import SwiftUI
import AppKit

// MARK: - Bridge to the underlying NSTextView (used for ⌘F)

final class EditorBridge: ObservableObject {
    weak var textView: NSTextView?
    var noteID: String?
    var titleFocusNoteID: String?
    weak var titleTextField: NSTextField?
    private var focusGeneration = 0
    @Published var matchCount = 0
    /// Opened from a search: go to this instead of the end of the note, once.
    var landOn: String?

    func cancelPendingBodyFocus() { focusGeneration &+= 1 }

    /// A new card's Markdown view may mount after its lightweight title field.
    /// Retry the title-to-body handoff only while this note still owns focus.
    func focusBodyAfterTitle(for id: String) {
        focusGeneration &+= 1
        let generation = focusGeneration
        func attempt(_ remaining: Int) {
            guard focusGeneration == generation, titleFocusNoteID == id else { return }
            if noteID == id, let tv = textView, tv.window?.isKeyWindow == true {
                focusText()
            } else if remaining > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60.0) {
                    attempt(remaining - 1)
                }
            }
        }
        // Return is still being processed by AppKit's shared field editor.
        // Let it finish the title command/action before changing responders,
        // otherwise its remaining editing work can reclaim title focus.
        DispatchQueue.main.async { attempt(80) }
    }

    @discardableResult
    func focusTitle(for id: String) -> Bool {
        guard titleFocusNoteID == id, let field = titleTextField,
              let window = field.window, window.isKeyWindow else { return false }
        focusGeneration &+= 1 // cancel any older delayed body-focus request
        guard window.makeFirstResponder(field) else { return false }
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        NotyDiag.log("focusTitle target=\(id.prefix(6)) firstResp=\(window.firstResponder?.className ?? "nil")")
        return window.firstResponder === field || field.currentEditor() === window.firstResponder
    }

    func recount(_ q: String) {
        guard let tv = textView, !q.isEmpty else { matchCount = 0; return }
        let ns = tv.string as NSString
        var count = 0, loc = 0
        while loc < ns.length {
            let r = ns.range(of: q, options: [.caseInsensitive],
                             range: NSRange(location: loc, length: ns.length - loc))
            if r.location == NSNotFound { break }
            count += 1
            loc = r.location + max(1, r.length)
        }
        matchCount = count
    }

    func findNext(_ q: String, forward: Bool = true) {
        guard let tv = textView, !q.isEmpty else { return }
        let ns = tv.string as NSString
        let sel = tv.selectedRange()
        var found: NSRange

        if forward {
            let start = min(ns.length, NSMaxRange(sel))
            found = ns.range(of: q, options: [.caseInsensitive],
                             range: NSRange(location: start, length: ns.length - start))
            if found.location == NSNotFound {
                found = ns.range(of: q, options: [.caseInsensitive])   // wrap
            }
        } else {
            found = ns.range(of: q, options: [.caseInsensitive, .backwards],
                             range: NSRange(location: 0, length: sel.location))
            if found.location == NSNotFound {
                found = ns.range(of: q, options: [.caseInsensitive, .backwards])
            }
        }
        guard found.location != NSNotFound else { return }
        tv.setSelectedRange(found)
        tv.scrollRangeToVisible(found)
    }

    /// Turn the caret's line into a task, or strip the checkbox back off it.
    func toggleTaskLine() {
        guard let tv = textView, let storage = tv.textStorage else { return }
        let ns = tv.string as NSString
        let caret = min(tv.selectedRange().location, ns.length)
        let line = ns.lineRange(for: NSRange(location: caret, length: 0))
        let text = ns.substring(with: line)
        let taskPrefix = try! NSRegularExpression(pattern: "^([ \\t]*)[-*] +\\[[ xX]\\] +")
        let full = NSRange(location: 0, length: (text as NSString).length)
        let match = taskPrefix.firstMatch(in: text, range: full)
        let indentation = match?.range(at: 1).length ?? 0
        let prefix = match.map {
            NSRange(location: line.location + indentation,
                    length: $0.range.length - indentation)
        }
        let leadingWhitespace = (text as NSString).range(of: "^[ \\t]*",
                                                         options: .regularExpression).length
        let range = prefix ?? NSRange(location: line.location + leadingWhitespace, length: 0)
        let replacement = prefix == nil ? "- [ ] " : ""
        guard tv.shouldChangeText(in: range, replacementString: replacement) else { return }
        storage.replaceCharacters(in: range, with: replacement)
        tv.didChangeText()
    }

    /// Make the text view first responder and place the caret at the end of
    /// the note. The caret always lands at the end so the scroll view has
    /// something to follow — a caret at location 0 on a view that is already
    /// scrolled to the top is invisible, and the user gets no feedback that
    /// the new note has loaded.
    func focusText() {
        guard let tv = textView, let window = tv.window else {
            NotyDiag.log("focusText: no tv or window"); return
        }
        focusGeneration &+= 1
        let generation = focusGeneration
        window.layoutIfNeeded()
        let target = landOn.flatMap { word -> NSRange? in
            let found = (tv.string as NSString).range(of: word, options: SearchResults.options)
            return found.location == NSNotFound ? nil : found
        }
        landOn = nil
        Self.placeCaret(in: tv, at: target)
        window.makeFirstResponder(tv)
        NotyDiag.log("focusText firstResp=\(window.firstResponder?.className ?? "nil") sel=\(tv.selectedRange) len=\(tv.string.utf16.count) visibleOrigin=\(tv.enclosingScrollView?.contentView.bounds.origin ?? .zero)")
        // SwiftUI's hosting view can re-take first responder in the same
        // pass that built the text view; re-assert on the next runloop to
        // win that race, and again a frame later to win the host's pass.
        DispatchQueue.main.async { [weak self, weak tv] in
            guard let self, let tv = tv, self.textView === tv,
                  self.focusGeneration == generation,
                  let w = tv.window else { return }
            w.makeFirstResponder(tv)
            Self.placeCaret(in: tv, at: target)
            if let target {
                (tv as? NativeTextView).map(NoteCaretFollowController.revealCaret)
                tv.showFindIndicator(for: target)
            }
            NotyDiag.log("focusText async1 firstResp=\(w.firstResponder?.className ?? "nil") sel=\(tv.selectedRange)")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0 / 60.0) { [weak self, weak tv] in
            // The note may still have been growing to its size a moment ago.
            if target != nil, let tv = tv as? NativeTextView, self?.textView === tv, self?.focusGeneration == generation {
                NoteCaretFollowController.revealCaret(in: tv)
            }
            guard let self, let tv = tv, self.textView === tv,
                  self.focusGeneration == generation,
                  let w = tv.window, w.firstResponder !== tv else { return }
            w.makeFirstResponder(tv)
            Self.placeCaret(in: tv, at: target)
            NotyDiag.log("focusText async3 firstResp=\(w.firstResponder?.className ?? "nil") sel=\(tv.selectedRange)")
        }
    }

    private static func placeCaret(in tv: NSTextView, at target: NSRange?) {
        let totalLen = tv.string.utf16.count
        // After the match, not over it: the next key typed must not replace it.
        tv.selectedRange = NSRange(location: min(totalLen, target.map(NSMaxRange) ?? totalLen), length: 0)
        // Reading `layoutManager` on a TextKit 2 view switches it permanently
        // to TextKit 1. That drops the engine's custom drawing fragments while
        // its source text remains hidden, leaving blank checkboxes/formulas.
        if let layout = tv.textLayoutManager {
            if let document = layout.textContentManager?.documentRange {
                layout.ensureLayout(for: document)
            }
        } else if let lm = tv.layoutManager, let tc = tv.textContainer {
            lm.ensureLayout(for: tc)
        }
        tv.scrollRangeToVisible(tv.selectedRange)
    }
}

