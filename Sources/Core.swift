import Foundation
import SwiftUI
import AppKit
import CryptoKit

// MARK: - Paths

enum Paths {
    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Noty", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()
    static var db: URL { support.appendingPathComponent("notes.db") }
    static var key: URL { support.appendingPathComponent("note.key") }
}

// MARK: - Crypto (AES-GCM for note bodies)

enum Crypto {
    private static let key: SymmetricKey = {
        if let d = try? Data(contentsOf: Paths.key), d.count == 32 {
            return SymmetricKey(data: d)
        }
        let k = SymmetricKey(size: .bits256)
        let d = k.withUnsafeBytes { Data($0) }
        try? d.write(to: Paths.key, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600],
                                               ofItemAtPath: Paths.key.path)
        return k
    }()

    static func seal(_ text: String) -> Data {
        (try? sealData(Data(text.utf8))) ?? Data()
    }

    static func sealData(_ data: Data) throws -> Data {
        try AES.GCM.seal(data, using: key).combined!
    }

    static func openData(_ data: Data) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key)
    }

    static func open(_ data: Data) -> String {
        guard !data.isEmpty,
              let box = try? AES.GCM.SealedBox(combined: data),
              let plain = try? AES.GCM.open(box, using: key) else { return "" }
        return String(decoding: plain, as: UTF8.self)
    }
}

// MARK: - Palette

struct NoteColor {
    let name: String       // stable English archive value
    let markerID: Int      // canonical choice; old database indices stay intact
    let dash: Color
    var paper: Color {
        switch markerID {
        case 4: Self.hex(0xEBF1F5)
        case 5: Self.hex(0xEFF3E9)
        case 0: Self.hex(0xF8F1DD)
        default: Self.hex(0xFAF8F2)
        }
    }
    var ink: Color { Self.hex(0x302F2B) }
    var tab: Color {
        switch markerID {
        case 4: Self.hex(0xE3E5E4)
        case 5: Self.hex(0xE5E7DE)
        case 0: Self.hex(0xEDE6D6)
        default: Self.hex(0xE9E6DE)
        }
    }
    /// The same four markers, brighter: in the top tray a note is a small chip
    /// among others, and paper tints that work as a whole sheet all look alike.
    var chip: Color {
        switch markerID {
        case 4: Self.hex(0xB5D6F4)
        case 5: Self.hex(0xBFE0B0)
        case 0: Self.hex(0xFAD67C)
        default: Self.hex(0xF6CDB8)
        }
    }

    static let defaultIndex = 7
    // Keep all eight legacy slots and archive names. Only their presentation
    // changes; opening an old note never rewrites its stored colour or content.
    static let all: [NoteColor] = [
        NoteColor(name: "Lemon", markerID: 0, dash: hex(0xAF9257)),
        NoteColor(name: "Peach", markerID: 0, dash: hex(0xAF9257)),
        NoteColor(name: "Rose",  markerID: 7, dash: hex(0x969187)),
        NoteColor(name: "Lilac", markerID: 4, dash: hex(0x7B91A2)),
        NoteColor(name: "Sky",   markerID: 4, dash: hex(0x7B91A2)),
        NoteColor(name: "Mint",  markerID: 5, dash: hex(0x849782)),
        NoteColor(name: "Sand",  markerID: 0, dash: hex(0xAF9257)),
        NoteColor(name: "Slate", markerID: 7, dash: hex(0x969187)),
    ]
    static let choices: [NoteColor] = [all[7], all[4], all[5], all[0]]

    static func randomIndex() -> Int { choices.randomElement()!.markerID }

    static func at(_ i: Int) -> NoteColor { all[((i % all.count) + all.count) % all.count] }

    static func nextIndex(after index: Int) -> Int {
        let current = choices.firstIndex { $0.markerID == at(index).markerID } ?? 0
        return choices[(current + 1) % choices.count].markerID
    }

    var localizedName: String {
        switch markerID {
        case 4: L10n.text("marker.blue")
        case 5: L10n.text("marker.sage")
        case 0: L10n.text("marker.ochre")
        default: L10n.text("marker.neutral")
        }
    }

