import AppKit

/// Geometry comes from the very same layout that rasterizes the grid. Keeping
/// weak image keys ties its lifetime to the existing bounded image cache.
final class TableGridGeometry {
    static let images = NSMapTable<NSImage, TableGridGeometry>(keyOptions: .weakMemory, valueOptions: .strongMemory)
    let columnLeft: [CGFloat]
    let rowTop: [CGFloat]
    let headerFill: NSColor
    init(columnLeft: [CGFloat], rowTop: [CGFloat], headerFill: NSColor) {
        self.columnLeft = columnLeft
        self.rowTop = rowTop
        self.headerFill = headerFill
    }
    var columns: Int { columnLeft.count - 1 }
    var rows: Int { rowTop.count - 1 }
    func rect(row: Int, column: Int) -> NSRect {
        NSRect(x: columnLeft[column], y: rowTop[row],
               width: columnLeft[column + 1] - columnLeft[column] - 1,
               height: rowTop[row + 1] - rowTop[row] - 1)
    }
    func cell(at point: NSPoint) -> (Int, Int)? {
        for row in 0..<rows {
            for column in 0..<columns where rect(row: row, column: column).contains(point) {
                return (row, column)
            }
        }
        return nil
    }
}

/// Only one cell owns an editor. The document's Markdown remains the source of
/// truth; every committed input goes through its normal NSTextView edit/undo
/// lifecycle. No second document binding or text-view delegate is installed.
final class TableCellEditing: NSObject, NSTextViewDelegate {
    weak var overlay: WideTableOverlay?
    let documentID: String?
    var sourceRange: NSRange
    var source: String
    var geometry: TableGridGeometry
    private(set) var activeCell: (row: Int, column: Int)?
    private(set) var editor: TableCellTextView?
    private var isWriting = false

    init(overlay: WideTableOverlay, range: NSRange, source: String,
         geometry: TableGridGeometry, documentID: String?) {
        self.overlay = overlay
        self.sourceRange = range
        self.source = source
        self.geometry = geometry
        self.documentID = documentID
    }

    private var owner: NativeTextView? { overlay?.ownerTextView }
    private var coordinator: NativeTextViewCoordinator? { owner?.delegate as? NativeTextViewCoordinator }
    var activeRect: NSRect? {
        guard let cell = activeCell, cell.row < geometry.rows, cell.column < geometry.columns else { return nil }
        return geometry.rect(row: cell.row, column: cell.column)
    }

    /// Source offsets are UTF-16, matching NSTextView. Escape parity matters:
    /// an escaped pipe belongs to the cell, while an unescaped pipe divides it.
    private func cellRanges() -> [[NSRange]] {
        let ns = source as NSString
        var lines: [[NSRange]] = []
        var offset = 0
        var lineIndex = 0
        while offset < ns.length {
            let line = ns.lineRange(for: NSRange(location: offset, length: 0))
            defer { offset = NSMaxRange(line); lineIndex += 1 }
            if lineIndex == 1 { continue } // alignment row is structural
            var start = line.location
            var end = NSMaxRange(line)
            while end > start, [UInt16(32), 9, 10, 13].contains(ns.character(at: end - 1)) { end -= 1 }
            while start < end, ns.character(at: start) == 32 || ns.character(at: start) == 9 { start += 1 }
            guard start < end else { continue }
            if ns.character(at: start) == 124 { start += 1 }
            var separators: [Int] = []
            var escaped = false
            for i in start..<end {
                let ch = ns.character(at: i)
                if escaped { escaped = false }
                else if ch == 92 { escaped = true }
                else if ch == 124 { separators.append(i) }
            }
            if separators.last == end - 1 { end -= 1; separators.removeLast() }
            var cells: [NSRange] = []
            for stop in separators + [end] {
                var a = start, b = stop
                while a < b, ns.character(at: a) == 32 || ns.character(at: a) == 9 { a += 1 }
                while b > a, ns.character(at: b - 1) == 32 || ns.character(at: b - 1) == 9 { b -= 1 }
                cells.append(NSRange(location: a, length: b - a))
                start = stop + 1
            }
            lines.append(cells)
        }
        return lines
    }