/// Collapses glyphs carrying `.notyHidden` to nothing. This is the only way to
/// hide characters without deleting them: colouring them clear still leaves
/// their width behind, and the caret still walks through them.
final class HidingLayoutManager: NSLayoutManager {
    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage else { return }
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        storage.enumerateAttribute(.notyTableRow, in: characters) { value, range, _ in
            guard let row = value as? MarkdownTableRow else { return }
            let glyph = self.glyphIndexForCharacter(at: range.location)
            let fragment = self.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            row.draw(in: NSRect(x: origin.x + fragment.minX + (self.textContainers.first?.lineFragmentPadding ?? 5),
                                y: origin.y + fragment.minY,
                                width: row.widths.reduce(0, +), height: row.height))
        }
    }

    override func setGlyphs(_ glyphs: UnsafePointer<CGGlyph>,
                            properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
                            characterIndexes charIndexes: UnsafePointer<Int>,
                            font aFont: NSFont,
                            forGlyphRange glyphRange: NSRange) {
        guard let storage = textStorage else {
            super.setGlyphs(glyphs, properties: props, characterIndexes: charIndexes,
                            font: aFont, forGlyphRange: glyphRange)
            return
        }
        var edited = Array(UnsafeBufferPointer(start: props, count: glyphRange.length))
        var changed = false
        for i in 0..<glyphRange.length {
            let ci = charIndexes[i]
            guard ci < storage.length else { continue }
            if storage.attribute(.notyHidden, at: ci, effectiveRange: nil) != nil {
                // Keep paragraph terminators as control glyphs. Nulling them
                // merges every rendered table row into one line fragment.
                let character = storage.mutableString.character(at: ci)
                if character == 10 || character == 13 { continue }
                edited[i] = .null
                changed = true
            }
        }
        guard changed else {
            super.setGlyphs(glyphs, properties: props, characterIndexes: charIndexes,
                            font: aFont, forGlyphRange: glyphRange)
            return
        }
        edited.withUnsafeBufferPointer { buf in
            super.setGlyphs(glyphs, properties: buf.baseAddress!, characterIndexes: charIndexes,
                            font: aFont, forGlyphRange: glyphRange)
        }
    }
}

