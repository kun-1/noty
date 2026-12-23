import AppKit
import ServiceManagement

/// The language macOS should use for Noty. `system` means there is no
/// application-specific override, so the normal language preference chain wins.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    var id: String { rawValue }

    var localizedName: String {
        switch self {
        case .system:            L10n.text("language.system")
        case .english:           L10n.text("language.english")
        case .simplifiedChinese: L10n.text("language.simplified_chinese")
        }
    }

    var appleLanguageIdentifier: String? {
        self == .system ? nil : rawValue
    }

    static func resolve(_ identifiers: [String]?) -> AppLanguage {
        guard let identifier = identifiers?.first?.lowercased() else { return .system }
        if identifier.hasPrefix("en") { return .english }
        if identifier == "zh" || identifier.hasPrefix("zh-hans")
            || identifier.hasPrefix("zh-cn") || identifier.hasPrefix("zh-sg") {
            return .simplifiedChinese
        }
        return .system
    }
}

/// Thin UserDefaults wrapper for the handful of togglable preferences.
enum Settings {
    private static let d = UserDefaults.standard
    private static let applicationDomain = Bundle.main.bundleIdentifier ?? "app.noty.Noty"

    /// Uses the same application-domain preference as macOS System Settings,
    /// rather than maintaining a second Noty-only language setting.
    static var appLanguage: AppLanguage {
        get { appLanguage(in: d, applicationDomain: applicationDomain) }
        set { setAppLanguage(newValue, in: d) }
    }

    static func appLanguage(in defaults: UserDefaults,
                            applicationDomain: String) -> AppLanguage {
        let identifiers = defaults.persistentDomain(forName: applicationDomain)?["AppleLanguages"]
            as? [String]
        return AppLanguage.resolve(identifiers)
    }

    static func setAppLanguage(_ language: AppLanguage, in defaults: UserDefaults) {
        if let identifier = language.appleLanguageIdentifier {
            defaults.set([identifier], forKey: "AppleLanguages")
        } else {
            defaults.removeObject(forKey: "AppleLanguages")
        }
    }

    static var showOverFullScreen: Bool {
        get { d.object(forKey: "showOverFullScreen") as? Bool ?? false }
        set { d.set(newValue, forKey: "showOverFullScreen") }
    }

    /// Where the deck hangs on one display. Each display remembers its own.
    ///
    /// Until it is moved, a laptop's own screen keeps the deck at the side, and an
    /// external one hangs it from the middle of the top edge, between the app's
    /// menus and the status icons.
    static func dock(for display: CGDirectDisplayID) -> DeckDock {
        let key = displayKey(display)
        if let hit = cachedDocks[key] { return hit }
        var dock = DeckDock(edge: d.bool(forKey: "deckOnLeftEdge") ? .left : .right,
                            x: 0.5, y: deckYRatio)
        if CGDisplayIsBuiltin(display) == 0 { dock.edge = .top }
        if let saved = (d.dictionary(forKey: "deckDocks") ?? [:])[key] as? [String: Any] {
            if let edge = (saved["edge"] as? String).flatMap(DeckEdge.init(rawValue:)) { dock.edge = edge }
            if let x = saved["x"] as? Double { dock.x = min(max(x, 0), 1) }
            if let y = saved["y"] as? Double { dock.y = min(max(y, 0), 1) }
            dock.keepOpen = saved["keepOpen"] as? Bool ?? false
        }
        cachedDocks[key] = dock
        return dock
    }

    static func setDock(_ dock: DeckDock, for display: CGDirectDisplayID) {
        let key = displayKey(display)
        var all = d.dictionary(forKey: "deckDocks") ?? [:]
        all[key] = ["edge": dock.edge.rawValue, "x": Double(dock.x), "y": Double(dock.y),
                    "keepOpen": dock.keepOpen]
        d.set(all, forKey: "deckDocks")
        cachedDocks[key] = dock
    }
    private static var cachedDocks: [String: DeckDock] = [:]