    private static func hex(_ v: UInt32) -> Color {
        Color(.sRGB,
              red:   Double((v >> 16) & 0xFF) / 255,
              green: Double((v >> 8) & 0xFF) / 255,
              blue:  Double(v & 0xFF) / 255,
              opacity: 1)
    }
}

// MARK: - Type

/// One entry per face offered for note bodies.
struct NoteFace {
    let name: String          // stable face name; localizedName is shown in UI
    let body: String          // PostScript name, "" for the system font
    let tab: String           // heavier cut used on the tab labels
    let bump: CGFloat         // size nudge so faces look the same size as each other

    var localizedName: String {
        body.isEmpty ? L10n.text("font.system") : name
    }
}

enum Ink {
    /// Faces that suit a note. Filtered to what is actually installed, so the
    /// menu never offers something that would silently fall back.
    static let allFaces: [NoteFace] = [
        NoteFace(name: "System",       body: "",                     tab: "",                     bump: 0),
        NoteFace(name: "Noteworthy",   body: "Noteworthy-Light",     tab: "Noteworthy-Bold",      bump: 1.5),
        NoteFace(name: "Bradley Hand", body: "BradleyHandITCTT-Bold", tab: "BradleyHandITCTT-Bold", bump: 1.5),
        NoteFace(name: "Marker Felt",  body: "MarkerFelt-Thin",      tab: "MarkerFelt-Wide",      bump: 1),
        NoteFace(name: "Chalkboard",   body: "ChalkboardSE-Light",   tab: "ChalkboardSE-Bold",    bump: 0),
        NoteFace(name: "Avenir Next",  body: "AvenirNext-Regular",   tab: "AvenirNext-DemiBold",  bump: 0),
        NoteFace(name: "New York",     body: "NewYork-Regular",      tab: "NewYork-Semibold",     bump: 0),
        NoteFace(name: "Georgia",      body: "Georgia",              tab: "Georgia-Bold",         bump: 0),
        NoteFace(name: "Menlo",        body: "Menlo-Regular",        tab: "Menlo-Bold",           bump: -1),
    ]

    /// Installed faces do not change while the app runs, and this is asked for on
    /// every text render — resolving it each time cost nine font lookups a call.
    static let faces: [NoteFace] =
        allFaces.filter { $0.body.isEmpty || NSFont(name: $0.body, size: 12) != nil }

    private static var faceCache: (name: String, face: NoteFace)?

    static var face: NoteFace {
        let want = Settings.noteFontName
        if let cached = faceCache, cached.name == want { return cached.face }
        let resolved = faces.first { $0.body == want } ?? faces[0]
        faceCache = (want, resolved)
        return resolved
    }

    /// The hand (or face) note bodies are set in.
    static func body(_ size: CGFloat) -> NSFont {
        body(size, face: face)
    }

    /// Resolve a preview without changing the selected face or the tab cache.
    /// Use the same optical size adjustment as the actual note body.
    static func body(_ size: CGFloat, fontName: String) -> NSFont {
        let f = faces.first { $0.body == fontName } ?? faces[0]
        return body(size, face: f)
    }

    private static func body(_ size: CGFloat, face f: NoteFace) -> NSFont {
        guard !f.body.isEmpty, let font = NSFont(name: f.body, size: size + f.bump) else {
            return .systemFont(ofSize: size)
        }
        return font
    }

    // Tab labels use the same face a shade bolder, so they hold up turned on
    // their side at this size.
    /// Labels scale with the deck, so a bigger tab carries a bigger title rather
    /// than more empty paper. Layout measures the strip with this very font, so
    /// the two cannot drift apart.
    static var tabSize: CGFloat { 9.5 * DeckGeom.scale }
    static var tabTracking: CGFloat { 0.1 * DeckGeom.scale }

    /// For measuring — layout sizes each tab's strip to the longest label.
    static var tabNSFont: NSFont {
        let f = face
        guard !f.tab.isEmpty, let font = NSFont(name: f.tab, size: tabSize + f.bump) else {
            return .systemFont(ofSize: tabSize - 0.5, weight: .semibold)
        }
        return font
    }

