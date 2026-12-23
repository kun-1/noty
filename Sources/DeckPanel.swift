import AppKit
import SwiftUI

// MARK: - Geometry

/// How the deck draws itself once it fans out.
enum DeckStyle: String, CaseIterable {
    case tabs      // labelled vertical tabs — the full deck
    case compact   // colour chips only — barely touches the screen

    var title: String {
        switch self {
        case .tabs: return L10n.text("deck_style.labelled_tabs")
        case .compact: return L10n.text("deck_style.colour_chips")
        }
    }
}

/// The screen edge the deck hangs from.
///
/// Everything in the deck is measured *along* its edge (down a side, or across
/// the top) and *inward* from it, so one set of metrics serves all three.
enum DeckEdge: String, CaseIterable {
    case left, top, right

    var title: String {
        switch self {
        case .left:  return L10n.text("edge.left")
        case .top:   return L10n.text("edge.top")
        case .right: return L10n.text("edge.right")
        }
    }

    var isTop: Bool { self == .top }

    /// The corner offsets along the edge are measured from.
    var origin: Alignment { self == .right ? .topTrailing : .topLeading }
    /// The middle of the docked side.
    var side: Alignment {
        switch self {
        case .left: return .leading
        case .top: return .top
        case .right: return .trailing
        }
    }
    var anchor: UnitPoint {
        switch self {
        case .left: return .leading
        case .top: return .top
        case .right: return .trailing
        }
    }
    /// Padding against the screen edge.
    var docked: Edge.Set {
        switch self {
        case .left: return .leading
        case .top: return .top
        case .right: return .trailing
        }
    }
    /// Padding that moves something along the edge, away from `origin`.
    var along: Edge.Set { isTop ? .leading : .top }

    /// `distance` points into the screen, away from the edge.
    func inward(_ distance: CGFloat) -> CGSize {
        switch self {
        case .left: return CGSize(width: distance, height: 0)
        case .top: return CGSize(width: 0, height: distance)
        case .right: return CGSize(width: -distance, height: 0)
        }
    }
    /// How far a drag has travelled away from the edge.
    func inwardTravel(_ t: CGSize) -> CGFloat {
        switch self {
        case .left: return t.width
        case .top: return t.height
        case .right: return -t.width
        }
    }
    /// How far a drag has travelled along the edge.
    func alongTravel(_ t: CGSize) -> CGFloat { isTop ? t.width : t.height }

    /// A frame size given as (along the edge, depth from the edge).
    func size(along: CGFloat, depth: CGFloat) -> CGSize {
        isTop ? CGSize(width: along, height: depth) : CGSize(width: depth, height: along)
    }

    /// Side labels are turned to read along the edge; along the top they already do.
    var labelAngle: Angle {
        switch self {
        case .left: return .degrees(-90)
        case .top: return .zero
        case .right: return .degrees(90)
        }
    }
}

/// Where the deck sits on one display: the edge, and how far along it. Both
/// positions are kept, so trying another edge and coming back loses neither.
struct DeckDock: Equatable {
    var edge: DeckEdge
    var x: CGFloat      // along the top: 0 = left, 1 = right
    var y: CGFloat      // along a side: 0 = bottom, 1 = top
    /// Pinned open on this display, whatever the general preference says.
    var keepOpen = false

    /// Pill position from the start of the edge (top, or left).
    var startRatio: CGFloat { edge.isTop ? x : 1 - y }
}

/// Resolved metrics for one fan.
///
/// Tabs *shingle*: each is full height but sits `pitch` below the one before, so
/// it laps over it like a roof tile. That keeps every tab tall enough to carry a
/// label while the deck as a whole stays well short of the screen.
///
/// Heights here run along the docked edge: on the top edge a "height" is drawn
/// as a width.
struct DeckLayout {
    var itemHeight: CGFloat     // full height of one tab
    var pitch: CGFloat          // top-to-top spacing; < itemHeight means overlap
    var moreGap: CGFloat
    var moreHeight: CGFloat
    var count: Int
    var hasMore: Bool
    var panelHeight: CGFloat
    /// The most of the edge the fan may take before it scrolls.
    var cap: CGFloat
    /// Along the top the deck is one flat tray, not a stack of overlapping tabs.
    var isTray = false
    /// Tray only: each chip's own width.
    var widths: [CGFloat] = []
    /// Tray only: the stretch of the menu bar that is safe to cover.
    var band: ClosedRange<CGFloat> = 0...0

