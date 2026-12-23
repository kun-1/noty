import Foundation

enum ClipperTests {
    static func run(check: (Bool, String) -> Void) {
        typealias Clip = Clipper.Clip
        let page = Clip(text: "one\r\n\n  two", title: "A [b]", url: "https://x.com/a_(b)")
        let first = "[A (b)](https://x.com/a_%28b%29)\n> one\n> two\n"
        check(Clipper.adding(page, to: "") == .body(first), "page and quote")
        check(Clipper.adding(page, to: "todo\n\n") == .body("todo\n\n" + first), "goes after what is there")
        check(Clipper.adding(page, to: first) == .alreadyThere, "the same clip twice is one clip")
        var more = page; more.text = "three"
        check(Clipper.adding(more, to: first) == .body(first.dropLast() + "\n\n> three\n"), "the page is named once")
        check(Clipper.adding(more, to: first + "[B](https://y.com)\n")
              == .body(first + "[B](https://y.com)\n\n[A (b)](https://x.com/a_%28b%29)\n> three\n"), "named again after another page")
        check(Clipper.adding(Clip(text: "only"), to: "") == .body("> only\n"), "text without a page")
        check(Clipper.adding(Clip(text: " \n"), to: "a") == .nothing, "nothing to clip")
        check(Clipper.adding(Clip(url: "https://x.com"), to: "") == .body("[x.com](https://x.com)\n"), "an untitled page uses its host")
        check(Clipper.withoutBrowserName("News - Today - Google Chrome - Max") == "News - Today", "browser name removed")
        check(Clipper.withoutBrowserName("Safari - a guide") == "Safari - a guide", "page titles kept")
    }
}