// MARK: - NSTextView wrapper

/// Text view that treats a leading ☐ / ☑ as a real checkbox: clicking the box
/// toggles it, Return carries the list on, and finished lines get struck through.
final class TaskTextView: NSTextView {
    var editingTable: NSRange?
    var tablePresentationChanged: (() -> Void)?
    private var pendingTableResize = false

    override func setFrameSize(_ newSize: NSSize) {
        let changed = abs(newSize.width - frame.width) > 1
        super.setFrameSize(newSize)
        guard changed, !pendingTableResize else { return }
        pendingTableResize = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingTableResize = false
            self.tablePresentationChanged?()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if revealTable(at: point) { return }
        if toggleBox(at: point) { return }
        // ⌘-click follows a link. A plain click has to keep placing the caret —
        // the note is a thing you edit first and read second.
        if event.modifierFlags.contains(.command), openLink(at: point) { return }
        super.mouseDown(with: event)
    }

    private func revealTable(at point: NSPoint) -> Bool {
        guard let storage = textStorage, let layout = layoutManager,
              let container = textContainer else { return false }
        layout.ensureLayout(for: container)
        var hit: NSRange?
        var table: NSRange?
        storage.enumerateAttribute(.notyTableRow, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard let row = value as? MarkdownTableRow else { return }
            let glyph = layout.glyphIndexForCharacter(at: range.location)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let rect = NSRect(x: self.textContainerOrigin.x + line.minX,
                              y: self.textContainerOrigin.y + line.minY,
                              width: row.widths.reduce(0, +), height: row.height)
            guard rect.contains(point) else { return }
            hit = range
            table = (storage.attribute(.notyTableRange, at: range.location, effectiveRange: nil) as? NSValue)?.rangeValue
            stop.pointee = true
        }
        guard let hit, let table else { return false }
        editingTable = table
        tablePresentationChanged?()
        window?.makeFirstResponder(self)
        setSelectedRange(NSRange(location: hit.location, length: 0))
        scrollRangeToVisible(selectedRange())
        return true
    }

    /// Readline-style cursor + edit keys. ⌃P/⌃N provide alternate line
    /// movement alongside the normal ↑/↓ keys; ⌃B/⌃F do character motion —
    /// the rest of vim's `$ 0 w b D C` family maps to ⌃E/⌃A/⌥F/⌥B/⌃K/⌃U.
    /// Marked text (IME) is left to super so composing still works.
    override func keyDown(with event: NSEvent) {
        if hasMarkedText() {
            super.keyDown(with: event); return
        }
        if let action = Self.readlineAction(for: event), responds(to: action) {
            perform(action, with: event); return
        }
        super.keyDown(with: event)
    }

    /// ⌘ is reserved for app-level actions; only ⌃ and ⌥ are remapped here.
    private static func readlineAction(for event: NSEvent) -> Selector? {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !mods.contains(.command) else { return nil }
        let chars = event.charactersIgnoringModifiers ?? ""
        let ctrl = mods.contains(.control)
        let opt = mods.contains(.option)
        if ctrl, !opt {
            switch chars {
            case "a": return #selector(NSResponder.moveToBeginningOfLine(_:))
            case "e": return #selector(NSResponder.moveToEndOfLine(_:))
            case "b": return #selector(NSResponder.moveBackward(_:))
            case "f": return #selector(NSResponder.moveForward(_:))
            case "n": return #selector(NSResponder.moveDown(_:))
            case "p": return #selector(NSResponder.moveUp(_:))
            case "d": return #selector(NSResponder.deleteForward(_:))
            case "h": return #selector(NSResponder.deleteBackward(_:))
            case "k": return #selector(NSResponder.deleteToEndOfLine(_:))
            case "u": return #selector(NSResponder.deleteToBeginningOfLine(_:))
            case "w": return #selector(NSResponder.deleteWordBackward(_:))
            default: return nil
            }
        }
        if opt, !ctrl {
            switch chars.lowercased() {
            case "b": return #selector(NSResponder.moveWordBackward(_:))
            case "f": return #selector(NSResponder.moveWordForward(_:))
            case "d": return #selector(NSResponder.deleteWordForward(_:))
            case "\u{7F}": return #selector(NSResponder.deleteWordBackward(_:))   // ⌥⌫
            default: return nil
            }
        }
        return nil
    }

