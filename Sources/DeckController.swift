import AppKit
import SwiftUI
import Combine

// MARK: - Deck state

enum DeckState: Equatable {
    case rest
    case fan
    case expanded(String)

    var rank: Int {
        switch self {
        case .rest: return 0
        case .fan: return 1
        case .expanded: return 2
        }
    }
    var expandedID: String? {
        if case .expanded(let id) = self { return id }
        return nil
    }
}

final class DeckModel: ObservableObject {
    @Published var state: DeckState = .rest
    @Published var showAll = false          // "+N more" opened into a scrolling list
    @Published var findQuery: String?       // nil = find bar hidden
    /// One-shot intent set only by New Note; reopening a note still focuses its body.
    @Published var titleFocusNoteID: String?
    @Published var revealTick = 0           // bumped to restage the fan animation

    /// Owns the NSTextView of the open note so ⌘F can drive it.
    let bridge = EditorBridge()

    /// The deck shows tabs in every state except rest.
    var fanVisible: Bool { state != .rest }

    // Mirrored from Settings so SwiftUI re-renders when a preference flips.
    @Published var style: DeckStyle = Settings.deckStyle
    @Published var alwaysShown: Bool = Settings.deckAlwaysShown
    @Published var pillHidden: Bool = Settings.deckPillHidden
    /// DeckGeom reads the scale straight from Settings; this mirror exists purely
    /// so a change to it invalidates the views that measure against it.
    @Published var scale: Double = Settings.deckScale
    @Published var dock: DeckDock
    var edge: DeckEdge { dock.edge }
    var keptOpen: Bool { alwaysShown || dock.keepOpen }
    private let displayID: CGDirectDisplayID
    /// Transparent strip above a top deck: the camera housing on a notched
    /// display. The panel covers it so the pointer wakes the deck there too.
    @Published var topInset: CGFloat = 0
    @Published var fontSize: Double = Settings.noteFontSize
    @Published var markdown: Bool = Settings.markdownStyling
    @Published var noteSize = Settings.noteSize
    @Published var openOnHover: Bool = Settings.openOnHover
    @Published var tabPreview: Bool = Settings.tabPreview
    /// Set while a tab is being dragged. The deck must not tidy itself away
    /// mid-drag just because the pointer strayed out of the edge strip.
    @Published var isDragging = false
    /// The note mid-way off the deck: its in-deck sheet hides while the
    /// floating panel tracks the pointer, but the view stays in the hierarchy —
    /// removing it would kill the very drag gesture steering the detach.
    @Published var detachingID: String?
    /// Where the preview card is, from the panel's top left, while one is up. Not
    /// published: only the controller's hit-testing reads it.
    var previewFrame: CGRect?
    var previewShowing: Bool { previewFrame != nil }
    /// The note's extent along the edge at the moment it opened. Its position is
    /// anchored from this and nothing else — recomputing it from a size that
    /// changes mid-resize makes the note jump the instant the drag ends.
    @Published var openedLength: CGFloat = 0
    /// The note's offset along the edge at the moment it opened. Anchored so title
    /// edits and autosaves while typing never make the open note jump or flicker.
    @Published var openedStart: CGFloat?
    @Published var openedStartNoteID: String?

    func forgetOpenedPosition() {
        openedLength = DeckGeom.noteLength(edge)
        openedStart = nil
        openedStartNoteID = nil
    }

    init(displayID: CGDirectDisplayID) {
        self.displayID = displayID
        dock = Settings.dock(for: displayID)
        openedLength = DeckGeom.noteLength(dock.edge)
    }

    func syncPreferences() {
        style = Settings.deckStyle
        alwaysShown = Settings.deckAlwaysShown
        pillHidden = Settings.deckPillHidden
        scale = Settings.deckScale
        let saved = Settings.dock(for: displayID)
        if dock != saved {
            dock = saved
            forgetOpenedPosition()      // measured from the old position
        }
        fontSize = Settings.noteFontSize
        markdown = Settings.markdownStyling
        noteSize = Settings.noteSize
        openOnHover = Settings.openOnHover
        tabPreview = Settings.tabPreview
    }
}

// MARK: - Controller

/// One deck per physical display. Keyed by CGDirectDisplayID because NSScreen
/// instances are replaced wholesale on display reconfiguration.
final class DeckController: NSObject {
    let displayID: CGDirectDisplayID
    let model: DeckModel

    private let panel = DeckPanel()
    private var hosting: DeckHostingView<DeckRootView>!
    private var container: DeckContentView!
    private var keyMonitor: Any?
    private var outsideMonitor: Any?
    private var wheelMonitor: Any?
    private var topRowMonitor: Any?
    private var idleTimer: Timer?
    private var lastActivity = Date()
    private var lastPointer = NSEvent.mouseLocation
    private var exitWork: DispatchWorkItem?     // debounced pointer-exit check
    private var shrinkWork: DispatchWorkItem?   // delayed panel shrink after collapse
    private var pendingStateWork: DispatchWorkItem?
    private var focusGeneration = 0
    private var previousApplication: NSRunningApplication?
    private var bag = Set<AnyCancellable>()

    weak var manager: DeckManager?

    /// Where the deck sits when nothing is happening: the pill, or the tabs
    /// themselves once the user has asked for them to stay put.
    private var restingState: DeckState { model.keptOpen ? .fan : .rest }

    /// The tray's pin. Pinning is for this display alone; unpinning also has to
    /// clear the general preference, or the button would do nothing.
    func toggleKeepOpen() {
        let keep = !model.keptOpen
        var dock = Settings.dock(for: displayID)
        dock.keepOpen = keep
        Settings.setDock(dock, for: displayID)
        if !keep { Settings.deckAlwaysShown = false }
        (NSApp.delegate as? AppDelegate)?.refreshDecks()
        SettingsWindow.shared.syncPreferences()
    }

