import AppKit
import Foundation

/// A host-defined block insertion. The engine owns context and native edits;
/// the host owns command labels, aliases, and picker UI.
public struct MarkdownBlockCommand: Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let symbol: String
    public let insertion: String
    public let caretOffset: Int?
    public let aliases: [String]

    public init(id: String, title: String, subtitle: String, symbol: String,
                insertion: String, caretOffset: Int? = nil, aliases: [String] = []) {
        self.id = id; self.title = title; self.subtitle = subtitle
        self.symbol = symbol
        self.insertion = insertion; self.caretOffset = caretOffset
        self.aliases = aliases
    }
}

public struct BlockCompletionContext: Sendable {
    public let documentId: String
    public let replacementRange: NSRange
    public let expectedText: String
    /// Rectangle in the scroll view's content viewport coordinates.
    public let caretRect: CGRect
    public let candidates: [MarkdownBlockCommand]
}

public struct BlockCompletionRequest: Sendable {
    public let id = UUID()
    public let documentId: String
    public let replacementRange: NSRange
    public let expectedText: String
    public let commandId: String

    public init(context: BlockCompletionContext, command: MarkdownBlockCommand) {
        documentId = context.documentId
        replacementRange = context.replacementRange
        expectedText = context.expectedText
        commandId = command.id
    }
}

extension NativeTextViewCoordinator {
    private static let completionPrefix = try! NSRegularExpression(
        pattern: #"^[ \t]*(?:(?:[-*+]|[0-9]{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?)?(?=/)"#
    )

    func dismissBlockCompletion() {
        let wasActive = blockCompletionContext != nil
        guard wasActive else { return }
        blockCompletionContext = nil
        blockCompletionGeneration &+= 1
        let generation = blockCompletionGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.blockCompletionGeneration == generation else { return }
            self.onBlockCompletion?(nil)
        }
    }

    /// Only standalone slash queries at a paragraph's end are eligible.
    /// Code/math, selections, IME composition and read-only/raw modes stay native.
    func updateBlockCompletion(_ tv: NSTextView, text: NSString,
                               protectedTokens: [MarkdownToken], suppressed: Bool = false) {
        guard !suppressed, !configuration.rawSourceMode, !isWritingToolsActive,
              !isProgrammaticEdit, !isRebuildingDocument, tv.isEditable,
              !tv.hasMarkedText(), onBlockCompletion != nil, !blockCommands.isEmpty,
              let documentId, let window = tv.window, window.isKeyWindow,
              window.firstResponder === tv else {
            dismissBlockCompletion(); return
        }
        let selection = tv.selectedRange()
        guard selection.length == 0, selection.location <= text.length else {
            dismissBlockCompletion(); return
        }
        let caret = selection.location
        guard !protectedTokens.contains(where: {
            switch $0.kind {
            case .codeBlock, .inlineCode, .inlineLatex, .blockLatex:
                return caret >= $0.range.location && caret <= NSMaxRange($0.range)
            default: return false
            }
        }) else { dismissBlockCompletion(); return }

        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd,
                          for: NSRange(location: caret, length: 0))
        guard caret == contentsEnd, caret - start <= 128 else {
            dismissBlockCompletion(); return
        }
        let line = text.substring(with: NSRange(location: start, length: caret - start))
        let lineText = line as NSString
        guard let prefix = Self.completionPrefix.firstMatch(in: line, range: NSRange(location: 0, length: lineText.length)) else {
            dismissBlockCompletion(); return
        }
        let expected = lineText.substring(from: NSMaxRange(prefix.range))
        let query = String(expected.dropFirst())
        // Slash paths, whitespace and ordinary sentences stay literal text.
        // Stable IDs make English shortcuts work in every UI language.
        guard query.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }),
              !query.contains("/"),
              let rect = tv.viewRect(forCharacterRange: selection, using: layoutBridge) else {
            dismissBlockCompletion(); return
        }
        func matches(_ value: String) -> Bool {
            value.range(of: query, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
        }
        // Prefer names the picker actually displays (and stable command IDs).
        // Aliases are a fallback: /l means Link, while /la still finds LaTeX.
        let primary = blockCommands.filter { matches($0.id) || matches($0.title) }
        let candidates: [MarkdownBlockCommand]
        if query.isEmpty {
            candidates = blockCommands
        } else if !primary.isEmpty {
            candidates = primary
        } else {
            candidates = blockCommands.filter { $0.aliases.contains(where: matches) }
        }
        guard !candidates.isEmpty else { dismissBlockCompletion(); return }
        let context = BlockCompletionContext(
            documentId: documentId,
            replacementRange: NSRange(location: caret - (expected as NSString).length,
                                      length: (expected as NSString).length),
            expectedText: expected, caretRect: rect, candidates: candidates)
        blockCompletionContext = context // Key routing must become active synchronously.
        blockCompletionGeneration &+= 1
        let generation = blockCompletionGeneration
        DispatchQueue.main.async { [weak self, weak tv] in
            guard let self, let tv,
                  self.blockCompletionGeneration == generation,
                  self.documentId == context.documentId,
                  tv.window?.isKeyWindow == true, tv.window?.firstResponder === tv else { return }
            self.onBlockCompletion?(context)
        }
    }

    func applyBlockCompletion(_ request: BlockCompletionRequest, to tv: NSTextView) {
        lastAppliedBlockCompletionID = request.id
        guard !configuration.rawSourceMode, tv.isEditable, !tv.hasMarkedText(),
              tv.window?.isKeyWindow == true, tv.window?.firstResponder === tv,
              request.documentId == documentId,
              let live = blockCompletionContext,
              live.documentId == request.documentId,
              live.replacementRange == request.replacementRange,
              live.expectedText == request.expectedText,
              tv.selectedRange() == NSRange(location: NSMaxRange(request.replacementRange), length: 0),
              let command = live.candidates.first(where: { $0.id == request.commandId }) else {
            dismissBlockCompletion(); return
        }
        let text = tv.string as NSString
        let range = request.replacementRange
        guard range.location != NSNotFound, NSMaxRange(range) <= text.length,
              text.substring(with: range) == request.expectedText else {
            dismissBlockCompletion(); return
        }
        dismissBlockCompletion()
        tv.breakUndoCoalescing()
        isProgrammaticEdit = true
        defer { isProgrammaticEdit = false }
        let lineRange = text.lineRange(for: NSRange(location: range.location, length: 0))
        let prefix = text.substring(with: NSRange(location: lineRange.location, length: range.location - lineRange.location))
        let continuation = String(prefix.map { $0 == "\t" ? "\t" : " " })
        let insertion = command.insertion.replacingOccurrences(of: "\n", with: "\n" + continuation)
        guard tv.shouldChangeText(in: range, replacementString: insertion) else { return }
        tv.textStorage?.replaceCharacters(in: range, with: insertion)
        tv.didChangeText()
        tv.undoManager?.setActionName(command.title)
        tv.breakUndoCoalescing()
        let offset = min(max(command.caretOffset ?? (command.insertion as NSString).length, 0),
                         (command.insertion as NSString).length)
        let preceding = (command.insertion as NSString).substring(to: offset)
        let indentationLength = preceding.filter { $0 == "\n" }.count * (continuation as NSString).length
        let location = min(range.location + offset + indentationLength, (tv.string as NSString).length)
        tv.setSelectedRange(NSRange(location: location, length: 0))
        tv.scrollRangeToVisible(tv.selectedRange())
    }
}

