import AppKit
import ApplicationServices

/// How far the frontmost app's menus reach along the menu bar.
///
/// A top deck shares that strip with an auto-hiding menu bar, and menus vary
/// enormously: Finder's end where Chrome's are half done. macOS only tells
/// another app this with Accessibility access. Noty never asks for that by
/// itself; without it the deck keeps to a fixed middle stretch.
final class MenuBarSpace: ObservableObject {
    static let shared = MenuBarSpace()

    /// Distance from the left of the screen to the end of the menus, if known.
    @Published private(set) var menusEnd: CGFloat?

    static var isPermitted: Bool { AXIsProcessTrusted() }

    /// Shows the system's own request, which leads to System Settings.
    static func requestPermission() {
        _ = AXIsProcessTrustedWithOptions(
            [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    private let queue = DispatchQueue(label: "app.noty.menubar", qos: .userInitiated)

    private init() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        refresh()
    }

    /// Asked off the main thread: a hung app must not take the deck down with it.
    func refresh() {
        guard Self.isPermitted, let app = NSWorkspace.shared.menuBarOwningApplication else {
            if menusEnd != nil { menusEnd = nil }
            return
        }
        let pid = app.processIdentifier
        guard pid != getpid() else { return }
        queue.async { [weak self] in
            let end = Self.menusEnd(of: pid)
            DispatchQueue.main.async {
                guard let self, self.menusEnd != end else { return }
                self.menusEnd = end
            }
        }
    }

    private static func menusEnd(of pid: pid_t) -> CGFloat? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        guard let bar = attribute(app, kAXMenuBarAttribute),
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        let menuBar = bar as! AXUIElement
        guard let items = attribute(menuBar, kAXChildrenAttribute) as? [AXUIElement],
              let last = items.last, let barFrame = frame(menuBar), let lastFrame = frame(last)
        else { return nil }
        let end = lastFrame.maxX - barFrame.minX
        return end > 0 && end < barFrame.width ? end : nil
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        guard let p = attribute(element, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = attribute(element, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }
}
