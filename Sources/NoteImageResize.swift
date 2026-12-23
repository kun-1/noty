import AppKit

/// A small native handle above each visible local image. Its position comes
/// from the same TextKit 2 geometry that draws the image, without TextKit 1.
final class NoteImageResizeController {
    struct Target {
        var range: NSRange
        var reference: String
        var rect: NSRect
    }

    private weak var editor: NativeTextView?
    private var observers: [NSObjectProtocol] = []
    private var handles: [NoteImageResizeHandle] = []
    private var pending = false
    private var detached = false
    private var resizing = false
    private static let imagePattern = try! NSRegularExpression(
        pattern: #"!\[[^\]\r\n]*\]\((noty-image:[a-f0-9]{64}(?:#width=[0-9]{1,4})?)\)"#)

    init(editor: NativeTextView) {
        self.editor = editor
        let center = NotificationCenter.default
        for name in [NSText.didChangeNotification, NSTextView.didChangeSelectionNotification,
                     NSView.frameDidChangeNotification] {
            observers.append(center.addObserver(forName: name, object: editor, queue: .main) { [weak self] _ in
                self?.scheduleUpdate()
            })
        }
        if let clip = editor.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            observers.append(center.addObserver(forName: NSView.boundsDidChangeNotification,
                                                object: clip, queue: .main) { [weak self] _ in self?.scheduleUpdate() })
        }
        scheduleUpdate()
    }

    func detach() {
        detached = true
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        for handle in handles { handle.removeFromSuperview() }
        handles.removeAll()
    }

    deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }

    func scheduleUpdate() {
        guard !pending, !detached else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pending = false
            self.update()
        }
    }

    func targets() -> [Target] {
        guard let editor, editor.isEditable, !editor.configuration.rawSourceMode,
              let layout = editor.textLayoutManager,
              let content = layout.textContentManager else { return [] }
        let visible = editor.visibleRect
        let ns = editor.string as NSString
        var result: [Target] = []
        let start = layout.textViewportLayoutController.viewportRange?.location ?? content.documentRange.location
        layout.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            let origin = NSPoint(x: frame.minX + editor.textContainerOrigin.x,
                                 y: frame.minY + editor.textContainerOrigin.y)
            if origin.y > visible.maxY { return false }
            guard let markdown = fragment as? MarkdownTextLayoutFragment else { return true }
            for image in markdown.renderedBlockImages(at: origin) where image.rect.intersects(visible) {
                guard image.range.location < ns.length else { continue }
                let line = ns.lineRange(for: NSRange(location: image.range.location, length: 0))
                guard let match = Self.imagePattern.firstMatch(in: editor.string, range: line),
                      NSIntersectionRange(match.range, image.range).length > 0 else { continue }
                let reference = ns.substring(with: match.range(at: 1))
                guard NotyImages.id(in: reference) != nil else { continue }
                result.append(Target(range: match.range(at: 1), reference: reference, rect: image.rect))
            }
            return true
        }
        return result
    }

    func update() {
        guard !detached, !resizing, let editor else { return }
        for handle in handles { handle.removeFromSuperview() }
        handles = targets().map { target in
            let handle = NoteImageResizeHandle(frame: NSRect(x: target.rect.maxX - 13,
                                                            y: target.rect.maxY - 13, width: 14, height: 14))
            handle.controller = self
            handle.target = target
            handle.toolTip = L10n.text("image.resize_help")
            handle.setAccessibilityRole(.button)
            handle.setAccessibilityLabel(L10n.text("image.resize_help"))
            editor.addSubview(handle)
            return handle
        }
    }

    /// Every drag update joins one native undo group, so the saved width is
    /// editable text, survives reload/export, and one Undo restores its size.
    @discardableResult
    func applyWidth(_ width: CGFloat, to target: Target) -> Target? {
        guard let editor, NSMaxRange(target.range) <= editor.string.utf16.count,
              (editor.string as NSString).substring(with: target.range) == target.reference,
              let reference = NotyImages.resizedReference(target.reference, width: width) else { return nil }
        if reference == target.reference { return target }
        editor.insertText(reference, replacementRange: target.range)
        let range = NSRange(location: target.range.location, length: reference.utf16.count)
        let ns = editor.string as NSString
        guard NSMaxRange(range) <= ns.length, ns.substring(with: range) == reference else { return nil }
        // Keep the caret outside the image's source line while its handle is
        // being dragged. This preserves the collapsed image presentation.
        let line = ns.lineRange(for: range)
        editor.setSelectedRange(NSRange(location: NSMaxRange(line), length: 0))
        editor.layoutSubtreeIfNeeded()
        var updated = target
        updated.range = range
        updated.reference = reference
        return updated
    }

    func trackResize(_ initial: Target, event: NSEvent, handle: NoteImageResizeHandle) {
        guard let editor, let window = editor.window else { return }
        resizing = true
        window.makeFirstResponder(editor)
        editor.breakUndoCoalescing()
        let undo = editor.undoManager
        undo?.beginUndoGrouping()
        defer {
            undo?.endUndoGrouping()
            undo?.setActionName(L10n.text("image.resize_action"))
            editor.breakUndoCoalescing()
            resizing = false
            scheduleUpdate()
        }
        let start = editor.convert(event.locationInWindow, from: nil)
        let initialWidth = initial.rect.width
        let aspect = initial.rect.height / max(1, initialWidth)
        let maxWidth = max(40, (editor.textContainer?.size.width ?? 400) - 2 * (editor.textContainer?.lineFragmentPadding ?? 0))
        var target = initial
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp],
                                           until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            let point = editor.convert(next.locationInWindow, from: nil)
            // Project diagonal movement onto the image's aspect-ratio vector.
            let dx = point.x - start.x, dy = point.y - start.y
            let delta = (dx + aspect * dy) / (1 + aspect * aspect)
            let width = min(maxWidth, max(40, initialWidth + delta)).rounded()
            guard let updated = applyWidth(width, to: target) else { break }
            target = updated
            if let geometry = targets().first(where: { $0.range == target.range }) {
                target.rect = geometry.rect
                handle.frame.origin = NSPoint(x: geometry.rect.maxX - 13, y: geometry.rect.maxY - 13)
            }
            if next.type == .leftMouseUp { break }
        }
    }
}

final class NoteImageResizeHandle: NSView {
    weak var controller: NoteImageResizeController?
    var target: NoteImageResizeController.Target?
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(0.9).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3).fill()
        NSColor.white.setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1.2
        path.move(to: NSPoint(x: 5, y: 10)); path.line(to: NSPoint(x: 10, y: 5))
        path.move(to: NSPoint(x: 8, y: 10)); path.line(to: NSPoint(x: 10, y: 8))
        path.stroke()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        guard let target else { return }
        controller?.trackResize(target, event: event, handle: self)
    }
}
