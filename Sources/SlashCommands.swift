import AppKit
import SwiftUI

enum SlashCommands {
    static var all: [MarkdownBlockCommand] {
        let tableHeader = "| A | B |\n| --- | --- |\n"
        func command(_ id: String, _ symbol: String,
                     _ insertion: String, _ offset: Int? = nil) -> MarkdownBlockCommand {
            MarkdownBlockCommand(id: id, title: L10n.text("slash." + id),
                                 subtitle: ["table": "| … |", "code": "```", "task": "- [ ]",
                                            "formula": "$$ … $$", "link": "[…](…) "][id] ?? "",
                                 symbol: symbol,
                                 insertion: insertion, caretOffset: offset,
                                 aliases: ["table": ["表格"], "code": ["代码"],
                                           "task": ["todo", "任务"],
                                           "formula": ["math", "latex", "公式"],
                                           "link": ["url", "链接"]][id] ?? [])
        }
        return [
            // Start inside the first empty body cell, not past the table.
            command("table", "tablecells", tableHeader + "|  |  |\n\n",
                    (tableHeader + "| ").utf16.count),
            // Type an optional language at the opening fence, then Return
            // creates the first body line before the existing closing fence.
            command("code", "chevron.left.forwardslash.chevron.right", "```\n```\n", 3),
            command("task", "checklist", "- [ ] "),
            command("formula", "function", "$$\nx^2\n$$\n", 6),
            command("link", "link", "[]()", 1)
        ]
    }
}

/// Non-key child panel: the native editor keeps focus, IME and undo ownership.
private final class SlashMenuPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class SlashMenuController: ObservableObject {
    private(set) var context: BlockCompletionContext?
    private(set) var selectedIndex = 0
    @Published var pending: BlockCompletionRequest?
    weak var textView: NSTextView?
    private var documentId: String?
    private var panel: SlashMenuPanel?
    private var menuView: SlashMenuContentView?
    private var observers: [NSObjectProtocol] = []
    private var anchorRect = CGRect.zero

    func bind(to textView: NSTextView, documentId: String) {
        guard self.textView !== textView || self.documentId != documentId else { return }
        detach()
        self.textView = textView
        self.documentId = documentId
        let center = NotificationCenter.default
        if let clip = textView.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            observers.append(center.addObserver(forName: NSView.boundsDidChangeNotification,
                                                object: clip, queue: .main) { [weak self] _ in
                // The saved rectangle is viewport-relative. Dismiss rather than
                // let a scrolled-off caret leave a stale floating menu.
                self?.hide()
            })
        }
        if let window = textView.window {
            for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification,
                         NSWindow.didMiniaturizeNotification] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    self?.hide()
                })
            }
            for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    self?.position()
                })
            }
        }
    }

    func receive(_ value: BlockCompletionContext?) {
        guard let value, value.documentId == documentId,
              let tv = textView, let window = tv.window,
              window.isKeyWindow, window.firstResponder === tv,
              value.replacementRange.location != NSNotFound,
              NSMaxRange(value.replacementRange) <= (tv.string as NSString).length,
              (tv.string as NSString).substring(with: value.replacementRange) == value.expectedText,
              tv.selectedRange() == NSRange(location: NSMaxRange(value.replacementRange), length: 0)
        else { hide(); return }
        let oldId = context.flatMap { old in
            old.candidates.indices.contains(selectedIndex) ? old.candidates[selectedIndex].id : nil
        }
        context = value
        selectedIndex = value.candidates.firstIndex { $0.id == oldId } ?? 0
        anchorRect = value.caretRect
        if panel == nil {
            let p = SlashMenuPanel(contentRect: .zero,
                                   styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.acceptsMouseMovedEvents = true
            p.hidesOnDeactivate = true
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.fullScreenAuxiliary]
            let content = SlashMenuContentView(owner: self)
            p.contentView = content
            menuView = content
            panel = p
        }
        menuView?.update(commands: value.candidates, selected: selectedIndex)
        guard let panel else { return }
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        position()
    }

    @discardableResult
    func handle(_ key: InlinePreviewKey) -> Bool {
        guard let context, !context.candidates.isEmpty,
              let tv = textView, tv.window?.isKeyWindow == true,
              tv.window?.firstResponder === tv, !tv.hasMarkedText(),
              tv.selectedRange() == NSRange(location: NSMaxRange(context.replacementRange), length: 0),
              NSMaxRange(context.replacementRange) <= (tv.string as NSString).length,
              (tv.string as NSString).substring(with: context.replacementRange) == context.expectedText
        else { hide(); return false }
        switch key {
        case .moveUp:
            selectedIndex = (selectedIndex + context.candidates.count - 1) % context.candidates.count
            menuView?.select(selectedIndex)
            return true
        case .moveDown:
            selectedIndex = (selectedIndex + 1) % context.candidates.count
            menuView?.select(selectedIndex)
            return true
        case .confirm:
            choose(selectedIndex)
            return true
        default:
            return false // Esc always belongs to the card.
        }
    }

    func choose(_ index: Int) {
        guard let context, context.candidates.indices.contains(index),
              let tv = textView, tv.window?.firstResponder === tv, !tv.hasMarkedText(),
              tv.selectedRange() == NSRange(location: NSMaxRange(context.replacementRange), length: 0),
              NSMaxRange(context.replacementRange) <= (tv.string as NSString).length,
              (tv.string as NSString).substring(with: context.replacementRange) == context.expectedText
        else { hide(); return }
        pending = BlockCompletionRequest(context: context, command: context.candidates[index])
        hide()
    }

    func hover(_ index: Int) {
        guard let context, context.candidates.indices.contains(index) else { return }
        selectedIndex = index
        menuView?.select(index)
    }

    func hide() {
        context = nil
        if let panel {
            panel.orderOut(nil)
            panel.parent?.removeChildWindow(panel)
        }
    }

    func detach() {
        hide()
        panel?.contentView = nil
        panel = nil
        menuView = nil
        pending = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        textView = nil
        documentId = nil
    }

    private func position() {
        guard let context, let tv = textView, let scroll = tv.enclosingScrollView,
              let window = tv.window, let panel, window.isVisible, window.isKeyWindow else {
            panel?.orderOut(nil); return
        }
        let clip = scroll.contentView
        // Engine rectangles are relative to the viewport, including its scroll offset.
        var clipRect = anchorRect.offsetBy(dx: clip.bounds.origin.x, dy: clip.bounds.origin.y)
        clipRect.size.width = max(1, clipRect.width)
        clipRect.size.height = max(tv.font?.pointSize ?? 14, clipRect.height)
        guard clip.bounds.intersects(clipRect) else { panel.orderOut(nil); return }
        let screenRect = window.convertToScreen(clip.convert(clipRect, to: nil))
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        let width: CGFloat = 210
        let height = CGFloat(context.candidates.count) * SlashMenuContentView.rowHeight + 12
        let x = min(max(screenRect.minX, visible.minX + 8), visible.maxX - width - 8)
        var y = screenRect.minY - height - 5
        if y < visible.minY + 8 { y = screenRect.maxY + 5 }
        y = min(max(y, visible.minY + 8), visible.maxY - height - 8)
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
        panel.level = window.level
        panel.orderFront(nil)
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        panel?.orderOut(nil)
    }
}