    /// The body face as a SwiftUI font. Falls back to the system font by name,
    /// which `Font.custom` cannot express for the system face.
    static func bodyFont(_ size: CGFloat) -> Font {
        let f = face
        guard !f.body.isEmpty, NSFont(name: f.body, size: size) != nil else {
            return .system(size: size)
        }
        return .custom(f.body, size: size + f.bump)
    }

    static var tabFont: Font {
        let f = face
        guard !f.tab.isEmpty, NSFont(name: f.tab, size: tabSize) != nil else {
            return .system(size: tabSize - 0.5, weight: .semibold)
        }
        return .custom(f.tab, size: tabSize + f.bump)
    }
}

// MARK: - Model

enum NoteTextDirection: String, Codable, CaseIterable, Identifiable {
    case automatic
    case leftToRight
    case rightToLeft

    var id: Self { self }

    var title: String {
        switch self {
        case .automatic:   L10n.text("direction.automatic")
        case .leftToRight: L10n.text("direction.left_to_right")
        case .rightToLeft: L10n.text("direction.right_to_left")
        }
    }

    var symbol: String? {
        switch self {
        case .automatic:   nil
        case .leftToRight: "text.alignleft"
        case .rightToLeft: "text.alignright"
        }
    }

    var writingDirection: NSWritingDirection {
        switch self {
        case .automatic:   .natural
        case .leftToRight: .leftToRight
        case .rightToLeft: .rightToLeft
        }
    }

    var alignment: NSTextAlignment {
        switch self {
        case .automatic:   .natural
        case .leftToRight: .left
        case .rightToLeft: .right
        }
    }

    var paragraphStyle: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.baseWritingDirection = writingDirection
        style.alignment = alignment
        return style
    }

    /// Resolve Automatic from the first strong character in a paragraph.
    /// AppKit's `.natural` alignment follows the app's locale on macOS rather
    /// than reliably aligning each paragraph from its contents, so the editor
    /// stores an explicit paragraph direction after inspecting the text.
    func paragraphStyle(for paragraph: String) -> NSParagraphStyle {
        guard self == .automatic else { return paragraphStyle }
        let direction = Self.firstStrongDirection(in: paragraph) ?? .leftToRight
        let style = NSMutableParagraphStyle()
        style.baseWritingDirection = direction
        style.alignment = direction == .rightToLeft ? .right : .left
        return style
    }

    static func firstStrongDirection(in text: String) -> NSWritingDirection? {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x200E: return .leftToRight  // LEFT-TO-RIGHT MARK
            case 0x061C, 0x200F: return .rightToLeft // ARABIC/RIGHT-TO-LEFT MARK
            default: break
            }

            // Punctuation, whitespace, emoji, combining marks, and digits are
            // neutral here; they must not decide the paragraph's direction.
            guard scalar.properties.isAlphabetic else { continue }
            return Self.isRightToLeftLetter(scalar.value) ? .rightToLeft : .leftToRight
        }
        return nil
    }

    private static func isRightToLeftLetter(_ value: UInt32) -> Bool {
        switch value {
        case 0x0590...0x08FF,   // Hebrew, Arabic, Syriac, Thaana, N'Ko, etc.
             0xFB1D...0xFDFF,   // Hebrew and Arabic presentation forms
             0xFE70...0xFEFF,   // Arabic presentation forms B
             0x10800...0x10FFF, // historic right-to-left scripts
             0x1E800...0x1EEFF: // Mende, Adlam, Arabic mathematical letters
            true
        default:
            false
        }
    }
}

struct Note: Identifiable, Hashable {
    var id: String = UUID().uuidString
    var title: String = ""
    var body: String = ""
    var color: Int = NoteColor.randomIndex()
    var created: Date = Date()
    var modified: Date = Date()
    var archived: Bool = false
    var pinned: Bool = false
    var textDirection: NoteTextDirection = .automatic
    var order: Double = 0

    var palette: NoteColor { NoteColor.at(color) }

