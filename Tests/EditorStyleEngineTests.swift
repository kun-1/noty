import AppKit
import Darwin
import SQLite3
import SwiftUI

@main
struct EditorStyleEngineTests {
    private static var failures = 0

    static func main() {
        testSingleCharacterScope()
        testNewlineBoundaries()
        testDistantRangesStayDisjoint()
        testUTF16Ranges()
        testMarkedTextAccumulation()
        testMarkdownTaskStorageAdapter()
        testMarkdownEngineEditorIntegration()
        testMarkdownTaskAndLatexRendering()
        testEditorBridgeWaitsForEngineMount()
        testMarkdownListInputLayout()
        testScopedMarkdownAndTasks()
        testMarkdownTaskNormalization()
        testMarkdownTables()
        testIndependentTitleMigration()
        testTitleMigrationBackup()
        testMarkdownCanBeRemovedIncrementally()
        testMarkdownLinks()
        testStaleLinkAttributesAreCleared()
        testLongNotePlanningStaysLocal()
        testTextDirectionConfiguration()
        testLegacyArchiveDefaultsToAutomaticDirection()
        testTextDirectionDatabaseMigration()
        LocalizationTests.run { check($0, $1) }
        testCustomNoteTitleBehavior()
        testQuietPaletteCompatibility()
        testSingleNoteMarkdownSave()
        testTypedSlashCompletion()
        testDeleteUndoGrouping()
        testTitleReturnHandoff()
        testMultipleEditorBindings()
        testTypingFollowsCaret()
        NoteImageTests.run { check($0, $1) }
        NotePreviewTests.run { check($0, $1) }
        StickyLayoutTests.run { check($0, $1) }
        ClipperTests.run { check($0, $1) }
        StorageTests.run { check($0, $1) }
        SearchTests.run { check($0, $1) }
        CodeAndListTests.run { check($0, $1) }
        testCodeBlockInEditor()

        guard failures == 0 else {
            fputs("EditorStyleEngineTests: \(failures) failure(s)\n", stderr)
            exit(1)
        }
        print("EditorStyleEngineTests: all checks passed")
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        guard !condition() else { return }
        failures += 1
        fputs("\(file):\(line): failure: \(message)\n", stderr)
    }