    /// Room item `index` takes up along the edge.
    func length(_ index: Int) -> CGFloat {
        isTray ? (widths.indices.contains(index) ? widths[index] : 0) : pitch
    }
    /// Where item `index` begins, from the start of the fan.
    func offset(_ index: Int) -> CGFloat {
        isTray ? DeckGeom.trayPad + widths.prefix(index).reduce(0, +) : CGFloat(index) * pitch
    }

    /// Negative for shingled tabs — VStack spacing that produces the overlap.
    var spacing: CGFloat { pitch - itemHeight }

    var stackHeight: CGFloat {
        guard count > 0 else { return 0 }
        if isTray {
            return DeckGeom.trayPad * 2 + widths.reduce(0, +)
                + (hasMore ? moreGap + moreHeight : 0) + DeckGeom.trayControls
        }
        return CGFloat(count - 1) * pitch + itemHeight
            + (hasMore ? moreGap + moreHeight : 0)
            + DeckGeom.plusGap + DeckGeom.plusSize      // new note
            + DeckGeom.cogGap + DeckGeom.cogSize        // settings
    }

    var top: CGFloat { max(12, (panelHeight - stackHeight) / 2) }

    /// Centre of the strip of item `index` that is actually visible.
    func center(_ index: Int) -> CGFloat {
        let strip = index == count - 1 ? itemHeight : pitch
        return top + CGFloat(index) * pitch + strip / 2
    }

    var overflows: Bool { stackHeight > cap }
}

enum DeckGeom {
    /// Every length below is expressed at 100% and passed through `s(_:)`, so one
    /// preference resizes the deck as a whole. Rounding to whole points keeps the
    /// shingled tabs from landing on half pixels and showing a seam.
    static var scale: CGFloat { CGFloat(Settings.deckScale) }
    private static func s(_ v: CGFloat) -> CGFloat { (v * scale).rounded() }

    // Rest — a 12 pt pill of colour dashes
    static var pillWidth: CGFloat { s(12) }
    static var pillTouchWidth: CGFloat { s(14) }
    static var dashHeight: CGFloat { s(14) }
    static var dashWidth: CGFloat { s(7) }
    static var dashGap: CGFloat { s(5) }
    static var pillPad: CGFloat { s(7) }
    static let maxDashes = 14

    // Fan
    static var tabWidth: CGFloat { s(30) }
    static var tabGap: CGFloat { s(7) }
    /// How far the next tab laps over the one before it.
    static var tabLap: CGFloat { s(40) }
    static var pitchMin: CGFloat { s(56) }
    static var pitchMax: CGFloat { s(106) }
    /// The smallest pitch the guard rail may squeeze a tab down to.
    static var pitchFloor: CGFloat { s(36) }
    /// The strip is the label plus this much; the label is drawn inside it with
    /// `labelInset`. Keeping the two different is what leaves the last glyph room
    /// — sizing the strip to exactly the text width truncates on rounding.
    static var labelPad: CGFloat { s(20) }
    static var labelInset: CGFloat { s(12) }
    /// Tabs and notes are drawn a little past the screen edge so their lean cannot
    /// open a wedge of background between them and the edge they are stuck to.
    static var bleed: CGFloat { s(14) }

    /// Everything leans the same way — a deck of tabs at matching angles reads as
    /// deliberate, where per-note angles just look scattered.
    static let leanDegrees: Double = 3.0
    static func lean(_ edge: DeckEdge) -> Double {
        switch edge {
        case .right: return -leanDegrees
        case .left: return leanDegrees
        case .top: return 0
        }
    }

    /// Hover preview card.
    static let previewWidth: CGFloat = 360

    // Top tray — the pill grown wide enough to read. The deck size setting counts
    // for a third below 100%: type that works as a sliver on the side is too
    // small to read lying flat.
    private static func t(_ v: CGFloat) -> CGFloat {
        (v * (scale < 1 ? 1 - (1 - scale) / 3 : scale)).rounded()
    }
    static var trayHeight: CGFloat { t(34) }
    static var trayPad: CGFloat { t(5) }
    /// The tray and the open note float just clear of the top edge: rounded
    /// corners pressed against it would look cut off.
    static var trayGap: CGFloat { t(4) }
    static let noteGap: CGFloat = 8
    /// Space between the open note and the edge it belongs to.
    static func noteInset(_ edge: DeckEdge) -> CGFloat { edge.isTop ? noteGap : 0 }
    static var trayFontSize: CGFloat { t(12) }
    static var trayDot: CGFloat { t(16) }
    /// Clear space either side of a chip, so neighbours never touch.
    static var trayChipGap: CGFloat { t(2) }
    static var trayItemHeight: CGFloat { t(24) }
    static var trayButton: CGFloat { t(26) }
    static var trayDivider: CGFloat { t(11) }
    /// The divider, new note, settings and keep-open, always at the far end.
    static var trayControls: CGFloat { trayDivider + trayButton * 3 }
    /// Everything in a tray item that is not its label.
    static var trayItemChrome: CGFloat { (trayItemInset + trayChipGap) * 2 }
    static var trayItemInset: CGFloat { t(11) }
    static var trayItemGap: CGFloat { t(4) }

