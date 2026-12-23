import AppKit
import Combine

/// What a query finds, and which of it is selected. Every word has to appear,
/// in the title or the body, in any order.
struct SearchResults {
    static let options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
    private static let images = try! NSRegularExpression(pattern: "!\\[[^\\]\\n]*\\]\\([^)\\n]*\\)")

    private(set) var words: [String] = []
    private(set) var notes: [Note] = []
    private(set) var index = 0
    var selected: Note? { notes.indices.contains(index) ? notes[index] : nil }

    mutating func update(query: String, in all: [Note]) {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        // A note edited while the list is open moves; the selection stays with it.
        let kept = words == self.words ? selected?.id : nil
        self.words = words
        func has(_ text: String, _ word: String) -> Bool { text.range(of: word, options: Self.options) != nil }
        notes = all.compactMap { note -> (note: Note, inTitle: Bool)? in
            if words.isEmpty { return (note, false) }
            if words.allSatisfy({ has(note.title, $0) }) { return (note, true) }
            let body = Self.readable(note.body)
            return words.allSatisfy { has(note.title, $0) || has(body, $0) } ? (note, false) : nil
        }
        .sorted { $0.inTitle != $1.inTitle ? $0.inTitle : $0.note.modified > $1.note.modified }
        .map(\.note)
        index = kept.flatMap { id in notes.firstIndex { $0.id == id } } ?? 0
    }

    mutating func move(_ delta: Int) { select(index + delta) }
    mutating func select(_ i: Int) { index = max(0, min(notes.count - 1, i)) }

    /// The word to go to once the note is open; nil when only its title matched.
    var wordInBody: String? {
        guard let body = selected.map({ Self.readable($0.body) }) else { return nil }
        return words.first { body.range(of: $0, options: Self.options) != nil }
    }

    /// Image references are long strings of nothing anyone would search for.
    private static func readable(_ body: String) -> String {
        guard body.contains("](") else { return body }
        return images.stringByReplacingMatches(in: body, range: NSRange(location: 0, length: (body as NSString).length),
                                               withTemplate: "")
    }

    /// One line of the note around the first match, however far down it is.
    func snippet(for note: Note) -> String {
        let text = Self.readable(note.body).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let first = words.compactMap { text.range(of: $0, options: Self.options)?.lowerBound }.min() ?? text.startIndex
        let start = text.index(first, offsetBy: -18, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(start, offsetBy: 120, limitedBy: text.endIndex) ?? text.endIndex
        return (start > text.startIndex ? "…" : "") + text[start..<end] + (end < text.endIndex ? "…" : "")
    }

    /// `text` with every match picked out.
    func marked(_ text: String, font: NSFont, color: NSColor) -> NSAttributedString {
        let out = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let ns = text as NSString
        for word in words {
            var from = 0
            while from < ns.length {
                let found = ns.range(of: word, options: Self.options, range: NSRange(location: from, length: ns.length - from))
                guard found.length > 0 else { break }
                out.addAttributes([.backgroundColor: NSColor.systemYellow.withAlphaComponent(0.35),
                                   .foregroundColor: NSColor.labelColor], range: found)
                from = NSMaxRange(found)
            }
        }
        return out
    }
}

/// ⌃⌥⌘F: find any note from anywhere. The panel takes the keyboard without
/// bringing Noty forward, so Esc leaves the user exactly where they were.
final class GlobalSearch: NSObject, NSWindowDelegate, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = GlobalSearch()
    private var panel: NSPanel?
    private let field = NSSearchField()
    private let table = NSTableView()
    private let status = NSTextField(labelWithString: "")
    private let empty = NSTextField(labelWithString: "")
    private var results = SearchResults()
    private var observer: AnyCancellable?
    private var shownAt = Date.distantPast

    func toggle() {
        // A held key repeats, and each repeat arrives as a fresh press.
        guard Date().timeIntervalSince(shownAt) > 0.35 else { return }
        if panel?.isVisible == true { dismiss() } else { show() }
    }

