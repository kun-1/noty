import AppKit
import Combine
import SwiftUI

/// Notes torn off the deck and stuck to the screen. As many as you like; each
/// stays where it was put, across relaunches and monitors coming and going, until
/// it is sent back to the deck.
final class StickyBoard: NSObject, ObservableObject {
    static let shared = StickyBoard()

    /// Which notes are out, for the deck to mark.
    @Published private(set) var posted: Set<String> = []
    private(set) var isHidden = false
    private var lastToggle = Date.distantPast

    /// Most recently used last.
    private var stickies: [Sticky] = []
    private var keyMonitor: Any?
    private var cancellables: Set<AnyCancellable> = []
    private var screenWork: DispatchWorkItem?
    /// Where typing goes back to on Esc.
    private var previousApp: NSRunningApplication?

    /// True when a point is over a deck; dropping a note there puts it back.
    var isOverDeck: (NSPoint) -> Bool = { _ in false }

    private override init() {
        super.init()
        if let front = NSWorkspace.shared.frontmostApplication, front != .current { previousApp = front }
        NoteStore.shared.$notes.receive(on: RunLoop.main).sink { [weak self] notes in
            // A note deleted or archived elsewhere has nothing left to show.
            let alive = Set(notes.filter { !$0.archived }.map(\.id))
            self?.stickies.filter { !alive.contains($0.id) }.forEach { self?.remove($0, home: false) }
        }.store(in: &cancellables)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if let app, app != .current { self?.previousApp = app }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            // Docking a laptop reports several times over; wait for the last.
            self?.screenWork?.cancel()
            let work = DispatchWorkItem { self?.screensChanged() }
            self?.screenWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let sticky = self.keySticky else { return event }
            return self.handle(event, in: sticky) ? nil : event
        }
    }

    func isPosted(_ id: String) -> Bool { posted.contains(id) }
    func sticky(_ id: String) -> Sticky? { stickies.first { $0.id == id } }
    private var keySticky: Sticky? { stickies.first { $0.panel.isKeyWindow } }

    // MARK: Tearing off

    /// Mid-drag, the moment a note comes away. It grows out of `source` under the
    /// pointer; `drag` steers it until `drop`.
    func tear(_ id: String, from source: CGRect, pointer: NSPoint) {
        if isHidden { showAll() }
        let sticky = self.sticky(id) ?? add(id, frame: source)
        sticky.tear(from: source, pointer: pointer)
    }

    func drag(_ id: String, to pointer: NSPoint) { sticky(id)?.drag(to: pointer) }

    func drop(_ id: String, at pointer: NSPoint, focus: Bool = true) {
        guard let sticky = sticky(id) else { return }
        sticky.endDrag()
        if isOverDeck(pointer) { remove(sticky, home: true); return }
        sticky.settle(at: landing(of: sticky))
        save()
        if focus { self.focus(sticky) }
    }

    /// Without the mouse: straight from `source` to the first free place.
    func post(_ id: String, from source: CGRect, on screen: NSScreen) {
        guard sticky(id) == nil else { reveal(id); return }
        if isHidden { showAll() }
        let sticky = add(id, frame: source)
        sticky.settle(at: slot(Settings.floatingNoteSize, on: screen, except: sticky))
        save()
        focus(sticky)
    }

    /// The note is already out: bring it to the user rather than open it twice.
    func reveal(_ id: String, at word: String? = nil) {
        guard let sticky = sticky(id) else { return }
        sticky.model.bridge.landOn = word
        if isHidden { showAll() }
        focus(sticky)
        sticky.model.pulse += 1
    }

    func sendHome(_ id: String) { sticky(id).map { remove($0, home: true) } }

    /// Where a dragged note would come to rest if let go now.
    func landing(of sticky: Sticky) -> CGRect {
        let frame = CGRect(origin: sticky.spot.origin, size: sticky.spot.size)
        guard let screen = NSScreen.containing(sticky.pointer, orNearest: frame) else { return frame }
        return StickyLayout.snap(frame, in: screen.visibleFrame, others: others(than: sticky))
    }

    private func add(_ id: String, frame: CGRect, onTop: Bool = true, rolledFrom: Double? = nil) -> Sticky {
        let sticky = Sticky(id: id, frame: frame, onTop: onTop, rolledFrom: rolledFrom.map { CGFloat($0) }, board: self)
        stickies.append(sticky)
        posted.insert(id)
        return sticky
    }

    private func remove(_ sticky: Sticky, home: Bool) {
        let wasKey = sticky.panel.isKeyWindow
        stickies.removeAll { $0 === sticky }
        posted.remove(sticky.id)
        sticky.leave(home: home)
        save()
        if wasKey { returnFocus() }
    }

    private func others(than sticky: Sticky?) -> [CGRect] {
        stickies.filter { $0 !== sticky }.map(\.rest)
    }

    private func slot(_ size: CGSize, on screen: NSScreen, except: Sticky?) -> CGRect {
        let edge = Settings.dock(for: screen.displayID).edge
        let inset = DeckGeom.depth(edge) + 6
        return StickyLayout.freeSlot(size, in: screen.visibleFrame, others: others(than: except),
                                     leftInset: edge == .left ? inset : 0, rightInset: edge == .right ? inset : 0)
    }

    // MARK: Showing and hiding

    /// The one global shortcut: come here, and put away. With nothing out yet it
    /// posts the note last used, so it always has something to answer with.
    func toggleAll() {
        // A held key repeats, and each repeat is a fresh press to Carbon.
        guard Date().timeIntervalSince(lastToggle) > 0.35 else { return }
        lastToggle = Date()
        if stickies.isEmpty {
            let active = NoteStore.shared.active
            guard let note = active.first(where: { $0.id == Settings.lastOpenedNoteID }) ?? active.first,
                  let screen = NSScreen.containing(NSEvent.mouseLocation) ?? NSScreen.main else { return }
            post(note.id, from: Self.deckSpot(on: screen, size: CGSize(width: 180, height: 120)), on: screen)
        } else if let key = keySticky, !isHidden {
            if key.returnTo != nil { returnFocus() } else { hideAll() }
        } else {
            if isHidden { showAll() } else { stickies.forEach { $0.panel.orderFrontRegardless() } }
            stickies.last.map(summon)
        }
    }

    /// Focus a note where the user is: from another display it flies over, and goes
    /// back to its own place on Esc.
    private func summon(_ sticky: Sticky) {
        if let here = NSScreen.containing(NSEvent.mouseLocation),
           let there = NSScreen.containing(CGPoint(x: sticky.rest.midX, y: sticky.rest.midY), orNearest: sticky.rest),
           here != there {
            sticky.setRolled(false)
            sticky.visit(slot(sticky.rest.size, on: here, except: sticky))
        }
        focus(sticky)
    }

    /// The note in use: the last one typed in, clicked or torn off.
    var currentID: String? { stickies.last?.id }

    func flash(_ id: String) { sticky(id)?.model.pulse += 1 }

    /// Clicking into a note makes it the current one too.
    func didBecomeKey(_ sticky: Sticky) {
        guard stickies.last !== sticky, stickies.contains(where: { $0 === sticky }) else { return }
        stickies.removeAll { $0 === sticky }
        stickies.append(sticky)
    }

    private func hideAll() {
        isHidden = true
        returnFocus()
        stickies.forEach { $0.setHidden(true) }
    }

    private func showAll() {
        isHidden = false
        stickies.forEach { $0.setHidden(false) }
    }

    // MARK: Keyboard

    private func focus(_ sticky: Sticky) {
        if let front = NSWorkspace.shared.frontmostApplication, front != .current { previousApp = front }
        stickies.removeAll { $0 === sticky }
        stickies.append(sticky)
        sticky.focus()
    }

    /// Hand the keyboard back without moving anything.
    private func returnFocus() {
        keySticky?.goBack()
        if NSApp.isActive, let previousApp, !previousApp.isTerminated {
            NSApp.yieldActivation(to: previousApp)
            _ = previousApp.activate(from: .current, options: [])
        }
        // A panel that took the keyboard without activating Noty only gives it up
        // by leaving the screen; this puts it straight back.
        if let panel = keySticky?.panel {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
    }

    /// Only ever called while a posted note has the keyboard, so none of these can
    /// get in the way of another app.
    private func handle(_ event: NSEvent, in sticky: Sticky) -> Bool {
        // Esc and arrows belong to the input method while it is composing.
        if (sticky.panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        let mods = event.modifierFlags.intersection([.control, .command, .option, .shift])
        if event.keyCode == 53, mods.isEmpty { returnFocus(); return true }
        if mods == [.control, .command] {
            let direction: StickyLayout.Direction
            switch event.keyCode {
            case 123: direction = .left
            case 124: direction = .right
            case 125: direction = .down
            case 126: direction = .up
            default: return false
            }
            move(sticky, direction)
            return true
        }
        if mods == .control, event.keyCode == 38 || event.keyCode == 40 {
            cycle(from: sticky, by: event.keyCode == 40 ? 1 : -1)
            return true
        }
        if mods == .command, event.keyCode == 46 {
            // Rolled up there is nothing to type in, so the keyboard goes back too.
            sticky.setRolled(true)
            returnFocus()
        } else if Settings.scTear.matches(event) || (mods == .command && event.keyCode == 13) {
            remove(sticky, home: true)
        } else if Settings.scTask.matches(event) {
            sticky.model.bridge.toggleTaskLine()
        } else if Settings.scPin.matches(event) {
            setOnTop(sticky, !sticky.model.onTop)
        } else if Settings.scColour.matches(event) {
            NoteStore.shared.cycleColor(id: sticky.id)
        } else if Settings.scArchiveNote.matches(event) {
            NoteStore.shared.setArchived(id: sticky.id, true)
        } else if Settings.scDelete.matches(event) {
            NoteStore.shared.delete(id: sticky.id)
        } else if Settings.scBigger.matches(event) {
            (NSApp.delegate as? AppDelegate)?.stepFontSize(by: 1.5)
        } else if Settings.scSmaller.matches(event) {
            (NSApp.delegate as? AppDelegate)?.stepFontSize(by: -1.5)
        } else {
            return false
        }
        return true
    }

    /// In reading order, top to bottom and right to left, as they are dealt out.
    private func cycle(from sticky: Sticky, by delta: Int) {
        let ordered = stickies.sorted {
            abs($0.rest.midX - $1.rest.midX) > 60 ? $0.rest.midX > $1.rest.midX : $0.rest.midY > $1.rest.midY
        }
        guard ordered.count > 1, let i = ordered.firstIndex(where: { $0 === sticky }) else { return }
        let next = ordered[(i + delta + ordered.count) % ordered.count]
        focus(next)
        next.model.pulse += 1
    }

    func move(_ sticky: Sticky, _ direction: StickyLayout.Direction) {
        guard let screen = NSScreen.containing(sticky.rest.center, orNearest: sticky.rest) else { return }
        let others = others(than: sticky)
        if let next = StickyLayout.step(sticky.rest, direction, in: screen.visibleFrame, others: others) {
            sticky.settle(at: next)
        } else if let screen = neighbour(of: screen, direction) {
            // Off the edge, onto the display next to it.
            let area = screen.visibleFrame
            var r = sticky.rest
            switch direction {
            case .left:  r.origin.x = area.maxX
            case .right: r.origin.x = area.minX - r.width
            case .up:    r.origin.y = area.minY - r.height
            case .down:  r.origin.y = area.maxY
            }
            r = StickyLayout.clamp(r, to: area)
            if others.contains(where: { $0.intersects(r) }) { r = slot(r.size, on: screen, except: sticky) }
            sticky.settle(at: r)
        } else { return }
        save()
    }

    private func neighbour(of screen: NSScreen, _ direction: StickyLayout.Direction) -> NSScreen? {
        let f = screen.frame
        return NSScreen.screens.first { s in
            guard s != screen else { return false }
            switch direction {
            case .left:  return abs(s.frame.maxX - f.minX) < 2
            case .right: return abs(s.frame.minX - f.maxX) < 2
            case .up:    return abs(s.frame.minY - f.maxY) < 2
            case .down:  return abs(s.frame.maxY - f.minY) < 2
            }
        }
    }

    func setOnTop(_ sticky: Sticky, _ onTop: Bool) {
        sticky.model.onTop = onTop
        sticky.applyLevel()
        save()
    }

    func refresh() { stickies.forEach { $0.applyLevel(); $0.model.objectWillChange.send() } }

    // MARK: Remembering

    /// Kept relative to a display, by its lasting identity: a note put on the
    /// monitor at the desk goes back there when the laptop does.
    struct Place: Codable, Equatable {
        var id: String
        var display: String
        var x: Double, y: Double, width: Double, height: Double
        var onTop: Bool
        /// Its full height, while it is rolled up.
        var rolledFrom: Double?
    }

    func save() {
        Settings.stickies = stickies.map(\.place)
    }

    func restore() {
        for place in Settings.stickies where sticky(place.id) == nil {
            guard let note = NoteStore.shared.note(id: place.id), !note.archived else { continue }
            let size = CGSize(width: place.width, height: place.height)
            let sticky = add(place.id, frame: CGRect(origin: .zero, size: size), onTop: place.onTop,
                             rolledFrom: place.rolledFrom)
            sticky.home = place
            sticky.jump(to: frame(for: place, sticky))
            sticky.setHidden(false)
        }
    }

    private func frame(for place: Place, _ sticky: Sticky) -> CGRect {
        let size = CGSize(width: place.width, height: place.height)
        if let screen = NSScreen.screens.first(where: { Settings.displayKey($0.displayID) == place.display }) {
            let area = screen.frame
            return StickyLayout.clamp(CGRect(origin: CGPoint(x: area.minX + place.x, y: area.maxY - place.y - size.height),
                                             size: size), to: screen.visibleFrame)
        }
        // Its display is away: somewhere visible for now, its own place not forgotten.
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return sticky.rest }
        return slot(size, on: screen, except: sticky)
    }

    private func screensChanged() {
        for sticky in stickies { sticky.jump(to: frame(for: sticky.place, sticky)) }
    }

    /// Where the deck rests on a screen, which is where notes come from and go to.
    static func deckSpot(on screen: NSScreen, size: CGSize) -> CGRect {
        let dock = Settings.dock(for: screen.displayID), f = screen.frame
        let r: CGPoint
        switch dock.edge {
        case .top:   r = CGPoint(x: f.minX + dock.x * f.width - size.width / 2, y: f.maxY - size.height)
        case .left:  r = CGPoint(x: f.minX, y: f.minY + dock.y * f.height - size.height / 2)
        case .right: r = CGPoint(x: f.maxX - size.width, y: f.minY + dock.y * f.height - size.height / 2)
        }
        return CGRect(origin: r, size: size)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }

    static func containing(_ point: NSPoint, orNearest rect: CGRect) -> NSScreen? {
        containing(point) ?? screens.max {
            let a = $0.frame.intersection(rect), b = $1.frame.intersection(rect)
            return a.width * a.height < b.width * b.height
        }
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

// MARK: - One note

final class StickyModel: ObservableObject {
    let bridge = EditorBridge()
    @Published var onTop: Bool
    @Published var overDeck = false
    @Published var rolled = false
    /// Bumped to say "here I am".
    @Published var pulse = 0
    init(onTop: Bool) { self.onTop = onTop }
}

final class Sticky: NSObject, NSWindowDelegate {
    let id: String
    let panel: NSPanel
    let model: StickyModel
    /// Where it belongs, whatever an animation is doing at the moment.
    private(set) var rest: CGRect
    /// Its place on a display that may be unplugged right now.
    var home: StickyBoard.Place?
    /// Where it came from while it is visiting another display.
    private(set) var returnTo: CGRect?
    private var fullHeight: CGFloat = 260
    /// Where the drag has it, at full size.
    private(set) var spot: CGRect = .zero

    private unowned let board: StickyBoard
    private var spring: RectSpring
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    /// Where in the note it was grabbed, as a fraction, so it stays under the
    /// pointer while its size is still changing. Nil when not being dragged.
    private var grab: CGPoint?
    private(set) var pointer = NSPoint.zero

    init(id: String, frame: CGRect, onTop: Bool, rolledFrom full: CGFloat?, board: StickyBoard) {
        self.id = id
        self.board = board
        rest = frame
        spring = RectSpring(frame, target: frame)
        model = StickyModel(onTop: onTop)
        // .resizable on a borderless window turns every edge and corner into a
        // native live-resize band, cursors included.
        panel = StickyPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel, .resizable],
                            backing: .buffered, defer: false)
        super.init()
        if let full { fullHeight = full; model.rolled = true }
        limitSize()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.delegate = self
        panel.contentView = StickyHostingView(rootView: StickyView(noteID: id, model: model, sticky: self))
        applyLevel()
    }

    var place: StickyBoard.Place {
        if let home { return home }
        let screen = NSScreen.containing(CGPoint(x: rest.midX, y: rest.midY), orNearest: rest)
        let f = screen?.frame ?? .zero
        return .init(id: id, display: Settings.displayKey(screen?.displayID ?? CGMainDisplayID()),
                     x: rest.minX - f.minX, y: f.maxY - rest.maxY, width: rest.width, height: rest.height,
                     onTop: model.onTop, rolledFrom: model.rolled ? fullHeight : nil)
    }

    /// Kept above other windows, or an ordinary window that work can cover. A drag
    /// is always above: it must not slip beneath the deck it is leaving.
    func applyLevel() {
        panel.level = model.onTop || grab != nil ? .floating : .normal
        panel.collectionBehavior = Settings.showOverFullScreen ? [.canJoinAllSpaces, .fullScreenAuxiliary]
                                                               : [.canJoinAllSpaces, .fullScreenNone]
        home?.onTop = model.onTop
    }

    // MARK: Dragging

    func tear(from source: CGRect, pointer: NSPoint) {
        let size = board.isPosted(id) && panel.isVisible ? rest.size : Settings.floatingNoteSize
        // Held by its top strip, however small the thing it came off.
        grab = CGPoint(x: min(max((pointer.x - source.minX) / max(1, source.width), 0.08), 0.92),
                       y: 1 - 10 / size.height)
        self.pointer = pointer
        spring.jump(to: held(CGSize(width: max(source.width, size.width * 0.55),
                                    height: max(source.height, size.height * 0.55))))
        spring.damping = 0.86
        spring.target = held(size)
        spot = spring.target
        panel.setFrame(spring.value, display: false)
        applyLevel()
        fadeIn()
        run()
    }

    /// Picked up again by its strip.
    func beginDrag(at pointer: NSPoint) {
        let f = panel.frame
        grab = CGPoint(x: (pointer.x - f.minX) / f.width, y: (pointer.y - f.minY) / f.height)
        self.pointer = pointer
        spring.jump(to: f)
        spring.target = held(rest.size)
        applyLevel()
        panel.orderFrontRegardless()
        if f.size != rest.size { run() }
    }

    var isDragging: Bool { grab != nil }

    func drag(to pointer: NSPoint) {
        guard grab != nil else { return }
        self.pointer = pointer
        spot = held(spring.target.size)
        // The pointer leads directly; only the size is on a spring.
        panel.setFrameOrigin(held(panel.frame.size).origin)
        let over = board.isOverDeck(pointer)
        if model.overDeck != over { model.overDeck = over }
        let landing = board.landing(of: self)
        LandingMark.shared.show(over || abs(landing.minX - spot.minX) + abs(landing.minY - spot.minY) < 3 ? nil : landing,
                                color: NoteStore.shared.note(id: id)?.palette, below: panel)
    }

    func endDrag() {
        spring.jump(to: panel.frame)
        grab = nil
        model.overDeck = false
        LandingMark.shared.show(nil, color: nil, below: panel)
        applyLevel()
    }

    private func held(_ size: CGSize) -> CGRect {
        let g = grab ?? CGPoint(x: 0.5, y: 0.5)
        return CGRect(x: pointer.x - g.x * size.width, y: pointer.y - g.y * size.height,
                      width: size.width, height: size.height)
    }

    private static func aligned(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX.rounded(), y: r.minY.rounded(), width: r.width.rounded(), height: r.height.rounded())
    }

    // MARK: Visiting

    /// Come over to another display for a moment. Its own place is kept, both for
    /// going back and for the next launch.
    func visit(_ frame: CGRect) {
        let origin = returnTo ?? rest, kept = place
        settle(at: frame)
        returnTo = origin
        home = kept
    }

    func goBack() {
        guard let returnTo else { return }
        settle(at: returnTo)
    }

    // MARK: Rolling up

    /// Down to its title, and back. The top edge stays where it is.
    func setRolled(_ rolled: Bool) {
        guard rolled != model.rolled else { return }
        if rolled { fullHeight = rest.height }
        model.rolled = rolled
        let height = rolled ? StickyView.rolledHeight : max(fullHeight, Settings.floatingNoteMinimum.height)
        limitSize()
        var r = rest
        r.origin.y = rest.maxY - height
        r.size.height = height
        if !rolled, let area = NSScreen.containing(CGPoint(x: rest.midX, y: rest.midY), orNearest: rest)?.visibleFrame {
            r = StickyLayout.clamp(r, to: area)
        }
        settle(at: r)
        spring.damping = 0.9
        board.save()
    }

    private func limitSize() {
        let least = Settings.floatingNoteMinimum
        panel.minSize = NSSize(width: least.width, height: model.rolled ? StickyView.rolledHeight : least.height)
        panel.maxSize = NSSize(width: 4000, height: model.rolled ? StickyView.rolledHeight : 4000)
    }

    // MARK: Motion

    /// Glide to a place and stay there.
    func settle(at frame: CGRect) {
        rest = Self.aligned(frame)
        home = nil
        returnTo = nil
        spring.damping = 0.76
        spring.target = rest
        if !panel.isVisible { panel.setFrame(spring.value, display: false); fadeIn() }
        run()
    }

    /// Be there already: relaunch, and displays coming and going.
    func jump(to frame: CGRect) {
        let kept = place
        rest = Self.aligned(frame)
        home = kept
        returnTo = nil
        stop()
        spring.jump(to: rest)
        panel.setFrame(rest, display: true)
    }

    private func fadeIn() {
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.14; panel.animator().alphaValue = 1 }
    }

    private func run() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            spring.jump(to: spring.target)
            panel.setFrame(grab == nil ? spring.value : held(spring.value.size), display: true)
            panel.invalidateShadow()
            return
        }
        guard link == nil else { return }
        lastTick = CACurrentMediaTime()
        let link = panel.displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func stop() { link?.invalidate(); link = nil }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        spring.advance(CGFloat(now - lastTick))
        lastTick = now
        let done = spring.isSettled
        if done { spring.jump(to: spring.target) }
        panel.setFrame(grab == nil ? spring.value : held(spring.value.size), display: true)
        if done { stop(); panel.invalidateShadow() }
    }

    func setHidden(_ hidden: Bool) {
        stop()
        spring.jump(to: rest)
        // A short slide towards the nearer side, enough to say where they went.
        let area = NSScreen.containing(CGPoint(x: rest.midX, y: rest.midY), orNearest: rest)?.frame ?? rest
        let away = rest.offsetBy(dx: rest.midX > area.midX ? 40 : -40, dy: 0)
        if !hidden {
            panel.setFrame(away, display: false)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = hidden ? 0.18 : 0.24
            ctx.timingFunction = CAMediaTimingFunction(name: hidden ? .easeIn : .easeOut)
            panel.animator().setFrame(hidden ? away : rest, display: true)
            panel.animator().alphaValue = hidden ? 0 : 1
        }, completionHandler: { [weak self] in
            guard let self, self.board.isHidden == hidden, hidden else { return }
            self.panel.orderOut(nil)
        })
    }

    /// Off the screen for good: back into the deck, or just gone.
    func leave(home: Bool) {
        stop()
        let panel = self.panel
        var target = panel.frame
        if home, let screen = NSScreen.containing(CGPoint(x: rest.midX, y: rest.midY), orNearest: rest) {
            target = StickyBoard.deckSpot(on: screen, size: CGSize(width: rest.width * 0.4, height: rest.height * 0.4))
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = home ? 0.30 : 0.16
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.8, 0.4)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: {
            panel.orderOut(nil)
            panel.contentView = nil      // ends the editor, which saves on the way out
        })
    }

    func focus(attempts: Int = 60) {
        setRolled(false)        // there is nowhere to type on a rolled-up note
        panel.orderFrontRegardless()
        panel.makeKey()
        focusBody(attempts: attempts)
    }

    /// The editor mounts a few frames after its window does.
    private func focusBody(attempts: Int) {
        if panel.isKeyWindow, model.bridge.textView?.window === panel { model.bridge.focusText(); return }
        guard attempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in
            self?.focusBody(attempts: attempts - 1)
        }
    }

    func windowDidBecomeKey(_ notification: Notification) { board.didBecomeKey(self) }

    func windowDidEndLiveResize(_ notification: Notification) {
        rest = panel.frame
        home = nil
        returnTo = nil
        spring.jump(to: rest)
        // Rolled up, only the width was really chosen.
        Settings.floatingNoteSize = CGSize(width: rest.width, height: model.rolled ? fullHeight : rest.height)
        board.save()
    }
}