    var hasCustomTitle: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Title shown in the fan / lists, derived from the first non-empty line.
    static func derivedTitle(from body: String) -> String {
        let line = body.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        var clean = line.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "^#{1,6}\\s*", with: "", options: .regularExpression)
        clean = Tasks.stripped(clean)
        if clean.isEmpty { return "" }
        return clean.count > 60 ? String(clean.prefix(60)) + "…" : clean
    }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return L10n.text("note.untitled")
    }

    /// One-time conversion from the old first-body-line title convention. Only
    /// remove a line when it supplied the title or repeats the stored title.
    /// Subsequent section headings and unrelated body text remain intact.
    mutating func separateLegacyTitle() {
        let source = body as NSString
        var location = 0
        while location < source.length {
            let range = source.lineRange(for: NSRange(location: location, length: 0))
            let raw = source.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty { location = NSMaxRange(range); continue }
            let candidate = Tasks.stripped(raw.replacingOccurrences(of: "^#{1,6}\\s*", with: "", options: .regularExpression))
            guard !candidate.isEmpty else { return }
            let current = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard current.isEmpty || current == candidate || current == Self.derivedTitle(from: raw) else { return }
            if current.isEmpty || current == Self.derivedTitle(from: raw) { title = candidate }
            // A leading task, table, or code example is body content even if
            // the old interface used it as the derived tab label.
            if Tasks.isTask(raw) || raw.hasPrefix("- ") || raw.hasPrefix("* ")
                || raw.hasPrefix("| ") || raw.hasPrefix("```") || raw.hasPrefix("~~~") {
                return
            }
            body = source.substring(from: NSMaxRange(range))
                .trimmingCharacters(in: .newlines)
            return
        }
    }

    static func splitDocumentTitle(title: String, body: String) -> (title: String, body: String) {
        guard body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("# ") else {
            return (title, body)
        }
        var note = Note(title: title, body: body)
        note.separateLegacyTitle()
        return (note.title, note.body)
    }

    /// Completed / total, or nil when the note holds no tasks.
    var taskProgress: (done: Int, total: Int)? {
        var done = 0, total = 0
        for line in body.split(whereSeparator: \.isNewline) {
            switch Tasks.marker(of: line) {
            case Tasks.done: done += 1; total += 1
            case Tasks.open: total += 1
            default: break
            }
        }
        return total > 0 ? (done, total) : nil
    }

    /// Collapsed body snippet used as list subtitle. The title is independent.
    var preview: String {
        let lines = body.split(whereSeparator: \.isNewline).map(String.init)
        let rest = lines
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return rest.count > 120 ? String(rest.prefix(120)) + "…" : rest
    }
}

// MARK: - Tasks

/// Checkbox tasks are stored inline in the note body as ☐ / ☑ line prefixes, so a
/// note is still plain text and exports cleanly to Markdown task syntax.
enum Tasks {
    static let open: Character = "\u{2610}"    // ☐
    static let done: Character = "\u{2611}"    // ☑
    static let openPrefix = "\u{2610} "
    static let donePrefix = "\u{2611} "

    private static let openMarkdown = try! NSRegularExpression(
        pattern: "^([ \\t]*)[-*][ \\t]+\\[[ ]\\](?:[ \\t]+|$)",
        options: [.anchorsMatchLines])
    private static let doneMarkdown = try! NSRegularExpression(
        pattern: "^([ \\t]*)[-*][ \\t]+\\[[xX]\\](?:[ \\t]+|$)",
        options: [.anchorsMatchLines])

    static func marker(of line: some StringProtocol) -> Character? {
        guard let f = line.first, f == open || f == done else { return nil }
        return f
    }

    static func isTask(_ line: some StringProtocol) -> Bool { marker(of: line) != nil }

    /// A task line in either form, ☐/☑ or `- [ ]`, already trimmed.
    static func parse(_ line: String) -> (done: Bool, text: String)? {
        if let mark = marker(of: line) { return (mark == done, stripped(line)) }
        let full = NSRange(location: 0, length: (line as NSString).length)
        for (pattern, isDone) in [(openMarkdown, false), (doneMarkdown, true)] {
            if let m = pattern.firstMatch(in: line, range: full) {
                return (isDone, (line as NSString).substring(from: NSMaxRange(m.range)))
            }
        }
        return nil
    }

