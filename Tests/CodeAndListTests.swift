import AppKit

enum CodeAndListTests {
    static func run(check: (Bool, String) -> Void) {
        func tokens(_ code: String, _ language: String) -> [String] {
            guard let grammar = CodeHighlighter.grammar(for: language) else { return ["none"] }
            let ns = code as NSString
            return CodeHighlighter.tokens(in: ns, range: NSRange(location: 0, length: ns.length), grammar: grammar)
                .map { "\($0.kind):\(ns.substring(with: $0.range))" }
        }
        check(tokens("let 名 = \"a // b\" // 注", "swift") == ["keyword:let", "string:\"a // b\"", "comment:// 注"], "swift: \(tokens("let 名 = \"a // b\" // 注", "swift"))")
        check(tokens("echo $#  # hi", "bash") == ["keyword:echo", "comment:# hi"], "shell: \(tokens("echo $#  # hi", "bash"))")
        check(tokens("SELECT 1", "sql") == ["keyword:SELECT", "number:1"], "SQL in capitals")
        check(tokens("s = '''a\nb''' + 'open\nx = 2", "python").contains("string:'''a\nb'''"), "strings over several lines")
        check(tokens("\"unclosed \\", "js") == ["string:\"unclosed \\"], "an unfinished string at the end is safe")
        check(tokens("x", "markdown") == ["none"] && tokens("", "swift").isEmpty, "prose and nothing get no colours")
        let shown = NotySyntaxHighlighter(ink: .black).highlight(code: "let a", language: "Swift title=\"x\"")
        check(shown?.string == "let a", "the first word names the language")

        func same(_ body: String, _ want: String, _ why: String) {
            let got = OrderedLists.renumbered(body)
            check(got == want, "\(why): \(got.debugDescription)")
        }
        same("1. a\n2. new\n2. b\n3. c", "1. a\n2. new\n3. b\n4. c", "an inserted item moves the rest down")
        same("1. a\n3. c", "1. a\n2. c", "a deleted one moves them up")
        same("5. a\n1. b", "5. a\n6. b", "a list may start anywhere")
        same("1. a\n\t1. x\n\t1. y\n1. b", "1. a\n\t1. x\n\t2. y\n2. b", "nested lists count on their own")
        same("1. a\n\n文字\n\n1. b", "1. a\n\n文字\n\n1. b", "text starts a new list")
        same("1. a\n\t☐ t\n1. b", "1. a\n\t☐ t\n2. b", "a task inside does not")
        same("9. a\n9. b\n9. c", "9. a\n10. b\n11. c", "numbers may grow longer")
        same("```\n1. a\n1. b\n```\n1. c\n1. d", "```\n1. a\n1. b\n```\n1. c\n2. d", "code is left alone")
        same("版本 1. 说明\n没有列表", "版本 1. 说明\n没有列表", "nor anything that is not a list")
        check(Transfer.markdownBody(Note(title: "t", body: "1. a\n1. b")).hasSuffix("1. a\n2. b"), "Markdown export carries the numbers")
        check(PreviewBlock.parse("1. a\n1. b").blocks == [.item(indent: 0, marker: "1.", text: "a"), .item(indent: 0, marker: "2.", text: "b")],
              "and so does the preview")
        check(PreviewBlock.parse("```swift\nx\n```").blocks == [.code("x", language: "swift")], "the preview knows the language")
    }
}