    /// How deep the deck itself reaches in from the edge.
    static func depth(_ edge: DeckEdge) -> CGFloat { edge.isTop ? trayGap + trayHeight : tabWidth }

    private static func trayLabelWidth(_ title: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: trayFontSize, weight: .medium)
        return ceil((title as NSString).size(withAttributes: [.font: font]).width) + 2
    }

    /// Trims the widest until everything fits, leaving short ones alone.
    static func fit(_ widths: [CGFloat], into room: CGFloat) -> [CGFloat] {
        guard widths.reduce(0, +) > room else { return widths }
        var left = max(0, room)
        var limit: CGFloat = 0
        for (i, w) in widths.sorted().enumerated() {
            limit = left / CGFloat(widths.count - i)
            if w > limit { break }
            left -= w
        }
        return widths.map { min($0, limit.rounded(.down)) }
    }

    private static func tray(panelLength: CGFloat, notes: [Note], hasMore: Bool,
                             scrolls: Bool, style: DeckStyle, menusEnd: CGFloat?) -> DeckLayout {
        let band = topBand(panelLength, menusEnd: menusEnd)
        let cap = band.upperBound - band.lowerBound
        let n = max(1, notes.count)
        var lay = DeckLayout(itemHeight: 0, pitch: 0, moreGap: 0, moreHeight: t(36), count: n,
                             hasMore: hasMore, panelHeight: panelLength, cap: cap, isTray: true,
                             band: band)
        if style == .compact {
            lay.widths = Array(repeating: t(24), count: n)
        } else {
            lay.widths = notes.isEmpty
                ? [trayLabelWidth(L10n.text("note.new_tab")) + trayItemChrome]
                : notes.map { note in
                    let pin = note.pinned ? trayFontSize * 0.7 + trayItemGap + 2 : 0
                    return min(t(210), max(t(52), trayLabelWidth(note.displayTitle) + trayItemChrome + pin))
                }
            // Five notes share the room there is, the long titles giving way
            // first; the full list scrolls instead.
            if !scrolls {
                let room = cap - (lay.stackHeight - lay.widths.reduce(0, +))
                lay.widths = fit(lay.widths, into: room)
            }
        }
        return lay
    }
    static let previewGap: CGFloat = 10
    /// The tallest the card gets before it scrolls.
    static let previewHeight: CGFloat = 380
    static let previewHeader: CGFloat = 34

    /// Rendered width of a tab label, used to size the strip that shows it.
    /// Must use the same face the tab draws with or the strip will not fit.
    ///
    /// Measured once per title per face: the deck asks for this on every layout
    /// pass, and text measurement is not cheap enough to repeat that often.
    private static var labelCache: [String: CGFloat] = [:]

    static func labelWidth(_ title: String) -> CGFloat {
        let text = title.uppercased() as NSString
        guard text.length > 0 else { return 0 }
        let font = Ink.tabNSFont
        let key = "\(font.fontName)|\(font.pointSize)|\(text)"
        if let hit = labelCache[key] { return hit }
        let w = text.size(withAttributes: [.font: font]).width
            + Ink.tabTracking * CGFloat(text.length)
        if labelCache.count > 400 { labelCache.removeAll(keepingCapacity: true) }
        labelCache[key] = w
        return w
    }
    static var chipWidth: CGFloat { s(30) }
    static var chipHeight: CGFloat { s(24) }
    static var chipGap: CGFloat { s(6) }
    static var fanWidth: CGFloat { s(50) }
    static var plusSize: CGFloat { s(28) }
    static var plusGap: CGFloat { s(12) }
    // The cog sits under the plus, so it has to grow with it.
    static var cogSize: CGFloat { s(24) }
    static var cogGap: CGFloat { s(8) }

    static var moreTabHeight: CGFloat { s(34) }

    /// The deck may claim at most this much of the screen before tabs start shrinking.
    static let heightBudget: CGFloat = 0.68

    /// The open note carries its own tab as a left gutter, so it reads as
    /// growing out of the deck rather than floating beside it. It matches the tab
    /// it grew from, so it scales with one.
    static var gutterWidth: CGFloat { tabWidth }

    // Expanded — the note slides clear of the deck
    static var editorWidth: CGFloat { Settings.noteSize.width }
    static var editorHeight: CGFloat { Settings.noteSize.height }
    /// The open note runs to the screen edge and covers its own tab, exactly as a
    /// pulled sticky would — so there is no gap between note and deck to tune.
    /// A little wider than the note so the lean has somewhere to go, and it grows
    /// with the note when the corner is dragged.
    static var expandedWidth: CGFloat { max(tabWidth + previewGap + previewWidth, editorWidth) + 22 }
    /// Same, for a deck hanging from the top. The note's shadow falls downwards,
    /// so it gets more room than the sides need.
    static var expandedHeight: CGFloat { max(depth(.top) + previewGap + previewHeight, noteGap + editorHeight) + 44 }

    /// The open note's extent along the docked edge.
    static func noteLength(_ edge: DeckEdge) -> CGFloat { edge.isTop ? editorWidth : editorHeight }

    /// Share of the top edge the deck keeps to. A centred deck this wide clears the
    /// app's menus on the left and the status icons on the right.
    static let topShare: CGFloat = 0.45

    static func pillStart(_ dock: DeckDock, panelLength: CGFloat, noteCount: Int) -> CGFloat {
        dock.startRatio * max(0, panelLength - pillHeight(noteCount: max(1, noteCount)))
    }

    /// The fan is centred on the pill it came from, and kept on screen.
    static func fanStart(_ lay: DeckLayout, dock: DeckDock, noteCount: Int) -> CGFloat {
        let length = dock.edge.isTop ? min(lay.stackHeight, lay.cap) : lay.stackHeight
        let ideal = pillCenter(lay, dock: dock, noteCount: noteCount) - length / 2
        if let band = usableBand(lay, dock: dock, noteCount: noteCount) {
            return min(max(band.lowerBound, ideal), max(band.lowerBound, band.upperBound - length))
        }
        return min(max(12, ideal), max(12, lay.panelHeight - length - 12))
    }

    /// The safe stretch only binds a deck that lives in it. One dragged out over
    /// the menus was put there on purpose.
    private static func usableBand(_ lay: DeckLayout, dock: DeckDock,
                                   noteCount: Int) -> ClosedRange<CGFloat>? {
        guard lay.isTray, abs(dock.x - 0.5) < topShare / 2 else { return nil }
        return lay.band
    }

    /// The middle of the top edge, less whatever the current app's menus take.
    static func topBand(_ panelLength: CGFloat, menusEnd: CGFloat?) -> ClosedRange<CGFloat> {
        let upper = panelLength * (1 + topShare) / 2
        let lower = max(panelLength * (1 - topShare) / 2, (menusEnd ?? 0) + 10)
        return min(lower, upper - 320)...upper
    }

    private static func pillCenter(_ lay: DeckLayout, dock: DeckDock, noteCount: Int) -> CGFloat {
        let pillH = pillHeight(noteCount: max(1, noteCount))
        return dock.startRatio * max(1, lay.panelHeight - pillH) + pillH / 2
    }

    /// The open note sits level with its own tab, on screen — and along the top,
    /// within the stretch the deck keeps to.
    static func noteStart(_ lay: DeckLayout, dock: DeckDock, noteCount: Int,
                          index: Int, length: CGFloat) -> CGFloat {
        let strip = lay.isTray ? lay.length(index) : (index == lay.count - 1 ? lay.itemHeight : lay.pitch)
        let tab = fanStart(lay, dock: dock, noteCount: noteCount) + lay.offset(index) + strip / 2
        var start = tab - length / 2
        if let band = usableBand(lay, dock: dock, noteCount: noteCount) {
            let room = band.upperBound - band.lowerBound - length
            // Too big for the stretch: spill evenly rather than all to one side.
            start = room >= 0 ? min(max(start, band.lowerBound), band.upperBound - length)
                              : band.lowerBound + room / 2
        } else if dock.edge.isTop {
            let center = pillCenter(lay, dock: dock, noteCount: noteCount)
            let slack = max(0, lay.cap - length) / 2
            start = min(max(start, center - length / 2 - slack), center - length / 2 + slack)
        }
        return min(max(10, start), max(10, lay.panelHeight - length - 10))
    }

    /// Metrics for the notes a deck is currently showing. The view draws from
    /// this and the controller hit-tests against it, so the two cannot disagree.
    static func layout(panelLength: CGFloat, edge: DeckEdge, active: [Note], showAll: Bool,
                       style: DeckStyle, menusEnd: CGFloat?) -> DeckLayout {
        let visible = showAll ? active : Array(active.prefix(Settings.fanLimit))
        if edge.isTop {
            return tray(panelLength: panelLength, notes: visible,
                        hasMore: active.count > Settings.fanLimit,
                        scrolls: showAll, style: style, menusEnd: menusEnd)
        }
        return layout(panelHeight: panelLength, count: max(1, visible.count),
                      hasMore: active.count > Settings.fanLimit, style: style,
                      longestLabel: visible.map { labelWidth($0.displayTitle) }.max() ?? 0)
    }

    static func pillHeight(noteCount: Int) -> CGFloat {
        let shown = min(noteCount, maxDashes)
        let n = max(1, shown + (noteCount > maxDashes ? 1 : 0))
        return pillPad * 2 + CGFloat(n) * dashHeight + CGFloat(n - 1) * dashGap
    }

    static func layout(panelHeight: CGFloat, count: Int, hasMore: Bool,
                       style: DeckStyle, longestLabel: CGFloat = 0) -> DeckLayout {
        let n = max(1, count)
        let cap = max(140, panelHeight - 76)
        switch style {
        case .compact:
            return DeckLayout(itemHeight: chipHeight, pitch: chipHeight + chipGap,
                              moreGap: chipGap, moreHeight: 22,
                              count: n, hasMore: hasMore, panelHeight: panelHeight, cap: cap)
        case .tabs:
            // The uncovered strip of each tab is sized to the longest label on the
            // deck, so titles read in full until they hit the cap and ellipsise.
            var pitch = min(pitchMax, max(pitchMin, longestLabel + labelPad))

            // Guard rail: on a short display, shrink rather than run off-screen.
            let reserved = hasMore ? moreTabHeight + tabGap : 0
            let budget = panelHeight * heightBudget - reserved
            if CGFloat(n) * pitch + tabLap > budget {
                pitch = max(pitchFloor, (budget - tabLap) / CGFloat(n))
            }
            return DeckLayout(itemHeight: pitch + tabLap, pitch: pitch,
                              moreGap: tabGap, moreHeight: moreTabHeight,
                              count: n, hasMore: hasMore, panelHeight: panelHeight, cap: cap)
        }
    }
}

