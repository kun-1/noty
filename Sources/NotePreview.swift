import SwiftUI

// MARK: - Reading a note into blocks

/// One drawable piece of a note. The preview has no editor behind it, so it needs
/// the structure spelled out rather than styled onto the source text.
enum PreviewBlock: Equatable {
    case heading(level: Int, text: String)
    /// `line` is the task's line in the body, which is what ticking it needs.
    case task(line: Int, indent: Int, done: Bool, text: String)
    case item(indent: Int, marker: String, text: String)
    case quote(String)
    case code(String, language: String)
    case table(header: [String], rows: [[String]], alignments: [NSTextAlignment])
    case image(String)
    case rule
    case text(String)

    /// Enough to fill the card many times over; a very long note is for opening.
    static let limit = 150

    static func parse(_ body: String, limit: Int = PreviewBlock.limit) -> (blocks: [PreviewBlock], truncated: Bool) {
        let lines = body.components(separatedBy: "\n")
        let numbers = OrderedLists.corrections(in: body)
        var blocks: [PreviewBlock] = []
        var i = 0
        while i < lines.count {
            if blocks.count >= limit {
                return (blocks, lines[i...].contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
            }
            let raw = lines[i]
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { i += 1; continue }

            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                let fence = String(line.prefix(3))
                let language = line.drop { $0 == fence.first }.trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[i]); i += 1
                }
                blocks.append(.code(code.joined(separator: "\n"), language: language))
                i += 1
                continue
            }

            if line.contains("|"), i + 1 < lines.count, MarkdownTable.cells(in: lines[i + 1]) != nil {
                var end = i
                while end < lines.count, MarkdownTable.cells(in: lines[end]) != nil { end += 1 }
                let source = lines[i..<end].joined(separator: "\n") as NSString
                if let table = MarkdownTable.parse(source).first, table.range.location == 0 {
                    blocks.append(.table(header: table.header.cells, rows: table.rows.map(\.cells),
                                         alignments: table.alignments))
                    i = end
                    continue
                }
            }

            blocks.append(contentsOf: single(line, raw: raw, index: i, number: numbers[i]))
            i += 1
        }
        return (blocks, false)
    }

    private static func single(_ line: String, raw: String, index: Int, number: Int?) -> [PreviewBlock] {
        let columns = raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let indent = min(4, columns / 2)
        if let task = Tasks.parse(line) {
            return [.task(line: index, indent: indent, done: task.done, text: task.text)]
        }
        if let m = match("^(#{1,6})\\s+(.*)$", line) { return [.heading(level: m[1].count, text: m[2])] }
        if line.range(of: "^([-*_])(\\s*\\1){2,}$", options: .regularExpression) != nil { return [.rule] }
        if let m = match("^[-*+]\\s+(.*)$", line) { return [.item(indent: indent, marker: "•", text: m[1])] }
        if let m = match("^(\\d{1,4})([.)])\\s+(.*)$", line) {
            return [.item(indent: indent, marker: (number.map(String.init) ?? m[1]) + m[2], text: m[3])]
        }
        if let m = match("^>+\\s?(.*)$", line) { return m[1].isEmpty ? [] : [.quote(m[1])] }

        let images = imagePattern.matches(in: line, range: NSRange(location: 0, length: (line as NSString).length))
        guard !images.isEmpty else { return [.text(line)] }
        let rest = imagePattern.stringByReplacingMatches(
            in: line, range: NSRange(location: 0, length: (line as NSString).length), withTemplate: "")
            .trimmingCharacters(in: .whitespaces)
        return (rest.isEmpty ? [] : [.text(rest)])
            + images.map { .image((line as NSString).substring(with: $0.range(at: 1))) }
    }

    private static let imagePattern = try! NSRegularExpression(pattern: "!\\[[^\\]]*\\]\\(([^)\\s]+)[^)]*\\)")

    private static func match(_ pattern: String, _ line: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = line as NSString
        guard let m = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }

    /// Bold, italics, code, links and strikethrough, plus the inline forms Noty
    /// adds: ==highlight== and $formula$.
    static func inline(_ source: String) -> AttributedString {
        var text = source
        for (pattern, isMath) in [("(?<![\\\\$])\\$([^$\\n]+)\\$(?!\\$)", true), ("==([^=\\n]+)==", false)] {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = text as NSString
            let out = NSMutableString(string: text)
            for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
                let inner = ns.substring(with: m.range(at: 1))
                if isMath {
                    guard let shown = NotyLatexRenderer.displayText(inner) else { continue }
                    out.replaceCharacters(in: m.range, with: shown)
                } else {
                    out.replaceCharacters(in: m.range, with: inner)
                }
            }
            text = out as String
        }
        return (try? AttributedString(markdown: text, options: .init(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible))) ?? AttributedString(text)
    }
}

