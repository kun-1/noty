import AppKit

/// Colours code blocks in the editor and in the preview card. Every note is light
/// paper with dark ink, in Dark Mode too, so one set of colours does.
struct NotySyntaxHighlighter: SyntaxHighlighter {
    let ink: NSColor

    func codeFont(size: CGFloat) -> NSFont { .monospacedSystemFont(ofSize: size, weight: .regular) }
    func backgroundColor() -> NSColor { ink.withAlphaComponent(0.06) }
    var appearanceDidChangeNotification: Notification.Name? { nil }

    func highlight(code: String, language: String?) -> NSAttributedString? {
        // ```swift title="x" — only the first word names the language.
        let name = language?.split(whereSeparator: { $0 == " " || $0 == "{" || $0 == "," }).first?.lowercased() ?? ""
        guard let grammar = CodeHighlighter.grammar(for: name) else { return nil }
        let text = code as NSString
        let out = NSMutableAttributedString(string: code)
        for token in CodeHighlighter.tokens(in: text, range: NSRange(location: 0, length: text.length), grammar: grammar) {
            out.addAttribute(.foregroundColor, value: color(token.kind), range: token.range)
        }
        return out
    }

    private func color(_ kind: CodeHighlighter.Kind) -> NSColor {
        switch kind {
        case .keyword: NSColor(srgbRed: 0.61, green: 0.14, blue: 0.58, alpha: 1)
        case .type: NSColor(srgbRed: 0.04, green: 0.31, blue: 0.47, alpha: 1)
        case .string: NSColor(srgbRed: 0.77, green: 0.10, blue: 0.09, alpha: 1)
        case .number: NSColor(srgbRed: 0.11, green: 0.00, blue: 0.81, alpha: 1)
        case .comment: ink.withAlphaComponent(0.55)
        }
    }
}

/// Keyword, string, number and comment colouring for the languages people
/// most often paste into a note. A small scanner rather than a parser: it
/// knows where strings and comments start and end, which words are reserved,
/// and nothing about grammar — enough to make a snippet readable.
enum CodeHighlighter {
    enum Kind: Equatable { case keyword, type, string, number, comment }

    struct Token: Equatable {
        var range: NSRange
        var kind: Kind
    }

    struct Grammar {
        var keywords: Set<String> = []
        var lineComments: [String] = []
        var blockComments: [(open: String, close: String)] = []
        /// Longest first: `"""` must win over `"`.
        var quotes: [String] = ["\"", "'"]
        /// Quotes whose strings may run over several lines.
        var multiline: Set<String> = []
        /// SQL and Dockerfile do not care how a keyword is spelt.
        var caseInsensitive = false
        /// Capitalised words are types (Swift, Kotlin, Rust…).
        var capitalisedTypes = false
        /// `#` starts a comment only at the start of a word, as in a shell,
        /// where `$#` and `${#x}` are not comments.
        var hashNeedsSpace = false
        /// HTML/XML: tag names are keywords, and quotes only count inside a
        /// tag, so an apostrophe in running text is not a string.
        var markup = false
    }