    /// Returns true when the click landed on a link and opened it.
    private func openLink(at point: NSPoint) -> Bool {
        guard let storage = textStorage, storage.length > 0 else { return false }
        let index = min(characterIndexForInsertion(at: point), storage.length - 1)
        guard let value = storage.attribute(.link, at: index, effectiveRange: nil) else { return false }
        // The engine only ever stores a vetted URL here, but this is the point
        // where a note's own text would reach NSWorkspace, so it is checked again.
        let raw = (value as? URL)?.absoluteString ?? value as? String
        guard let raw, let url = EditorStyleEngine.openableURL(raw) else { return false }
        NSWorkspace.shared.open(url)
        return true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard let lm = layoutManager, let tc = textContainer,
              let storage = textStorage else { return }
        let ns = storage.mutableString
        guard ns.length > 0, !visibleRect.isEmpty else { return }

        let origin = textContainerOrigin
        var containerVisible = visibleRect
        containerVisible.origin.x -= origin.x
        containerVisible.origin.y -= origin.y
        let visibleGlyphs = lm.glyphRange(forBoundingRect: containerVisible, in: tc)
        let visibleCharacters = lm.characterRange(forGlyphRange: visibleGlyphs,
                                                   actualGlyphRange: nil)
        let safeLocation = min(visibleCharacters.location, ns.length)
        let safeLength = min(visibleCharacters.length, ns.length - safeLocation)
        let lines = ns.lineRange(for: NSRange(location: safeLocation, length: safeLength))

        ns.enumerateSubstrings(in: lines,
                               options: .byLines) { sub, range, _, _ in
            guard let sub, Tasks.isTask(sub) else { return }
            let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: range.location, length: 1),
                                       actualCharacterRange: nil)
            var r = lm.boundingRect(forGlyphRange: glyphs, in: tc)
            r.origin.x += origin.x
            r.origin.y += origin.y
            self.addCursorRect(r.insetBy(dx: -3, dy: -2), cursor: .pointingHand)
        }
    }

    /// Returns true when the click landed on a checkbox and was consumed.
    private func toggleBox(at point: NSPoint) -> Bool {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage else { return false }
        let ns = string as NSString
        guard ns.length > 0 else { return false }

        let index = min(characterIndexForInsertion(at: point), max(0, ns.length - 1))
        let line = ns.lineRange(for: NSRange(location: index, length: 0))
        guard line.length > 0 else { return false }
        let first = ns.character(at: line.location)
        guard first == Tasks.open.unicodeScalars.first!.value ||
              first == Tasks.done.unicodeScalars.first!.value else { return false }

        let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: line.location, length: 1),
                                   actualCharacterRange: nil)
        var box = lm.boundingRect(forGlyphRange: glyphs, in: tc)
        box.origin.x += textContainerOrigin.x
        box.origin.y += textContainerOrigin.y
        guard box.insetBy(dx: -4, dy: -3).contains(point) else { return false }

        let target = NSRange(location: line.location, length: 1)
        let flipped = String(first == Tasks.open.unicodeScalars.first!.value ? Tasks.done : Tasks.open)
        guard shouldChangeText(in: target, replacementString: flipped) else { return true }
        storage.replaceCharacters(in: target, with: flipped)
        didChangeText()
        return true
    }
}

struct NoteTextView: View {
    @StateObject private var slashMenu = SlashMenuController()
    @Binding var text: String
    let ink: NSColor
    let bridge: EditorBridge
    var noteID: String?
    var autofocus: Bool
    var fontSize: CGFloat = 13.5
    var markdownEnabled: Bool = Settings.markdownStyling
    var textDirection: NoteTextDirection = .automatic
    var styleToken: String = ""

    static func bodyFont(_ size: CGFloat) -> NSFont { Ink.body(size) }