// MARK: - Card

/// Flyout shown while the pointer rests on a tab: the note itself, laid out to be
/// read, with tasks that can be ticked without opening it.
struct NotePreviewCard: View {
    let note: Note
    let edge: DeckEdge
    var onHoverChanged: ((Bool) -> Void)? = nil
    let action: () -> Void

    private var ink: Color { note.palette.ink }

    var body: some View {
        let content = PreviewBlock.parse(note.body)
        VStack(alignment: .leading, spacing: 0) {
            header(content.blocks)
            if content.blocks.isEmpty {
                Text(L10n.text("note.empty"))
                    .font(.system(size: 12).italic())
                    .foregroundStyle(ink.opacity(0.45))
                    .padding(14)
            } else {
                ScrollView(.vertical) { NoteReading(note: note, content: content) }
                .scrollBounceBehavior(.basedOnSize)
                // As tall as the note needs, up to the limit, then it scrolls.
                .frame(maxHeight: DeckGeom.previewHeight - DeckGeom.previewHeader)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: DeckGeom.previewWidth, alignment: .leading)
        .background(note.palette.paper)
        .clipShape(shape)
        .overlay(shape.strokeBorder(ink.opacity(0.12), lineWidth: 1))
        .background(shape.fill(note.palette.paper)
            .shadow(color: .black.opacity(0.26), radius: 12, x: edge.inward(3).width, y: 4))
        .contentShape(shape)
        // Not a Button: the tasks inside are buttons, and would lose to it.
        .onTapGesture(perform: action)
        .onHover { onHoverChanged?($0) }
        .environment(\.colorScheme, .light)
        .accessibilityAction(named: Text(note.displayTitle)) { action() }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 12, style: .continuous) }

    private func header(_ blocks: [PreviewBlock]) -> some View {
        let done = blocks.compactMap { block -> Bool? in
            if case .task(_, _, let done, _) = block { return done }
            return nil
        }
        return HStack(spacing: 6) {
            Text(note.displayTitle)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(ink)
                .lineLimit(1)
            Spacer(minLength: 0)
            if !done.isEmpty {
                Text("\(done.filter { $0 }.count)/\(done.count)")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(ink.opacity(0.7))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(ink.opacity(0.10)))
            }
            if note.pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(ink.opacity(0.6))
            }
        }
        .padding(.horizontal, 14)
        .frame(height: DeckGeom.previewHeader)
        .background(edge.isTop ? note.palette.chip : note.palette.tab)
    }
}