    static func tokens(in text: NSString, range: NSRange, grammar: Grammar) -> [Token] {
        guard range.length > 0 else { return [] }
        var chars = [unichar](repeating: 0, count: range.length)
        text.getCharacters(&chars, range: range)
        let base = range.location
        let n = chars.count
        var out: [Token] = []
        var i = 0
        var inTag = false

        let lineComments = grammar.lineComments.map { Array($0.utf16) }
        let blockComments = grammar.blockComments.map { (Array($0.open.utf16), Array($0.close.utf16)) }
        let quotes = grammar.quotes.map { ($0, Array($0.utf16)) }

        func at(_ p: Int, _ needle: [unichar]) -> Bool {
            guard p + needle.count <= n else { return false }
            for k in 0..<needle.count where chars[p + k] != needle[k] { return false }
            return true
        }
        func emit(_ start: Int, _ end: Int, _ kind: Kind) {
            guard end > start else { return }
            out.append(Token(range: NSRange(location: base + start, length: end - start), kind: kind))
        }
        func lineEnd(from p: Int) -> Int {
            var e = p
            while e < n, chars[e] != 0x0A, chars[e] != 0x0D { e += 1 }
            return e
        }

        scanning: while i < n {
            let c = chars[i]

            for (open, close) in blockComments where at(i, open) {
                var e = i + open.count
                while e < n, !at(e, close) { e += 1 }
                e = min(n, e + close.count)
                emit(i, e, .comment)
                i = e
                continue scanning
            }
            for prefix in lineComments where at(i, prefix) {
                if prefix == [0x23], grammar.hashNeedsSpace, i > 0, !isSpace(chars[i - 1]) { break }
                let e = lineEnd(from: i)
                emit(i, e, .comment)
                i = e
                continue scanning
            }
            if !grammar.markup || inTag {
                for (quote, delimiter) in quotes where at(i, delimiter) {
                    let spans = grammar.multiline.contains(quote)
                    var e = i + delimiter.count
                    while e < n {
                        if chars[e] == 0x5C { e += 2; continue }          // backslash escape
                        if !spans, chars[e] == 0x0A || chars[e] == 0x0D { break }
                        if at(e, delimiter) { e += delimiter.count; break }
                        e += 1
                    }
                    e = min(e, n)
                    emit(i, e, .string)
                    i = e
                    continue scanning
                }
            }
            if grammar.markup {
                if c == 0x3C {                                          // <
                    var s = i + 1
                    if s < n, chars[s] == 0x2F || chars[s] == 0x21 || chars[s] == 0x3F { s += 1 }
                    var e = s
                    while e < n, isWord(chars[e]) || chars[e] == 0x2D || chars[e] == 0x3A { e += 1 }
                    if e > s {
                        emit(s, e, .keyword)
                        inTag = true
                        i = e
                        continue scanning
                    }
                } else if c == 0x3E {                                   // >
                    inTag = false
                }
                i += 1
                continue scanning
            }
            if isDigit(c), i == 0 || !isWord(chars[i - 1]) {
                var e = i + 1
                while e < n {
                    let d = chars[e]
                    if isWord(d) { e += 1; continue }
                    if d == 0x2E, e + 1 < n, isDigit(chars[e + 1]) { e += 1; continue }
                    break
                }
                emit(i, e, .number)
                i = e
                continue scanning
            }
            // A word, or an `@attribute` / `@decorator`.
            if isWordStart(c) || (c == 0x40 && i + 1 < n && isWordStart(chars[i + 1])) {
                if i > 0, isWord(chars[i - 1]) || chars[i - 1] == 0x24 {   // mid-word, or `$name`
                    var e = i
                    while e < n, isWord(chars[e]) { e += 1 }
                    i = max(e, i + 1)
                    continue scanning
                }
                var e = i + 1
                while e < n, isWord(chars[e]) { e += 1 }
                let word = String(utf16CodeUnits: Array(chars[i..<e]), count: e - i)
                if c == 0x40 {
                    emit(i, e, .keyword)
                } else if grammar.keywords.contains(grammar.caseInsensitive ? word.lowercased() : word) {
                    emit(i, e, .keyword)
                } else if grammar.capitalisedTypes, (0x41...0x5A).contains(c),
                          word.contains(where: { $0.isLowercase }) {
                    emit(i, e, .type)
                }
                i = e
                continue scanning
            }
            i += 1
        }
        return out
    }