    var screen: NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }
    }

    init(displayID: CGDirectDisplayID) {
        self.displayID = displayID
        model = DeckModel(displayID: displayID)
        super.init()
        panel.applyLevel(edge: model.edge)

        container = DeckContentView()
        container.controller = self
        container.autoresizingMask = [.width, .height]

        hosting = DeckHostingView(rootView: DeckRootView(deck: model, controller: self))
        hosting.autoresizingMask = [.width, .height]
        hosting.frame = container.bounds
        container.addSubview(hosting)

        panel.contentView = container
        model.state = restingState
        layout()
        panel.orderFrontRegardless()

        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.sidewaysScroll(event) ?? event
        }

        topRowMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            self?.forwardTopRowClick()
        }

        // Pill height tracks the note count.
        NoteStore.shared.$notes
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.model.state == .rest else { return }
                self.layout()
            }
            .store(in: &bag)
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
        if let topRowMonitor { NSEvent.removeMonitor(topRowMonitor) }
        idleTimer?.invalidate()
        panel.orderOut(nil)
    }

    /// The full list runs sideways along the top, and a plain mouse wheel only
    /// turns vertically — without this the tabs past the end are unreachable.
    private func sidewaysScroll(_ event: NSEvent) -> NSEvent? {
        guard event.window === panel, model.edge.isTop, model.showAll, model.state == .fan,
              !pointerOnPreview,        // a long note scrolls down, not sideways
              abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX),
              let cg = event.cgEvent?.copy() else { return nil }
        noteActivity()
        let axes: [(CGEventField, CGEventField)] = [
            (.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2),
            (.scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2),
            (.scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2)]
        // Read everything first: writing the coarse delta rewrites the finer ones.
        let deltas = axes.map { cg.getDoubleValueField($0.0) }
        for (axis, delta) in zip(axes, deltas) {
            cg.setDoubleValueField(axis.1, value: delta)
            cg.setDoubleValueField(axis.0, value: 0)
        }
        return NSEvent(cgEvent: cg)
    }

    /// With an auto-hiding menu bar, macOS keeps the topmost row of pixels for
    /// itself: no window gets a click there, at any level. It is also exactly
    /// where a pointer thrown at the top of the screen comes to rest, so such a
    /// click is replayed one point lower, where the tray can have it.
    private func forwardTopRowClick() {
        guard model.edge.isTop, model.topInset == 0, model.state == .fan, !model.isDragging,
              pointerInHotZone else { return }
        let p = NSEvent.mouseLocation
        guard p.y > panel.frame.maxY - 1 else { return }
        let point = NSPoint(x: p.x - panel.frame.minX, y: panel.frame.height - 2)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else { return }
            panel.sendEvent(event)
        }
    }

    // MARK: Layout

    func layout() { layout(for: model.state) }

    func layout(for state: DeckState) {
        guard let screen else { return }
        let edge = model.edge
        let inset = edge.isTop ? Self.topDock(on: screen).inset : 0
        if model.topInset != inset { model.topInset = inset }

        let frame: NSRect
        switch state {
        case .rest:
            frame = Self.restFrame(on: screen, dock: model.dock)
        case .fan, .expanded:
            let full = screen.frame
            let vis = screen.visibleFrame
            if edge.isTop {
                let h = DeckGeom.expandedHeight + inset
                frame = NSRect(x: vis.minX, y: Self.topDock(on: screen).y - h,
                               width: vis.width, height: h)
                break
            }
            // Same width for both. Resizing the panel as a note opens makes the
            // window resize and SwiftUI's relayout land in different frames, and
            // for one frame the deck draws against the panel's far edge — which
            // looks exactly like the note flying in from mid-screen.
            // Width follows the note's live size, so a resize drag does not have
            // to round-trip through UserDefaults to widen the panel.
            let w = DeckGeom.expandedWidth
            frame = NSRect(x: edge == .right ? full.maxX - w : full.minX,
                           y: vis.minY, width: w, height: vis.height)
        }
        panel.setFrame(frame, display: true, animate: false)
    }

    /// Where a top deck's panel begins, and how much of it to leave blank.
    ///
    /// Under a permanent menu bar the deck hangs just below it. With an auto-hiding
    /// one it uses the real top of the screen, so throwing the pointer upwards
    /// always lands on it — less the camera strip, which nothing can be drawn in.
    private static func topDock(on screen: NSScreen) -> (y: CGFloat, inset: CGFloat) {
        Settings.menuBarAutoHides
            ? (screen.frame.maxY, screen.safeAreaInsets.top)
            : (screen.visibleFrame.maxY, 0)
    }

    /// The dormant panel, which is also the detection strip: the pill is drawn at
    /// the edge and the rest of the depth is transparent and click-through.
    private static func restFrame(on screen: NSScreen, dock: DeckDock) -> NSRect {
        let edge = dock.edge
        let full = screen.frame
        let vis = screen.visibleFrame
        let count = NoteStore.shared.active.count
        let length = DeckGeom.pillHeight(noteCount: max(1, count))
        let depth = max(DeckGeom.pillWidth + 2, CGFloat(Settings.edgeWidth))
        let start = DeckGeom.pillStart(dock, panelLength: edge.isTop ? vis.width : vis.height,
                                       noteCount: count)
        switch edge {
        case .top:
            let top = topDock(on: screen)
            return NSRect(x: round(vis.minX + start), y: top.y - top.inset - depth,
                          width: length, height: depth + top.inset)
        case .left, .right:
            return NSRect(x: edge == .right ? full.maxX - depth : full.minX,
                          y: round(vis.maxY - start - length), width: depth, height: length)
        }
    }

    func refreshLevel() {
        panel.applyLevel(edge: model.edge)
        panel.orderFrontRegardless()
    }

    // MARK: Transitions

    private func setState(_ new: DeckState) {
        let old = model.state
        guard old != new else { return }
        focusGeneration &+= 1
        pendingStateWork?.cancel()
        pendingStateWork = nil
        shrinkWork?.cancel(); shrinkWork = nil
        DeckLog.line("setState \(old) -> \(new)  panel=\(Int(panel.frame.width))x\(Int(panel.frame.height))")

        if new.rank >= old.rank {
            layout(for: new)
            if new == .fan {
                model.state = new
                model.revealTick &+= 1
            } else if old == .rest, !pointerInHotZone {
                // A hotkey opened this note — the pointer is nowhere near the
                // deck and nobody is watching the edge choreography. The staged
                // passes below assume an on-screen, settled panel; fired into a
                // fresh resize on another space they stall mid-flight and leave
                // the note stuck invisible at its transition's start, with its
                // tab poking through the screen edge (issue #27). Show the note
                // outright instead.
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { model.state = new }
            } else {
                // The panel has to be its final size *and rendered* before the note
                // animates in. `main.async` is not enough — SwiftUI coalesces the
                // resize and the state change into one pass, and then animates the
                // container's width, dragging the whole deck across the screen with
                // it. Two display frames of delay keeps them in separate passes.
                let stateGeneration = focusGeneration
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.focusGeneration == stateGeneration else { return }
                    self.pendingStateWork = nil
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                        self.model.state = new
                    }
                }
                pendingStateWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0 / 60.0,
                                               execute: work)
            }
        } else {
            // Let the exit animation play at full size, then shrink the panel.
            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                self.model.state = new
            }
            let leftDeck = !pointerInHotZone
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                DeckLog.line("shrink fires; state=\(self.model.state)")
                self.shrinkWork = nil
                self.layout()
                // A pointer that came back while the deck was folding away never
                // left the full-size panel, so no "entered" event is coming and
                // the pill would sit dead under it. Only for a pointer that had
                // really left, or a deck that tidied itself away would reopen.
                if leftDeck, self.model.state == .rest, !self.model.isDragging,
                   NSMouseInRect(NSEvent.mouseLocation, self.panel.frame, false) {
                    self.pointerEntered()
                }
            }
            shrinkWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }

        noteActivity()
        if new.expandedID != nil {
            installKeyMonitor(); installOutsideMonitor()
        } else {
            removeKeyMonitor(); removeOutsideMonitor()
        }
        // A deck that is already at rest has nothing to tidy away, so the poll
        // only runs above the resting state — with the tabs kept open, that means
        // it runs for an open note and not for the fan.
        if new.rank > restingState.rank { startIdleWatch() } else { stopIdleWatch() }
        if new == restingState { model.showAll = false; model.findQuery = nil }
    }

    /// Anything the user does keeps the deck awake.
    func noteActivity() { lastActivity = Date() }

    private var isSavingMarkdown = false

    func prepareForMarkdownSave() {
        isSavingMarkdown = true
        // Let AppKit finish the current edit before opening a modal dialog.
        panel.makeFirstResponder(nil)
    }

    func finishMarkdownSave() {
        isSavingMarkdown = false
        noteActivity()
        activateEditingPanel()
        model.bridge.focusText()
    }

    /// A deck left untouched tidies itself away: the fan after a few seconds, an
    /// open note after a minute. Polling the pointer avoids needing mouse-moved
    /// events (and the permissions that can come with watching them globally).
    private func startIdleWatch() {
        guard idleTimer == nil else { return }
        lastActivity = Date()
        lastPointer = NSEvent.mouseLocation
        idleTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.isSavingMarkdown { self.lastActivity = Date(); return }
            // A note is a frame or two from opening. Clicking a preview card takes
            // the card away first, which leaves the pointer outside the deck —
            // folding now would cancel the very note that was asked for.
            if self.pendingStateWork != nil { return }
            let now = NSEvent.mouseLocation
            // The panel is wider than the deck, so the tracking area cannot tell us
            // the pointer has left the tabs; compare against the strip instead.
            if self.model.state == .fan, !self.model.isDragging,
               !self.pointerInHotZone {
                self.collapse(); return
            }
            if self.model.isDragging { self.lastActivity = Date(); return }
            if abs(now.x - self.lastPointer.x) > 2 || abs(now.y - self.lastPointer.y) > 2 {
                self.lastPointer = now
                self.lastActivity = Date()
            }
            let idle = Date().timeIntervalSince(self.lastActivity)
            switch self.model.state {
            // Reading a card is a still pointer too; give it as long as a note.
            case .fan where idle > (self.model.previewShowing ? Settings.noteIdleTimeout
                                                               : Settings.fanIdleTimeout):
                self.collapse()
            case .expanded where idle > Settings.noteIdleTimeout && !self.openNoteIsPinned:
                self.dismiss()
            default: break
            }
        }
    }

    private func stopIdleWatch() {
        idleTimer?.invalidate()
        idleTimer = nil
    }

    func pointerEntered() {
        // Folding away, the panel is still full size for a moment. Only the pill
        // may wake the deck then, not the clear space around it.
        if model.state == .rest, shrinkWork != nil, let screen,
           !NSMouseInRect(NSEvent.mouseLocation,
                          Self.restFrame(on: screen, dock: model.dock), false) { return }
        noteActivity()
        exitWork?.cancel(); exitWork = nil
        shrinkWork?.cancel(); shrinkWork = nil
        DeckLog.line("pointerEntered state=\(model.state) panel=\(Int(panel.frame.width))")
        guard !NSEvent.modifierFlags.contains(.option) else { return }
        guard model.state == .rest else { layout(); return }
        if model.edge.isTop { MenuBarSpace.shared.refresh() }
        manager?.deckDidActivate(self)
        setState(.fan)
    }

    /// Whether an ⌥-click should pick the deck up. "Keep the deck open" makes
    /// the fan the resting state, and the pill is then never the thing on screen
    /// to grab — without this the two preferences cancel each other out.
    var canBeginPillDrag: Bool { model.state == restingState }

    /// Interactive drag triggered when clicking the pill with ⌥ Option held.
    /// Moves the pill across screens and snaps to the nearest edge (left, right or top), following the cursor along it.
    func beginPillDrag(with initialEvent: NSEvent) {
        exitWork?.cancel(); exitWork = nil
        shrinkWork?.cancel(); shrinkWork = nil

        if model.state != .rest {
            setState(.rest)
            // setState queues a shrink back to the *old* position; left alone it
            // would yank the pill out from under the pointer mid-drag.
            shrinkWork?.cancel(); shrinkWork = nil
        }

        model.isDragging = true
        noteActivity()
        NSCursor.closedHand.push()

        defer {
            NSCursor.pop()
            model.isDragging = false
            refreshLevel()
        }

        var targetScreen: NSScreen = self.screen ?? NSScreen.main ?? NSScreen.screens.first!
        var dock = model.dock

        let mask: NSEvent.EventTypeMask = [.leftMouseDragged, .leftMouseUp, .flagsChanged]

        while true {
            // A nested modal loop on the main thread: waiting on .distantFuture
            // wedges the whole app if the mouse-up is ever delivered elsewhere,
            // so poll and check the button instead.
            guard let event = NSApp.nextEvent(matching: mask,
                                              until: Date(timeIntervalSinceNow: 0.1),
                                              inMode: .eventTracking, dequeue: true) else {
                if NSEvent.pressedMouseButtons & 1 == 0 { break }
                continue
            }
            if event.type == .leftMouseUp {
                break
            }

            let p = NSEvent.mouseLocation
            if let s = NSScreen.containing(p) { targetScreen = s }

            let full = targetScreen.frame
            let vis = targetScreen.visibleFrame
            dock.edge = Self.nearestEdge(to: p, in: full, current: dock.edge)

            let length = DeckGeom.pillHeight(noteCount: max(1, NoteStore.shared.active.count))
            if dock.edge.isTop {
                dock.x = min(max((p.x - length / 2 - vis.minX) / max(1, vis.width - length), 0), 1)
                // Dead centre is the spot worth hitting, and hard to hit by hand.
                if abs(dock.x - 0.5) * vis.width < 16 { dock.x = 0.5 }
            } else {
                dock.y = min(max((p.y - length / 2 - vis.minY) / max(1, vis.height - length), 0), 1)
            }
            // The pill turns on its side with the edge, so the view has to follow
            // the drag as well as the panel.
            if model.dock != dock { model.dock = dock; model.forgetOpenedPosition() }
            let inset = dock.edge.isTop ? Self.topDock(on: targetScreen).inset : 0
            if model.topInset != inset { model.topInset = inset }
            panel.setFrame(Self.restFrame(on: targetScreen, dock: dock), display: true, animate: false)
        }

        // The display it was dropped on takes the new position; under "All
        // Displays" this deck then goes back to its own.
        if let id = (targetScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value {
            Settings.setDock(dock, for: id)
        }
        // Only follow the drag across displays when the deck is already pinned to
        // one. Doing it under "All Displays" would take the deck off every other
        // screen as a side effect of nudging the pill up a bit.
        if Settings.displayTarget != "all",
           let id = (targetScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value {
            Settings.displayTarget = "id:\(id)"
        }
        (NSApp.delegate as? AppDelegate)?.refreshDecks()
        SettingsWindow.shared.syncPreferences()
    }

    /// The closest of the three edges, favouring the one the pill is already on so
    /// it does not flip back and forth in a corner.
    static func nearestEdge(to p: NSPoint, in full: NSRect, current: DeckEdge) -> DeckEdge {
        func distance(_ e: DeckEdge) -> CGFloat {
            switch e {
            case .left: return p.x - full.minX
            case .right: return full.maxX - p.x
            case .top: return full.maxY - p.y
            }
        }
        let best = DeckEdge.allCases.min { distance($0) < distance($1) } ?? current
        return distance(best) + 40 < distance(current) ? best : current
    }

    /// The panel is wide enough to hold an open note, but the deck itself only
    /// occupies the strip against the screen edge — that strip is what "leaving
    /// the deck" means. A preview card counts too; see `pointerInHotZone`.
    private var hotZone: NSRect {
        let f = panel.frame
        var depth = DeckGeom.fanWidth + 20
        switch model.edge {
        case .left:  return NSRect(x: f.minX, y: f.minY, width: depth, height: f.height)
        case .right: return NSRect(x: f.maxX - depth, y: f.minY, width: depth, height: f.height)
        case .top:
            depth = max(depth, DeckGeom.depth(.top) + 24)
            // Unlike a side, the top of the screen is busy: tab bars, toolbars,
            // menus. Only the stretch the tabs cover counts, or the deck would
            // hang open while the pointer works somewhere else entirely.
            depth += model.topInset
            let active = NoteStore.shared.active
            let lay = DeckGeom.layout(panelLength: f.width, edge: .top, active: active,
                                      showAll: model.showAll, style: model.style,
                                      menusEnd: menusEnd)
            let start = DeckGeom.fanStart(lay, dock: model.dock, noteCount: active.count)
            let length = min(lay.stackHeight, lay.cap)
            return NSRect(x: f.minX + start - 24, y: f.maxY - depth, width: length + 48, height: depth)
        }
    }

    /// Only when the deck really lies over the menu bar: under a permanent one, or
    /// below a camera strip, there are no menus to keep clear of.
    var menusEnd: CGFloat? {
        Settings.menuBarAutoHides && model.topInset == 0 ? MenuBarSpace.shared.menusEnd : nil
    }

    /// `NSMouseInRect`, not `contains`: a pointer pushed against the top of the
    /// screen reports y == maxY, which `contains` counts as outside. The deck
    /// would fold away under a pointer resting exactly where it belongs.
    var pointerInHotZone: Bool {
        let p = NSEvent.mouseLocation
        return NSMouseInRect(p, hotZone, false) || pointerOnPreview
    }

    /// Over the card, or in the gap between it and its tab.
    private var pointerOnPreview: Bool {
        guard let card = model.previewFrame else { return false }
        let f = panel.frame, p = NSEvent.mouseLocation
        return card.insetBy(dx: -14, dy: -14).contains(CGPoint(x: p.x - f.minX, y: f.maxY - p.y))
    }

    /// Pointer position along the docked edge, in the panel's own coordinates.
    var pointerAlongEdge: CGFloat {
        let p = NSEvent.mouseLocation
        return model.edge.isTop ? p.x - panel.frame.minX : panel.frame.maxY - p.y
    }

    func pointerExited() {
        guard model.state == .fan, restingState != .fan else { return }   // an open note stays open until Esc
        // Tracking areas fire spuriously across a resize, so confirm the pointer really left.
        exitWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.model.state == .fan, !self.model.isDragging,
                  self.pendingStateWork == nil else { return }
            if !self.pointerInHotZone {
                DeckLog.line("pointerExited confirmed")
                self.setState(self.restingState)
            }
        }
        exitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// Open the note in the deck. ⌘K, ⌃J/⌃K all land on this — caret at the
    /// end of the note, scroll view following. The "stay where you were"
    /// behaviour was tried and abandoned: a caret at location 0 on an
    /// already-scrolled-to-top view is invisible to the user, and the panel
    /// being non-activating meant there was no obvious visual feedback that
    /// the new note had actually loaded.
    func expand(_ id: String, focusTitle: Bool = false, at word: String? = nil) {
        noteActivity()
        model.titleFocusNoteID = focusTitle ? id : nil
        // Already floating somewhere on the screen — focus it there instead of
        // opening the same body in two editors.
        if StickyBoard.shared.isPosted(id) {
            NotyDiag.log("expand \(id.prefix(6)) routed to posted note")
            StickyBoard.shared.reveal(id, at: word); return
        }
        model.bridge.landOn = word
        if model.state.expandedID == id {
            if focusTitle { _ = model.bridge.focusTitle(for: id) }
            else { model.bridge.focusText() }
            return
        }
        model.forgetOpenedPosition()
        manager?.deckDidActivate(self)
        setState(.expanded(id))
        let requestGeneration = focusGeneration
        Settings.lastOpenedNoteID = id
        if !NSApp.isActive,
           let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost != NSRunningApplication.current {
            previousApplication = frontmost
        }
        // Explicitly reactivate Noty and promote the panel before scheduling
        // editor focus. This is required because the deck is an accessory app
        // and the SwiftUI editor mounts asynchronously.
        activateEditingPanel()
        NotyDiag.log("expand panelKey=\(self.panel.isKeyWindow) appActive=\(NSApp.isActive) target=\(id.prefix(6)) focusTitle=\(focusTitle)")
        // The SwiftUI pass that builds the text view is asynchronous — by the
        // time the text view exists, the panel may or may not be the key window,
        // and vice versa. Poll until both are true; give up after ~1.3 s so a
        // stuck window does not hang the runloop.
        scheduleFocusOnKey(for: id, generation: requestGeneration)
    }

    /// ⌘K has to land the caret at the end of the note without a click. The
    /// panel becoming key and the text view being built are independent
    /// async events; this retries until both have happened, then hands focus
    /// to the editor bridge. 80 frames ≈ 1.3 s covers the slowest SwiftUI
    /// pass on first launch and is short enough that a stuck window does
    /// not leave the user waiting.
    private func scheduleFocusOnKey(for targetID: String,
                                    generation: Int,
                                    attempts: Int = 80) {
        // A newer navigation request owns the editor now. Any delayed poll
        // belonging to an older request must become a no-op.
        guard generation == focusGeneration else { return }

        // Re-assert the whole chain on every poll instead of waiting for a
        // one-shot `makeKey()` call to win the accessory-app timing race.
        if !panel.isKeyWindow {
            activateEditingPanel()
        }

        // A new note's title is a separate native control. It must not wait
        // for the much heavier Markdown body to finish mounting.
        if model.state.expandedID == targetID,
           model.titleFocusNoteID == targetID,
           model.bridge.focusTitle(for: targetID) {
            model.titleFocusNoteID = nil
            return
        }

        let tv = model.bridge.textView
        let targetBody = NoteStore.shared.note(id: targetID).map { Tasks.toMarkdown($0.body) }
        if let tv,
           model.state.expandedID == targetID,
           model.bridge.noteID == targetID,
           tv.string == targetBody,
           tv.window?.isKeyWindow == true {
            NotyDiag.log("focus ready after \(80 - attempts) polls target=\(targetID.prefix(6)) tvLen=\(tv.string.utf16.count)")
            if model.titleFocusNoteID != targetID {
                model.bridge.focusText()
                return
            }
        }
        guard attempts > 0 else {
            NotyDiag.log("focus gave up tv=\(tv == nil ? "nil" : "ok") panelKey=\(self.panel.isKeyWindow)")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60.0) { [weak self] in
            self?.scheduleFocusOnKey(for: targetID,
                                     generation: generation,
                                     attempts: attempts - 1)
        }
    }

    private func activateEditingPanel() {
        // The running-application API promotes all windows, while NSApp's
        // activation call brings an accessory app to the foreground.
        _ = NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate(ignoringOtherApps: true)
        panel.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        panel.makeKey()
    }

    // MARK: Quick navigation (⌘K, ⌃J/⌃K)

    /// ⌘K lands on the note the user last had open. If that note is gone
    /// (archived, deleted), fall back to the most recently modified active
    /// note. If the store is empty, fall through to `newNote()` so the hotkey
    /// still does *something* useful the first time the app runs.
    func openMostRecent() {
        let active = NoteStore.shared.active
        if let lastID = Settings.lastOpenedNoteID,
           let remembered = active.first(where: { $0.id == lastID }) {
            expand(remembered.id)
        } else if let first = active.first {
            expand(first.id)
        } else {
            (NSApp.delegate as? AppDelegate)?.newNote()
        }
    }

    /// Step to the next or previous note in `NoteStore.active`. The list is
    /// sorted newest-first, so +1 is "older" and -1 is "newer". Wraps in both
    /// directions — pausing at the oldest means pressing ↓ does nothing, and
    /// a notes stack small enough to memorise wants the round trip. Browses
    /// only: each navigation pass focuses the new note and places the caret at
    /// the end once its editor has finished mounting.
    func cycleNote(by delta: Int) {
        // Posted notes are already in view, and opening one would only go there.
        let active = NoteStore.shared.active.filter { !StickyBoard.shared.isPosted($0.id) }
        guard !active.isEmpty else { return }
        let count = active.count
        let current = active.firstIndex { $0.id == model.state.expandedID }
        let idx: Int
        if let current {
            // Two modulos handle negative deltas correctly: Swift's % keeps
            // the sign of the dividend, so a single (-1) % count returns -1.
            idx = ((current + delta) % count + count) % count
        } else if delta > 0 {
            idx = 0
        } else {
            idx = count - 1
        }
        NotyDiag.log("cycle delta=\(delta) cur=\(current ?? -1) -> idx=\(idx) of \(count) id=\(active[idx].id.prefix(6))")
        expand(active[idx].id)
    }

    /// Closing a note steps back to the deck — the tabs stay where they were.
    /// Only leaving the deck entirely puts it back to sleep.
    func collapse(reason: String = #function) {
        NotyDiag.log("collapse reason=\(reason) state=\(self.model.state) event=\(NSApp.currentEvent?.type.rawValue ?? 0)")
        model.forgetOpenedPosition()
        if model.state.expandedID != nil {
            setState(.fan)
            returnFocusToPreviousApplication()
            // The expanded key monitor is removed by setState, so Esc no longer
            // leaks into the editor after the note has closed.
        } else {
            setState(restingState)
        }
    }

    /// True while the open note is pinned — it should survive anything the user
    /// did not aim at it.
    private var openNoteIsPinned: Bool {
        guard let id = model.state.expandedID else { return false }
        return NoteStore.shared.note(id: id)?.pinned ?? false
    }

    /// The open note crossed the detach threshold: the board takes it from its
    /// place on screen, so the paper continues under the cursor.
    func detachExpandedNote(at pointer: NSPoint) {
        guard let id = model.state.expandedID else { return }
        model.detachingID = id
        StickyBoard.shared.tear(id, from: openNoteFrame ?? panel.frame, pointer: pointer)
    }

    /// Mouse released: the note lives on the screen now, the deck steps back.
    func finishDetach() {
        let id = model.detachingID
        model.detachingID = nil
        setState(.fan)
        if let id { StickyBoard.shared.drop(id, at: NSEvent.mouseLocation) }
    }

    /// From the keyboard or a menu: straight to a free place on this screen.
    func post(_ id: String) {
        guard let screen else { return }
        let source = model.state.expandedID == id ? openNoteFrame : nil
        if source != nil {
            model.detachingID = id
            model.forgetOpenedPosition()
            setState(restingState)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                if self?.model.detachingID == id { self?.model.detachingID = nil }
            }
        }
        StickyBoard.shared.post(id, from: source ?? StickyBoard.deckSpot(on: screen, size: CGSize(width: 180, height: 120)),
                                on: screen)
    }

    /// Dismiss the whole deck, note and tabs together.
    func dismiss(reason: String = #function) {
        NotyDiag.log("dismiss reason=\(reason) state=\(self.model.state)")
        let wasExpanded = model.state.expandedID != nil
        setState(restingState)
        if wasExpanded { returnFocusToPreviousApplication() }
    }

    private func returnFocusToPreviousApplication() {
        guard let application = previousApplication,
              application != NSRunningApplication.current else { return }
        previousApplication = nil
        _ = application.activate(options: [.activateAllWindows])
    }

    func collapseToRest() { setState(restingState) }

    /// Adopt a change to the preference: fan out, or fall back to the pill once
    /// the pointer is off the deck. Called after Settings writes it.
    func applyRestingState() {
        switch model.state {
        case .rest where restingState == .fan:
            setState(.fan)
        case .fan where restingState == .fan:
            stopIdleWatch()     // nothing left to tidy away to
        case .fan where restingState == .rest:
            // The pointer may still be on the deck, and yanking the tabs out from
            // under it reads as a glitch. Restart the idle poll instead and let it
            // fold the deck away the moment the pointer leaves — without this the
            // fan stays stuck open, because the poll is not running while the deck
            // is at its resting state.
            if pointerInHotZone { startIdleWatch() }
            else { setState(.rest) }
        default:
            break
        }
    }

    // MARK: Key handling for the expanded note

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  !self.isSavingMarkdown,
                  let id = self.model.state.expandedID,
                  self.panel.isKeyWindow else { return event }
            self.noteActivity()

            // Esc closes the card even while a slash picker or find bar is open.
            let isBareEscape = event.keyCode == 53 && event.modifierFlags.intersection(
                [.control, .command, .option, .shift]).isEmpty
            if isBareEscape || Settings.scClose.matches(event) {
                self.model.findQuery = nil
                self.collapse()
                return nil
            }

            // Control+J/K follow Vim's down/up direction for note navigation.
            // Bare arrows pass through to NSTextView for movement inside text.
            let navigationModifiers = event.modifierFlags.intersection(
                [.control, .command, .option, .shift])
            if navigationModifiers == .control {
                if event.keyCode == 38 { self.cycleNote(by: -1); return nil } // ⌃J: newer/up
                if event.keyCode == 40 { self.cycleNote(by: 1); return nil }  // ⌃K: older/down
            }
            if Settings.scArchiveNote.matches(event) {
                NoteStore.shared.setArchived(id: id, true); self.collapse(); return nil
            }
            if Settings.scDelete.matches(event) {
                NoteStore.shared.delete(id: id); self.collapse(); return nil
            }
            if Settings.scTear.matches(event) {
                self.post(id); return nil
            }
            if Settings.scFind.matches(event) {
                self.model.findQuery = self.model.findQuery == nil ? "" : nil; return nil
            }
            if Settings.scTask.matches(event) {
                self.model.bridge.toggleTaskLine(); return nil
            }
            if Settings.scPin.matches(event) {
                NoteStore.shared.togglePin(id: id); return nil
            }
            if Settings.scColour.matches(event) {
                NoteStore.shared.cycleColor(id: id); return nil
            }
            if Settings.scBigger.matches(event) {
                (NSApp.delegate as? AppDelegate)?.stepFontSize(by: 1.5); return nil
            }
            if Settings.scSmaller.matches(event) {
                (NSApp.delegate as? AppDelegate)?.stepFontSize(by: -1.5); return nil
            }
            return event
        }
    }

    /// A click in any other app dismisses the open note. Mouse-only global
    /// monitors need no Accessibility permission.
    private func installOutsideMonitor() {
        guard outsideMonitor == nil else { return }
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(
            // Decide on release so pressing a screenshot thumbnail or Finder
            // image can begin a drag without dismissing its destination note.
            matching: [.leftMouseUp, .rightMouseUp]) { [weak self] _ in
            guard let self, let targetID = self.model.state.expandedID,
                  !self.isSavingMarkdown,
                  !self.openNoteIsPinned else { return }
            let generation = self.focusGeneration
            let point = NSEvent.mouseLocation
            // The panel has transparent margins. Only the visible note owns
            // its clicks; its native title must never count as an outside tap.
            guard !self.openNoteContains(point) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.focusGeneration == generation,
                      !self.isSavingMarkdown,
                      self.model.state.expandedID == targetID,
                      !self.openNoteIsPinned, !self.openNoteContains(point) else { return }
                self.dismiss(reason: "outside click")
            }
        }
    }

    private func openNoteContains(_ point: NSPoint) -> Bool {
        guard model.state.expandedID != nil else { return false }
        // During the opening transition, before SwiftUI publishes its anchor,
        // conservatively protect the panel until the note geometry is known.
        return NSMouseInRect(point, openNoteFrame ?? panel.frame, false)
    }

    /// The open note on screen, once it is known.
    private var openNoteFrame: NSRect? {
        guard let id = model.state.expandedID, model.openedStartNoteID == id,
              let start = model.openedStart else { return nil }
        let size = model.noteSize
        let frame = panel.frame
        let origin: NSPoint
        switch model.edge {
        case .left:  origin = NSPoint(x: frame.minX, y: frame.maxY - start - size.height)
        case .right: origin = NSPoint(x: frame.maxX - size.width, y: frame.maxY - start - size.height)
        case .top:   origin = NSPoint(x: frame.minX + start,
                                      y: frame.maxY - model.topInset - DeckGeom.noteGap - size.height)
        }
        return NSRect(origin: origin, size: size)
    }

    private func removeOutsideMonitor() {
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        outsideMonitor = nil
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    // MARK: Context menu

    func showContextMenu(at event: NSEvent) {
        let menu = NSMenu()
        menu.addItem(withTitle: L10n.text("menu.new_note"), action: #selector(AppDelegate.newNote), keyEquivalent: "")
        menu.addItem(withTitle: L10n.text("menu.all_notes"), action: #selector(AppDelegate.openAllNotes), keyEquivalent: "")
        menu.addItem(withTitle: L10n.text("menu.archive"), action: #selector(AppDelegate.openArchive), keyEquivalent: "")
        menu.addItem(withTitle: L10n.text("library.trash"), action: #selector(AppDelegate.openTrash), keyEquivalent: "")
        menu.addItem(withTitle: L10n.text("search.title"), action: #selector(AppDelegate.openSearch), keyEquivalent: "")
        menu.addItem(.separator())

        let overFS = NSMenuItem(title: L10n.text("menu.show_over_fullscreen"),
                                action: #selector(AppDelegate.toggleOverFullScreen), keyEquivalent: "")
        overFS.state = Settings.showOverFullScreen ? .on : .off
        menu.addItem(overFS)

        let styleItem = NSMenuItem(title: L10n.text("menu.deck_style"), action: nil, keyEquivalent: "")
        let styleMenu = NSMenu()
        for s in DeckStyle.allCases {
            let it = NSMenuItem(title: s.title, action: #selector(AppDelegate.setDeckStyle(_:)), keyEquivalent: "")
            it.representedObject = s.rawValue
            it.state = Settings.deckStyle == s ? .on : .off
            styleMenu.addItem(it)
        }
        styleItem.submenu = styleMenu
        menu.addItem(styleItem)

        let fontItem = NSMenuItem(title: L10n.text("menu.note_font"), action: nil, keyEquivalent: "")
        let fontMenu = NSMenu()
        for f in Ink.faces {
            let it = NSMenuItem(title: f.localizedName, action: #selector(AppDelegate.setNoteFont(_:)),
                                keyEquivalent: "")
            it.representedObject = f.body
            it.state = Ink.face.body == f.body ? .on : .off
            fontMenu.addItem(it)
        }
        fontItem.submenu = fontMenu
        menu.addItem(fontItem)

        let textItem = NSMenuItem(title: L10n.text("menu.text_size"), action: nil, keyEquivalent: "")
        let textMenu = NSMenu()
        for entry in Settings.fontSizes {
            let it = NSMenuItem(title: L10n.text(entry.nameKey), action: #selector(AppDelegate.setFontSize(_:)),
                                keyEquivalent: "")
            it.representedObject = entry.size
            it.state = abs(Settings.noteFontSize - entry.size) < 0.01 ? .on : .off
            textMenu.addItem(it)
        }
        textItem.submenu = textMenu
        menu.addItem(textItem)

        let sizeItem = NSMenuItem(title: L10n.text("menu.deck_size"), action: nil, keyEquivalent: "")
        let sizeMenu = NSMenu()
        for entry in Settings.deckSizes {
            let it = NSMenuItem(title: L10n.text(entry.nameKey), action: #selector(AppDelegate.setDeckScale(_:)),
                                keyEquivalent: "")
            it.representedObject = entry.scale
            it.state = abs(Settings.deckScale - entry.scale) < 0.01 ? .on : .off
            sizeMenu.addItem(it)
        }
        sizeItem.submenu = sizeMenu
        menu.addItem(sizeItem)

        let keepOpen = NSMenuItem(title: L10n.text("menu.keep_deck_open"),
                                  action: #selector(AppDelegate.toggleDeckAlwaysShown), keyEquivalent: "")
        keepOpen.state = Settings.deckAlwaysShown ? .on : .off
        menu.addItem(keepOpen)

        let edgeItem = NSMenuItem(title: L10n.text("menu.dock_edge"), action: nil, keyEquivalent: "")
        let edgeMenu = NSMenu()
        for edge in DeckEdge.allCases {
            let it = NSMenuItem(title: edge.title, action: #selector(AppDelegate.setDeckEdge(_:)),
                                keyEquivalent: "")
            it.representedObject = [NSNumber(value: displayID), edge.rawValue] as [Any]
            it.state = model.edge == edge ? .on : .off
            edgeMenu.addItem(it)
        }
        edgeItem.submenu = edgeMenu
        menu.addItem(edgeItem)

        if NSScreen.screens.count > 1 {
            let displayItem = NSMenuItem(title: L10n.text("menu.display"), action: nil, keyEquivalent: "")
            let displayMenu = NSMenu()

            let allItem = NSMenuItem(title: L10n.text("display.all"), action: #selector(AppDelegate.setDisplayTarget(_:)), keyEquivalent: "")
            allItem.representedObject = "all"
            allItem.state = Settings.displayTarget == "all" ? .on : .off
            displayMenu.addItem(allItem)

            let mainItem = NSMenuItem(title: L10n.text("display.main"), action: #selector(AppDelegate.setDisplayTarget(_:)), keyEquivalent: "")
            mainItem.representedObject = "main"
            mainItem.state = Settings.displayTarget == "main" ? .on : .off
            displayMenu.addItem(mainItem)

            displayMenu.addItem(.separator())

            for screen in NSScreen.screens {
                guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { continue }
                let name = screen.localizedName
                let title = screen == NSScreen.main ? L10n.format("display.named_main", name) : name
                let it = NSMenuItem(title: title, action: #selector(AppDelegate.setDisplayTarget(_:)), keyEquivalent: "")
                it.representedObject = "id:\(id)"
                it.state = Settings.displayTarget == "id:\(id)" ? .on : .off
                displayMenu.addItem(it)
            }
            displayItem.submenu = displayMenu
            menu.addItem(displayItem)
        }

        let updates = NSMenuItem(title: L10n.text("menu.check_for_updates"),
                                 action: #selector(AppDelegate.checkForUpdates), keyEquivalent: "")
        menu.addItem(updates)

        let autoUpdate = NSMenuItem(title: L10n.text("menu.check_automatically"),
                                    action: #selector(AppDelegate.toggleAutoUpdates), keyEquivalent: "")
        autoUpdate.state = Updater.shared.automaticallyChecks ? .on : .off
        autoUpdate.isEnabled = Updater.available
        menu.addItem(autoUpdate)
        menu.addItem(.separator())

        let login = NSMenuItem(title: L10n.text("menu.launch_at_login"),
                               action: #selector(AppDelegate.toggleLaunchAtLogin), keyEquivalent: "")
        login.state = Settings.launchAtLogin ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())

        let exportItem = NSMenuItem(title: L10n.text("menu.export"), action: nil, keyEquivalent: "")
        let exportMenu = NSMenu()
        exportMenu.addItem(withTitle: L10n.text("export.markdown_per_note"),
                           action: #selector(AppDelegate.exportMarkdown), keyEquivalent: "")
        exportMenu.addItem(withTitle: L10n.text("export.plain_per_note"),
                           action: #selector(AppDelegate.exportPlainText), keyEquivalent: "")
        exportMenu.addItem(withTitle: L10n.text("export.single_document"),
                           action: #selector(AppDelegate.exportSingleFile), keyEquivalent: "")
        exportMenu.addItem(withTitle: L10n.text("export.sticky_archive"),
                           action: #selector(AppDelegate.exportStickies), keyEquivalent: "")
        exportItem.submenu = exportMenu
        menu.addItem(exportItem)
        menu.addItem(withTitle: L10n.text("menu.import"), action: #selector(AppDelegate.importStickies), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.text("menu.settings"), action: #selector(AppDelegate.openSettings), keyEquivalent: "")
        menu.addItem(withTitle: L10n.text("menu.quit"), action: #selector(AppDelegate.quit), keyEquivalent: "")

        for item in menu.items where item.action != nil {
            item.target = NSApp.delegate
        }
        NSMenu.popUpContextMenu(menu, with: event, for: container)
    }
}

extension NSScreen {
    /// The screen under a pointer location, including one held against its top
    /// edge (see `pointerInHotZone`).
    static func containing(_ p: NSPoint) -> NSScreen? {
        screens.first { NSMouseInRect(p, $0.frame, false) }
    }
}

// MARK: - Manager

/// Keeps one deck alive per targeted display and rebuilds the set when displays or settings change.
final class DeckManager {
    private(set) var decks: [CGDirectDisplayID: DeckController] = [:]

    init() {
        rebuild()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { [weak self] _ in self?.rebuild() }
    }

    private func targetDisplayIDs() -> Set<CGDirectDisplayID> {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return [] }

        let screenMap: [CGDirectDisplayID: NSScreen] = Dictionary(uniqueKeysWithValues: screens.compactMap { s in
            guard let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { return nil }
            return (id, s)
        })

        let mainID: CGDirectDisplayID = {
            if let main = NSScreen.main,
               let id = (main.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value {
                return id
            }
            return screenMap.keys.first ?? CGMainDisplayID()
        }()

        let target = Settings.displayTarget
        if target == "all" {
            return Set(screenMap.keys)
        } else if target == "main" {
            return [mainID]
        } else if target.hasPrefix("id:"), let id = UInt32(target.dropFirst(3)) {
            if screenMap.keys.contains(id) {
                return [id]
            } else {
                return [mainID]
            }
        }
        return Set(screenMap.keys)
    }

    func rebuild() {
        let targetIDs = targetDisplayIDs()
        for id in Array(decks.keys) where !targetIDs.contains(id) {
            decks.removeValue(forKey: id)
        }
        for id in targetIDs where decks[id] == nil {
            let d = DeckController(displayID: id)
            d.manager = self
            decks[id] = d
        }
        decks.values.forEach { $0.layout() }
    }

    /// Only one deck is open at a time — the one the pointer entered.
    func deckDidActivate(_ active: DeckController) {
        for d in decks.values where d !== active { d.collapseToRest() }
    }

    func refreshAll() {
        rebuild()
        decks.values.forEach {
            $0.model.syncPreferences(); $0.refreshLevel(); $0.layout(); $0.applyRestingState()
        }
    }

    /// Within a tray's depth of where a deck is docked.
    func isOverDeck(_ p: NSPoint) -> Bool {
        decks.values.contains { deck in
            guard let screen = deck.screen, NSMouseInRect(p, screen.frame, false) else { return false }
            let spot = StickyBoard.deckSpot(on: screen, size: .zero)
            let depth = DeckGeom.depth(deck.model.edge) + 6
            switch deck.model.edge {
            case .top:   return p.y > spot.minY - depth - deck.model.topInset && abs(p.x - spot.minX) < 260
            case .left:  return p.x < spot.minX + depth && abs(p.y - spot.minY) < 260
            case .right: return p.x > spot.minX - depth && abs(p.y - spot.minY) < 260
            }
        }
    }

    /// Deck on the screen holding the pointer, else the first available deck.
    var focused: DeckController? {
        if let s = NSScreen.containing(NSEvent.mouseLocation),
           let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
           let deck = decks[id] {
            return deck
        }
        return decks.values.first
    }
}