/// A note laid out for reading: the preview card, and notes in the trash.
struct NoteReading: View {
    let note: Note
    let content: (blocks: [PreviewBlock], truncated: Bool)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(content.blocks.enumerated()), id: \.offset) { index, block in
                PreviewBlockView(block: block, note: note, isFirst: index == 0)
            }
            if content.truncated {
                Text("…").font(.system(size: 13)).foregroundStyle(note.palette.ink.opacity(0.5))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PreviewBlockView: View {
    let block: PreviewBlock
    let note: Note
    let isFirst: Bool

    private static let size: CGFloat = 12.5
    private var ink: Color { note.palette.ink }

    var body: some View {
        switch block {
        case .heading(let level, let text):
            styled(text, size: level == 1 ? 16 : (level == 2 ? 14.5 : 13), weight: .bold)
                .padding(.top, isFirst ? 0 : 5)
        case .task(let line, let indent, let done, let text):
            PreviewTask(note: note, line: line, done: done, text: PreviewBlock.inline(text))
                .padding(.leading, CGFloat(indent) * 14)
        case .item(let indent, let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker).font(.system(size: Self.size)).foregroundStyle(ink.opacity(0.55))
                    .frame(minWidth: 10, alignment: .trailing)
                styled(text)
            }
            .padding(.leading, CGFloat(indent) * 14)
        case .quote(let text):
            styled(text, opacity: 0.68)
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Capsule().fill(ink.opacity(0.25)).frame(width: 3)
                }
        case .code(let source, let language):
            Text(highlighted(source, language))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(ink.opacity(0.88))
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(ink.opacity(0.06)))
        case .table(let header, let rows, let alignments):
            table(header, rows, alignments)
        case .image(let reference):
            if let image = NotyImages.image(for: reference) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: min(image.size.width, DeckGeom.previewWidth - 28), maxHeight: 180,
                           alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: "photo").foregroundStyle(ink.opacity(0.4))
            }
        case .rule:
            Rectangle().fill(ink.opacity(0.15)).frame(height: 1).padding(.vertical, 3)
        case .text(let text):
            styled(text)
        }
    }

    private func highlighted(_ source: String, _ language: String) -> AttributedString {
        guard let colored = NotySyntaxHighlighter(ink: NSColor(ink)).highlight(code: source, language: language)
        else { return AttributedString(source) }
        var out = AttributedString()
        colored.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: colored.length)) { value, range, _ in
            var piece = AttributedString(colored.attributedSubstring(from: range).string)
            if let color = value as? NSColor { piece.foregroundColor = Color(nsColor: color) }
            out += piece
        }
        return out
    }

    private func styled(_ text: String, size: CGFloat = size, weight: Font.Weight = .regular,
                        opacity: Double = 0.88) -> some View {
        Text(PreviewBlock.inline(text))
            .font(.system(size: size, weight: weight))
            .foregroundStyle(ink.opacity(opacity))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func table(_ header: [String], _ rows: [[String]], _ alignments: [NSTextAlignment]) -> some View {
        VStack(spacing: 0) {
            row(header, alignments, isHeader: true)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, cells in
                Rectangle().fill(ink.opacity(0.10)).frame(height: 1)
                row(cells, alignments, isHeader: false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(ink.opacity(0.15), lineWidth: 1))
    }

    private func row(_ cells: [String], _ alignments: [NSTextAlignment], isHeader: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.offset) { i, cell in
                let side = alignments.indices.contains(i) ? alignments[i] : .left
                Text(PreviewBlock.inline(cell))
                    .font(.system(size: 11.5, weight: isHeader ? .semibold : .regular))
                    .foregroundStyle(ink.opacity(0.88))
                    .multilineTextAlignment(side == .center ? .center : (side == .right ? .trailing : .leading))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity,
                           alignment: side == .center ? .center : (side == .right ? .trailing : .leading))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
            }
        }
        .background(ink.opacity(isHeader ? 0.07 : 0))
    }
}

/// The whole row ticks, not just the box: this is the thing the card is for.
private struct PreviewTask: View {
    let note: Note
    let line: Int
    let done: Bool
    let text: AttributedString
    @State private var hovering = false

    var body: some View {
        let ink = note.palette.ink
        Button {
            NoteStore.shared.toggleTask(id: note.id, line: line)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: done ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13))
                    .foregroundStyle(ink.opacity(done ? 0.45 : 0.75))
                // Done tasks dim in the note's own ink, exactly as the editor
                // draws them.
                Text(text)
                    .font(.system(size: 12.5))
                    .strikethrough(done, color: ink.opacity(0.45))
                    .foregroundStyle(ink.opacity(done ? 0.45 : 0.9))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5).fill(ink.opacity(hovering ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -5)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(done ? .isSelected : [])
    }
}