    private static func isDigit(_ c: unichar) -> Bool { (0x30...0x39).contains(c) }
    private static func isSpace(_ c: unichar) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }
    private static func isWordStart(_ c: unichar) -> Bool {
        (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c) || c == 0x5F || c > 0x7F
    }
    private static func isWord(_ c: unichar) -> Bool { isWordStart(c) || isDigit(c) }

    // MARK: Languages

    /// The grammar for a fence's language, by name or common alias. No
    /// language, or one that is prose (Markdown, text), gets none: the block
    /// is still set in monospace, just not coloured.
    static func grammar(for language: String) -> Grammar? {
        switch language {
        case "", "text", "txt", "plain", "plaintext", "markdown", "md", "output", "log": return nil
        case "swift": return swift
        case "python", "py", "python3", "py3": return python
        case "javascript", "js", "jsx", "mjs", "cjs", "node": return javascript
        case "typescript", "ts", "tsx": return typescript
        case "json", "jsonc", "json5": return json
        case "bash", "sh", "shell", "zsh", "console", "terminal", "fish": return shell
        case "ruby", "rb": return ruby
        case "go", "golang": return go
        case "rust", "rs": return rust
        case "c", "h", "cpp", "c++", "cc", "cxx", "hpp", "objc", "objective-c", "objectivec", "m", "mm":
            return cFamily
        case "java": return java
        case "kotlin", "kt", "kts": return kotlin
        case "csharp", "cs", "c#": return csharp
        case "php": return php
        case "sql", "mysql", "postgres", "postgresql", "sqlite", "psql": return sql
        case "html", "xml", "svg", "plist", "xhtml", "vue": return markup
        case "css", "scss", "sass", "less": return css
        case "yaml", "yml", "toml", "ini", "conf", "properties", "env", "dotenv": return config
        case "dockerfile", "docker": return dockerfile
        default: return generic
        }
    }

    private static func words(_ s: String) -> Set<String> {
        Set(s.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))
    }

    static let swift = Grammar(
        keywords: words("""
            associatedtype class deinit enum extension fileprivate func import init inout internal let \
            open operator private precedencegroup protocol public rethrows static struct subscript \
            typealias var break case catch continue default defer do else fallthrough for guard if in \
            repeat return throw switch where while as await async false is nil self Self super throws \
            true try some any actor nonisolated lazy weak unowned mutating override final convenience \
            required get set willSet didSet indirect consume borrowing consuming macro
            """),
        lineComments: ["//"], blockComments: [("/*", "*/")],
        quotes: ["\"\"\"", "\""], multiline: ["\"\"\""], capitalisedTypes: true)

    static let python = Grammar(
        keywords: words("""
            False None True and as assert async await break class continue def del elif else except \
            finally for from global if import in is lambda nonlocal not or pass raise return try while \
            with yield match case self
            """),
        lineComments: ["#"],
        quotes: ["\"\"\"", "'''", "\"", "'"], multiline: ["\"\"\"", "'''"], capitalisedTypes: true)

    private static let jsWords = """
        break case catch class const continue debugger default delete do else export extends false \
        finally for function if import in instanceof let new null return super switch this throw true \
        try typeof undefined var void while with yield async await of static get set from as
        """

    static let javascript = Grammar(
        keywords: words(jsWords),
        lineComments: ["//"], blockComments: [("/*", "*/")],
        quotes: ["`", "\"", "'"], multiline: ["`"], capitalisedTypes: true)

    static let typescript = Grammar(
        keywords: words(jsWords + """
             interface type enum implements namespace declare abstract public private protected readonly \
            any unknown never string number boolean keyof infer is satisfies
            """),
        lineComments: ["//"], blockComments: [("/*", "*/")],
        quotes: ["`", "\"", "'"], multiline: ["`"], capitalisedTypes: true)

    static let json = Grammar(
        keywords: ["true", "false", "null"],
        lineComments: ["//"], blockComments: [("/*", "*/")],
        quotes: ["\""])

    static let shell = Grammar(
        keywords: words("""
            if then else elif fi case esac for while until do done in function return local export \
            readonly declare unset shift exit break continue select time echo cd source alias set eval \
            exec trap test sudo
            """),
        lineComments: ["#"], hashNeedsSpace: true)

    static let ruby = Grammar(
        keywords: words("""
            alias and begin break case class def defined do else elsif end ensure false for if in module \
            next nil not or redo rescue retry return self super then true undef unless until when while \
            yield require attr_accessor attr_reader puts lambda proc
            """),
        lineComments: ["#"], capitalisedTypes: true)

    static let go = Grammar(
        keywords: words("""
            break case chan const continue default defer else fallthrough for func go goto if import \
            interface map package range return select struct switch type var nil true false iota string \
            int int64 int32 uint error bool byte rune float64 float32 any make new len append
            """),
        lineComments: ["//"], blockComments: [("/*", "*/")],
        quotes: ["`", "\"", "'"], multiline: ["`"], capitalisedTypes: true)

    static let rust = Grammar(
        keywords: words("""
            as async await break const continue crate dyn else enum extern false fn for if impl in let \
            loop match mod move mut pub ref return self Self static struct super trait true type unsafe \
            use where while Some None Ok Err
            """),
        lineComments: ["//"], blockComments: [("/*", "*/")],
        quotes: ["\""], capitalisedTypes: true)

    static let cFamily = Grammar(
        keywords: words("""
            auto break case char const continue default do double else enum extern float for goto if \
            inline int long register return short signed sizeof static struct switch typedef union \
            unsigned void volatile while bool true false NULL nullptr class namespace template typename \
            public private protected virtual override new delete this using try catch throw explicit \
            friend operator constexpr noexcept include define ifdef ifndef endif pragma import self nil \
            YES NO id instancetype interface implementation end property synthesize protocol
            """),
        lineComments: ["//"], blockComments: [("/*", "*/")], capitalisedTypes: true)

    static let java = Grammar(
        keywords: words("""
            abstract assert boolean break byte case catch char class const continue default do double \
            else enum extends final finally float for goto if implements import instanceof int interface \
            long native new package private protected public return short static super switch \
            synchronized this throw throws transient try void volatile while true false null var record
            """),
        lineComments: ["//"], blockComments: [("/*", "*/")], capitalisedTypes: true)

    static let kotlin = Grammar(
        keywords: words("""
            as break class continue do else false for fun if in interface is null object package return \
            super this throw true try typealias val var when while by catch constructor init finally get \
            set import data sealed open override private public internal protected companion suspend \
            lateinit enum
            """),
        lineComments: ["//"], blockComments: [("/*", "*/")],
        quotes: ["\"\"\"", "\"", "'"], multiline: ["\"\"\""], capitalisedTypes: true)

    static let csharp = Grammar(
        keywords: words("""
            abstract as base bool break byte case catch char checked class const continue decimal default \
            delegate do double else enum event explicit extern false finally fixed float for foreach goto \
            if implicit in int interface internal is lock long namespace new null object operator out \
            override params private protected public readonly ref return sealed short sizeof static \
            string struct switch this throw true try typeof uint ulong using virtual void volatile while \
            var async await get set record
            """),
        lineComments: ["//"], blockComments: [("/*", "*/")], capitalisedTypes: true)

    static let php = Grammar(
        keywords: words("""
            abstract and array as break case catch class clone const continue declare default do echo \
            else elseif empty extends final finally fn for foreach function global if implements include \
            instanceof interface isset list match namespace new or print private protected public \
            readonly require require_once return static switch throw trait try unset use var while yield \
            true false null
            """),
        lineComments: ["//", "#"], blockComments: [("/*", "*/")])

    static let sql = Grammar(
        keywords: words("""
            select from where insert into values update set delete create table drop alter add primary \
            key foreign references join left right inner outer full cross on group by order having limit \
            offset as and or not null is in like between distinct union all case when then else end \
            exists index view count sum avg min max default unique check returning with asc desc true \
            false begin commit rollback transaction integer text varchar boolean
            """),
        lineComments: ["--"], blockComments: [("/*", "*/")], caseInsensitive: true)

    static let markup = Grammar(
        blockComments: [("<!--", "-->")], markup: true)

    static let css = Grammar(
        keywords: ["important", "inherit", "initial", "none", "auto"],
        lineComments: ["//"], blockComments: [("/*", "*/")])

    static let config = Grammar(
        keywords: ["true", "false", "null", "yes", "no", "on", "off"],
        lineComments: ["#", ";"], hashNeedsSpace: true)

    static let dockerfile = Grammar(
        keywords: words("""
            from run cmd copy add env expose workdir entrypoint arg label user volume shell healthcheck \
            onbuild stopsignal maintainer as
            """),
        lineComments: ["#"], caseInsensitive: true, hashNeedsSpace: true)

    /// A language with no grammar of its own: strings, numbers, the comment
    /// styles most languages share, and the most common keywords.
    static let generic = Grammar(
        keywords: words("""
            if else for while return function func fn def class struct import let var const true false \
            null nil none
            """),
        lineComments: ["//", "#"], blockComments: [("/*", "*/")],
        quotes: ["\""], hashNeedsSpace: true)
}