/// A native completion list, deliberately modeless so deletion and IME keep
/// reaching the text view. A tracking NSMenu would take those keys for itself.
private final class SlashMenuContentView: NSVisualEffectView, NSTableViewDataSource, NSTableViewDelegate {
    static let rowHeight: CGFloat = 26
    private weak var owner: SlashMenuController?
    private var commands: [MarkdownBlockCommand] = []
    private let table = SlashCompletionTable()

    init(owner: SlashMenuController) {
        self.owner = owner
        super.init(frame: NSRect(x: 0, y: 0, width: 210, height: 142))
        material = .popover
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.masksToBounds = true

        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.focusRingType = .none
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .regular
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = false
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.frame = NSRect(x: 0, y: 0, width: 198, height: 130)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("command"))
        column.resizingMask = .autoresizingMask
        column.width = 198
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clickedRow)
        table.onHover = { [weak owner] index in owner?.hover(index) }
        table.setAccessibilityLabel(L10n.text("slash.title"))

        // All five rows fit. No scroll view means no inherited clip offset
        // when the panel grows from its initial zero-sized frame.
        addSubview(table)
    }

    required init?(coder: NSCoder) { return nil }

    override func layout() {
        super.layout()
        table.frame = bounds.insetBy(dx: 6, dy: 6)
    }

    func update(commands: [MarkdownBlockCommand], selected: Int) {
        self.commands = commands
        table.reloadData()
        select(selected)
    }

    func select(_ index: Int) {
        guard commands.indices.contains(index) else { return }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
    }

    @objc private func clickedRow() {
        guard commands.indices.contains(table.clickedRow) else { return }
        owner?.choose(table.clickedRow)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { commands.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard commands.indices.contains(row) else { return nil }
        let item = commands[row]
        let cell = NSTableCellView()
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .regular))
        icon.contentTintColor = .secondaryLabelColor
        let title = NSTextField(labelWithString: item.title)
        title.font = .systemFont(ofSize: NSFont.systemFontSize)
        title.lineBreakMode = .byTruncatingTail
        title.textColor = .labelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        title.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(icon)
        cell.addSubview(title)
        cell.imageView = icon
        cell.textField = title
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 7),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            title.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -8)
        ])
        cell.setAccessibilityLabel(item.title)
        return cell
    }
}

private final class SlashCompletionTable: NSTableView {
    var onHover: ((Int) -> Void)?
    private var hoverTracking: NSTrackingArea?

    // Keyboard input stays in the editor; it forwards only arrows and Enter.
    override var acceptsFirstResponder: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let index = row(at: convert(event.locationInWindow, from: nil))
        if index >= 0 { onHover?(index) }
    }
}