    /// Display IDs are handed out afresh as monitors come and go; the UUID stays.
    static func displayKey(_ display: CGDirectDisplayID) -> String {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else {
            return "id:\(display)"
        }
        return CFUUIDCreateString(nil, uuid) as String
    }

    /// Whether macOS hides the menu bar until the pointer reaches the top.
    static var menuBarAutoHides: Bool { d.bool(forKey: "_HIHideMenuBar") }

    /// Vertical position of the pill along a side edge (0.0 = bottom, 1.0 = top),
    /// for displays that have no position of their own yet.
    static var deckYRatio: CGFloat {
        get {
            if let hit = cachedYRatio { return hit }
            let v = (d.object(forKey: "deckYRatio") as? CGFloat).map { min(max($0, 0.0), 1.0) } ?? 0.5
            cachedYRatio = v
            return v
        }
        set {
            let v = min(max(newValue, 0.0), 1.0)
            cachedYRatio = v
            d.set(v, forKey: "deckYRatio")
        }
    }
    private static var cachedYRatio: CGFloat?

    /// Target display: "all" for all screens, "main" for primary, or "id:<displayID>".
    static var displayTarget: String {
        get { d.string(forKey: "displayTarget") ?? "all" }
        set { d.set(newValue, forKey: "displayTarget") }
    }

    /// Max tabs the fan shows before collapsing the remainder into "+N".
    /// Five keeps every tab at full size instead of squeezing the deck.
    static let fanLimit = 5

    /// Body text size inside a note.
    static let fontSizes: [(nameKey: String, size: Double)] = [
        ("size.small", 12), ("size.medium", 13.5), ("size.large", 15.5), ("size.extra_large", 18)
    ]

    static let fontRange: ClosedRange<Double> = 10...30

    static var noteFontSize: Double {
        get {
            let v = d.double(forKey: "noteFontSize")
            return fontRange.contains(v) ? v : 13.5
        }
        set { d.set(min(max(newValue, fontRange.lowerBound), fontRange.upperBound),
                    forKey: "noteFontSize") }
    }

    /// PostScript name of the face note bodies are set in; empty means the
    /// system font. Defaults to a hand, the way a sticky note actually looks.
    static var noteFontName: String {
        get {
            if let v = d.string(forKey: "noteFontName") { return v }
            // migrate the old boolean
            let hand = d.object(forKey: "handwrittenBody") as? Bool ?? true
            return hand ? "Noteworthy-Light" : ""
        }
        set { d.set(newValue, forKey: "noteFontName") }
    }

    /// Missing or unknown values preserve the original note layout. Selecting
    /// a rhythm never writes noteFontName or noteFontSize.
    static var noteRhythm: NoteRhythm {
        get { NoteRhythm(rawValue: d.string(forKey: "noteRhythm") ?? "") ?? .standard }
        set { d.set(newValue.rawValue, forKey: "noteRhythm") }
    }

    // MARK: Shortcuts