    func cell(atSourceLocation location: Int) -> (Int, Int) {
        let local = location - sourceRange.location
        let ranges = cellRanges()
        for (row, cells) in ranges.enumerated() {
            guard let last = cells.last else { continue }
            if local <= NSMaxRange(last) {
                return (min(row, geometry.rows - 1), min(geometry.columns - 1,
                    cells.firstIndex { local <= NSMaxRange($0) } ?? cells.count - 1))
            }
        }
        return (max(0, geometry.rows - 1), 0)
    }

    private func cellValue(row: Int, column: Int) -> String {
        guard let table = MarkdownStyler.tableMeta(for: source).parsed else { return "" }
        let cells = row == 0 ? table.header : table.rows[row - 1]
        return MarkdownStyler.expandCellLineBreaks(cells[column])
    }

    func refresh(range: NSRange, source: String, geometry: TableGridGeometry) {
        let sourceChanged = self.source != source
        sourceRange = range
        self.source = source
        self.geometry = geometry
        guard let cell = activeCell, let editor else { return }
        if cell.row >= geometry.rows || cell.column >= geometry.columns {
            finish(); return
        }
        // Never replace AppKit's marked text during Chinese composition.
        // Our own edits already exist in the cell. Parsing GFM trims padding;
        // replaying it on a resize/restyle would eat the space just typed at
        // the end of a word. Only external edits (including undo) replace it.
        if sourceChanged && !isWriting && !editor.hasMarkedText() {
            let value = cellValue(row: cell.row, column: cell.column)
            if editor.string != value {
                let selection = editor.selectedRange()
                editor.string = value
                let count = (value as NSString).length
                let loc = min(selection.location, count)
                editor.setSelectedRange(NSRange(location: loc, length: min(selection.length, count - loc)))
            }
        }
        positionEditor()
    }