/// Borderless panels refuse key status by default; a note that cannot be typed
/// into is a screenshot.
private final class StickyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    /// Going home to the top edge takes a note past the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class StickyHostingView: NSHostingView<StickyView> {
    /// The first press on a note in the background already picks it up.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The outline of where a dragged note will land.
private final class LandingMark {
    static let shared = LandingMark()
    private var panel: NSPanel?
    private var target: CGRect?

    func show(_ frame: CGRect?, color: NoteColor?, below: NSWindow) {
        guard frame != target else { return }
        let wasShowing = target != nil
        target = frame
        let panel = self.panel ?? make()
        self.panel = panel
        guard let frame else {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.12; panel.animator().alphaValue = 0 },
                                                 completionHandler: { [weak self] in
                if self?.target == nil { panel.orderOut(nil) }
            })
            return
        }
        if let color, let layer = panel.contentView?.layer {
            layer.backgroundColor = NSColor(color.chip).withAlphaComponent(0.35).cgColor
            layer.borderColor = NSColor(color.dash).withAlphaComponent(0.8).cgColor
        }
        if !wasShowing { panel.setFrame(frame.insetBy(dx: 10, dy: 10), display: false) }
        panel.level = below.level
        panel.order(.below, relativeTo: below.windowNumber)
        NSAnimationContext.runAnimationGroup {
            $0.duration = 0.16
            $0.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = 1
        }
    }

    private func make() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.alphaValue = 0
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let v = NSView()
        v.wantsLayer = true
        v.layer?.cornerRadius = StickyView.radius
        v.layer?.cornerCurve = .continuous
        v.layer?.borderWidth = 1.5
        p.contentView = v
        return p
    }
}