    // The command-line test runner does not own application activation. Model
    // an eligible key window here; verify real focus separately in the app.
    private final class CompletionTestWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    private static func testDeleteUndoGrouping() {
        let note = TestNoteText("")
        let bridge = EditorBridge()
        let root = NoteTextView(text: Binding(get: { note.value }, set: { note.value = $0 }),
                                ink: .textColor, bridge: bridge,
                                noteID: "delete-undo-test", autofocus: false, markdownEnabled: true)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: 500, height: 400)
        let window = CompletionTestWindow(contentRect: hosting.frame, styleMask: [.titled],
                                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        defer { window.close() }
        guard let editor = findNativeTextView(in: hosting) else {
            check(false, "undo test must mount the native editor"); return
        }
        window.makeFirstResponder(editor)
        func key(_ characters: String, code: UInt16) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil,
                                              characters: characters, charactersIgnoringModifiers: characters,
                                              isARepeat: false, keyCode: code) else { return }
            window.sendEvent(event)
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        key("a", code: 0)
        key("b", code: 11)
        key("\u{7f}", code: 51)
        check(editor.string == "a", "backspace must remove the final typed character, got \(editor.string.debugDescription)")
        editor.undoManager?.undo()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        check(editor.string == "ab", "undo after deletion must restore the deleted character before undoing typing, got \(editor.string.debugDescription)")
        editor.undoManager?.redo()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        check(editor.string == "a", "redo must delete the restored character again")
        key("b", code: 11)
        check(editor.string == "ab", "typing after a deletion must insert normally")
        editor.undoManager?.undo()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        check(editor.string == "a", "undo must separate new typing from the preceding deletion")
        editor.undoManager?.undo()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        check(editor.string == "ab", "the next undo must restore the earlier deletion")
        key("\u{7f}", code: 51)
        key("\u{7f}", code: 51)
        check(editor.string.isEmpty, "consecutive backspaces must delete consecutive characters")
        editor.undoManager?.undo()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        check(editor.string == "ab", "consecutive backspaces must undo as one native editing group")
    }

    private static func testTypingFollowsCaret() {
        for markdown in [true, false] {
            let prefix = markdown ? "# 输入测试\n\n| 项目 | 内容 |\n| --- | --- |\n| 已有表格 | 光标应在后续文字中继续跟随 |\n\n" : ""
            let body = TestNoteText(prefix + (1...55).map { "第 \($0) 行：用于验证输入时的光标跟随。" }.joined(separator: "\n"))
            let bridge = EditorBridge()
            let root = NoteTextView(text: Binding(get: { body.value }, set: { body.value = $0 }),
                                    ink: .textColor, bridge: bridge, noteID: "caret-follow-\(markdown)",
                                    autofocus: false, markdownEnabled: markdown)
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(x: 0, y: 0, width: 360, height: 200)
            let window = CompletionTestWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            defer { window.close() }
            guard let tv = bridge.textView as? NativeTextView,
                  let scroll = tv.enclosingScrollView, let doc = scroll.documentView else {
                check(false, "caret regression must mount the native Noty editor"); continue
            }
            window.makeFirstResponder(tv)
            let originalLayout = tv.textLayoutManager
            tv.setSelectedRange(NSRange(location: tv.string.utf16.count, length: 0))
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)

            func checkCaret(_ message: String) {
                // firstRect returns zero for an offscreen CLI test window.
                // Read the actual last line fragment instead, independently
                // of the controller's insertion-segment measurement.
                guard let layout = tv.textLayoutManager else { check(false, "caret layout must exist"); return }
                layout.ensureLayout(for: layout.documentRange)
                var caret: NSRect = .zero
                layout.enumerateTextLayoutFragments(from: layout.documentRange.endLocation,
                                                     options: [.reverse, .ensuresLayout, .ensuresExtraLineFragment]) { fragment in
                    if let line = fragment.textLineFragments.last {
                        let local = line.typographicBounds.offsetBy(dx: fragment.layoutFragmentFrame.minX + tv.textContainerOrigin.x,
                                                                   dy: fragment.layoutFragmentFrame.minY + tv.textContainerOrigin.y)
                        caret = doc.convert(local, from: tv)
                    }
                    return false
                }
                let visible = scroll.contentView.bounds
                check(caret.height > 0 && caret.minY >= visible.minY - 1 && caret.maxY <= visible.maxY - 12,
                      "\(message), markdown=\(markdown), caret=\(caret), visible=\(visible)")
            }

            tv.insertText("\n新的输入行", replacementRange: tv.selectedRange())
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            check(scroll.contentView.bounds.minY > 0, "typing below the viewport must scroll to the insertion point")
            checkCaret("newline input must keep the caret visible with space below")
            for _ in 0..<5 {
                tv.insertText(String(repeating: "连续输入自动换行", count: 5), replacementRange: tv.selectedRange())
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                checkCaret("soft-wrapped text must keep following the current line")
            }

            tv.insertNewline(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            checkCaret("the empty last line must scroll into view after Return")
            tv.setMarkedText("正在输入中文", selectedRange: NSRange(location: 6, length: 0), replacementRange: tv.selectedRange())
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            checkCaret("Chinese marked-text input must keep its insertion line visible")
            tv.unmarkText()

            // Reading older text must not repeatedly pull the view back down.
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            check(abs(scroll.contentView.bounds.minY) < 1, "manual scrolling without typing must retain the reading position")

            // Exercise a user scroll arriving after an edit's reveal was queued,
            // as well as focus/document changes before the next run-loop turn.
            let queued = NoteCaretFollowController(editor: tv)
            queued.requestFollow()
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            check(abs(scroll.contentView.bounds.minY) < 1, "manual scrolling must cancel an already queued caret reveal")
            queued.requestFollow()
            window.makeFirstResponder(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            check(abs(scroll.contentView.bounds.minY) < 1, "queued caret follow must not scroll an inactive editor")
            window.makeFirstResponder(tv)
            queued.requestFollow()
            if let coordinator = tv.delegate as? NativeTextViewCoordinator {
                let previousID = coordinator.documentId
                coordinator.documentId = "another-note"
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                check(abs(scroll.contentView.bounds.minY) < 1, "queued caret follow must not scroll a newly selected document")
                coordinator.documentId = previousID
            }
            queued.requestFollow()
            queued.detach()
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            check(abs(scroll.contentView.bounds.minY) < 1, "dismantling an editor must cancel its pending caret reveal")

            tv.insertText("继续写", replacementRange: tv.selectedRange())
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            checkCaret("resuming typing must reveal the caret again")
            check(tv.textLayoutManager === originalLayout && originalLayout != nil,
                  "caret follow must keep the Markdown editor in TextKit 2")
        }
    }

    private static func testTitleReturnHandoff() {
        let bridge = EditorBridge()
        let title = TestNoteText("Initial title")
        let body = TestNoteText("")
        let id = "native-title-return"
        var submissions = 0
        let root = VStack {
            NoteTitleField(text: Binding(get: { title.value }, set: { title.value = $0 }),
                           bridge: bridge, noteID: id, fontSize: 13, ink: .textColor,
                           onSubmit: { submissions += 1 })
            NoteTextView(text: Binding(get: { body.value }, set: { body.value = $0 }),
                         ink: .textColor, bridge: bridge, noteID: id, autofocus: false)
        }
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        let window = CompletionTestWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        defer { window.close() }
        guard let field = bridge.titleTextField, let tv = bridge.textView else {
            check(false, "title regression must mount the real title control and Markdown body"); return
        }

        func beginTitle(_ value: String) -> NSTextView? {
            guard window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView else {
                check(false, "title regression must acquire AppKit's native field editor"); return nil
            }
            editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
            editor.insertText(value, replacementRange: editor.selectedRange())
            return editor
        }

        // Exercise the native control action path, not a direct call to our
        // coordinator. This was missing from the previous title test.
        guard let native = beginTitle("刚输入的标题") else { return }
        native.insertNewline(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        check(submissions == 1 && title.value == "刚输入的标题",
              "native field-editor Return must commit the current title exactly once")
        check(window.firstResponder === tv, "native title Return must focus the actual Markdown body")
        tv.insertText("正文内容", replacementRange: tv.selectedRange())
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        check(body.value == "正文内容" && title.value == "刚输入的标题",
              "typing after title Return must edit the body and preserve the title; body=\(body.value.debugDescription), title=\(title.value.debugDescription)")

        guard let commandEditor = beginTitle("Changed title") else { return }
        commandEditor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        check(window.firstResponder === commandEditor,
              "title Return must wait until AppKit finishes its current command before changing responders")
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        check(submissions == 2 && title.value == "Changed title" && window.firstResponder === tv,
              "command-delegate Return must also submit once and hand off to the body")

        guard let composing = beginTitle("Chinese ") else { return }
        composing.setMarkedText("标题", selectedRange: NSRange(location: 2, length: 0), replacementRange: composing.selectedRange())
        guard let coordinator = field.delegate as? NoteTitleField.Coordinator else { return }
        let handled = coordinator.control(field, textView: composing, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        check(!handled && submissions == 2 && window.firstResponder === composing,
              "Return during Chinese composition must stay with the input method")
        composing.unmarkText()

        // Merely leaving the title is not a Return submission.
        window.makeFirstResponder(tv)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        check(submissions == 2, "clicking away from the title must not fire its Return action")

        // A queued handoff must not steal focus after the user returns to the
        // title or navigation gives another note ownership of the bridge.
        guard let returning = beginTitle("Keep title focus") else { return }
        bridge.focusBodyAfterTitle(for: id)
        bridge.cancelPendingBodyFocus()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        check(window.firstResponder === returning, "cancelled title handoff must not steal title focus")
        bridge.focusBodyAfterTitle(for: id)
        bridge.titleFocusNoteID = "another-note"
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        check(window.firstResponder === returning, "stale title handoff must not focus a different note")
    }

    private static func testCodeBlockInEditor() {
        let source = "1. a\n1. b\n\n`x` starts this line\n\n```swift\nlet a = \"s\" // c\n```\n\nend"
        let note = TestNoteText(source)
        let bridge = EditorBridge()
        let hosting = NSHostingView(rootView: NoteTextView(
            text: Binding(get: { note.value }, set: { note.value = $0 }), ink: .black, bridge: bridge,
            noteID: "code-test", autofocus: false, markdownEnabled: true))
        hosting.frame = NSRect(x: 0, y: 0, width: 420, height: 320)
        let window = CompletionTestWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        defer { window.close() }
        guard let editor = findNativeTextView(in: hosting), let storage = editor.textStorage else {
            check(false, "code test must mount the editor"); return
        }
        let ns = editor.string as NSString
        func color(_ s: String) -> NSColor? { storage.attribute(.foregroundColor, at: ns.range(of: s).location, effectiveRange: nil) as? NSColor }
        func fill(_ s: String) -> Bool { storage.attribute(.codeBlockFill, at: ns.range(of: s).location, effectiveRange: nil) != nil }
        check(color("let") != color("a = "), "keywords in a code block must be coloured")
        check(fill("let a") && !fill("`x`") && !fill("end"), "only the fenced block gets the block fill")

        // Typed text is coloured as it goes.
        editor.setSelectedRange(NSRange(location: NSMaxRange(ns.range(of: "// c")), length: 0))
        editor.insertText("\nreturn", replacementRange: editor.selectedRange())
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        let at = (editor.string as NSString).range(of: "return").location
        check(storage.attribute(.foregroundColor, at: at, effectiveRange: nil) as? NSColor == color("let"),
              "a keyword typed into a block must be coloured too")

        // From a search: the caret goes to the match, and only the first time.
        bridge.landOn = "STARTS"
        bridge.focusText()
        let hit = (editor.string as NSString).range(of: "starts")
        check(editor.selectedRange() == NSRange(location: NSMaxRange(hit), length: 0), "search must land after its match")
        bridge.focusText()
        check(editor.selectedRange().location == (editor.string as NSString).length, "and next time at the end again")

        let board = NSPasteboard.general
        let before = board.pasteboardItems?.map { item in item.types.compactMap { t in item.data(forType: t).map { (t, $0) } } } ?? []
        editor.setSelectedRange((editor.string as NSString).range(of: "1. b"))
        editor.copy(nil)
        let copied = board.string(forType: .string)
        board.clearContents()
        board.writeObjects(before.map { entries in
            let item = NSPasteboardItem(); entries.forEach { item.setData($0.1, forType: $0.0) }; return item
        })
        check(copied == "2. b", "copying must take the number on screen, got \(copied ?? "nil")")
        check(note.value.contains("1. a\n1. b"), "and leave the text alone")
    }

    private static func testMultipleEditorBindings() {
        let first = TestNoteText("")
        let second = TestNoteText("")
        let firstBridge = EditorBridge()
        let secondBridge = EditorBridge()
        let root = VStack {
            NoteTextView(text: Binding(get: { first.value }, set: { first.value = $0 }),
                         ink: .textColor, bridge: firstBridge, noteID: "first-editor", autofocus: false)
            NoteTextView(text: Binding(get: { second.value }, set: { second.value = $0 }),
                         ink: .textColor, bridge: secondBridge, noteID: "second-editor", autofocus: false)
        }
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 400)
        let window = CompletionTestWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        defer { window.close() }
        let firstID = (firstBridge.textView?.delegate as? NativeTextViewCoordinator)?.documentId
        let secondID = (secondBridge.textView?.delegate as? NativeTextViewCoordinator)?.documentId
        check(firstID == "first-editor" && secondID == "second-editor" && firstBridge.textView !== secondBridge.textView,
              "each editor bridge must bind to its own document when multiple editors share a window")
    }

    private static func testTypedSlashCompletion() {
        let note = TestNoteText("")
        let bridge = EditorBridge()
        let root = NoteTextView(text: Binding(get: { note.value }, set: { note.value = $0 }),
                                ink: .textColor, bridge: bridge,
                                noteID: "typed-slash-test", autofocus: false, markdownEnabled: true)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: 500, height: 400)
        let window = CompletionTestWindow(contentRect: hosting.frame, styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        defer { window.close() }
        guard let tv = findNativeTextView(in: hosting),
              let coordinator = tv.delegate as? NativeTextViewCoordinator else {
            check(false, "slash regression must mount the native editor"); return
        }
        window.makeFirstResponder(tv)
        check(window.isKeyWindow && window.firstResponder === tv,
              "slash tests must run in an active editor window")
        tv.insertText("/", replacementRange: tv.selectedRange())
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        check(window.childWindows?.contains(where: { $0.isVisible }) == true,
              "typing slash must show the actual editor's completion menu")
        tv.selectAll(nil)
        tv.insertText("", replacementRange: tv.selectedRange())
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        let picker = SlashMenuController()
        picker.bind(to: tv, documentId: "typed-slash-test")
        defer { picker.detach() }
        coordinator.blockCommands = SlashCommands.all
        coordinator.onBlockCompletion = { picker.receive($0) }
        coordinator.onInlinePreviewKey = { picker.handle($0) }

        func scan(_ source: String) -> BlockCompletionContext? {
            tv.string = source
            tv.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
            coordinator.updateBlockCompletion(tv, text: source as NSString, protectedTokens: [])
            return coordinator.blockCompletionContext
        }
        for (query, expected) in [("/", ["table", "code", "task", "formula", "link"]),
                                  ("/t", ["table", "task"]), ("/tab", ["table"]),
                                  ("/code", ["code"]), ("/task", ["task"]),
                                  ("/math", ["formula"]), ("/LATEX", ["formula"]),
                                  ("/l", ["link"]), ("/L", ["link"]),
                                  ("/la", ["formula"]), ("/url", ["link"]),
                                  ("/li", ["link"]), ("/链接", ["link"])] {
            check(scan(query)?.candidates.map(\.id) == expected,
                  "typed query \(query) must filter the available commands")
        }
        for source in ["/unknown", "/path/to", "/link ", "正文 /link", "https://example.com"] {
            check(scan(source) == nil && tv.string == source,
                  "unmatched queries and ordinary text must remain unchanged: \(source)")
        }
        let source = "中文🙂\n  /link"
        let context = scan(source)
        check(context?.replacementRange == (source as NSString).range(of: "/link"),
              "replacement must cover the complete query using UTF-16 offsets")
        for item in ["1. /link", "12) /link", "  - /link", "\t+ [x] /link", "* [ ] /link"] {
            let listContext = scan(item)
            check(listContext?.candidates.first?.id == "link" &&
                  listContext?.replacementRange == (item as NSString).range(of: "/link"),
                  "slash queries must work after list markers: \(item)")
        }
        for item in ["1. text /link", "- text /link", "1./link", "a /link"] {
            check(scan(item) == nil, "ordinary list text must not open the slash menu: \(item)")
        }
        if let listContext = scan("1. /link"), let link = listContext.candidates.first {
            coordinator.applyBlockCompletion(BlockCompletionRequest(context: listContext, command: link), to: tv)
            check(tv.string == "1. []()" && tv.selectedRange() == NSRange(location: 4, length: 0),
                  "link completion must preserve the list marker and position the caret")
        }
        if let listContext = scan("1. /code"), let code = listContext.candidates.first {
            coordinator.applyBlockCompletion(BlockCompletionRequest(context: listContext, command: code), to: tv)
            check(tv.string == "1. ```\n   ```\n   " && tv.selectedRange() == NSRange(location: 6, length: 0),
                  "multiline completion must remain indented inside the list")
        }
        check(scan("/li")?.candidates.count == 1 && scan("/")?.candidates.count == 5,
              "backspacing query letters must restore the full list")
        _ = scan("/code")
        let protected = MarkdownToken(kind: .codeBlock, range: NSRange(location: 0, length: 5),
                                      contentRange: NSRange(location: 0, length: 5), markerRanges: [])
        coordinator.updateBlockCompletion(tv, text: tv.string as NSString, protectedTokens: [protected])
        check(coordinator.blockCompletionContext == nil, "code/math protection must still suppress slash completion")
        coordinator.configuration.rawSourceMode = true
        check(scan("/link") == nil, "raw source mode must not run slash completion")
        coordinator.configuration.rawSourceMode = false

        // No runloop between queries and Enter: the host must use the latest context.
        _ = scan("/")
        _ = scan("/l")
        let handled = coordinator.textView(tv, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        check(handled && picker.pending?.expectedText == "/l" && picker.pending?.commandId == "link",
              "rapid typing followed by Enter must confirm the current filtered command")
        if let request = picker.pending {
            coordinator.applyBlockCompletion(request, to: tv)
            check(tv.string == "[]()" && tv.selectedRange() == NSRange(location: 1, length: 0),
                  "link insertion must remove the entire slash query and leave empty brackets with the caret inside")
        }
        if let stale = scan("/li"), let link = stale.candidates.first {
            let request = BlockCompletionRequest(context: stale, command: link)
            _ = scan("/link")
            coordinator.applyBlockCompletion(request, to: tv)
            check(tv.string == "/link", "a stale query must never overwrite newer typed text")
        }

        let title = TestNoteText("Old title")
        var submissions = 0
        bridge.titleFocusNoteID = "typed-slash-test"
        let titleField = NoteTitleField(text: Binding(get: { title.value }, set: { title.value = $0 }),
                                       bridge: bridge, noteID: "typed-slash-test", fontSize: 13,
                                       ink: .textColor, onSubmit: { submissions += 1 })
        let titleCoordinator = titleField.makeCoordinator()
        let field = NSTextField(string: "刚输入的标题")
        let submitted = titleCoordinator.control(field, textView: tv,
                                                  doCommandBy: #selector(NSResponder.insertNewline(_:)))
        check(submitted && submissions == 1 && title.value == "刚输入的标题",
              "Return must commit the latest title and submit exactly once")
        check(window.firstResponder === tv && titleCoordinator.appliedInitialFocus,
              "Return must hand focus to the body and cancel queued initial-title focus")
    }

    private static func testQuietPaletteCompatibility() {
        let legacyNames = ["Lemon", "Peach", "Rose", "Lilac", "Sky", "Mint", "Sand", "Slate"]
        let markerIDs = Set(NoteColor.choices.map(\.markerID))
        let ink = NSColor(NoteColor.at(NoteColor.defaultIndex).ink)
        for _ in 0..<32 {
            check(markerIDs.contains(Note().color), "new notes must randomly choose from the four available colours")
        }
        check(markerIDs.count == 4, "offer neutral plus three optional marker colours")
        for (index, name) in legacyNames.enumerated() {
            let original = Note(title: "Existing note", body: "Keep this content", color: index)
            let exported = StickyNote(original)
            check(exported.color == index && exported.colorName == name,
                  "legacy colour \(index) must keep its archive index and English name")
            check(exported.note.color == index && exported.note.body == original.body,
                  "archive round trips must preserve stored colours and content")
            check(markerIDs.contains(original.palette.markerID),
                  "every old colour must resolve to an available marker")
            check(NSColor(original.palette.paper) == NSColor(NoteColor.at(original.palette.markerID).paper)
                    && NSColor(original.palette.ink) == ink,
                  "legacy colours must use the matching paper tint and shared dark text")
            check(markerIDs.contains(NoteColor.nextIndex(after: index)),
                  "cycling from old colours must use only the four current choices")
        }
        var index = NoteColor.defaultIndex
        var visited = Set<Int>()
        for _ in 0..<4 {
            visited.insert(index)
            index = NoteColor.nextIndex(after: index)
        }
        check(visited == markerIDs && index == NoteColor.defaultIndex,
              "the colour shortcut must visit each choice once and return to neutral")
        let papers = NoteColor.choices.map { NSColor($0.paper) }
        for i in papers.indices {
            for j in papers.indices where i != j {
                check(papers[i] != papers[j], "each colour choice must visibly change the paper")
            }
        }
    }

    private static func testSingleNoteMarkdownSave() {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("noty-markdown-save-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let body = "课堂中文笔记\n\n☐ 待复习\n☑ 已理解\n\n| 概念 | 含义 |\n| --- | --- |\n| 例子 | 内容 |\n\n```swift\nlet x = 1\n```\n\n$$\nx^2 + y^2\n$$\n"
            let note = Note(title: "第 01 课 / 课程笔记", body: body)
            let filename = Transfer.markdownFilename(note)
            check(filename == "第 01 课 - 课程笔记.md", "sanitize the title into a Markdown filename")
            check(Transfer.markdownFilename(Note(title: "第 02 课.md")) == "第 02 课.md",
                  "a Markdown title must not acquire a duplicate extension")
            let url = folder.appendingPathComponent(filename)
            try Transfer.writeMarkdown(note, to: url)
            let written = try String(contentsOf: url, encoding: .utf8)
            check(written == "# \(note.title)\n\n" + Tasks.toMarkdown(body),
                  "save a UTF-8 copy with the current title and all Markdown content")
            check(written.contains("- [ ] 待复习") && written.contains("- [x] 已理解"),
                  "stored checkbox prefixes must export as standard Markdown tasks")
            check(note.body == body, "saving a copy must not mutate the original note")
            var edited = note
            edited.body += "\n刚刚输入的最后一句。"
            try Transfer.writeMarkdown(edited, to: url)
            let updated = try String(contentsOf: url, encoding: .utf8)
            check(updated == Transfer.markdownBody(edited),
                  "saving a replacement must include the latest draft")
            do {
                try Transfer.writeMarkdown(note, to: folder.appendingPathComponent("missing/note.md"))
                check(false, "an unwritable destination must report failure")
            } catch { /* The UI displays this error rather than claiming success. */ }
        } catch {
            check(false, "single-note Markdown file round trip failed: \(error)")
        }
    }

    private static func testTextDirectionConfiguration() {
        let source = "English العربية עברית"
        let tv = makeTextView(source)
        let selection = NSRange(location: 4, length: 3)
        tv.setSelectedRange(selection)

        for direction in NoteTextDirection.allCases {
            NoteTextView.applyTextDirection(direction, to: tv)
            _ = EditorStyleEngine.apply(
                to: tv,
                ranges: [NSRange(location: 0, length: (source as NSString).length)],
                revealing: nil,
                ink: .textColor,
                size: 13.5,
                markdownEnabled: true,
                textDirection: direction,
                bodyFont: { NSFont.systemFont(ofSize: $0) },
                isCompletedTask: { _ in false })
            let expectedParagraphDirection: NSWritingDirection =
                direction == .automatic ? .leftToRight : direction.writingDirection
            let expectedParagraphAlignment: NSTextAlignment =
                direction == .automatic ? .left : direction.alignment
            check(tv.baseWritingDirection == expectedParagraphDirection,
                  "text view must apply \(direction.title) as its base writing direction")
            check(tv.alignment == expectedParagraphAlignment,
                  "text view must apply \(direction.title) alignment")
            let paragraph = tv.textStorage?.attribute(.paragraphStyle, at: 0,
                                                       effectiveRange: nil) as? NSParagraphStyle
            check(paragraph?.baseWritingDirection == expectedParagraphDirection,
                  "restyling must preserve \(direction.title) writing direction")
            check(paragraph?.alignment == expectedParagraphAlignment,
                  "restyling must preserve \(direction.title) paragraph alignment")
            check(tv.string == source, "changing direction must not mutate note text")
            check(tv.selectedRange() == selection,
                  "changing direction must preserve the editor selection")
        }

        let mixedParagraphs = "  123 مرحبا بالعالم\n... Hello world\n# שלום עולם"
        let mixed = makeTextView(mixedParagraphs)
        _ = EditorStyleEngine.apply(
            to: mixed,
            ranges: [NSRange(location: 0, length: (mixedParagraphs as NSString).length)],
            revealing: nil,
            ink: .textColor,
            size: 13.5,
            markdownEnabled: true,
            textDirection: .automatic,
            bodyFont: { NSFont.systemFont(ofSize: $0) },
            isCompletedTask: { _ in false })

        // The live wrapper applies this after the initial style pass. Automatic
        // must leave the per-paragraph results intact rather than replacing
        // them with NSTextView's locale-based natural alignment.
        NoteTextView.applyTextDirection(.automatic, to: mixed)

        let ns = mixedParagraphs as NSString
        let arabic = mixed.textStorage?.attribute(.paragraphStyle, at: 0,
                                                   effectiveRange: nil) as? NSParagraphStyle
        let englishLocation = ns.range(of: "Hello").location
        let english = mixed.textStorage?.attribute(.paragraphStyle, at: englishLocation,
                                                    effectiveRange: nil) as? NSParagraphStyle
        let hebrewLocation = ns.range(of: "שלום").location
        let hebrew = mixed.textStorage?.attribute(.paragraphStyle, at: hebrewLocation,
                                                   effectiveRange: nil) as? NSParagraphStyle
        check(arabic?.baseWritingDirection == .rightToLeft && arabic?.alignment == .right,
              "Automatic must resolve an Arabic paragraph from its first strong character")
        check(english?.baseWritingDirection == .leftToRight && english?.alignment == .left,
              "Automatic must resolve an English paragraph from its first strong character")
        check(hebrew?.baseWritingDirection == .rightToLeft && hebrew?.alignment == .right,
              "Automatic must resolve a Hebrew paragraph after neutral Markdown punctuation")
    }

    private struct LegacyStickyNote: Codable {
        var id = "legacy"
        var title = ""
        var body = "مرحبا"
        var color = 0
        var colorName = "Lemon"
        var created = Date(timeIntervalSince1970: 1)
        var modified = Date(timeIntervalSince1970: 2)
        var archived = false
        var order = 0.0
    }

    private static func testLegacyArchiveDefaultsToAutomaticDirection() {
        do {
            let data = try JSONEncoder().encode(LegacyStickyNote())
            let decoded = try JSONDecoder().decode(StickyNote.self, from: data)
            check(decoded.textDirection == nil,
                  "archives created before direction support must still decode")
            check(decoded.note.textDirection == .automatic,
                  "legacy archives must import with automatic direction")
        } catch {
            check(false, "legacy archive decoding failed: \(error)")
        }
    }

    private static func testTextDirectionDatabaseMigration() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("noty-migration-\(UUID().uuidString)", isDirectory: true)
        let url = directory.appendingPathComponent("notes.db")
        do {
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }

            var db: OpaquePointer?
            guard sqlite3_open(url.path, &db) == SQLITE_OK else {
                check(false, "test database must open")
                return
            }
            let legacySchema = """
            CREATE TABLE notes (
              id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', body BLOB NOT NULL,
              color INTEGER NOT NULL DEFAULT 0, created REAL NOT NULL,
              modified REAL NOT NULL, archived INTEGER NOT NULL DEFAULT 0,
              sort_order REAL NOT NULL DEFAULT 0, pinned INTEGER NOT NULL DEFAULT 0
            );
            """
            check(sqlite3_exec(db, legacySchema, nil, nil, nil) == SQLITE_OK,
                  "legacy schema setup must succeed")
            sqlite3_close(db)

            let migratedStore = Store(dbURL: url)
            _ = migratedStore

            db = nil
            guard sqlite3_open(url.path, &db) == SQLITE_OK else {
                check(false, "migrated database must reopen")
                return
            }
            defer { sqlite3_close(db) }

            check(sqlite3_exec(db,
                               "INSERT INTO notes (id,body,created,modified) VALUES ('legacy',X'00',1,1);",
                               nil, nil, nil) == SQLITE_OK,
                  "rows written after migration must receive the direction default")
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db,
                                     "SELECT text_direction FROM notes WHERE id='legacy';",
                                     -1, &statement, nil) == SQLITE_OK else {
                check(false, "migrated direction column must be queryable")
                return
            }
            defer { sqlite3_finalize(statement) }
            check(sqlite3_step(statement) == SQLITE_ROW,
                  "migrated database must return the inserted row")
            let raw = sqlite3_column_text(statement, 0).map { String(cString: $0) }
            check(raw == NoteTextDirection.automatic.rawValue,
                  "existing databases must default migrated notes to automatic direction")
        } catch {
            check(false, "migration test setup failed: \(error)")
        }
    }

    private static func testSingleCharacterScope() {
        let text = "alpha\nbeta gamma\ndelta\n" as NSString
        let edit = NSRange(location: text.range(of: "gamma").location + 2, length: 1)
        let ranges = EditorStyleEngine.affectedLineRanges(for: [edit], in: text)
        let expected = text.lineRange(for: edit)
        check(ranges == [expected], "a character edit must style only its line")
    }

    private static func testNewlineBoundaries() {
        let inserted = "alpha\nbeta" as NSString
        let insertion = NSRange(location: 5, length: 1)
        let insertedRanges = EditorStyleEngine.affectedLineRanges(for: [insertion], in: inserted)
        check(insertedRanges == [NSRange(location: 0, length: inserted.length)],
              "newline insertion must include both resulting lines")

        let deleted = "alphabeta\nend" as NSString
        let deletion = NSRange(location: 5, length: 0)
        let deletedRanges = EditorStyleEngine.affectedLineRanges(for: [deletion], in: deleted)
        check(deletedRanges == [deleted.lineRange(for: deletion)],
              "newline deletion must include the merged line")
    }

    private static func testDistantRangesStayDisjoint() {
        let text = "first\nsecond\nthird\nfourth\n" as NSString
        let first = NSRange(location: text.range(of: "first").location + 2, length: 1)
        let fourth = NSRange(location: text.range(of: "fourth").location + 2, length: 1)
        let ranges = EditorStyleEngine.affectedLineRanges(for: [first, fourth], in: text)
        check(ranges.count == 2, "distant edited lines must not absorb untouched lines")
        check(NSMaxRange(ranges[0]) <= ranges[1].location,
              "distant planned ranges must remain ordered and disjoint")
    }

    private static func testUTF16Ranges() {
        let text = "😀 emoji\n中文输入\nlast" as NSString
        let cjk = text.range(of: "输")
        let ranges = EditorStyleEngine.affectedLineRanges(for: [cjk], in: text)
        check(ranges.count == 1, "CJK edit must produce one line range")
        check(ranges.allSatisfy { $0.location >= 0 && NSMaxRange($0) <= text.length },
              "emoji/CJK ranges must stay inside UTF-16 storage bounds")
        check(EditorStyleEngine.lineRange(containing: Int.max, in: text).location <= text.length,
              "out-of-bounds caret locations must clamp to EOF")
    }

    private static func testMarkedTextAccumulation() {
        let text = "compose 中文 here" as NSString
        var edits = EditorEditAccumulator()
        edits.record(NSRange(location: 8, length: 1))
        check(edits.consume(in: text, hasMarkedText: true).isEmpty,
              "marked text must not release style ranges")
        check(edits.hasPendingEdits, "marked text must retain its dirty range")
        edits.record(NSRange(location: 8, length: 2))
        let committed = edits.consume(in: text, hasMarkedText: false)
        check(!committed.isEmpty, "composition commit must release accumulated ranges")
        check(!edits.hasPendingEdits, "composition commit must clear accumulated ranges")
    }

    private static func testMarkdownTaskStorageAdapter() {
        let stored = "☐ 中文待办\n  ☑ 已完成\n普通正文"
        let markdown = Tasks.toMarkdown(stored)
        check(markdown == "- [ ] 中文待办\n  - [x] 已完成\n普通正文",
              "editor boundary must export Noty task markers as Markdown without losing indentation")
        check(Tasks.fromMarkdown(markdown) == stored,
              "Markdown task lists must convert back to Noty's persisted markers")
        check(Tasks.fromMarkdown("- [X] 大写已完成\n- [ ] 新任务") == "☑ 大写已完成\n☐ 新任务",
              "Markdown task adapter must accept standard checked and unchecked syntax")
    }

    private final class TestNoteText {
        var value: String
        init(_ value: String) { self.value = value }
    }

    private static func testMarkdownEngineEditorIntegration() {
        _ = NSApplication.shared
        let note = TestNoteText("☐ 中文待办\n☑ 已完成\n普通正文\n\n| 名称 | 值 |\n|---|---|\n| 项目 | 一个 |")
        let bridge = EditorBridge()
        let binding = Binding<String>(get: { note.value }, set: { note.value = $0 })
        let root = NoteTextView(text: binding, ink: .textColor, bridge: bridge,
                                noteID: "markdown-engine-test", autofocus: false,
                                markdownEnabled: true)
        let hostingView = NSHostingView(rootView: root)
        hostingView.frame = NSRect(x: 0, y: 0, width: 640, height: 420)
        let window = NSWindow(contentRect: hostingView.frame,
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        hostingView.layoutSubtreeIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        defer { window.close() }

        guard let textView = findNativeTextView(in: hostingView) else {
            check(false, "SwiftMarkdownEngine must mount its native text view in Noty's editor")
            return
        }
        check(bridge.textView === textView,
              "Noty's search and focus bridge must connect to the engine-owned text view")
        check(textView.string == "- [ ] 中文待办\n- [x] 已完成\n普通正文\n\n| 名称 | 值 |\n|---|---|\n| 项目 | 一个 |",
              "engine editor must receive Markdown while Noty storage keeps its task markers")

        var checkboxStates: [Bool] = []
        textView.textStorage?.enumerateAttribute(.taskCheckbox,
                                                 in: NSRange(location: 0, length: textView.string.utf16.count)) { value, _, _ in
            if let checked = value as? Bool { checkboxStates.append(checked) }
        }
        check(checkboxStates == [false, true],
              "engine must style unchecked and completed task checkboxes")

        let coordinator = textView.delegate as? NativeTextViewCoordinator
        check(coordinator?.cachedParsedDocument?.tableTokens.count == 1,
              "engine must parse a Markdown table in a live Noty editor")
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        coordinator?.textViewDidChangeSelection(
            Notification(name: NSTextView.didChangeSelectionNotification, object: textView))
        let tableStart = (textView.string as NSString).range(of: "| 名称 |").location
        var hasRenderedTableAttribute = false
        if let storage = textView.textStorage {
            storage.enumerateAttribute(.scrollableBlockFullRange,
                                       in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                if value != nil { hasRenderedTableAttribute = true }
            }
        }
        check(tableStart != NSNotFound && hasRenderedTableAttribute,
              "engine must apply rendered-table layout attributes to the live editor")

        bridge.recount("中文")
        check(bridge.matchCount == 1,
              "Noty's find count must inspect the Markdown engine's document text")
        bridge.findNext("已完成")
        check((textView.string as NSString).substring(with: textView.selectedRange()) == "已完成",
              "Noty's find navigation must select a match in the engine editor")

        let bodyRange = (textView.string as NSString).range(of: "普通正文")
        textView.setSelectedRange(NSRange(location: NSMaxRange(bodyRange), length: 0))
        bridge.toggleTaskLine()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        check(note.value == "☐ 中文待办\n☑ 已完成\n☐ 普通正文\n\n| 名称 | 值 |\n|---|---|\n| 项目 | 一个 |",
              "Noty's task shortcut must write back through the Markdown adapter")

        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        textView.setMarkedText("zhongwen", selectedRange: NSRange(location: 8, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
        check(textView.hasMarkedText(), "engine text view must preserve an active IME composition")
        let markedRange = textView.markedRange()
        hostingView.rootView = root
        hostingView.layoutSubtreeIfNeeded()
        check(textView.hasMarkedText() && textView.markedRange() == markedRange,
              "SwiftUI refresh must not replace text while Chinese IME composition is active")
        textView.unmarkText()
    }

    private static func testMarkdownListInputLayout() {
        _ = NSApplication.shared
        let note = TestNoteText("上一行")
        let bridge = EditorBridge()
        let binding = Binding<String>(get: { note.value }, set: { note.value = $0 })
        let root = NoteTextView(text: binding, ink: .textColor, bridge: bridge,
                                noteID: "markdown-list-input-test", autofocus: false,
                                markdownEnabled: true)
        let hostingView = NSHostingView(rootView: root)
        hostingView.frame = NSRect(x: 0, y: 0, width: 480, height: 300)
        let window = NSWindow(contentRect: hostingView.frame, styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        hostingView.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        defer { window.close() }

        guard let textView = findNativeTextView(in: hostingView) else {
            check(false, "list typing test must mount the engine text view")
            return
        }
        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        textView.insertNewline(nil)
        textView.insertText("-", replacementRange: textView.selectedRange())
        textView.insertText(" ", replacementRange: textView.selectedRange())
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        hostingView.layoutSubtreeIfNeeded()

        let source = textView.string as NSString
        let markerLocation = source.range(of: "- ", options: .backwards).location
        check(markerLocation != NSNotFound,
              "typing dash-space on a new line must preserve the Markdown list prefix")
        guard markerLocation != NSNotFound,
              let style = textView.textStorage?.attribute(.paragraphStyle,
                                                         at: markerLocation,
                                                         effectiveRange: nil) as? NSParagraphStyle else { return }
        let font = Ink.body(13.5)
        let baseLineHeight = ceil(font.ascender - font.descender + font.leading)
        check(style.maximumLineHeight == 0 || style.maximumLineHeight <= baseLineHeight + 4,
              "typing dash-space must not create an abnormally tall list line")
        check(style.paragraphSpacing < baseLineHeight,
              "typing dash-space must not add a paragraph gap larger than one text line")
        check(style.firstLineHeadIndent >= 0 && style.firstLineHeadIndent <= 8,
              "first-level list markers must remain near the note's writing edge")
        let listLineRect = textView.firstRect(forCharacterRange: NSRange(location: markerLocation, length: 0),
                                               actualRange: nil)
        let previousLocation = max(0, markerLocation - 1)
        let previousRect = textView.firstRect(forCharacterRange: NSRange(location: previousLocation, length: 0),
                                               actualRange: nil)
        check(abs(listLineRect.minY - previousRect.minY) < baseLineHeight * 3,
              "dash-space caret must remain near the preceding line, without a large vertical jump")
    }

    private static func testMarkdownTaskAndLatexRendering() {
        _ = NSApplication.shared
        let note = TestNoteText("")
        let bridge = EditorBridge()
        let binding = Binding<String>(get: { note.value }, set: { note.value = $0 })
        let root = NoteTextView(text: binding, ink: .textColor, bridge: bridge,
                                noteID: "markdown-task-latex-test", autofocus: false,
                                markdownEnabled: true)
        let hostingView = NSHostingView(rootView: root)
        hostingView.frame = NSRect(x: 0, y: 0, width: 480, height: 240)
        let window = NSWindow(contentRect: hostingView.frame, styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        hostingView.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.12))
        defer { window.close() }

        guard let textView = findNativeTextView(in: hostingView), let storage = textView.textStorage else {
            check(false, "task and LaTeX rendering test must mount the editor")
            return
        }
        textView.insertText("- [ ] 待办\n公式 $x^2$ 与 $\\alpha_1$",
                            replacementRange: textView.selectedRange())
        RunLoop.current.run(until: Date().addingTimeInterval(0.12))
        let originalLayout = textView.textLayoutManager
        check(originalLayout != nil, "the Markdown editor must start with TextKit 2")
        bridge.focusText()
        RunLoop.current.run(until: Date().addingTimeInterval(0.12))
        check(textView.textLayoutManager === originalLayout,
              "focusing a note must preserve TextKit 2 and its checkbox/formula drawing fragments")
        guard let layout = textView.textLayoutManager,
              let document = layout.textContentManager?.documentRange else { return }
        check(layout.textLayoutFragment(for: document.location) is MarkdownTextLayoutFragment,
              "a focused editor must retain the engine's custom drawing fragment")
        check(textView.selectedRange() == NSRange(location: textView.string.utf16.count, length: 0),
              "focusing a rendered task note must still place the caret at the document end")
        let taskRange = (textView.string as NSString).range(of: "[ ]")
        check(taskRange.location != NSNotFound
              && storage.attribute(.taskCheckbox, at: taskRange.location, effectiveRange: nil) as? Bool == false,
              "an unchecked Markdown task must retain its checkbox drawing attribute")
        if let paragraph = storage.attribute(.paragraphStyle, at: taskRange.location,
                                             effectiveRange: nil) as? NSParagraphStyle {
            let font = (textView as? NativeTextView)?.baseFont ?? NSFont.systemFont(ofSize: 13.5)
            let prefixWidth = HeadingHelpers.textWidth("- ", font: font)
            let contentX = paragraph.firstLineHeadIndent + prefixWidth
            let boxX = TaskCheckboxGeometry.boxX(contentX: contentX,
                                                 size: TaskCheckboxGeometry.size(for: font))
            check(boxX >= 0, "compact list indents must not clip the checkbox's left edge")
            check(abs(paragraph.headIndent - contentX) < 0.5,
                  "wrapped task text must align with the first line after reserving checkbox room (first=\(contentX), wrapped=\(paragraph.headIndent))")
        }
        let formulaRange = (textView.string as NSString).range(of: "x^2")
        let renderedFormula = formulaRange.location == NSNotFound ? nil
            : storage.attribute(.latexImage, at: formulaRange.location, effectiveRange: nil) as? NSImage
        check(renderedFormula != nil && (renderedFormula?.size.width ?? 0) > 0,
              "inline $...$ math must produce a visible formula image in Noty")
        let renderer = NotyLatexRenderer()
        if let formula = renderer.render(latex: "x^2", fontSize: 13.5, theme: .default) {
            check(formula.baselineOffset >= 0 && formula.baselineOffset < formula.size.height,
                  "a formula's bottom must extend below its baseline rather than float above the text")
        } else {
            check(false, "a basic formula must render for the baseline regression check")
        }
        check(renderer.render(latex: #"\unknown{x}"#, fontSize: 13.5, theme: .default) == nil,
              "unsupported TeX must preserve its source instead of dropping unknown commands")
        check(renderer.render(latex: "x^{ab}", fontSize: 13.5, theme: .default) == nil,
              "unsupported superscripts must not silently become ordinary baseline text")
    }

    private static func testEditorBridgeWaitsForEngineMount() {
        let bridge = EditorBridge()
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 240))
        let probe = NSHostingView(rootView: EditorBridgeProbe(
            bridge: bridge, noteID: "delayed-mount", autofocus: false,
            textDirection: .automatic))
        probe.frame = NSRect(x: 0, y: 0, width: 4, height: 4)
        root.addSubview(probe)
        let window = NSWindow(contentRect: root.frame, styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = root
        root.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.06))
        check(bridge.textView == nil, "the delayed-mount fixture must start without an engine")

        let engine = NSHostingView(rootView: NativeTextViewWrapper(
            text: .constant("late-mounted editor"), documentId: "delayed-mount"))
        engine.frame = root.bounds
        root.addSubview(engine)
        root.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        check(bridge.textView != nil && bridge.textView === findNativeTextView(in: engine),
              "the bridge must connect when the engine mounts after its first update")
        check(bridge.noteID == "delayed-mount", "a delayed connection must retain its target note identity")
        window.close()
    }

    private static func findNativeTextView(in view: NSView) -> NSTextView? {
        if let scrollView = view as? NSScrollView, let textView = scrollView.nativeTextView {
            return textView
        }
        for child in view.subviews {
            if let found = findNativeTextView(in: child) { return found }
        }
        return nil
    }

    private static func testScopedMarkdownAndTasks() {
        let source = "plain\n# Heading\n**bold** *italic* `code` ~~gone~~\n> quote\n- bullet\n☑ done\noutside"
        let text = source as NSString
        let tv = makeTextView(source)
        guard let storage = tv.textStorage else {
            check(false, "test text view must have text storage")
            return
        }

        let styledStart = text.range(of: "# Heading").location
        let taskLine = text.lineRange(for: text.range(of: "☑ done"))
        let styled = NSRange(location: styledStart, length: NSMaxRange(taskLine) - styledStart)
        let outside = text.range(of: "outside")
        storage.addAttribute(.backgroundColor, value: NSColor.systemRed, range: outside)
        let selection = NSRange(location: text.range(of: "bold").location + 2, length: 0)
        tv.setSelectedRange(selection)

        let active = text.lineRange(for: text.range(of: "plain"))
        let original = tv.string
        let applied = apply(to: tv, ranges: [styled], revealing: active, markdown: true)

        check(applied == [styled], "style engine must report the scoped range it applied")
        check(tv.string == original, "styling must not mutate plain-text source")
        check(tv.selectedRange() == selection, "styling must not rewrite selection")
        check((storage.attribute(.backgroundColor, at: outside.location,
                                 effectiveRange: nil) as? NSColor) == NSColor.systemRed,
              "styling must not alter attributes outside its range")

        let heading = text.range(of: "Heading")
        let headingFont = storage.attribute(.font, at: heading.location,
                                            effectiveRange: nil) as? NSFont
        check((headingFont?.pointSize ?? 0) > 13.5, "heading must retain its larger font")

        let bold = text.range(of: "bold")
        let boldFont = storage.attribute(.font, at: bold.location,
                                         effectiveRange: nil) as? NSFont
        check(boldFont?.fontDescriptor.symbolicTraits.contains(.bold) == true,
              "bold Markdown must retain a bold font")

        let italic = text.range(of: "italic")
        check(storage.attribute(.obliqueness, at: italic.location,
                                effectiveRange: nil) != nil,
              "italic Markdown must retain obliqueness")

        let code = text.range(of: "code")
        check(storage.attribute(.backgroundColor, at: code.location,
                                effectiveRange: nil) != nil,
              "code Markdown must retain its background")

        let gone = text.range(of: "gone")
        check(storage.attribute(.strikethroughStyle, at: gone.location,
                                effectiveRange: nil) != nil,
              "strikethrough Markdown must retain its decoration")
        check(storage.attribute(.strikethroughStyle, at: taskLine.location,
                                effectiveRange: nil) != nil,
              "completed tasks must remain struck through")

        let openingBoldMarker = text.range(of: "**bold").location
        check(storage.attribute(.notyHidden, at: openingBoldMarker,
                                effectiveRange: nil) != nil,
              "Markdown markers outside the caret line must stay hidden")
    }

    private static func testMarkdownTaskNormalization() {
        let source = "- [ ] open\n- [x] done\n* [X]\nplain"
        let selection = NSRange(location: (source as NSString).length, length: 0)
        let normalized = Tasks.normalizedForEditor(source, selection: selection)
        check(normalized.text == "☐ open\n☑ done\n☑ \nplain",
              "Markdown task prefixes must normalize to the editor checkbox form")
        check(normalized.selection?.location == (normalized.text as NSString).length,
              "normalizing task prefixes must preserve a caret at the end")
        check(Tasks.fromMarkdown("- [ ]") == "☐ ",
              "a task without body text must still normalize")
    }

    private static func testMarkdownCanBeRemovedIncrementally() {
        let source = "**bold**\nplain"
        let text = source as NSString
        let tv = makeTextView(source)
        let line = text.lineRange(for: text.range(of: "bold"))
        _ = apply(to: tv, ranges: [line], revealing: nil, markdown: true)
        check(tv.textStorage?.attribute(.notyHidden, at: 0, effectiveRange: nil) != nil,
              "setup must add hidden Markdown markers")
        _ = apply(to: tv, ranges: [line], revealing: nil, markdown: false)
        check(tv.textStorage?.attribute(.notyHidden, at: 0, effectiveRange: nil) == nil,
              "turning Markdown off must remove hidden markers in the styled range")
    }

    private static func testMarkdownLinks() {
        let source = "see [the repo](https://github.com/aimen08/noty) here\nplain"
        let text = source as NSString
        let tv = makeTextView(source)
        guard let storage = tv.textStorage else {
            check(false, "test text view must have text storage")
            return
        }

        let line = text.lineRange(for: text.range(of: "repo"))
        _ = apply(to: tv, ranges: [line], revealing: nil, markdown: true)

        let label = text.range(of: "the repo")
        check(storage.attribute(.underlineStyle, at: label.location,
                                effectiveRange: nil) != nil,
              "a link label must be underlined")
        let target = storage.attribute(.link, at: label.location, effectiveRange: nil) as? URL
        check(target?.absoluteString == "https://github.com/aimen08/noty",
              "a link label must carry its destination")

        check(storage.attribute(.notyHidden, at: text.range(of: "[the").location,
                                effectiveRange: nil) != nil,
              "the opening bracket must be hidden off the caret line")
        check(storage.attribute(.notyHidden, at: text.range(of: "github").location,
                                effectiveRange: nil) != nil,
              "the URL must be hidden off the caret line")
        check(storage.attribute(.notyHidden, at: label.location,
                                effectiveRange: nil) == nil,
              "the label itself must never be hidden")

        _ = apply(to: tv, ranges: [line], revealing: line, markdown: true)
        check(storage.attribute(.notyHidden, at: text.range(of: "github").location,
                                effectiveRange: nil) != nil,
              "live Markdown rendering must keep link syntax hidden on the caret line")

        // A note is text, and text can name any scheme. Only the three we open
        // ever become clickable.
        let hostile = "[run](javascript:alert(1)) and [file](file:///etc/passwd)"
        let hostileText = hostile as NSString
        let hostileView = makeTextView(hostile)
        _ = apply(to: hostileView, ranges: [NSRange(location: 0, length: hostileText.length)],
                  revealing: nil, markdown: true)
        check(hostileView.textStorage?.attribute(
                .link, at: hostileText.range(of: "run").location, effectiveRange: nil) == nil,
              "a javascript: link must be styled but never clickable")
        check(hostileView.textStorage?.attribute(
                .link, at: hostileText.range(of: "file").location, effectiveRange: nil) == nil,
              "a file: link must be styled but never clickable")
        check(EditorStyleEngine.openableURL("mailto:someone@example.com") != nil,
              "mailto must stay openable")
    }

    private static func testStaleLinkAttributesAreCleared() {
        // Styling is line-scoped: nothing else will ever come back to this line
        // to tidy up, so breaking the syntax has to clear the attributes itself.
        let tv = makeTextView("[label](https://example.com)\nplain")
        guard let storage = tv.textStorage else {
            check(false, "test text view must have text storage")
            return
        }
        let whole = NSRange(location: 0, length: (tv.string as NSString).length)
        let line = (tv.string as NSString).lineRange(for: NSRange(location: 0, length: 0))
        _ = apply(to: tv, ranges: [line], revealing: nil, markdown: true)
        check(storage.attribute(.link, at: 1, effectiveRange: nil) != nil,
              "setup must produce a link")

        storage.replaceCharacters(in: whole, with: "label https://example.com\nplain")
        let broken = (tv.string as NSString).lineRange(for: NSRange(location: 0, length: 0))
        _ = apply(to: tv, ranges: [broken], revealing: nil, markdown: true)
        check(storage.attribute(.link, at: 0, effectiveRange: nil) == nil,
              "breaking the syntax must clear .link")
        check(storage.attribute(.underlineStyle, at: 0, effectiveRange: nil) == nil,
              "breaking the syntax must clear the underline")
    }

    private static func testLongNotePlanningStaysLocal() {
        let line = "a moderately long line of note text\n"
        let source = String(repeating: line, count: 20_000)
        let text = source as NSString
        let edit = NSRange(location: text.length / 2, length: 1)
        let ranges = EditorStyleEngine.affectedLineRanges(for: [edit], in: text)
        let processed = ranges.reduce(0) { $0 + $1.length }
        check(processed <= line.utf16.count * 2,
              "single-character work in a long note must stay paragraph-local")
        check(processed * 1_000 < text.length,
              "long-note planning must not approach full-document work")
    }

    private static func testCustomNoteTitleBehavior() {
        var note = Note()
        check(note.displayTitle == "New note", "empty note without custom title must display 'New note'")
        check(!note.hasCustomTitle, "default note should not have custom title")

        note.body = "First line of body\nSecond line"
        check(note.displayTitle == "New note", "body edits must not create a second title")
        check(note.preview == "First line of body Second line", "preview must include the entire independent body")

        note.title = "Explicit Custom Title"
        check(note.hasCustomTitle, "note with non-empty title should have custom title")
        check(note.displayTitle == "Explicit Custom Title", "custom title must override derived title")
        check(note.preview == "First line of body Second line", "note with custom title must include first line in preview")

        // Single-line note with custom title
        let singleLineNote = Note(title: "Custom Title", body: "Only one line of body")
        check(singleLineNote.hasCustomTitle, "single-line note should have custom title")
        check(singleLineNote.preview == "Only one line of body", "single-line note with custom title must show body in preview")

        // Clearing the title leaves an untitled card with all body text intact.
        note.title = ""
        check(!note.hasCustomTitle, "cleared title should not be marked as custom")
        check(note.displayTitle == "New note", "clearing title must not derive it from body")
        check(note.preview == "First line of body Second line", "clearing title must not hide body text in the preview")
    }

    private static func testIndependentTitleMigration() {
        var derived = Note(body: "# Herdr 快捷键速查表\n\n前缀键 Ctrl+B\n\n## 基础\n正文")
        derived.separateLegacyTitle()
        check(derived.title == "Herdr 快捷键速查表", "legacy heading must become the independent title")
        check(derived.body == "前缀键 Ctrl+B\n\n## 基础\n正文", "migration must remove only the first title and retain section headings")
        let converted = derived
        derived.separateLegacyTitle()
        check(derived == converted, "migration must be idempotent once the body begins with unrelated content")
        var duplicate = Note(title: "标题😀", body: "\n# 标题😀\r\n\r\n保留正文")
        duplicate.separateLegacyTitle()
        check(duplicate.title == "标题😀" && duplicate.body == "保留正文", "matching custom title must be deduplicated across UTF-16 and CRLF")
        var different = Note(title: "我的标题", body: "## 章节\n正文")
        different.separateLegacyTitle()
        check(different.body == "## 章节\n正文", "an unrelated leading section must not be deleted")
        var tasks = Note(body: "☐ 保留这个任务\n☐ 另一个任务")
        tasks.separateLegacyTitle()
        check(tasks.body == "☐ 保留这个任务\n☐ 另一个任务", "migration must not discard a leading task")
        let longTitle = String(repeating: "长标题", count: 30)
        var truncated = Note(title: Note.derivedTitle(from: longTitle), body: longTitle + "\n\n正文")
        truncated.separateLegacyTitle()
        check(truncated.title == longTitle && truncated.body == "正文", "migration must preserve the complete text of a formerly truncated title")
        let pasted = Note.splitDocumentTitle(title: "", body: "# 粘贴的标题\n\n正文\n## 小节")
        check(pasted.title == "粘贴的标题" && pasted.body == "正文\n## 小节", "pasted document titles must move to the top field")
        let exported = Transfer.markdownBody(Note(title: "独立标题", body: "第一段正文\n☐ 待办"))
        check(exported == "# 独立标题\n\n第一段正文\n- [ ] 待办", "Markdown export must include the independent title and preserve first body paragraph")
    }

    private static func testTitleMigrationBackup() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("noty-title-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let original = Note(title: "旧标题", body: "# 旧标题\n\n正文😀", color: 3,
                                created: Date(timeIntervalSince1970: 1),
                                modified: Date(timeIntervalSince1970: 2), archived: true, pinned: true)
            let store = Store(dbURL: directory.appendingPathComponent("notes.db"))
            check(store.upsert(original), "migration fixture must persist")
            let backupURL = directory.appendingPathComponent("backup.db")
            try store.backup(to: backupURL)
            var migrated = original
            migrated.separateLegacyTitle()
            check(store.upsertAtomically([migrated]), "title migration must commit as a transaction")
            check((try? store.load()) == [migrated], "live database must preserve metadata alongside the migrated title and body")
            let backup = Store(dbURL: backupURL)
            check((try? backup.load()) == [original], "database backup must retain the original encrypted body and title")
        } catch { check(false, "title migration backup test failed: \(error)") }
    }

    private static func testMarkdownTables() {
        let source = "前缀键 `Ctrl+B`\n\n## 基础\n| 动作 | 按键 |\n|--|--|\n| 帮助 / 快捷键列表 | `prefix+?` |\n| 分离客户端（后台继续运行） | `prefix+d` |\n| 重新连接 | 终端运行 `herdr` |\n| 切换侧边栏 | `prefix+b` |\n\n表格之后的正文"
        let text = source as NSString
        let tables = MarkdownTable.parse(text)
        check(tables.count == 1 && tables[0].rows.count == 4, "screenshot table with short separator rules must parse")
        check(MarkdownTable.cells(in: "| `a|b` | a\\|b |") == ["`a|b`", "a\\|b"], "escaped pipes and code pipes must stay within their cell")
        check(MarkdownTable.parse("```md\n| a | b |\n|---|---|\n```" as NSString).isEmpty,
              "fenced examples must not render as tables")
        check(MarkdownTable.parse("a | b\n:--- | ---:\nx | y" as NSString).first?.alignments == [.left, .right],
              "optional outer pipes and column alignments must be supported")
        let tv = makeTaskTextView(source)
        let selection = NSRange(location: text.length, length: 0)
        tv.setSelectedRange(selection)
        _ = apply(to: tv, ranges: [NSRange(location: 0, length: text.length)], revealing: nil, markdown: true)
        guard let storage = tv.textStorage, let table = tables.first,
              let row = storage.attribute(.notyTableRow, at: table.header.range.location, effectiveRange: nil) as? MarkdownTableRow else {
            check(false, "table header must carry a row drawing decoration")
            return
        }
        check(row.cells.map(\.string) == ["动作", "按键"], "header drawing must not include pipe syntax")
        let bodyRow = storage.attribute(.notyTableRow, at: table.rows[0].range.location, effectiveRange: nil) as? MarkdownTableRow
        check(bodyRow?.cells[1].string == "prefix+?", "inline backticks must disappear from rendered cells")
        check(tv.string == source && tv.selectedRange() == selection, "table styling must preserve source text and selection")
        tv.layoutManager?.ensureLayout(for: tv.textContainer!)
        let headerGlyph = tv.layoutManager!.glyphIndexForCharacter(at: table.header.range.location)
        let frame = tv.layoutManager!.lineFragmentRect(forGlyphAt: headerGlyph, effectiveRange: nil)
        check(frame.height >= row.height - 1, "TextKit must reserve row height for the table drawing")
        let local = text.lineRange(for: text.range(of: "后台"))
        let restyled = apply(to: tv, ranges: [local], revealing: nil, markdown: true)
        check(restyled == [table.range], "editing a cell must restyle its table as a block")
        tv.editingTable = table.range
        _ = apply(to: tv, ranges: [local], revealing: local, markdown: true)
        check(storage.attribute(.notyTableRow, at: table.header.range.location, effectiveRange: nil) == nil,
              "explicit table editing must reveal source rather than overlay a row")
        check(storage.attribute(.notyHidden, at: table.header.range.location, effectiveRange: nil) == nil,
              "table editing must reveal its pipe syntax")
        tv.editingTable = nil
        _ = apply(to: tv, ranges: [local], revealing: nil, markdown: true)
        _ = apply(to: tv, ranges: [local], revealing: nil, markdown: false)
        check(storage.attribute(.notyTableRow, at: table.header.range.location, effectiveRange: nil) == nil,
              "turning Markdown off must clear all table decorations")
        check(tv.string == source, "source must survive rendering, editing, and Markdown toggling")

        // Removing the separator invalidates a table. Previously decorated
        // paragraphs must all return to normal editable text.
        let broken = makeTaskTextView(source)
        _ = apply(to: broken, ranges: [NSRange(location: 0, length: text.length)], revealing: nil, markdown: true)
        broken.textStorage?.replaceCharacters(in: table.separator, with: "not a separator\n")
        let changed = (broken.string as NSString).lineRange(for: NSRange(location: table.separator.location, length: 0))
        _ = apply(to: broken, ranges: [changed], revealing: nil, markdown: true)
        check(broken.textStorage?.attribute(.notyTableRow, at: table.header.range.location, effectiveRange: nil) == nil,
              "deleting separator syntax must clear the old table header decoration")

        let narrow = makeTaskTextView(source)
        narrow.textContainer?.size.width = 240
        _ = apply(to: narrow, ranges: [NSRange(location: 0, length: text.length)], revealing: nil, markdown: true)
        let narrowRow = narrow.textStorage?.attribute(.notyTableRow, at: table.rows[1].range.location, effectiveRange: nil) as? MarkdownTableRow
        check((narrowRow?.widths.reduce(0, +) ?? 1_000) <= 240,
              "tables must fit narrower note widths")
        check((narrowRow?.height ?? 0) > (bodyRow?.height ?? 0),
              "long Chinese cells must wrap and increase the row height on narrow cards")

        _ = apply(to: tv, ranges: [NSRange(location: 0, length: text.length)], revealing: nil, markdown: true)
        if let output = ProcessInfo.processInfo.environment["NOTY_TABLE_PREVIEW"] {
            tv.drawsBackground = true
            tv.backgroundColor = NSColor(calibratedRed: 0.80, green: 0.88, blue: 0.98, alpha: 1)
            if let bitmap = tv.bitmapImageRepForCachingDisplay(in: tv.bounds) {
                tv.cacheDisplay(in: tv.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output))
            }
        }
    }

    private static func makeTextView(_ source: String) -> NSTextView {
        let storage = NSTextStorage(string: source)
        let layout = NSLayoutManager()
        let container = NSTextContainer(
            size: NSSize(width: 500, height: CGFloat.greatestFiniteMagnitude))
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        return NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 500),
                          textContainer: container)
    }

    private static func makeTaskTextView(_ source: String) -> TaskTextView {
        let storage = NSTextStorage(string: source)
        let layout = HidingLayoutManager()
        let container = NSTextContainer(
            size: NSSize(width: 500, height: CGFloat.greatestFiniteMagnitude))
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        return TaskTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 500),
                            textContainer: container)
    }

    @discardableResult
    private static func apply(to tv: NSTextView, ranges: [NSRange],
                              revealing active: NSRange?, markdown: Bool) -> [NSRange] {
        EditorStyleEngine.apply(to: tv,
                                ranges: ranges,
                                revealing: active,
                                ink: .textColor,
                                size: 13.5,
                                markdownEnabled: markdown,
                                bodyFont: { NSFont.systemFont(ofSize: $0) },
                                isCompletedTask: { $0.first == "☑" })
    }
}