    /// The last folder explicitly selected for a single-note Markdown copy.
    static var markdownSaveDirectory: URL? {
        get {
            guard let path = d.string(forKey: "markdownSaveDirectory") else { return nil }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        set {
            if let newValue { d.set(newValue.path, forKey: "markdownSaveDirectory") }
            else { d.removeObject(forKey: "markdownSaveDirectory") }
        }
    }

    private static func shortcut(_ key: String, default def: Shortcut) -> Shortcut {
        guard let data = d.data(forKey: key),
              let s = try? JSONDecoder().decode(Shortcut.self, from: data) else { return def }
        return s
    }
    private static func setShortcut(_ key: String, _ value: Shortcut) {
        d.set(try? JSONEncoder().encode(value), forKey: key)
    }

    /// ⌥⌘N, ⌥⌘A, ⌥⌘L out of the box.
    static var scNewNote: Shortcut {
        get { shortcut("scNewNote", default: Shortcut(keyCode: 45, modifiers: 2048 | 256)) }
        set { setShortcut("scNewNote", newValue) }
    }
    static var scBrowse: Shortcut {
        get { shortcut("scBrowse", default: Shortcut(keyCode: 40, modifiers: 256)) }   // ⌘K
        set { setShortcut("scBrowse", newValue) }
    }
    static var scAllNotes: Shortcut {
        get { shortcut("scAllNotes", default: Shortcut(keyCode: 0, modifiers: 2048 | 256)) }
        set { setShortcut("scAllNotes", newValue) }
    }
    static var scCapture: Shortcut {
        get { shortcut("scCapture", default: Shortcut(keyCode: 49, modifiers: 512 | 256)) }  // ⇧⌘Space
        set { setShortcut("scCapture", newValue) }
    }
    static var scArchive: Shortcut {
        get { shortcut("scArchive", default: Shortcut(keyCode: 37, modifiers: 2048 | 256)) }
        set { setShortcut("scArchive", newValue) }
    }

    /// ⌃⌥⌘T. Three modifiers, because this one is taken from every other app.
    static var scStickies: Shortcut {
        get { shortcut("scStickies", default: Shortcut(keyCode: 17, modifiers: 4096 | 2048 | 256)) }
        set { setShortcut("scStickies", newValue) }
    }

    /// ⌃⌥⌘C.
    static var scClip: Shortcut {
        get { shortcut("scClip", default: Shortcut(keyCode: 8, modifiers: 4096 | 2048 | 256)) }
        set { setShortcut("scClip", newValue) }
    }

    /// ⌃⌥⌘F. ⌥⌘F is taken in Safari, Mail and most editors.
    static var scSearch: Shortcut {
        get { shortcut("scSearch", default: Shortcut(keyCode: 3, modifiers: 4096 | 2048 | 256)) }
        set { setShortcut("scSearch", newValue) }
    }

    /// The note clips go to while none is torn off.
    static var clipNoteID: String? {
        get { d.string(forKey: "clipNoteID") }
        set { d.set(newValue, forKey: "clipNoteID") }
    }

    // In-note shortcuts. These are matched by the open note itself rather than
    // registered globally, so a bare key like esc is safe here.
    private static let cmd: UInt32 = 256, shift: UInt32 = 512
    private static let opt: UInt32 = 2048, ctrl: UInt32 = 4096

    static var scArchiveNote: Shortcut {
        get { shortcut("scArchiveNote", default: Shortcut(keyCode: 0,  modifiers: shift | cmd)) }
        set { setShortcut("scArchiveNote", newValue) }
    }
    static var scClose: Shortcut {
        get { shortcut("scClose",       default: Shortcut(keyCode: 53, modifiers: 0)) }
        set { setShortcut("scClose", newValue) }
    }
    static var scTear: Shortcut {
        get { shortcut("scTear",        default: Shortcut(keyCode: 2,  modifiers: cmd)) }
        set { setShortcut("scTear", newValue) }
    }
    static var scFind: Shortcut {
        get { shortcut("scFind",        default: Shortcut(keyCode: 3,  modifiers: cmd)) }
        set { setShortcut("scFind", newValue) }
    }
    static var scTask: Shortcut {
        get { shortcut("scTask",        default: Shortcut(keyCode: 17, modifiers: cmd)) }
        set { setShortcut("scTask", newValue) }
    }
    static var scPin: Shortcut {
        get { shortcut("scPin",         default: Shortcut(keyCode: 35, modifiers: cmd)) }
        set { setShortcut("scPin", newValue) }
    }
    static var scColour: Shortcut {
        get { shortcut("scColour",      default: Shortcut(keyCode: 47, modifiers: cmd)) }
        set { setShortcut("scColour", newValue) }
    }
    static var scDelete: Shortcut {
        get { shortcut("scDelete",      default: Shortcut(keyCode: 51, modifiers: cmd)) }
        set { setShortcut("scDelete", newValue) }
    }
    static var scBigger: Shortcut {
        get { shortcut("scBigger",      default: Shortcut(keyCode: 24, modifiers: ctrl)) }
        set { setShortcut("scBigger", newValue) }
    }
    static var scSmaller: Shortcut {
        get { shortcut("scSmaller",     default: Shortcut(keyCode: 27, modifiers: ctrl)) }
        set { setShortcut("scSmaller", newValue) }
    }

    // MARK: Deck

    /// How far from the screen edge the deck notices the pointer. A wider strip
    /// is easier to hit; a narrower one stays further out of the way.
    static let edgeWidths: [(nameKey: String, width: Double)] = [
        ("width.narrow", 8), ("width.standard", 14), ("width.wide", 28), ("width.very_wide", 44)
    ]

    static var edgeWidth: Double {
        get {
            let v = d.double(forKey: "edgeWidth")
            return v >= 4 ? v : 14
        }
        set { d.set(newValue, forKey: "edgeWidth") }
    }

    // A short list of note sizes. Dragging a corner meant re-laying out a window
    // and a text view on every pointer move; picking from four does it once.
    static let noteSizes: [(nameKey: String, size: CGSize)] = [
        ("size.small",  CGSize(width: 400, height: 320)),
        ("size.medium", CGSize(width: 460, height: 380)),
        ("size.large",  CGSize(width: 560, height: 470)),
        ("size.huge",   CGSize(width: 680, height: 560)),
    ]

    static var noteSizeIndex: Int {
        get {
            if let hit = cachedNoteSizeIndex { return hit }
            let v: Int
            if let stored = d.object(forKey: "noteSizeIndex") as? Int,
               noteSizes.indices.contains(stored) {
                v = stored
            } else if case let w = d.double(forKey: "noteWidth"), w > 0 {
                // Carry over a size that was previously dragged: pick the nearest.
                v = noteSizes.enumerated()
                    .min { abs($0.element.size.width - w) < abs($1.element.size.width - w) }?
                    .offset ?? 1
            } else {
                v = 1
            }
            cachedNoteSizeIndex = v
            return v
        }
        set {
            let v = min(max(newValue, 0), noteSizes.count - 1)
            cachedNoteSizeIndex = v
            d.set(v, forKey: "noteSizeIndex")
        }
    }
    private static var cachedNoteSizeIndex: Int?

    static var noteSize: CGSize { noteSizes[noteSizeIndex].size }

    /// Open a note by hovering its tab instead of clicking it. Off by default:
    /// the deck is meant to stay quiet until you ask it for something.
    static var openOnHover: Bool {
        get { d.object(forKey: "openOnHover") as? Bool ?? false }
        set { d.set(newValue, forKey: "openOnHover") }
    }

    /// How long the pointer must rest on a tab before it opens, so sweeping past
    /// the deck does not open every note in turn.
    static let openOnHoverDelay: TimeInterval = 0.4

    /// Show a lightweight peek / flyout preview card when hovering a tab.
    static var tabPreview: Bool {
        get { d.object(forKey: "tabPreview") as? Bool ?? true }
        set { d.set(newValue, forKey: "tabPreview") }
    }

    /// How long the pointer must rest on a tab before its preview card appears.
    static let tabPreviewDelay: TimeInterval = 0.18

    /// Style Markdown inline — headings, emphasis, code, quotes.
    static var markdownStyling: Bool {
        get { d.object(forKey: "markdownStyling") as? Bool ?? true }
        set { d.set(newValue, forKey: "markdownStyling") }
    }

    /// The note the deck last expanded. ⌘K reopens this one instead of the
    /// most recently modified active note, so closing a note and re-opening
    /// via the hotkey returns you to where you were — not a different note
    /// the deck would have picked because it was edited later.
    static var lastOpenedNoteID: String? {
        get { d.string(forKey: "lastOpenedNoteID") }
        set { d.set(newValue, forKey: "lastOpenedNoteID") }
    }

    /// How long the deck may sit untouched before it tidies itself away.
    static let fanIdleTimeout: TimeInterval = 4
    static let noteIdleTimeout: TimeInterval = 60
    /// How long a kept-open top tray stays solid once the pointer has left it.
    static let trayDimDelay: TimeInterval = 2

    /// Keep the deck fanned out instead of letting it fall back to the pill.
    /// Only the *resting* state changes — notes still open and tidy away as usual.
    static var deckAlwaysShown: Bool {
        get { d.bool(forKey: "deckAlwaysShown") }
        set { d.set(newValue, forKey: "deckAlwaysShown") }
    }

    static let floatingNoteMinimum = CGSize(width: 220, height: 160)

    /// Notes stuck to the screen, and where.
    static var stickies: [StickyBoard.Place] {
        get { d.data(forKey: "stickies").flatMap { try? JSONDecoder().decode([StickyBoard.Place].self, from: $0) } ?? [] }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "stickies") }
    }

    /// The size a torn-off note was last resized to, and so the size of the next
    /// one. It starts smaller than an open note: several have to fit on a screen.
    static var floatingNoteSize: CGSize {
        get {
            let w = d.double(forKey: "floatingNoteW"), h = d.double(forKey: "floatingNoteH")
            return w >= floatingNoteMinimum.width && h >= floatingNoteMinimum.height
                ? CGSize(width: w, height: h) : CGSize(width: 300, height: 260)
        }
        set {
            d.set(newValue.width, forKey: "floatingNoteW")
            d.set(newValue.height, forKey: "floatingNoteH")
        }
    }

    /// Show nothing at all at rest — no pill, no dashes. The invisible edge
    /// strip still wakes the deck, so the notes are one hover away; they just
    /// leave the screen entirely alone until asked for.
    static var deckPillHidden: Bool {
        get { d.bool(forKey: "deckPillHidden") }
        set { d.set(newValue, forKey: "deckPillHidden") }
    }

    /// Multiplier on every deck metric — tab width, label type, the lap between
    /// tabs, the chips and the pill. One knob so the deck scales as a whole
    /// instead of drifting out of proportion with itself.
    static let deckScaleRange: ClosedRange<Double> = 0.7...1.8

    static let deckSizes: [(nameKey: String, scale: Double)] = [
        ("size.small", 0.85), ("size.default", 1.0), ("size.large", 1.25), ("size.extra_large", 1.5)
    ]

    /// Memoized: DeckGeom routes every metric through this, and SwiftUI reads
    /// those metrics dozens of times per body evaluation during the fan and drag
    /// animations. A UserDefaults read is a lock and a dictionary lookup (~320 ns
    /// measured); a stored static is free. All writes come through this setter
    /// and everything runs on the main thread, so the cache cannot go stale.
    static var deckScale: Double {
        get {
            if let hit = cachedDeckScale { return hit }
            let raw = d.double(forKey: "deckScale")
            let v = deckScaleRange.contains(raw) ? raw : 1.0
            cachedDeckScale = v
            return v
        }
        set {
            let v = min(max(newValue, deckScaleRange.lowerBound), deckScaleRange.upperBound)
            cachedDeckScale = v
            d.set(v, forKey: "deckScale")
        }
    }
    private static var cachedDeckScale: Double?

    /// Labelled tabs, or bare colour chips that barely touch the screen.
    static var deckStyle: DeckStyle {
        get { DeckStyle(rawValue: d.string(forKey: "deckStyle") ?? "") ?? .tabs }
        set { d.set(newValue.rawValue, forKey: "deckStyle") }
    }

    static var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() }
                else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("Noty: launch-at-login toggle failed — \(error.localizedDescription)")
            }
        }
    }
}