// MARK: - Paper

/// The note's paper, free of the deck. Same editor, same autosave; the coloured
/// strip it was torn off by is its handle.
struct StickyView: View {
    static let radius: CGFloat = 14
    static let stripHeight: CGFloat = 22
    static let titleHeight: CGFloat = 28
    static let rolledHeight = stripHeight + titleHeight

    let noteID: String
    @ObservedObject var model: StickyModel
    unowned let sticky: Sticky

    @ObservedObject private var store = NoteStore.shared
    @State private var text = ""
    @State private var title = ""
    @State private var savedBody: String?
    @State private var saveWork: DispatchWorkItem?
    @State private var titleSaveWork: DispatchWorkItem?
    @State private var hovering = false
    @State private var ring = false

    private var note: Note? { store.note(id: noteID) }

    var body: some View {
        if let note {
            let pal = note.palette
            let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
            VStack(spacing: 0) {
                strip(note, pal)
                NoteTitleField(text: $title, bridge: model.bridge, noteID: note.id,
                               fontSize: 12.5, ink: NSColor(pal.ink)) { flush() }
                    .padding(.horizontal, 12)
                    .frame(height: Self.titleHeight)
                NoteTextView(text: $text, ink: NSColor(pal.ink),
                             bridge: model.bridge, noteID: note.id, autofocus: false,
                             fontSize: Settings.noteFontSize,
                             markdownEnabled: Settings.markdownStyling,
                             textDirection: note.textDirection,
                             styleToken: "\(note.color)|\(Settings.noteFontSize)|\(Settings.noteFontName)|\(Settings.markdownStyling)")
                    .frame(minHeight: 0)
                    .opacity(model.rolled ? 0 : 1)
            }
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .frame(maxWidth: .infinity)
            .background(pal.paper)
            .clipShape(shape)
            .overlay(shape.strokeBorder(ring ? pal.dash : pal.ink.opacity(0.14), lineWidth: ring ? 3 : 1))
            .opacity(model.overDeck ? 0.55 : 1)
            .animation(.easeOut(duration: 0.15), value: model.overDeck)
            .animation(.easeInOut(duration: 0.22), value: ring)
            .onHover { hovering = $0 }
            .onChange(of: model.pulse) { _, _ in
                ring = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { ring = false }
            }
            .onAppear { text = note.body; title = note.title; savedBody = note.body }
            .onChange(of: text) { _, value in scheduleSave(value) }
            .onChange(of: title) { _, value in
                titleSaveWork?.cancel()
                let work = DispatchWorkItem { NoteStore.shared.updateTitle(id: noteID, title: value) }
                titleSaveWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
            }
            // Ticked in the deck's preview, or the last keystrokes of the editor it
            // was torn from. Our own saves come back here too, and are not news.
            .onChange(of: note.body) { _, body in
                guard body != savedBody else { return }
                saveWork?.cancel()
                savedBody = body
                text = body
            }
            .onChange(of: note.title) { old, value in if title == old { title = value } }
            .onDisappear { flush() }
        }
    }