// MARK: - Panel

/// Borderless floating panel. `canBecomeKey` must be overridden or the expanded
/// note silently refuses keystrokes.
final class DeckPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                   styleMask: [.borderless],
                   backing: .buffered,
                   defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false                 // shadows are drawn per-tab in SwiftUI
        isMovable = false
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    /// AppKit nudges windows clear of the menu bar; the deck decides for itself.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// `.statusBar` is required to draw over full-screen apps; `.floating` alone is not.
    func applyLevel(edge: DeckEdge) {
        // An auto-hiding menu bar slides down over the very strip a top deck
        // occupies, at the very moment the pointer arrives there. Below it, the
        // tabs would vanish as soon as they were reached for.
        let sharesMenuBarStrip = edge.isTop && Settings.menuBarAutoHides
        level = Settings.showOverFullScreen || sharesMenuBarStrip ? .statusBar : .floating
        // .fullScreenAuxiliary is what lets the panel join a full-screen space
        // at all — granting it unconditionally showed the deck over full-screen
        // apps with the setting off, just at a lower level (issue #27).
        var behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if Settings.showOverFullScreen { behavior.insert(.fullScreenAuxiliary) }
        collectionBehavior = behavior
    }
}

// MARK: - Tracking container

/// Owns the tracking area that drives pill → fan. Hit-testing is delegated to the
/// SwiftUI hosting view so empty regions stay click-through to the app underneath.
final class DeckContentView: NSView {
    weak var controller: DeckController?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self,
                                       userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { controller?.pointerEntered() }
    override func mouseExited(with event: NSEvent) { controller?.pointerExited() }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option), controller?.canBeginPillDrag == true {
            controller?.beginPillDrag(with: event)
            return
        }
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        controller?.showContextMenu(at: event)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit    // never swallow clicks on our own blank area
    }

    /// The deck is used while another app is frontmost, so a click must act on the
    /// first press rather than being eaten to activate the panel.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// SwiftUI host that also acts on the first click into an inactive panel, and lets
/// clicks on blank regions fall through to whatever is underneath.
final class DeckHostingView<Content: View>: NSHostingView<Content> {
    required init(rootView: Content) { super.init(rootView: rootView) }

    @MainActor @preconcurrency required dynamic init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option),
           let content = superview as? DeckContentView,
           content.controller?.canBeginPillDrag == true {
            content.controller?.beginPillDrag(with: event)
            return
        }
        super.mouseDown(with: event)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