    func begin(row: Int, column: Int) {
        guard let owner, owner.isEditable, coordinator?.documentId == documentID,
              row < geometry.rows, column < geometry.columns else { return }
        if let current = activeCell, current.row == row, current.column == column, let editor {
            owner.window?.makeFirstResponder(editor); return
        }
        if let editor, editor.hasMarkedText() { editor.unmarkText(); publish(editor) }
        finish()
        owner.breakUndoCoalescing()
        let view = TableCellTextView(usingTextLayoutManager: true)
        view.cellOwner = self
        view.delegate = self
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = false // the document owns undo, including cell edits
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 0, height: 0)
        view.textContainer?.lineFragmentPadding = 0
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.font = row == 0 ? NSFontManager.shared.convert(owner.baseFont, toHaveTrait: .boldFontMask) : owner.baseFont
        view.textColor = owner.configuration.theme.bodyText
        view.insertionPointColor = owner.configuration.theme.bodyText
        if let table = MarkdownStyler.tableMeta(for: source).parsed {
            switch table.alignments[column] {
            case .left: view.alignment = .left
            case .center: view.alignment = .center
            case .right: view.alignment = .right
            }
        }
        view.string = cellValue(row: row, column: column)
        view.setAccessibilityLabel("Table row \(row + 1), column \(column + 1)")
        activeCell = (row, column)
        editor = view
        overlay?.tableImageView.addSubview(view)
        positionEditor()
        owner.window?.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        overlay?.tableImageView.scrollToVisible(activeRect ?? .zero)
        revealEditor()
        overlay?.tableImageView.needsDisplay = true
    }

    private func revealEditor() {
        guard let owner, let overlay, let rect = activeRect else { return }
        // The inner scroll view only owns horizontal scrolling. Reveal the
        // cell vertically through the document's own scroll view as well.
        owner.scrollToVisible(owner.convert(rect, from: overlay.tableImageView).insetBy(dx: 0, dy: -8))
    }

    private func positionEditor() {
        guard let rect = activeRect, let editor else { return }
        editor.frame = rect.insetBy(dx: 12, dy: 6)
        editor.textContainer?.containerSize = NSSize(width: max(16, editor.bounds.width), height: .greatestFiniteMagnitude)
        overlay?.tableImageView.needsDisplay = true
    }

    func finish() {
        guard let editor else { return }
        if editor.hasMarkedText() { editor.unmarkText(); publish(editor) }
        editor.delegate = nil
        editor.removeFromSuperview()
        self.editor = nil
        activeCell = nil
        owner?.breakUndoCoalescing()
        overlay?.tableImageView.needsDisplay = true
    }

    func textDidChange(_ notification: Notification) {
        guard let editor = notification.object as? TableCellTextView else { return }
        publish(editor)
    }

    private func publish(_ editor: TableCellTextView) {
        guard !isWriting, !editor.hasMarkedText(), let cell = activeCell,
              let owner, let coordinator, coordinator.documentId == documentID,
              let storage = owner.textStorage,
              NSMaxRange(sourceRange) <= storage.length,
              (owner.string as NSString).substring(with: sourceRange) == source,
              let table = MarkdownStyler.tableMeta(for: source).parsed else { return }
        var rows = [table.header] + table.rows
        // A cell newline is a GFM <br>, and a literal pipe is escaped before
        // serialization so neither can silently create rows or columns.
        let value = editor.string.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: "<br>")
        rows[cell.row][cell.column] = value
        func escaped(_ value: String) -> String {
            var out = "", slashCount = 0
            for ch in value {
                if ch == "|", slashCount % 2 == 0 { out += "\\" }
                out.append(ch)
                slashCount = ch == "\\" ? slashCount + 1 : 0
            }
            return out
        }
        let ranges = cellRanges()
        if cell.row < ranges.count, cell.column < ranges[cell.row].count {
            // Preserve every other byte of the table, including custom
            // alignment spelling, padding and any extra source cells.
            let updated = NSMutableString(string: source)
            updated.replaceCharacters(in: ranges[cell.row][cell.column], with: escaped(value))
            replaceSource(with: updated as String)
            return
        }
        // GFM permits omitted trailing cells. Materialize a missing cell
        // only when the user actually starts writing into it.
        func line(_ cells: [String]) -> String { "| " + cells.map(escaped).joined(separator: " | ") + " |" }
        let alignment = table.alignments.map { a -> String in
            switch a { case .left: return "---"; case .center: return ":---:"; case .right: return "---:" }
        }
        let replacement = ([line(rows[0]), line(alignment)] + rows.dropFirst().map(line)).joined(separator: "\n")
            + (source.hasSuffix("\n") ? "\n" : "")
        replaceSource(with: replacement)
    }

    private func replaceSource(with replacement: String) {
        guard let owner, let coordinator, coordinator.documentId == documentID,
              NSMaxRange(sourceRange) <= (owner.string as NSString).length,
              (owner.string as NSString).substring(with: sourceRange) == source else { return }
        guard replacement != source else { return }
        isWriting = true
        coordinator.isProgrammaticEdit = true
        owner.isEditingTableCell = true
        defer { owner.isEditingTableCell = false; coordinator.isProgrammaticEdit = false; isWriting = false }
        let range = sourceRange
        // insertText owns native undo registration and should/didChangeText.
        // Keeping the document selection at the table also scopes restyling.
        owner.setSelectedRange(NSRange(location: range.location, length: 0))
        owner.insertText(replacement, replacementRange: range)
        source = replacement
        sourceRange.length = (replacement as NSString).length
        owner.updateWideTableOverlays(immediately: true)
        revealEditor()
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText(), let cell = activeCell else { return false }
        switch selector {
        case #selector(NSResponder.insertTab(_:)): moveCell(by: 1); return true
        case #selector(NSResponder.insertBacktab(_:)): moveCell(by: -1); return true
        case #selector(NSResponder.insertNewline(_:)):
            if NSApp.currentEvent?.modifierFlags.contains(.command) == true { exit(after: true); return true }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { return false }
            if cell.row + 1 < geometry.rows { begin(row: cell.row + 1, column: cell.column) }
            else { exit(after: true) }
            return true
        case #selector(NSResponder.moveUp(_:)) where textView.selectedRange().location == 0:
            if cell.row > 0 { begin(row: cell.row - 1, column: cell.column) } else { exit(after: false) }
            return true
        case #selector(NSResponder.moveDown(_:)) where NSMaxRange(textView.selectedRange()) == (textView.string as NSString).length:
            if cell.row + 1 < geometry.rows { begin(row: cell.row + 1, column: cell.column) } else { exit(after: true) }
            return true
        default: return false
        }
    }

    private func moveCell(by delta: Int) {
        guard let cell = activeCell else { return }
        let index = cell.row * geometry.columns + cell.column + delta
        if index < 0 { exit(after: false) }
        else if index >= geometry.rows * geometry.columns {
            let nextRow = geometry.rows
            replaceSource(with: source + "\n| " + Array(repeating: "", count: geometry.columns).joined(separator: " | ") + " |")
            if geometry.rows > nextRow { begin(row: nextRow, column: 0) }
        }
        else { begin(row: index / geometry.columns, column: index % geometry.columns) }
    }

    func exit(after: Bool) {
        guard let owner else { return }
        let ns = owner.string as NSString
        let location = after
            ? NSMaxRange(ns.lineRange(for: NSRange(location: max(sourceRange.location, NSMaxRange(sourceRange) - 1), length: 0)))
            : max(0, sourceRange.location - 1)
        finish()
        owner.window?.makeFirstResponder(owner)
        // At EOF create a real paragraph so subsequent typing cannot enter
        // the collapsed source again.
        if (after && location == ns.length) || (!after && sourceRange.location == 0) {
            let coordinator = self.coordinator
            coordinator?.isProgrammaticEdit = true
            owner.insertText("\n", replacementRange: NSRange(location: location, length: 0))
            coordinator?.isProgrammaticEdit = false
            if !after { owner.setSelectedRange(NSRange(location: 0, length: 0)) }
        } else { owner.setSelectedRange(NSRange(location: location, length: 0)) }
        owner.scrollRangeToVisible(owner.selectedRange())
    }

    func undo(redo: Bool) {
        guard let owner, coordinator?.documentId == documentID, editor?.hasMarkedText() != true else { return }
        owner.isEditingTableCell = true
        defer { owner.isEditingTableCell = false }
        if redo { owner.undoManager?.redo() } else { owner.undoManager?.undo() }
        owner.updateWideTableOverlays(immediately: true)
    }
}

final class TableCellTextView: NSTextView {
    weak var cellOwner: TableCellEditing?
    @objc func undo(_ sender: Any?) { cellOwner?.undo(redo: false) }
    @objc func redo(_ sender: Any?) { cellOwner?.undo(redo: true) }
    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), event.modifierFlags.contains(.command), event.keyCode == 36 {
            cellOwner?.exit(after: true); return
        }
        if !hasMarkedText(), event.modifierFlags.contains(.command),
           event.charactersIgnoringModifiers?.lowercased() == "z" {
            cellOwner?.undo(redo: event.modifierFlags.contains(.shift)); return
        }
        super.keyDown(with: event)
    }
    override func resignFirstResponder() -> Bool {
        if hasMarkedText() { unmarkText(); didChangeText() }
        let result = super.resignFirstResponder()
        if result {
            // Defer removal until AppKit completes the responder transition.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window?.firstResponder !== self,
                      self.cellOwner?.editor === self else { return }
                self.cellOwner?.finish()
            }
        }
        return result
    }
}