    private var markdownBinding: Binding<String> {
        Binding(get: { Tasks.toMarkdown(text) },
                set: { text = Tasks.fromMarkdown($0) })
    }

    private var engine: NativeTextViewWrapper {
        var theme = MarkdownEditorTheme.default
        theme.bodyText = ink
        theme.strikethroughColor = ink
        theme.mutedText = ink.withAlphaComponent(0.6)
        theme.latexLightModeText = ink
        theme.latexDarkModeText = ink
        var configuration = MarkdownEditorConfiguration.default
        configuration.theme = theme
        configuration.services.latex = NotyLatexRenderer()
        configuration.services.syntaxHighlighter = NotySyntaxHighlighter(ink: ink)
        configuration.services.images = NotyImageProvider()
        configuration.imageEmbed.minimumWidth = 1
        let rhythm = Settings.noteRhythm
        configuration.textInsets = TextInsets(horizontal: rhythm.horizontalInset, vertical: rhythm.verticalInset)
        configuration.paragraph.spacingFactor = rhythm.spacingFactor
        configuration.paragraph.lineHeightExtraSpacing = rhythm.lineHeightExtraSpacing
        // Keep list markers near the writing edge in a narrow floating card.
        // The text insets already leave room for the task checkbox to hang left.
        configuration.lists.indentPerLevel = 6
        configuration.lists.extraLineHeight = rhythm.lineHeightExtraSpacing
        configuration.blockquote.extraLineHeight = max(0, rhythm.lineHeightExtraSpacing - 2)
        configuration.rawSourceMode = !markdownEnabled
        configuration.editsTablesInPlace = true
        return NativeTextViewWrapper(text: markdownBinding,
                                     configuration: configuration,
                                     fontName: Self.bodyFont(fontSize).fontName,
                                     fontSize: Self.bodyFont(fontSize).pointSize,
                                     documentId: noteID ?? "noty-untitled",
                                     onPasteImage: { NotyImages.paste($0) },
                                     onInlinePreviewKey: { slashMenu.handle($0) },
                                     blockCommands: markdownEnabled ? SlashCommands.all : [],
                                     onBlockCompletion: { slashMenu.receive($0) },
                                     pendingBlockCompletion: $slashMenu.pending)
    }

    var body: some View {
        engine.background {
            EditorBridgeProbe(bridge: bridge, noteID: noteID,
                              autofocus: autofocus, textDirection: textDirection,
                              slashMenu: slashMenu)
                .frame(width: 0, height: 0)
        }
        .onDisappear { slashMenu.detach() }
    }
}

/// Finds the engine-owned NSTextView without wrapping or replacing its native
/// representable coordinator. This keeps the engine's focus, IME, and undo
/// lifecycle intact while exposing Noty's existing find/card-focus bridge.
struct EditorBridgeProbe: NSViewRepresentable {
    let bridge: EditorBridge
    let noteID: String?
    let autofocus: Bool
    let textDirection: NoteTextDirection
    var slashMenu: SlashMenuController? = nil

    final class Coordinator {
        weak var connectedTextView: NSTextView?
        weak var bridge: EditorBridge?
        var connectedNoteID: String?
        var generation = 0
        weak var slashMenu: SlashMenuController?
        var imageResizer: NoteImageResizeController?
        var caretFollower: NoteCaretFollowController?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        view.isHidden = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.bridge = bridge
        coordinator.slashMenu = slashMenu
        coordinator.generation &+= 1
        connect(view, coordinator: coordinator, generation: coordinator.generation)
    }

