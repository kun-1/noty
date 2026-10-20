import AppKit

extension NSAttributedString.Key {
    static let notyTableRow = NSAttributedString.Key("notyTableRow")
    static let notyTableRange = NSAttributedString.Key("notyTableRange")
}

/// Table ranges refer to the original UTF-16 source. Drawing never replaces
/// source text, so copy, save, undo, and Markdown export keep their usual data.
struct MarkdownTable {
    struct Row {
        let range: NSRange
        let cells: [String]
    }
    let range: NSRange
    let header: Row
    let separator: NSRange
    let rows: [Row]
    let alignments: [NSTextAlignment]

    static func parse(_ source: NSString) -> [MarkdownTable] {
        var lines: [(NSRange, String)] = []
        var location = 0
        while location < source.length {
            let range = source.lineRange(for: NSRange(location: location, length: 0))
            lines.append((range, source.substring(with: range).trimmingCharacters(in: .newlines)))
            location = NSMaxRange(range)
        }
        var result: [MarkdownTable] = []
        var index = 0
        var fence: Character?
        while index < lines.count {
            let line = lines[index].1.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                let marker = line.first!
                if fence == nil { fence = marker }
                else if fence == marker { fence = nil }
                index += 1
                continue
            }
            guard fence == nil, index + 1 < lines.count,
                  let header = cells(in: lines[index].1),
                  let separators = cells(in: lines[index + 1].1),
                  !header.isEmpty, header.count == separators.count,
                  separators.allSatisfy({ $0.range(of: "^:?-+:?$", options: .regularExpression) != nil }) else {
                index += 1
                continue
            }
            let start = index
            index += 2
            var rows: [Row] = []
            while index < lines.count, let values = cells(in: lines[index].1) {
                let padded = Array((values + Array(repeating: "", count: header.count)).prefix(header.count))
                rows.append(Row(range: lines[index].0, cells: padded))
                index += 1
            }
            let end = NSMaxRange(lines[index - 1].0)
            result.append(MarkdownTable(
                range: NSRange(location: lines[start].0.location, length: end - lines[start].0.location),
                header: Row(range: lines[start].0, cells: header),
                separator: lines[start + 1].0,
                rows: rows,
                alignments: separators.map {
                    $0.hasSuffix(":") ? ($0.hasPrefix(":") ? .center : .right) : .left
                }))
        }
        return result
    }

    /// Pipes inside backtick code spans and escaped pipes belong to the cell.
    static func cells(in line: String) -> [String]? {
        let characters = Array(line.trimmingCharacters(in: .whitespaces))
        var pieces = [""]
        var index = 0
        var codeDelimiter = 0
        var hasPipe = false
        while index < characters.count {
            let character = characters[index]
            if character == "\\", index + 1 < characters.count {
                pieces[pieces.count - 1].append(character)
                pieces[pieces.count - 1].append(characters[index + 1])
                index += 2
                continue
            }
            if character == "`" {
                var end = index
                while end < characters.count, characters[end] == "`" { end += 1 }
                let count = end - index
                if codeDelimiter == 0 { codeDelimiter = count }
                else if codeDelimiter == count { codeDelimiter = 0 }
                pieces[pieces.count - 1] += String(repeating: "`", count: count)
                index = end
                continue
            }
            if character == "|", codeDelimiter == 0 {
                hasPipe = true
                pieces.append("")
            } else { pieces[pieces.count - 1].append(character) }
            index += 1
        }
        guard hasPipe else { return nil }
        if pieces.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { pieces.removeFirst() }
        if pieces.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { pieces.removeLast() }
        return pieces.map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

/// An immutable row decoration drawn by the editor's existing layout manager.
/// Paragraph height reserves space for wrapped cells while hidden source glyphs
/// retain their character indexes and therefore remain editable.
final class MarkdownTableRow: NSObject {
    let cells: [NSAttributedString]
    let widths: [CGFloat]
    let height: CGFloat
    let header: Bool
    let alternate: Bool
    let ink: NSColor
    private static let padding: CGFloat = 8

    init(cells: [NSAttributedString], widths: [CGFloat], header: Bool,
         alternate: Bool, ink: NSColor) {
        self.cells = cells
        self.widths = widths
        self.header = header
        self.alternate = alternate
        self.ink = ink
        height = ceil(cells.enumerated().map { index, cell in
            cell.boundingRect(with: NSSize(width: max(1, widths[index] - Self.padding * 2),
                                          height: .greatestFiniteMagnitude),
                              options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        }.max() ?? 18) + Self.padding * 2
        super.init()
    }

    func draw(in frame: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if header || alternate {
            ink.withAlphaComponent(header ? 0.09 : 0.025).setFill()
            frame.fill()
        }
        ink.withAlphaComponent(0.20).setStroke()
        let grid = NSBezierPath()
        grid.lineWidth = 0.5
        grid.appendRect(frame.insetBy(dx: 0.25, dy: 0.25))
        var x = frame.minX
        for (index, cell) in cells.enumerated() {
            if index > 0 {
                grid.move(to: NSPoint(x: x, y: frame.minY))
                grid.line(to: NSPoint(x: x, y: frame.maxY))
            }
            cell.draw(with: NSRect(x: x + Self.padding, y: frame.minY + Self.padding,
                                  width: max(1, widths[index] - Self.padding * 2),
                                  height: frame.height - Self.padding * 2),
                      options: [.usesLineFragmentOrigin, .usesFontLeading])
            x += widths[index]
        }
        grid.stroke()
    }
}

enum MarkdownTableStyling {
    /// Restyle the whole table if any of its cells changed. Previously styled
    /// rows are also included when deleting a delimiter invalidates the table.
    static func expandedRanges(_ ranges: [NSRange], tables: [MarkdownTable],
                               storage: NSTextStorage) -> [NSRange] {
        var result = ranges
        for range in ranges where range.location != NSNotFound {
            for table in tables where NSIntersectionRange(range, table.range).length > 0 {
                result.append(table.range)
            }
            let safe = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
            guard safe.length > 0 else { continue }
            storage.enumerateAttribute(.notyTableRange, in: safe) { value, _, _ in
                if let previous = value as? NSValue { result.append(previous.rangeValue) }
            }
        }
        return result
    }

    static func apply(_ table: MarkdownTable, to tv: NSTextView,
                      ink: NSColor, size: CGFloat,
                      bodyFont: @escaping EditorStyleEngine.FontProvider) {
        guard let storage = tv.textStorage else { return }
        if let editor = tv as? TaskTextView, let editing = editor.editingTable,
           NSIntersectionRange(editing, table.range).length > 0 {
            editor.editingTable = table.range
            storage.removeAttribute(.notyHidden, range: table.range)
            return
        }
        let available = tv.textContainer?.size.width ?? tv.bounds.width
        let padding = (tv.textContainer?.lineFragmentPadding ?? 5) * 2
        let width = max(40, (available > 1 ? available : 400) - padding - 1)
        let allRows = [table.header] + table.rows
        let contents = allRows.enumerated().map { rowIndex, row in
            row.cells.enumerated().map { column, value -> NSAttributedString in
                let cell = EditorStyleEngine.renderedInline(value.replacingOccurrences(of: "\\|", with: "|"),
                                                           ink: ink, size: size, bodyFont: bodyFont)
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = table.alignments[column]
                paragraph.lineBreakMode = .byWordWrapping
                cell.addAttribute(.paragraphStyle, value: paragraph,
                                  range: NSRange(location: 0, length: cell.length))
                if rowIndex == 0 {
                    cell.addAttribute(.font, value: NSFont.systemFont(ofSize: size, weight: .semibold),
                                      range: NSRange(location: 0, length: cell.length))
                }
                return cell
            }
        }
        let desired = (0..<table.header.cells.count).map { column in
            min(width * 0.65, max(48, (contents.map { $0[column].size().width }.max() ?? 0) + 16))
        }
        let total = desired.reduce(0, +)
        let minimum = min(48, width / CGFloat(desired.count))
        let flexible = desired.map { max(0, $0 - minimum) }
        let extra = max(0, width - minimum * CGFloat(desired.count))
        let flexibleTotal = flexible.reduce(0, +)
        let widths = desired.enumerated().map { index, value in
            total <= width ? value + (width - total) / CGFloat(desired.count)
                : minimum + (flexibleTotal > 0 ? extra * flexible[index] / flexibleTotal : 0)
        }
        storage.addAttribute(.notyTableRange, value: NSValue(range: table.range), range: table.range)
        storage.addAttribute(.notyHidden, value: true, range: table.range)
        // Inline decoration belongs to the drawing copies of the cells. Leaving
        // it on collapsed source glyphs paints stray highlights at row starts.
        storage.removeAttribute(.backgroundColor, range: table.range)
        storage.removeAttribute(.underlineStyle, range: table.range)
        storage.removeAttribute(.link, range: table.range)
        storage.removeAttribute(.strikethroughStyle, range: table.range)
        // The delimiter is syntax only: collapse its paragraph to a hairline.
        let collapsed = NSMutableParagraphStyle()
        collapsed.minimumLineHeight = 0.1
        collapsed.maximumLineHeight = 0.1
        storage.addAttribute(.font, value: NSFont.systemFont(ofSize: 0.1), range: table.separator)
        storage.addAttribute(.paragraphStyle, value: collapsed, range: table.separator)
        for (index, row) in allRows.enumerated() {
            let rendered = MarkdownTableRow(cells: contents[index], widths: widths,
                                            header: index == 0, alternate: index % 2 == 0, ink: ink)
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = rendered.height
            paragraph.maximumLineHeight = rendered.height
            paragraph.paragraphSpacing = 0
            paragraph.paragraphSpacingBefore = 0
            storage.addAttribute(.paragraphStyle, value: paragraph, range: row.range)
            storage.addAttribute(.notyTableRow, value: rendered, range: row.range)
            // Keep one transparent anchor glyph per paragraph. With an entirely
            // null row TextKit associates its first character with the previous
            // line fragment, so multiple rows would be drawn on top of it.
            let anchor = storage.mutableString.rangeOfComposedCharacterSequence(at: row.range.location)
            storage.removeAttribute(.notyHidden, range: anchor)
            storage.addAttribute(.foregroundColor, value: NSColor.clear, range: anchor)
        }
    }
}
