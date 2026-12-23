import AppKit

/// Follow edits after the Markdown engine has finished restyling and resizing
/// its nested document view. Scrolling alone never requests a reveal.
final class NoteCaretFollowController {
    private weak var editor: NativeTextView?
    private var observers: [NSObjectProtocol] = []
    private var scheduled = false
    private var detached = false
    private struct Request {
        let documentID: String?
        let window: ObjectIdentifier
    }
    private var pending: Request?

    init(editor: NativeTextView) {
        self.editor = editor
        observe(NSText.didChangeNotification, object: editor) { [weak self] in self?.requestFollow() }
        // IME composition does not reliably post textDidChange. Its selection
        // and character-storage notifications still arrive before layout settles.
        observe(NSTextView.didChangeSelectionNotification, object: editor) { [weak self, weak editor] in
            if editor?.hasMarkedText() == true { self?.requestFollow() }
        }
        if let storage = editor.textStorage {
            observe(NSTextStorage.didProcessEditingNotification, object: storage) { [weak self, weak editor, weak storage] in
                if editor?.hasMarkedText() == true, storage?.editedMask.contains(.editedCharacters) == true {
                    self?.requestFollow()
                }
            }
        }
        if let scroll = editor.enclosingScrollView {
            // These notifications cover both trackpads and scrollbar dragging;
            // didLiveScroll also covers discrete mouse wheels without a gesture.
            for name in [NSScrollView.willStartLiveScrollNotification, NSScrollView.didLiveScrollNotification] {
                observe(name, object: scroll) { [weak self] in self?.pending = nil }
            }
        }
    }

    private func observe(_ name: Notification.Name, object: AnyObject, action: @escaping () -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { _ in action() })
    }

    func detach() {
        detached = true
        pending = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }

    deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }

    func requestFollow() {
        guard !detached, let editor, let window = editor.window,
              editor.isEditable, window.isKeyWindow, window.firstResponder === editor,
              editor.selectedRange().length == 0 || editor.hasMarkedText() else { return }
        pending = Request(documentID: (editor.delegate as? NativeTextViewCoordinator)?.documentId,
                          window: ObjectIdentifier(window))
        (editor.enclosingScrollView as? ClampedScrollView)?.cancelPendingScrollRestore()
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            guard !self.detached, let request = self.pending else { return }
            self.pending = nil
            guard let editor = self.editor, let window = editor.window,
                  ObjectIdentifier(window) == request.window, window.isKeyWindow,
                  window.firstResponder === editor, editor.isEditable,
                  (editor.delegate as? NativeTextViewCoordinator)?.documentId == request.documentID,
                  editor.selectedRange().length == 0 || editor.hasMarkedText() else { return }
            Self.revealCaret(in: editor)
        }
    }

    private static func caretRect(in editor: NativeTextView, document: NSView) -> NSRect? {
        guard let layout = editor.textLayoutManager, let content = layout.textContentManager else { return nil }
        let offset = min(NSMaxRange(editor.selectedRange()), editor.textStorage?.length ?? 0)
        guard let location = content.location(content.documentRange.location, offsetBy: offset) else { return nil }
        let range = NSTextRange(location: location)
        layout.ensureLayout(for: range)
        var measured: NSRect?
        layout.enumerateTextSegments(in: range, type: .standard, options: []) { _, rect, _, _ in
            if rect.height > 0, rect.minY.isFinite, rect.maxY.isFinite {
                // Segment coordinates belong to the text container. The view's
                // insets and its offset inside the document container both count.
                let local = rect.offsetBy(dx: editor.textContainerOrigin.x, dy: editor.textContainerOrigin.y)
                measured = document.convert(local, from: editor)
            }
            return false
        }
        return measured
    }

    /// `scrollRangeToVisible` misses in a document whose layout is still estimated;
    /// this settles the layout down to the caret first.
    static func revealCaret(in editor: NativeTextView) {
        guard editor.configuration.heightBehavior == .scrolls,
              let scroll = editor.enclosingScrollView, let document = scroll.documentView else { return }
        scroll.layoutSubtreeIfNeeded()
        guard var caret = caretRect(in: editor, document: document) else { return }
        let clip = scroll.contentView
        let insets = scroll.contentInsets
        let margin: CGFloat = 24

        if caret.minY < clip.bounds.minY + insets.top || caret.maxY > clip.bounds.maxY - insets.bottom {
            // An offscreen fragment may still have estimated Y coordinates,
            // especially below rendered tables/images. Settle to this caret
            // only when needed, rather than laying out the full note per key.
            if let layout = editor.textLayoutManager, let content = layout.textContentManager,
               let end = content.location(content.documentRange.location,
                                          offsetBy: min(NSMaxRange(editor.selectedRange()), editor.textStorage?.length ?? 0)),
               let range = NSTextRange(location: content.documentRange.location, end: end) {
                layout.ensureLayout(for: range)
                editor.recalcOverscroll(for: scroll, debugTag: "caretFollow")
                scroll.layoutSubtreeIfNeeded()
                if let settled = caretRect(in: editor, document: document) { caret = settled }
            }
        }

        let bounds = clip.bounds
        let target: CGFloat
        if caret.maxY > bounds.maxY - insets.bottom - margin {
            target = caret.maxY - bounds.height + insets.bottom + margin
        } else if caret.minY < bounds.minY + insets.top + margin {
            target = caret.minY - insets.top - margin
        } else { return }
        let minimum = -insets.top
        let contentHeight = (document as? NativeTextViewContainer)?.scrollableContentHeight ?? document.bounds.height
        let maximum = max(minimum, contentHeight - bounds.height + insets.bottom)
        let y = min(maximum, max(minimum, target))
        guard abs(y - bounds.minY) > 0.5 else { return }
        (scroll as? ClampedScrollView)?.cancelPendingScrollRestore()
        clip.scroll(to: NSPoint(x: bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
        (scroll as? ClampedScrollView)?.clampToInsets()
    }
}