    private func connect(_ view: NSView, coordinator: Coordinator,
                         generation: Int, attempts: Int = 80) {
        DispatchQueue.main.async { [weak view, weak bridge] in
            guard let view, let bridge, coordinator.generation == generation else { return }
            guard let scroll = Self.findEngineScroll(from: view, documentID: noteID ?? "noty-untitled"),
                  let textView = scroll.nativeTextView else {
                // The representable's update can precede attachment of the
                // engine's scroll view. Retry until that same mount completes.
                guard attempts > 0 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60.0) { [weak view] in
                    guard let view, coordinator.generation == generation else { return }
                    connect(view, coordinator: coordinator, generation: generation,
                            attempts: attempts - 1)
                }
                return
            }
            let isNewEditor = coordinator.connectedTextView !== textView || coordinator.connectedNoteID != noteID
            coordinator.connectedTextView = textView
            coordinator.connectedNoteID = noteID
            bridge.textView = textView
            bridge.noteID = noteID
            textView.registerImageDrops()
            if isNewEditor {
                coordinator.imageResizer?.detach()
                coordinator.imageResizer = NoteImageResizeController(editor: textView)
                coordinator.caretFollower?.detach()
                coordinator.caretFollower = NoteCaretFollowController(editor: textView)
            }
            coordinator.imageResizer?.scheduleUpdate()
            slashMenu?.bind(to: textView, documentId: noteID ?? "noty-untitled")
            NoteTextView.applyTextDirection(textDirection, to: textView)
            if isNewEditor, autofocus {
                let end = textView.string.utf16.count
                textView.setSelectedRange(NSRange(location: end, length: 0))
                textView.scrollRangeToVisible(textView.selectedRange())
            }
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.imageResizer?.detach()
        coordinator.imageResizer = nil
        coordinator.caretFollower?.detach()
        coordinator.caretFollower = nil
        coordinator.slashMenu?.detach()
        coordinator.generation &+= 1
        if let textView = coordinator.connectedTextView,
           coordinator.bridge?.textView === textView {
            coordinator.bridge?.textView = nil
            coordinator.bridge?.noteID = nil
        }
        coordinator.connectedTextView = nil
    }

    private static func findEngineScroll(from view: NSView, documentID: String) -> NSScrollView? {
        var root = view
        while let parent = root.superview { root = parent }
        return firstEngineScroll(in: root, documentID: documentID)
    }

    private static func firstEngineScroll(in view: NSView, documentID: String) -> NSScrollView? {
        if let scroll = view as? NSScrollView, let editor = scroll.nativeTextView,
           (editor.delegate as? NativeTextViewCoordinator)?.documentId == documentID { return scroll }
        for child in view.subviews {
            if let found = firstEngineScroll(in: child, documentID: documentID) { return found }
        }
        return nil
    }
}

extension NoteTextView {
    static func applyTextDirection(_ direction: NoteTextDirection, to textView: NSTextView) {
        guard direction != .automatic else { return }
        textView.baseWritingDirection = direction.writingDirection
        textView.alignment = direction.alignment
    }
}

// MARK: - Editor

struct NoteTextDirectionLabel: View {
    let direction: NoteTextDirection
    let foreground: Color

    var body: some View {
        Group {
            if let symbol = direction.symbol {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
            } else {
                Text(L10n.text("direction.auto_short"))
                    .font(.system(size: 9.5, weight: .semibold))
            }
        }
        .foregroundStyle(foreground)
        .frame(width: direction == .automatic ? 27 : 18, height: 18)
        .contentShape(Rectangle())
    }
}

struct NoteTextDirectionMenu: View {
    let direction: NoteTextDirection
    let foreground: Color
    let select: (NoteTextDirection) -> Void

    var body: some View {
        Menu {
            ForEach(NoteTextDirection.allCases) { option in
                Button(option == direction ? "✓ \(option.title)" : option.title) {
                    select(option)
                }
            }
        } label: {
            NoteTextDirectionLabel(direction: direction, foreground: foreground)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        // Borderless menus use the control tint for their label on macOS,
        // overriding the label's foreground style (most visibly for "Auto").
        .tint(foreground)
        .fixedSize()
        .help(L10n.format("help.text_direction", direction.title))
    }
}

struct NoteEditorView: View {
    let note: Note
    @ObservedObject var deck: DeckModel
    unowned let controller: DeckController
    var edge: DeckEdge = .right

    @State private var text = ""
    @State private var title = ""
    @State private var saveWork: DispatchWorkItem?
    @State private var titleSaveWork: DispatchWorkItem?
    @State private var savedAt: Date?
    @State private var markdownSavedURL: URL?
    @State private var detaching = false
    @FocusState private var findFocused: Bool

    private var pal: NoteColor { note.palette }

    var body: some View {
        Group {
            // On the sides the tab faces into the screen. Along the top it stays
            // where it hung, so the note drops down out of it.
            switch edge {
            case .right: HStack(spacing: 0) { gutter; sheet }
            case .left:  HStack(spacing: 0) { sheet; gutter }
            case .top:   VStack(spacing: 0) { gutter; sheet }
            }
        }
        .frame(width: deck.noteSize.width, height: deck.noteSize.height)
        .background(
            noteShape
                .fill(pal.paper)
                .shadow(color: .black.opacity(0.34), radius: 28, x: edge.inward(12).width, y: 12)
        )
        .clipShape(noteShape)
        .overlay(noteShape.strokeBorder(Color.black.opacity(0.07), lineWidth: 0.5))
        // After the paper, not before it: a note being pulled off must not leave
        // a blank sheet behind on the edge.
        .opacity(deck.detachingID == note.id ? 0 : 1)
        .onAppear {
            text = note.body
            title = note.title
            savedAt = note.modified
        }
        .onChange(of: text) { _, v in markdownSavedURL = nil; scheduleSave(v) }
        .onChange(of: title) { _, v in markdownSavedURL = nil; scheduleTitleSave(v) }
        .onChange(of: deck.findQuery) { _, q in
            if q != nil { findFocused = true } else { deck.bridge.focusText() }
        }
        .onDisappear {
            flush()
        }
    }

