import AppKit
import ApplicationServices
import SwiftUI

/// Notes down what is being read without leaving it: the selected text, and in a
/// browser the page it came from. It goes into the torn-off note used last, or
/// into a note of its own when none is out.
final class Clipper {
    static let shared = Clipper()

    struct Clip: Equatable {
        var text: String?
        var title: String?
        var url: String?
    }

    private let queue = DispatchQueue(label: "app.noty.clipper", qos: .userInitiated)
    private var lastPress = Date.distantPast
    private var isBusy = false

    func clip() {
        // A held key repeats, and each repeat is a fresh press to Carbon.
        guard !isBusy, Date().timeIntervalSince(lastPress) > 0.5 else { return }
        lastPress = Date()
        guard let app = NSWorkspace.shared.frontmostApplication, app != .current else { return }
        guard MenuBarSpace.isPermitted else { MenuBarSpace.requestPermission(); return }
        isBusy = true
        let pid = app.processIdentifier
        queue.async { [weak self] in
            var (clip, wantsCopy) = Self.read(pid)
            if wantsCopy { clip.text = Self.copySelection(from: pid) }
            DispatchQueue.main.async {
                self?.isBusy = false
                self?.save(clip)
            }
        }
    }

    // MARK: Writing it down

    private func save(_ clip: Clip) {
        let target = StickyBoard.shared.currentID ?? inboxID()
        guard let note = NoteStore.shared.note(id: target) else { return }
        switch Self.adding(clip, to: note.body) {
        case .nothing:
            ClipToast.shared.show(L10n.text("clip.nothing"), undo: nil)
        case .alreadyThere:
            StickyBoard.shared.flash(target)
            ClipToast.shared.show(L10n.format("clip.already", note.displayTitle), undo: nil)
        case .body(let body):
            let before = note.body
            NoteStore.shared.updateBody(id: target, body: body)
            StickyBoard.shared.flash(target)
            ClipToast.shared.show(L10n.format("clip.saved", note.displayTitle)) {
                // Only if nothing has been written there since.
                guard NoteStore.shared.note(id: target)?.body == body else { return }
                NoteStore.shared.updateBody(id: target, body: before)
            }
        }
    }

    private func inboxID() -> String {
        if let id = Settings.clipNoteID, let note = NoteStore.shared.note(id: id), !note.archived { return id }
        let note = NoteStore.shared.create(body: "", title: L10n.text("clip.inbox"))
        Settings.clipNoteID = note.id
        return note.id
    }

    enum Outcome: Equatable { case nothing, alreadyThere, body(String) }

    /// The page once, as a link, with everything quoted from it underneath.
    static func adding(_ clip: Clip, to body: String) -> Outcome {
        let quote = (clip.text ?? "")
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.map { "> " + $0 }.joined(separator: "\n")
        let link = clip.url.map { url in
            Self.link(title: clip.title, url: url)
        }
        guard !quote.isEmpty || link != nil else { return .nothing }

        // Still on the page the note last mentioned: no need to name it again.
        let isSamePage = clip.url.map { url in
            let target = "](" + escaped(url) + ")"
            guard let here = body.range(of: target, options: .backwards) else { return false }
            return body[here.upperBound...].range(of: "](http") == nil
        } ?? false
        if isSamePage, quote.isEmpty || body.contains(quote) { return .alreadyThere }

        var parts: [String] = []
        if let link, !isSamePage { parts.append(link) }
        if !quote.isEmpty { parts.append(quote) }
        let trimmed = body.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        return .body((trimmed.isEmpty ? "" : trimmed + "\n\n") + parts.joined(separator: "\n") + "\n")
    }

    static func link(title: String?, url: String) -> String {
        var name = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        if name.isEmpty { name = URL(string: url)?.host ?? url }
        name = name.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
        return "[\(name)](\(escaped(url)))"
    }

    /// A bracket in the address would end the Markdown link early.
    private static func escaped(_ url: String) -> String {
        url.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
            .replacingOccurrences(of: " ", with: "%20")
    }

    // MARK: Reading the front app

