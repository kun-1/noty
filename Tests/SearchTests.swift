import AppKit

enum SearchTests {
    static func run(check: (Bool, String) -> Void) {
        func at(_ t: Double) -> Date { Date(timeIntervalSince1970: t) }
        let notes = [Note(id: "body", title: "周会", body: "讨论产品计划", modified: at(30)),
                     Note(id: "title", title: "产品计划", body: "**初稿** Café", modified: at(10), archived: true),
                     Note(id: "image", title: "图", body: "![图片](noty-image:abc123)后面的字", modified: at(20))]
        var r = SearchResults()
        func find(_ q: String) -> [String] { r.update(query: q, in: notes); return r.notes.map(\.id) }
        check(find("") == ["body", "image", "title"], "with nothing typed, the latest first, archive included")
        check(find("产品计划") == ["title", "body"], "a title match comes before a newer body match")
        check(r.wordInBody == nil, "a title match opens at the end of the note")
        check(find(" 计划  周会 ") == ["body"] && r.wordInBody == "计划", "every word counts, wherever it is")
        check(find("ｃａｆｅ") == ["title"], "case, accents and full width do not matter")
        check(find("abc123").isEmpty && r.selected == nil, "image references are not text")
        r.move(1); check(r.selected == nil && r.index == 0 || r.selected == nil, "moving through nothing is safe")

        _ = find("")
        r.move(5); check(r.selected?.id == "title", "the selection stops at the end")
        var edited = notes; edited[1].modified = at(99)
        r.update(query: "", in: edited)
        check(r.selected?.id == "title" && r.index == 0, "it follows its note when the order changes")
        r.move(-3); check(r.index == 0, "and stops at the start")
        r.update(query: "周", in: edited); check(r.index == 0, "a new query starts from the top")

        let long = Note(body: String(repeating: "很长的内容 ", count: 80) + "关键字🙂 之后")
        r.update(query: "关键字", in: [long])
        let line = r.snippet(for: long)
        check(line.hasPrefix("…") && line.contains("关键字🙂 之后") && line.count < 140, "the snippet shows the match: \(line)")
        check(r.snippet(for: Note()).isEmpty, "an empty note has an empty snippet")
        let marked = r.marked("x 关键字 y 关键字", font: .systemFont(ofSize: 12), color: .black)
        var hits = 0
        marked.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: marked.length)) { v, _, _ in if v != nil { hits += 1 } }
        check(hits == 2, "every match is picked out")
    }
}
