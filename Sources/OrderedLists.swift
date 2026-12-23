import Foundation

/// The editor numbers a list by position and draws that number over whatever the
/// text says, so inserting an item never rewrites the lines below it. Text that
/// leaves the editor has to be given those numbers.
enum OrderedLists {
    private static let marker = try! NSRegularExpression(pattern: "^[ \\t]*\\d+[.)][ \\t]", options: .anchorsMatchLines)

    /// Line index → the number that line shows, where it is not the one written.
    static func corrections(in body: String) -> [Int: Int] {
        // Most notes have no numbered list, and this runs for every preview.
        guard marker.firstMatch(in: body, range: NSRange(location: 0, length: (body as NSString).length)) != nil
        else { return [:] }
        // A stored ☐ is a list item to the editor, and only reads as one in Markdown.
        // Converting never adds or removes a line, so line numbers carry over.
        let text = Tasks.toMarkdown(body) as NSString
        var out: [Int: Int] = [:]
        var line = 0, scanned = 0
        for (range, number) in MarkdownASTStyler.orderedNumberCorrections(in: text as String) {
            for i in scanned..<range.location where text.character(at: i) == 0x0A { line += 1 }
            scanned = range.location
            out[line] = number
        }
        return out
    }

    static func renumbered(_ body: String) -> String {
        let fixes = corrections(in: body)
        guard !fixes.isEmpty else { return body }
        var lines = body.components(separatedBy: "\n")
        for (line, number) in fixes {
            guard let digits = lines[line].range(of: "[0-9]+", options: .regularExpression) else { continue }
            lines[line].replaceSubrange(digits, with: "\(number)")
        }
        return lines.joined(separator: "\n")
    }
}