    /// Second value: the selection could not be read, and is worth copying.
    private static func read(_ pid: pid_t) -> (Clip, Bool) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        var clip = Clip()
        let window = element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute)
        var isWeb = false
        if let window {
            var budget = 600
            let page = webArea(in: window, depth: 0, budget: &budget)
            isWeb = page != nil
            let address = page.flatMap { attribute($0, "AXURL") as? URL }?.absoluteString
                ?? attribute(window, kAXDocumentAttribute) as? String
            if let address, address.hasPrefix("http://") || address.hasPrefix("https://") {
                clip.url = address
                let title = page.flatMap { attribute($0, kAXTitleAttribute) as? String }.flatMap { $0.isEmpty ? nil : $0 }
                    ?? attribute(window, kAXTitleAttribute) as? String
                clip.title = title.map(withoutBrowserName)
            }
        }
        let focused = element(app, kAXFocusedUIElementAttribute)
        if let focused, attribute(focused, kAXSubroleAttribute) as? String == "AXSecureTextField" { return (clip, false) }
        let selected = focused.flatMap { attribute($0, kAXSelectedTextAttribute) as? String }
        if let selected, !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            clip.text = selected
            return (clip, false)
        }
        return (clip, selected == nil || isWeb)
    }

    static func withoutBrowserName(_ title: String) -> String {
        title.replacingOccurrences(
            of: "\\s+[-–—]\\s+(Google Chrome|Microsoft Edge|Brave|Mozilla Firefox|Firefox|Arc|Safari)(\\s+[-–—]\\s+.*)?$",
            with: "", options: .regularExpression)
    }

    private static func webArea(in e: AXUIElement, depth: Int, budget: inout Int) -> AXUIElement? {
        budget -= 1
        guard budget > 0, depth < 16 else { return nil }
        if attribute(e, kAXRoleAttribute) as? String == "AXWebArea" { return e }
        for child in attribute(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            if let hit = webArea(in: child, depth: depth + 1, budget: &budget) { return hit }
        }
        return nil
    }

    private static func attribute(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &value) == .success ? value : nil
    }

    private static func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = attribute(e, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    /// Browsers rarely say what is selected on a page, so ask for a copy, then put
    /// the clipboard back as it was.
    private static func copySelection(from pid: pid_t) -> String? {
        // The shortcut is still being held; its other modifiers would spoil ⌘C.
        let limit = Date().addingTimeInterval(0.8)
        while !CGEventSource.flagsState(.combinedSessionState)
            .isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate, .maskShift]), Date() < limit { usleep(15_000) }

        let board = NSPasteboard.general
        let kept: [[(NSPasteboard.PasteboardType, Data)]] = DispatchQueue.main.sync {
            (board.pasteboardItems ?? []).map { item in item.types.compactMap { t in item.data(forType: t).map { (t, $0) } } }
        }
        let count = board.changeCount
        for down in [true, false] {
            let key = CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: down)
            key?.flags = .maskCommand
            key?.postToPid(pid)
        }
        let deadline = Date().addingTimeInterval(0.4)
        while board.changeCount == count, Date() < deadline { usleep(15_000) }
        guard board.changeCount != count else { return nil }
        usleep(30_000)
        return DispatchQueue.main.sync {
            let text = board.string(forType: .string)
            board.clearContents()
            board.writeObjects(kept.map { types in
                let item = NSPasteboardItem()
                types.forEach { item.setData($0.1, forType: $0.0) }
                return item
            })
            return text
        }
    }
}

/// Says where a clip went, with a moment to take it back.
final class ClipToast {
    static let shared = ClipToast()
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    func show(_ message: String, undo: (() -> Void)?) {
        hideWork?.cancel()
        panel?.orderOut(nil)
        let view = NSHostingView(rootView: ClipToastView(message: message, undo: undo.map { action in
            { [weak self] in action(); self?.hide() }
        }))
        let size = view.fittingSize
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.contentView = view
        guard let area = (NSScreen.containing(NSEvent.mouseLocation) ?? NSScreen.main)?.visibleFrame else { return }
        let end = NSPoint(x: area.midX - size.width / 2, y: area.minY + 28)
        p.setFrameOrigin(NSPoint(x: end.x, y: end.y - 10))
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup {
            $0.duration = 0.2
            $0.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().alphaValue = 1
            p.animator().setFrameOrigin(end)
        }
        panel = p
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (undo == nil ? 1.8 : 4), execute: work)
    }

    private func hide() {
        guard let p = panel else { return }
        panel = nil
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.18; p.animator().alphaValue = 0 },
                                             completionHandler: { p.orderOut(nil) })
    }
}

private struct ClipToastView: View {
    let message: String
    let undo: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Text(message).font(.system(size: 12, weight: .medium)).lineLimit(1).frame(maxWidth: 280)
                .fixedSize()
            if let undo {
                Button(L10n.text("action.undo"), action: undo)
                    .buttonStyle(.borderless).font(.system(size: 12, weight: .semibold))
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 36)
        .background(Capsule().fill(.regularMaterial)
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.22), radius: 10, y: 3))
        .padding(16)
    }
}