    /// Rounded where it leaves the deck, square where it meets the screen edge.
    /// Along the top it hangs clear of the edge, so there it is rounded all round.
    private var noteShape: UnevenRoundedRectangle {
        edge.isTop
            ? UnevenRoundedRectangle(cornerRadii: .init(topLeading: 14, bottomLeading: 14,
                                                        bottomTrailing: 14, topTrailing: 14),
                                     style: .continuous)
            : edgeTabShape(edge, radius: 14)
    }

    // MARK: The note itself

    private var sheet: some View {
        VStack(spacing: 0) {
            header
            if deck.findQuery != nil { findBar }
            NoteTextView(text: $text, ink: NSColor(pal.ink),
                         bridge: deck.bridge, noteID: note.id,
                         autofocus: deck.titleFocusNoteID != note.id,
                         fontSize: deck.fontSize,
                         markdownEnabled: deck.markdown,
                         textDirection: note.textDirection,
                         styleToken: "\(note.color)|\(deck.fontSize)|\(Settings.noteFontName)|\(deck.markdown)")
            footer
        }
    }

    /// The note's own tab, carried along so it reads as growing out of the deck.
    ///
    /// `rotationEffect` is a render transform, not a layout one: a rotated label
    /// still *measures* at its unrotated width, so the tint has to be sized on its
    /// own and the label clipped into it, or the background bleeds across the note.
    private var gutter: some View {
        Rectangle()
            .fill(edge.isTop ? pal.chip : pal.tab)
            .frame(width: edge.isTop ? nil : DeckGeom.gutterWidth,
                   height: edge.isTop ? 18 : nil)
            .overlay {
                if edge.isTop {
                    // The title is upright just below; repeating it here only
                    // clutters. A grip says what this strip is for.
                    Capsule().fill(pal.ink.opacity(0.28)).frame(width: 36, height: 4)
                } else {
                    Text(note.displayTitle.uppercased())
                        .font(Ink.tabFont)
                        .tracking(Ink.tabTracking)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(pal.ink.opacity(0.7))
                        .frame(width: DeckGeom.editorHeight - 44)
                        .rotationEffect(edge.labelAngle)
                }
            }
            .clipped()
            .contextMenu { NoteColorMenu(note: note) }
            .contentShape(Rectangle())
            .overlay(alignment: edge.side) {
                if !edge.isTop {
                    EdgeLine()
                        .stroke(style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                        .foregroundStyle(pal.ink.opacity(0.22))
                        .frame(width: 1)
                }
            }
            // Grab the tab and pull the note off the deck: past the threshold
            // the floating panel takes over under the cursor, and the sheet
            // here hides but stays in the hierarchy — removing it would end
            // this very gesture mid-drag.
            .gesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .onChanged { v in
                    if detaching {
                        StickyBoard.shared.drag(note.id, to: NSEvent.mouseLocation)
                    } else if edge.inwardTravel(v.translation) > 40 {
                        detaching = true
                        deck.isDragging = true
                        flush()
                        controller.detachExpandedNote(at: NSEvent.mouseLocation)
                    }
                }
                .onEnded { _ in
                    guard detaching else { return }
                    detaching = false
                    deck.isDragging = false
                    controller.finishDetach()
                })
    }

