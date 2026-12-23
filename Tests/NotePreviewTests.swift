import Foundation

enum NotePreviewTests {
    static func run(check: (Bool, String) -> Void) {
        let body = "# T\n\n| a | b |\n|---|:-:|\n| 1 | **2** |\n\u{2610} open\n  - [x] nested\n- item\n2. two\n> q\n```\n| not | table |\n```\n---\n![x](noty-image:abc) tail"
        let blocks = PreviewBlock.parse(body).blocks
        check(blocks == [
            .heading(level: 1, text: "T"),
            .table(header: ["a", "b"], rows: [["1", "**2**"]], alignments: [.left, .center]),
            .task(line: 5, indent: 0, done: false, text: "open"),
            .task(line: 6, indent: 1, done: true, text: "nested"),
            .item(indent: 0, marker: "•", text: "item"),
            .item(indent: 0, marker: "2.", text: "two"),
            .quote("q"), .code("| not | table |", language: ""), .rule,
            .text("tail"), .image("noty-image:abc"),
        ], "preview must recognise every block: \(blocks)")

        let once = Tasks.toggling(line: 5, in: body)
        check(once == body.replacingOccurrences(of: "\u{2610} open", with: "\u{2611} open"),
              "ticking changes only its own marker")
        check(once.flatMap { Tasks.toggling(line: 5, in: $0) } == body, "ticking twice restores the body")
        check(Tasks.toggling(line: 6, in: body)?.contains("  - [ ] nested") == true,
              "a Markdown task keeps its syntax and indent")
        check(Tasks.toggling(line: 0, in: body) == nil && Tasks.toggling(line: 99, in: body) == nil,
              "a line that is not a task is left alone")
        check(String(PreviewBlock.inline("**a** ==b== $x^2$ $5").characters) == "a b x² $5",
              "inline marks render: \(String(PreviewBlock.inline("**a** ==b== $x^2$ $5").characters))")
        check(PreviewBlock.parse(String(repeating: "x\n", count: 400)).truncated, "a long note is cut short")
        check(PreviewBlock.parse("a | b").blocks == [.text("a | b")], "a lone pipe is not a table")
    }
}