    /// The body with one task ticked or unticked, or nil if that line is not one.
    /// Whichever form the line is written in, it stays in.
    static func toggling(line index: Int, in body: String) -> String? {
        var lines = body.components(separatedBy: "\n")
        guard lines.indices.contains(index) else { return nil }
        let line = lines[index]
        guard let task = parse(line.trimmingCharacters(in: .whitespaces)) else { return nil }
        let swaps = task.done
            ? [(String(done), String(open)), ("[x]", "[ ]"), ("[X]", "[ ]")]
            : [(String(open), String(done)), ("[ ]", "[x]")]
        // The marker comes before any text, so the earliest one is it.
        let found = swaps.compactMap { from, to in line.range(of: from).map { ($0, to) } }
            .min { $0.0.lowerBound < $1.0.lowerBound }
        guard let (range, to) = found else { return nil }
        lines[index].replaceSubrange(range, with: to)
        return lines.joined(separator: "\n")
    }

    /// Strip the marker for display in lists and titles.
    static func stripped(_ line: some StringProtocol) -> String {
        guard isTask(line) else { return String(line) }
        return String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
    }

    /// Markdown task syntax in, ☐/☑ out.
    static func fromMarkdown(_ text: String) -> String {
        normalizedForEditor(text, selection: nil).text
    }

    /// Normalize Markdown task prefixes while preserving an editor selection.
    /// The editor stores its live form as ☐ / ☑ so the same representation can
    /// drive rendering, click-to-toggle, Return continuation, and export.
    static func normalizedForEditor(_ text: String,
                                    selection: NSRange?) -> (text: String, selection: NSRange?) {
        let source = text as NSString
        let full = NSRange(location: 0, length: source.length)
        let matches = [
            (openMarkdown.matches(in: text, range: full), openPrefix),
            (doneMarkdown.matches(in: text, range: full), donePrefix)
        ].flatMap { matches, marker in
            matches.map { ($0, marker) }
        }.sorted { $0.0.range.location < $1.0.range.location }

        guard !matches.isEmpty else { return (text, selection) }

        func replacement(for match: NSTextCheckingResult, marker: String) -> String {
            source.substring(with: match.range(at: 1)) + marker
        }

        func mapped(_ position: Int) -> Int {
            var oldCursor = 0
            var newCursor = 0
            for (match, marker) in matches {
                let range = match.range
                let before = range.location - oldCursor
                if position <= range.location {
                    return newCursor + max(0, position - oldCursor)
                }
                newCursor += before
                let replacementLength = (source.substring(with: match.range(at: 1)) + marker)
                    .utf16.count
                if position <= NSMaxRange(range) {
                    return newCursor + min(position - range.location, replacementLength)
                }
                newCursor += replacementLength
                oldCursor = NSMaxRange(range)
            }
            return newCursor + max(0, position - oldCursor)
        }

        var result = ""
        var cursor = 0
        for (match, marker) in matches {
            let range = match.range
            result += source.substring(with: NSRange(location: cursor,
                                                      length: range.location - cursor))
            result += replacement(for: match, marker: marker)
            cursor = NSMaxRange(range)
        }
        result += source.substring(with: NSRange(location: cursor,
                                                  length: source.length - cursor))

        let mappedSelection = selection.map {
            NSRange(location: mapped($0.location),
                    length: max(0, mapped(NSMaxRange($0)) - mapped($0.location)))
        }
        return (result, mappedSelection)
    }

    /// ☐/☑ out, Markdown task syntax in.
    static func toMarkdown(_ text: String) -> String {
        text.replacingOccurrences(of: openPrefix, with: "- [ ] ")
            .replacingOccurrences(of: donePrefix, with: "- [x] ")
    }
}

// MARK: - Formatting

enum Fmt {
    static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    static let fileStamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return f
    }()

    static func ago(_ d: Date) -> String {
        if Date().timeIntervalSince(d) < 60 { return L10n.text("date.just_now") }
        return relative.localizedString(for: d, relativeTo: Date())
    }
}