    private func strip(_ note: Note, _ pal: NoteColor) -> some View {
        ZStack {
            Rectangle().fill(pal.chip)
            Capsule().fill(pal.ink.opacity(0.28)).frame(width: 36, height: 4)
            HStack(spacing: 2) {
                Spacer()
                button(model.rolled ? "chevron.down" : "chevron.up", help: model.rolled ? "help.sticky_unroll" : "help.sticky_roll") {
                    sticky.setRolled(!model.rolled)
                }
                button(model.onTop ? "pin.fill" : "pin.slash", help: model.onTop ? "help.sticky_on_top" : "help.sticky_not_on_top") {
                    StickyBoard.shared.setOnTop(sticky, !model.onTop)
                }
                button("arrow.uturn.backward", help: "help.sticky_home") { StickyBoard.shared.sendHome(noteID) }
            }
            .padding(.trailing, 6)
            .foregroundStyle(pal.ink.opacity(0.7))
            .opacity(hovering ? 1 : 0)
            .animation(.easeOut(duration: 0.12), value: hovering)
        }
        .frame(height: Self.stripHeight)
        .contentShape(Rectangle())
        .contextMenu {
            Button(L10n.text("action.return_to_deck")) { StickyBoard.shared.sendHome(noteID) }
            Button(L10n.text("action.archive")) { NoteStore.shared.setArchived(id: noteID, true) }
            NoteColorMenu(note: note)
            Divider()
            Button(L10n.text("action.delete")) { NoteStore.shared.delete(id: noteID) }
        }
        .onTapGesture(count: 2) { sticky.setRolled(!model.rolled) }
        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { v in
                let p = NSEvent.mouseLocation
                // Held where it was pressed, not where the drag was noticed.
                if !sticky.isDragging {
                    let f = sticky.panel.frame     // not moved yet, so the press is where it was
                    sticky.beginDrag(at: NSPoint(x: f.minX + v.startLocation.x, y: f.maxY - v.startLocation.y))
                }
                sticky.drag(to: p)
            }
            .onEnded { _ in StickyBoard.shared.drop(noteID, at: NSEvent.mouseLocation, focus: false) })
    }

    private func button(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                .frame(width: 20, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.text(help))
        .accessibilityLabel(L10n.text(help))
    }

    private func scheduleSave(_ value: String) {
        let document = Note.splitDocumentTitle(title: title, body: value)
        if document.body != value {
            title = document.title
            text = document.body
            return
        }
        saveWork?.cancel()
        guard value != savedBody else { return }
        let work = DispatchWorkItem { save(value) }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func save(_ value: String) {
        savedBody = value
        NoteStore.shared.updateBody(id: noteID, body: value)
    }

    private func flush() {
        saveWork?.cancel()
        titleSaveWork?.cancel()
        NoteStore.shared.updateTitle(id: noteID, title: title)
        // Only what was typed here: the deck may have changed the note since.
        if text != savedBody { save(text) }
    }
}