    func show() {
        let panel = self.panel ?? build()
        self.panel = panel
        shownAt = Date()
        field.stringValue = ""
        results = SearchResults()
        observer = NoteStore.shared.$notes.sink { [weak self] in self?.refresh($0) }
        if let area = (NSScreen.containing(NSEvent.mouseLocation) ?? NSScreen.main)?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: area.midX - panel.frame.width / 2,
                                         y: area.minY + (area.height - panel.frame.height) * 0.65))
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    func dismiss() {
        shownAt = Date()
        observer = nil
        panel?.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        guard observer != nil else { return }       // already on its way out
        // The hotkey's own release can bounce the focus for a moment.
        if Date().timeIntervalSince(shownAt) < 0.35 { panel?.makeKeyAndOrderFront(nil) } else { dismiss() }
    }

    private func refresh(_ notes: [Note]) {
        results.update(query: field.stringValue, in: notes)
        table.reloadData()
        showSelection()
        status.stringValue = results.words.isEmpty ? L10n.text("search.recent") : L10n.plural("notes.count", results.notes.count)
        empty.stringValue = L10n.text(results.words.isEmpty ? "library.no_notes" : "library.no_matches")
        empty.isHidden = !results.notes.isEmpty
    }

    private func showSelection() {
        guard results.selected != nil else { return table.deselectAll(nil) }
        table.selectRowIndexes(IndexSet(integer: results.index), byExtendingSelection: false)
        table.scrollRowToVisible(results.index)
    }

    private func open() {
        guard let note = results.selected else { return }
        let word = results.wordInBody
        dismiss()
        (NSApp.delegate as? AppDelegate)?.open(note, at: word)
    }

    // MARK: Keyboard

    func controlTextDidChange(_ notification: Notification) { refresh(NoteStore.shared.notes) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        // While Pinyin is being composed these keys belong to the input method.
        guard !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.moveDown(_:)): results.move(1); showSelection()
        case #selector(NSResponder.moveUp(_:)): results.move(-1); showSelection()
        case #selector(NSResponder.insertNewline(_:)): open()
        case #selector(NSResponder.cancelOperation(_:)): dismiss()
        default: return false
        }
        return true
    }

    // MARK: List

    @objc private func clicked() {
        guard results.notes.indices.contains(table.clickedRow) else { return }
        results.select(table.clickedRow)
        open()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { results.notes.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SearchRow() }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("result")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? SearchCell ?? SearchCell()
        cell.identifier = id
        let note = results.notes[row]
        cell.swatch.fillColor = NSColor(note.palette.dash)
        cell.title.attributedStringValue = results.marked(note.displayTitle, font: .systemFont(ofSize: 14, weight: .semibold), color: .labelColor)
        cell.snippet.attributedStringValue = results.marked(results.snippet(for: note), font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
        cell.detail.stringValue = (note.archived ? L10n.text("library.archive") + " · " : "") + Fmt.ago(note.modified)
        return cell
    }

    // MARK: Panel

    private func build() -> NSPanel {
        let p = SearchPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 440),
                            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        p.title = L10n.text("search.title")
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.delegate = self
        let root = NSVisualEffectView()
        root.material = .popover
        root.state = .active
        p.contentView = root

        field.placeholderString = L10n.text("library.search_placeholder")
        field.font = .systemFont(ofSize: 18)
        field.controlSize = .large
        field.sendsSearchStringImmediately = true
        field.delegate = self

        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("note")))
        table.headerView = nil
        table.refusesFirstResponder = true      // the field keeps the keyboard and drives the list
        table.rowHeight = 50
        table.style = .inset
        table.backgroundColor = .clear
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.setAccessibilityLabel(L10n.text("search.title"))
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = table

        let hint = NSTextField(labelWithString: L10n.text("search.hint"))
        for label in [status, hint] {
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
        }
        empty.textColor = .secondaryLabelColor
        for view in [field, scroll, status, hint, empty] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            field.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            field.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            field.heightAnchor.constraint(equalToConstant: 34),
            scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            scroll.bottomAnchor.constraint(equalTo: status.topAnchor, constant: -8),
            status.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            status.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            hint.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            hint.bottomAnchor.constraint(equalTo: status.bottomAnchor),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
        return p
    }
}

private final class SearchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The list never has the keyboard, so the system would draw its selection as
/// inactive. A light tint keeps the marked words readable on it, too.
private final class SearchRow: NSTableRowView {
    override var isEmphasized: Bool { get { false } set {} }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(0.2).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: 0), xRadius: 8, yRadius: 8).fill()
    }
}

private final class SearchCell: NSTableCellView {
    let swatch = NSBox()
    let title = NSTextField(labelWithString: "")
    let snippet = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        swatch.boxType = .custom
        swatch.borderWidth = 0
        swatch.cornerRadius = 2
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .tertiaryLabelColor
        detail.setContentCompressionResistancePriority(.required, for: .horizontal)
        detail.setContentHuggingPriority(.required, for: .horizontal)
        for label in [title, snippet] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        for view in [swatch, title, snippet, detail] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            swatch.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            swatch.centerYAnchor.constraint(equalTo: centerYAnchor),
            swatch.widthAnchor.constraint(equalToConstant: 4),
            swatch.heightAnchor.constraint(equalToConstant: 32),
            title.leadingAnchor.constraint(equalTo: swatch.trailingAnchor, constant: 10),
            title.trailingAnchor.constraint(lessThanOrEqualTo: detail.leadingAnchor, constant: -10),
            title.bottomAnchor.constraint(equalTo: centerYAnchor),
            snippet.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            snippet.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            snippet.topAnchor.constraint(equalTo: centerYAnchor, constant: 3),
            detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            detail.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }
}