    private var header: some View {
        HStack(spacing: 8) {
            // Draw the independent title placeholder with the paper's ink so
            // it remains legible in dark mode too.
            NoteTitleField(text: $title, bridge: deck.bridge, noteID: note.id,
                           fontSize: 12.5, ink: NSColor(pal.ink)) {
                flushTitle()
            }
            .contextMenu {
                if note.hasCustomTitle {
                    Button(L10n.text("note.title_reset")) {
                        title = ""
                        NoteStore.shared.updateTitle(id: note.id, title: "")
                    }
                }
            }

            Spacer(minLength: 6)
            Text(savedAt.map { L10n.format("note.saved", Fmt.ago($0)) }
                 ?? L10n.text("note.not_saved"))
                .font(.system(size: 10))
                .foregroundStyle(pal.ink.opacity(0.42))
            Button { controller.post(note.id) } label: {
                Image(systemName: "rectangle.portrait.on.rectangle.portrait.angled")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 20, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(pal.ink.opacity(0.4))
            .help(L10n.text("help.tear_off"))
            Button { NoteStore.shared.togglePin(id: note.id) } label: {
                Image(systemName: note.pinned ? "pin.fill" : "pin")
                    .font(.system(size: 11, weight: .semibold))
                    .rotationEffect(.degrees(note.pinned ? 0 : 32))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(pal.ink.opacity(note.pinned ? 0.85 : 0.4))
            .help(note.pinned ? L10n.text("help.unpin") : L10n.text("help.pin"))

        }
        .padding(.horizontal, 14)
        .frame(height: 32)
    }

    private var findBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10)).foregroundStyle(pal.ink.opacity(0.45))
            TextField(L10n.text("note.find_placeholder"), text: Binding(
                get: { deck.findQuery ?? "" },
                set: { deck.findQuery = $0; deck.bridge.recount($0) }))
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(pal.ink)
                .focused($findFocused)
                .onSubmit { deck.bridge.findNext(deck.findQuery ?? "") }
            Text(deck.bridge.matchCount == 0 ? "—" : "\(deck.bridge.matchCount)")
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(pal.ink.opacity(0.45))
            Button { deck.bridge.findNext(deck.findQuery ?? "", forward: false) } label: {
                Image(systemName: "chevron.up").font(.system(size: 9, weight: .bold))
            }.buttonStyle(.plain).foregroundStyle(pal.ink.opacity(0.55))
            Button { deck.bridge.findNext(deck.findQuery ?? "") } label: {
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }.buttonStyle(.plain).foregroundStyle(pal.ink.opacity(0.55))
        }
        .padding(.horizontal, 14)
        .frame(height: 28)
        .background(pal.ink.opacity(0.04))
    }

    private var footer: some View {
        HStack(spacing: 7) {
            ForEach(NoteColor.choices, id: \.markerID) { color in
                Button {
                    NoteStore.shared.setColor(id: note.id, color: color.markerID)
                } label: {
                    Circle()
                        .fill(color.dash)
                        .frame(width: 11, height: 11)
                        .overlay(
                            Circle().strokeBorder(pal.ink.opacity(0.65),
                                lineWidth: color.markerID == pal.markerID ? 1.5 : 0)
                                .padding(-2.5)
                        )
                        .padding(2)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(color.localizedName)
            }
            Spacer(minLength: 8)
            footerButton(L10n.text(markdownSavedURL == nil ? "action.save_markdown" : "action.markdown_saved")) {
                // Finish native editing before exporting the current draft.
                controller.prepareForMarkdownSave()
                defer { controller.finishMarkdownSave() }
                flush()
                var snapshot = note
                snapshot.title = title
                snapshot.body = text
                if let url = Transfer.saveMarkdown(snapshot) { markdownSavedURL = url }
            }
            .help(markdownSavedURL?.path ?? L10n.text("help.save_markdown"))
            footerButton(L10n.text("action.archive")) {
                NoteStore.shared.setArchived(id: note.id, true)
                controller.collapse()
            }
            footerButton(L10n.text("action.delete")) {
                NoteStore.shared.delete(id: note.id)
                controller.collapse()
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
        .contentShape(Rectangle())
        .contextMenu { NoteColorMenu(note: note) }
    }

    private func footerButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(pal.ink.opacity(0.72))
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(pal.ink.opacity(0.08))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Autosave — 250 ms after typing stops

    private func scheduleSave(_ value: String) {
        let document = Note.splitDocumentTitle(title: title, body: value)
        if document.body != value {
            title = document.title
            text = document.body
            return
        }
        saveWork?.cancel()
        let work = DispatchWorkItem {
            NoteStore.shared.updateBody(id: note.id, body: value)
            savedAt = Date()
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func scheduleTitleSave(_ value: String) {
        titleSaveWork?.cancel()
        let work = DispatchWorkItem {
            NoteStore.shared.updateTitle(id: note.id, title: value)
            savedAt = Date()
        }
        titleSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func flushTitle() {
        titleSaveWork?.cancel()
        NoteStore.shared.updateTitle(id: note.id, title: title)
    }

    private func flush() {
        saveWork?.cancel()
        titleSaveWork?.cancel()
        NoteStore.shared.updateBody(id: note.id, body: text)
        NoteStore.shared.updateTitle(id: note.id, title: title)
    }
}
