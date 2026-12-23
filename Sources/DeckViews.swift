import SwiftUI

// MARK: - Root

struct DeckRootView: View {
    @ObservedObject var deck: DeckModel
    unowned let controller: DeckController
    @ObservedObject var store = NoteStore.shared
    @ObservedObject private var menuBar = MenuBarSpace.shared

    private var edge: DeckEdge { deck.dock.edge }

    private var visible: [Note] {
        deck.showAll ? store.active : Array(store.active.prefix(Settings.fanLimit))
    }
    /// Notes beyond the first few, whether or not they are showing right now.
    private var hiddenCount: Int {
        max(0, store.active.count - Settings.fanLimit)
    }

    var body: some View {
        // The length comes from the live layout pass, not from a value cached on
        // the model. When the panel resizes, AppKit relays out the existing view
        // tree at the new size *before* SwiftUI re-evaluates this body; anything
        // computed from a stored length is stale for that frame, and the pill
        // drew with zero padding at the top corner of the screen.
        GeometryReader { geo in
            let length = max(1, edge.isTop ? geo.size.width : geo.size.height)
            let lay = DeckGeom.layout(panelLength: length, edge: edge, active: store.active,
                                      showAll: deck.showAll, style: deck.style,
                                      menusEnd: controller.menusEnd)

            ZStack(alignment: edge.origin) {

                if deck.fanVisible || length > lay.stackHeight {
                    let start = DeckGeom.fanStart(lay, dock: deck.dock, noteCount: store.active.count)
                    FanColumn(deck: deck, controller: controller,
                              notes: visible, hiddenCount: hiddenCount,
                              layout: lay, edge: edge, start: start)
                        .padding(edge.along, start)
                }

                PillView(notes: store.active, edge: edge)
                    .padding(edge.along, DeckGeom.pillStart(deck.dock, panelLength: length,
                                                            noteCount: store.active.count))
                    .padding(edge.docked, 1)
                    .opacity(deck.state == .rest && !deck.pillHidden ? 1 : 0)
                    .animation(.easeInOut(duration: 0.20).delay(deck.state == .rest ? 0.12 : 0), value: deck.state)

                // Declared last so it covers the deck, flush to the screen edge.
                if let id = deck.state.expandedID, let note = store.note(id: id) {
                    NoteEditorView(note: note, deck: deck, controller: controller, edge: edge)
                        .padding(edge.along, editorStart(lay, id: id))
                        .padding(edge.docked, DeckGeom.noteInset(edge))
                        .transition(.modifier(
                            active: NotePull(hidden: true, edge: edge),
                            identity: NotePull(hidden: false, edge: edge)))
                        .id(id)
                }
            }
            // A ZStack is only as wide as its widest child, so it has to be told to fill
            // the panel — otherwise the deck sits at the panel's left edge with a dead
            // gap against the screen. Filling from the parent's proposal (rather than a
            // measured width) keeps it pinned to the edge through a resize.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge.origin)
            // Under a notch the deck hangs from the bottom of the camera strip, and
            // the overdraw meant to run off screen has to be cut there instead.
            .mask {
                Rectangle()
                    .padding(.top, deck.topInset > 0 ? 0 : -60)
                    .padding([.horizontal, .bottom], -60)
            }
        }
        .padding(.top, deck.topInset)
        .animation(.spring(response: 0.30, dampingFraction: 0.9), value: deck.fanVisible)
        .animation(.easeInOut(duration: 0.22), value: deck.style)
    }

    /// Keep the open note level with its own tab, without letting it run off-screen.
    private func editorStart(_ lay: DeckLayout, id: String) -> CGFloat {
        if deck.openedStartNoteID == id, let start = deck.openedStart { return start }
        let idx = visible.firstIndex { $0.id == id } ?? 0
        let resolved = DeckGeom.noteStart(lay, dock: deck.dock, noteCount: store.active.count,
                                          index: idx, length: deck.openedLength)
        DispatchQueue.main.async {
            // A body pass from the outgoing note may run during a rapid switch.
            // Never let it overwrite the position cached for the incoming note.
            guard deck.state.expandedID == id, deck.dock.edge == edge else { return }
            deck.openedStart = resolved
            deck.openedStartNoteID = id
        }
        return resolved
    }
}

// MARK: - Pill (at rest)

struct PillView: View {
    let notes: [Note]
    let edge: DeckEdge
    @Environment(\.colorScheme) private var systemScheme

    private var shown: [Note] { Array(notes.prefix(DeckGeom.maxDashes)) }
    private var overflow: Int { max(0, notes.count - DeckGeom.maxDashes) }

    var body: some View {
        let stack = edge.isTop
            ? AnyLayout(HStackLayout(spacing: DeckGeom.dashGap))
            : AnyLayout(VStackLayout(spacing: DeckGeom.dashGap))
        stack {
            if notes.isEmpty { dash(Color.secondary.opacity(0.4)) }
            ForEach(shown) { dash(edge.isTop ? $0.palette.chip : $0.palette.dash) }
            if overflow > 0 { dash(Color.secondary.opacity(0.5)) }
        }
        .padding(edge.isTop ? .horizontal : .vertical, DeckGeom.pillPad)
        .frame(width: edge.isTop ? nil : DeckGeom.pillWidth,
               height: edge.isTop ? DeckGeom.pillWidth : nil)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(edge.isTop ? TrayInk.paper.opacity(0.86) : Color.black.opacity(0.55))
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.ultraThinMaterial)
                )
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    if edge.isTop {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(.black.opacity(0.16), lineWidth: 0.5)
                    }
                }
                .shadow(color: .black.opacity(0.22), radius: 6, x: edge.inward(2).width, y: 1)
        )
        .environment(\.colorScheme, edge.isTop ? .light : systemScheme)
    }

    private func dash(_ color: Color) -> some View {
        let size = edge.size(along: DeckGeom.dashHeight, depth: DeckGeom.dashWidth)
        return RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .fill(color)
            .frame(width: size.width, height: size.height)
    }
}

// MARK: - Fan

struct FanColumn: View {
    @ObservedObject var deck: DeckModel
    unowned let controller: DeckController
    let notes: [Note]
    let hiddenCount: Int
    let layout: DeckLayout
    let edge: DeckEdge
    /// Where the fan begins along the edge.
    let start: CGFloat

    @State private var appeared = false
    @State private var hoverWork: DispatchWorkItem?
    @State private var previewWork: DispatchWorkItem?
    @State private var previewNoteID: String?
    /// Where the pointer was along the edge when the preview was asked for.
    @State private var previewPointer: CGFloat = 0
    @State private var dragID: String?
    @State private var dragTarget: Int = 0
    /// A tray that is kept open steps back once the pointer has left it, so what
    /// lies underneath can be read.
    @State private var dimmed = false
    @State private var dimWork: DispatchWorkItem?

    private var isRevealed: Bool {
        deck.state != .rest && appeared
    }

    private var activePreviewNote: Note? {
        guard let id = previewNoteID, dragID == nil, deck.state.expandedID == nil else { return nil }
        return notes.first { $0.id == id }
    }

    private var previewIndex: Int {
        guard let id = previewNoteID, let idx = notes.firstIndex(where: { $0.id == id }) else { return 0 }
        return idx
    }

    private var scrolls: Bool { deck.showAll && layout.overflows }

    /// Level with its tab. A scrolled list has moved its tabs, so there the card
    /// follows the pointer; and it never runs off the end of the screen.
    private var previewStart: CGFloat {
        let ideal = scrolls ? previewPointer - start - 20 : layout.offset(previewIndex)
        let card = edge.isTop ? DeckGeom.previewWidth : DeckGeom.previewHeight
        return min(ideal, layout.panelHeight - start - card - 10)
    }

    var body: some View {
        ZStack(alignment: edge.origin) {
            Group {
                if edge.isTop {
                    tray
                } else if scrolls {
                    ScrollView(.vertical, showsIndicators: false) {
                        stack.padding(.vertical, 4)
                    }
                    .frame(height: layout.cap)
                    .scrollClipDisabled()
                } else {
                    stack
                }
            }
            .overlay(alignment: edge.side) { if !edge.isTop { spine } }

            if let previewNote = activePreviewNote {
                NotePreviewCard(note: previewNote, edge: edge, onHoverChanged: { inside in
                    if inside {
                        previewWork?.cancel()
                    } else {
                        cancelHoverPreview(for: previewNote.id)
                    }
                }) {
                    previewNoteID = nil
                    open(previewNote)
                }
                .padding(edge.along, previewStart)
                .padding(edge.docked, DeckGeom.depth(edge) + DeckGeom.previewGap)
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .offset(edge.inward(-10))),
                    removal: .opacity
                ))
            }
        }
        .onAppear {
            DispatchQueue.main.async { appeared = true }
        }
        // The card sits outside the strip that keeps the deck open, so the
        // controller has to know it is there or reaching for it closes both.
        .onChange(of: activePreviewNote?.id) { _, id in deck.previewShowing = id != nil }
        .onDisappear { deck.previewShowing = false }
        .onChange(of: deck.revealTick) { _, _ in
            appeared = false
            previewNoteID = nil
            DispatchQueue.main.async { appeared = true }
        }
        .onChange(of: deck.state) { _, newState in
            if newState.expandedID != nil {
                cancelHoverOpen()
                cancelHoverPreview()
                previewNoteID = nil
            }
            if newState == .rest {
                appeared = false
                previewNoteID = nil
                cancelHoverPreview()
            }
        }
        // Keep the stack visible while the selected note is pulled out, then
        // clear it away so unrelated coloured tabs do not peek around the open
        // editor. On collapse the fan returns immediately.
        .opacity(deck.state.expandedID == nil ? 1 : 0)
        .allowsHitTesting(deck.state.expandedID == nil)
        .animation(.easeOut(duration: 0.14)
                    .delay(deck.state.expandedID == nil ? 0 : 0.30),
                   value: deck.state.expandedID)
    }

    /// The deck along the top: the resting pill, grown into a tray of titles. It
    /// opens out of the pill's own shape, so the two read as one thing changing
    /// size rather than one replacing the other.
    private var tray: some View {
        let length = min(layout.stackHeight, layout.cap)
        let pill = DeckGeom.pillHeight(noteCount: max(1, NoteStore.shared.active.count))
        let shape = Capsule(style: .circular)
        let gap = DeckGeom.trayGap
        let height = DeckGeom.trayHeight + gap
        let room = length - DeckGeom.trayPad * 2 - DeckGeom.trayControls
            - (hiddenCount > 0 ? layout.moreHeight : 0)
        return HStack(spacing: 0) {
            if scrolls {
                ScrollView(.horizontal, showsIndicators: false) { trayItems }
                    .frame(width: room)
                    // Titles fade out at the ends, which says there is more.
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0),
                                                 .init(color: .black, location: 0.025),
                                                 .init(color: .black, location: 0.975),
                                                 .init(color: .clear, location: 1)],
                                         startPoint: .leading, endPoint: .trailing))
            } else {
                trayItems
            }
            if hiddenCount > 0 {
                TrayButton(help: moreHelp, width: layout.moreHeight, action: toggleShowAll) {
                    if deck.showAll { Image(systemName: "chevron.left") } else { Text("+\(hiddenCount)") }
                }
            }
            Rectangle().fill(TrayInk.color.opacity(0.16))
                .frame(width: 1, height: DeckGeom.trayItemHeight * 0.6)
                .frame(width: DeckGeom.trayDivider)
                .padding(.top, gap)
            TrayButton(help: L10n.text("help.new_note"), width: DeckGeom.trayButton,
                       action: { (NSApp.delegate as? AppDelegate)?.newNote() }) { Image(systemName: "plus") }
            TrayButton(help: L10n.text("help.settings"), width: DeckGeom.trayButton,
                       action: { (NSApp.delegate as? AppDelegate)?.openSettings() }) { Image(systemName: "gearshape") }
            TrayPin(isOn: deck.keptOpen) { controller.toggleKeepOpen() }
        }
        .padding(.horizontal, DeckGeom.trayPad)
        .frame(width: length, height: height)
        .opacity(isRevealed ? 1 : 0)
        .animation(.easeOut(duration: isRevealed ? 0.16 : 0.08).delay(isRevealed ? 0.08 : 0), value: isRevealed)
        .frame(width: isRevealed ? length : pill,
               height: isRevealed ? height : DeckGeom.pillWidth + 1, alignment: .top)
        // A mask, not a clip: the items stay clickable in the gap above the tray,
        // so a pointer thrown against the top of the screen still hits them.
        .mask { shape.padding(.top, isRevealed ? gap : 1) }
        .background {
            shape.fill(TrayInk.paper.opacity(0.86))
                .background(shape.fill(.ultraThinMaterial))
                .overlay(shape.strokeBorder(.white.opacity(0.7), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.24), radius: 11, y: 4)
                .padding(.top, isRevealed ? gap : 1)
        }
        // The window server passes clicks through clear pixels before any view is
        // asked. This much is invisible, and enough to keep them in the gap.
        .background(alignment: .top) { Color.black.opacity(0.03).frame(height: gap).padding(.horizontal, DeckGeom.trayHeight / 2) }
        // Paper stays paper in dark mode, as the notes themselves do.
        .environment(\.colorScheme, .light)
        .opacity(isRevealed ? 1 : 0)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: isRevealed)
        .frame(width: length, height: height, alignment: .top)
        .opacity(dimmed ? 0.35 : 1)
        .animation(.easeInOut(duration: dimmed ? 0.5 : 0.12), value: dimmed)
        .onHover { $0 ? wake() : scheduleDim() }
        .onAppear { scheduleDim() }
        .onChange(of: deck.keptOpen) { _, _ in scheduleDim() }
        .onChange(of: deck.state) { _, _ in scheduleDim() }
        .onDisappear { dimWork?.cancel() }
    }

    private func wake() {
        dimWork?.cancel()
        dimmed = false
    }

    private func scheduleDim() {
        wake()
        guard deck.keptOpen else { return }
        let work = DispatchWorkItem {
            guard deck.keptOpen, deck.state == .fan else { return }
            if deck.isDragging || deck.previewShowing || controller.pointerInHotZone { scheduleDim(); return }
            dimmed = true
        }
        dimWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Settings.trayDimDelay, execute: work)
    }

    private var trayItems: some View {
        HStack(spacing: 0) {
            if notes.isEmpty {
                TrayButton(help: L10n.text("help.new_note"), width: layout.length(0),
                           action: { (NSApp.delegate as? AppDelegate)?.newNote() }) {
                    Text(L10n.text("note.new_tab"))
                }
            }
            ForEach(Array(notes.enumerated()), id: \.element.id) { idx, note in
                TrayItem(note: note, width: layout.length(idx), showsTitle: deck.style != .compact,
                         lifted: dragID == note.id,
                         action: { open(note) },
                         onDragChanged: { dragMoved(note, from: idx, by: $0) },
                         onHoverChanged: { handleHover(note: note, inside: $0) },
                         onDragEnded: { dragEnded(note, from: idx, by: $0) })
                    .offset(x: shift(idx))
                    .animation(dragID == note.id ? nil
                               : .spring(response: 0.26, dampingFraction: 0.86), value: dragTarget)
                    .zIndex(dragID == note.id ? 1 : 0)
            }
        }
    }

    private func dragMoved(_ note: Note, from idx: Int, by travel: CGFloat) {
        if dragID != note.id {
            dragID = note.id
            dragTarget = idx
            deck.isDragging = true
            cancelHoverOpen()
            cancelHoverPreview()
        }
        // Assign only on a real slot change, so the column redraws a handful of
        // times per drag rather than on every pointer move.
        let next = target(from: idx, dy: travel)
        if next != dragTarget { dragTarget = next }
    }

    private func dragEnded(_ note: Note, from idx: Int, by travel: CGFloat) {
        let to = target(from: idx, dy: travel)
        dragID = nil
        deck.isDragging = false
        if to != idx { NoteStore.shared.reorder(id: note.id, by: to - idx) }
    }

    /// The lap comes from negative stack spacing — real layout, so hit areas follow
    /// the tabs. (`.offset` would draw them in the right place but leave their taps
    /// behind at the top of the stack.) Paint order is left to declaration order: a
    /// stack draws later children on top, which is exactly the lap we want. An
    /// explicit `zIndex` per tab is *not* equivalent — it reorders neighbours and
    /// breaks the shingle.
    private var stack: some View {
        let total = notes.count + (hiddenCount > 0 ? 1 : 0) + 2
        return VStack(spacing: layout.spacing) {
            if notes.isEmpty {
                EmptyTab(height: layout.itemHeight, strip: layout.pitch, edge: edge) {
                    (NSApp.delegate as? AppDelegate)?.newNote()
                }
                .staged(index: 0, total: 3, revealed: isRevealed, edge: edge)
            }
            ForEach(Array(notes.enumerated()), id: \.element.id) { idx, note in
                Group {
                    if deck.style == .compact {
                        ChipTab(note: note,
                                isOpen: deck.state.expandedID == note.id,
                                edge: edge,
                                action: { open(note) },
                                onHoverChanged: { inside in
                                    handleHover(note: note, inside: inside)
                                })
                    } else {
                        VerticalTab(note: note,
                                    isOpen: deck.state.expandedID == note.id,
                                    height: layout.itemHeight,
                                    strip: layout.pitch,
                                    edge: edge,
                                    lifted: dragID == note.id,
                                    action: { open(note) },
                                    onDragChanged: { dragMoved(note, from: idx, by: $0) },
                                    onHoverChanged: { inside in
                                        handleHover(note: note, inside: inside)
                                    },
                                    onDragEnded: { dragEnded(note, from: idx, by: $0) })
                    }
                }
                // Only the tabs stepping aside animate; the dragged one carries its
                // own un-animated offset.
                .offset(y: shift(idx))
                .animation(dragID == note.id ? nil
                           : .spring(response: 0.26, dampingFraction: 0.86), value: dragTarget)
                // Only the tab being dragged is raised. Giving *every* tab a
                // zIndex reorders neighbours and breaks the shingle; leaving the
                // rest at the default keeps their declaration order intact.
                .zIndex(dragID == note.id ? 900 : 0)
                .staged(index: idx, total: total, revealed: isRevealed, edge: edge)
            }
            if hiddenCount > 0 {
                MoreTab(count: hiddenCount, height: layout.moreHeight, edge: edge,
                        isOpen: deck.showAll, help: moreHelp, action: toggleShowAll)
                .padding(edge.along, layout.moreGap - layout.spacing)   // undo the lap
                .staged(index: notes.count, total: total, revealed: isRevealed, edge: edge)
            }
            PlusButton { (NSApp.delegate as? AppDelegate)?.newNote() }
                .padding(edge.along, DeckGeom.plusGap - layout.spacing)
                .staged(index: notes.count + (hiddenCount > 0 ? 1 : 0), total: total, revealed: isRevealed, edge: edge)
            CogButton { (NSApp.delegate as? AppDelegate)?.openSettings() }
                .padding(edge.along, DeckGeom.cogGap - layout.spacing)
                .staged(index: notes.count + (hiddenCount > 0 ? 1 : 0) + 1, total: total, revealed: isRevealed, edge: edge)
        }
        .frame(width: DeckGeom.tabWidth)
    }

    private var moreHelp: String {
        deck.showAll ? L10n.text("help.show_fewer") : L10n.plural("notes.more", hiddenCount)
    }

    /// Both ways: a deck that is kept open never folds, so nothing else would ever
    /// put the full list away again.
    private func toggleShowAll() {
        previewNoteID = nil
        withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) { deck.showAll.toggle() }
    }

    private func handleHover(note: Note, inside: Bool) {
        guard dragID == nil, deck.state.expandedID == nil else {
            cancelHoverOpen()
            cancelHoverPreview()
            return
        }
        if inside {
            // Hover-to-open makes the preview pointless — the note itself is
            // about to appear — so it wins and the card is skipped entirely.
            if deck.openOnHover { scheduleHoverOpen(note.id) }
            else if deck.tabPreview { scheduleHoverPreview(note) }
        } else {
            cancelHoverOpen()
            cancelHoverPreview(for: note.id)
        }
    }

    /// The pointer has to rest on a tab before it opens, or sweeping across the
    /// deck opens every note on the way past.
    private func scheduleHoverOpen(_ id: String) {
        hoverWork?.cancel()
        let work = DispatchWorkItem {
            guard deck.openOnHover, dragID == nil, deck.state.expandedID == nil else { return }
            previewNoteID = nil
            controller.expand(id)
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Settings.openOnHoverDelay, execute: work)
    }

    private func cancelHoverOpen() { hoverWork?.cancel(); hoverWork = nil }

    private func scheduleHoverPreview(_ note: Note) {
        previewWork?.cancel()
        if previewNoteID != nil, previewNoteID != note.id {
            withAnimation(.easeOut(duration: 0.10)) {
                previewNoteID = nil
            }
        }
        let work = DispatchWorkItem {
            guard dragID == nil, deck.state.expandedID == nil, deck.tabPreview,
                  !deck.openOnHover else { return }
            previewPointer = controller.pointerAlongEdge
            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                previewNoteID = note.id
            }
        }
        previewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Settings.tabPreviewDelay, execute: work)
    }

    private func cancelHoverPreview(for id: String? = nil) {
        previewWork?.cancel()
        let work = DispatchWorkItem {
            if id == nil || previewNoteID == id {
                withAnimation(.easeOut(duration: 0.12)) {
                    previewNoteID = nil
                }
            }
        }
        previewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private var dragFrom: Int? { notes.firstIndex { $0.id == dragID } }

    /// Which slot the tab would drop into. A tab has to travel 60% of a slot
    /// before the target moves, not 50% — at the halfway mark the smallest
    /// pointer jitter flips the answer back and forth every frame, and each flip
    /// animates a whole row of tabs. That oscillation is the flashing.
    private func target(from: Int, dy: CGFloat) -> Int {
        // Slot by slot, because chips in the top tray differ in width.
        let step = dy > 0 ? 1 : -1
        var to = from
        var left = abs(dy)
        while notes.indices.contains(to + step), left > layout.length(to + step) * 0.6 {
            to += step
            left -= layout.length(to)
        }
        return to
    }

    /// The other tabs step aside as the dragged one passes, so the gap you are
    /// dropping into is always visible.
    private func shift(_ index: Int) -> CGFloat {
        guard let from = dragFrom, index != from else { return 0 }
        let to = dragTarget
        if from < to, index > from, index <= to { return -layout.length(from) }
        if from > to, index < from, index >= to { return layout.length(from) }
        return 0
    }

    private func open(_ note: Note) {
        if deck.state.expandedID == note.id { controller.collapse() }
        else { controller.expand(note.id) }
    }

    /// The dashed rule the deck hangs from, right at the screen edge.
    private var spine: some View {
        EdgeLine()
            .stroke(style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            .foregroundStyle(Color.white.opacity(0.35))
            .frame(width: 1, height: min(layout.stackHeight + 26, layout.cap))
            .padding(edge.docked, 3)
            .allowsHitTesting(false)
    }
}

/// The note emerging from its tab: a short slide, scale and edge anchored turn
/// make it read like a card being pulled from the stack rather than a window
/// flying in from off-screen.
struct NotePull: ViewModifier {
    let hidden: Bool
    let edge: DeckEdge

    func body(content: Content) -> some View {
        content
            .offset(hidden ? edge.inward(-34) : .zero)
            .scaleEffect(hidden ? 0.94 : 1, anchor: edge.anchor)
            .rotation3DEffect(.degrees(hidden ? (edge == .left ? 7 : -7) : 0),
                              axis: edge.isTop ? (x: 1, y: 0, z: 0) : (x: 0, y: 1, z: 0),
                              anchor: edge.anchor,
                              perspective: 0.8)
            .opacity(hidden ? 0 : 1)
    }
}

struct EdgeLine: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        return p
    }
}

/// Rounded on the outward-facing side only, so the tab reads as docked to the edge.
func edgeTabShape(_ edge: DeckEdge, radius r: CGFloat = 11) -> UnevenRoundedRectangle {
    UnevenRoundedRectangle(
        topLeadingRadius: edge == .right ? r : 0,
        bottomLeadingRadius: edge == .left ? 0 : r,
        bottomTrailingRadius: edge == .right ? 0 : r,
        topTrailingRadius: edge == .left ? r : 0,
        style: .continuous)
}

// MARK: - Top tray

enum TrayInk {
    static let color = Color(.sRGB, red: 0.19, green: 0.18, blue: 0.17, opacity: 1)
    static let paper = Color(.sRGB, red: 1.0, green: 0.99, blue: 0.965, opacity: 1)
}

/// One note in the top tray: its title on a chip of its own colour. Flat and upright — the
/// overlapping, tilted tabs of the side deck only work turned on their side.
struct TrayItem: View {
    let note: Note
    let width: CGFloat
    let showsTitle: Bool
    let lifted: Bool
    let action: () -> Void
    let onDragChanged: (CGFloat) -> Void
    let onHoverChanged: (Bool) -> Void
    let onDragEnded: (CGFloat) -> Void

    @State private var hovering = false
    @State private var dragging = false
    @State private var travel: CGFloat = 0

    /// A press that never travels is a tap; see `VerticalTab.press`. Global,
    /// because the item moves under the pointer as it is dragged.
    private var press: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { v in
                if !dragging, abs(v.translation.width) > 5 { dragging = true }
                guard dragging else { return }
                travel = v.translation.width
                onDragChanged(travel)
            }
            .onEnded { v in
                if dragging { onDragEnded(v.translation.width) } else { action() }
                dragging = false
                travel = 0
            }
    }

    var body: some View {
        HStack(spacing: DeckGeom.trayItemGap) {
            if note.pinned, showsTitle {
                Image(systemName: "pin.fill")
                    .font(.system(size: DeckGeom.trayFontSize * 0.7))
                    .foregroundStyle(TrayInk.color.opacity(0.55))
            }
            if showsTitle {
                Text(note.displayTitle)
                    .font(.system(size: DeckGeom.trayFontSize, weight: .medium))
                    .foregroundStyle(TrayInk.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, showsTitle ? DeckGeom.trayItemInset : 0)
        .frame(width: showsTitle ? width - DeckGeom.trayChipGap * 2 : DeckGeom.trayDot,
               height: showsTitle ? DeckGeom.trayItemHeight : DeckGeom.trayDot)
        .background {
            Capsule(style: .continuous)
                .fill(note.palette.chip)
                .brightness(hovering && !lifted ? -0.04 : 0)
                .shadow(color: .black.opacity(lifted ? 0.30 : (hovering ? 0.18 : 0)),
                        radius: lifted ? 6 : 3, y: lifted ? 3 : 1)
        }
        .overlay {
            if note.pinned, !showsTitle {
                Capsule().strokeBorder(TrayInk.color.opacity(0.6), lineWidth: 1.5)
            }
        }
        .scaleEffect(lifted ? 1.05 : 1)
        .frame(width: width)
        // The whole depth of the tray answers, up to the very edge of the screen.
        .frame(height: DeckGeom.trayHeight)
        .padding(.top, DeckGeom.trayGap)
        .contentShape(Rectangle())
        .offset(x: travel)
        .gesture(press)
        .onHover { hovering = $0; onHoverChanged($0) }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .noteContextMenu(note)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(note.displayTitle)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}

/// Keeps the tray open. The one dark thing on it, so it reads as a switch rather
/// than another action; upright and solid when on, tilted and faint when off.
struct TrayPin: View {
    let isOn: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let size = DeckGeom.trayButton - 4
        let help = L10n.text(isOn ? "help.unpin_deck" : "help.keep_deck_open")
        Button(action: action) {
            Image(systemName: "pin.fill")
                .font(.system(size: DeckGeom.trayFontSize * 0.85, weight: .semibold))
                .foregroundStyle(.white.opacity(isOn ? 1 : (hovering ? 0.85 : 0.55)))
                .rotationEffect(.degrees(isOn ? 0 : 45))
                .frame(width: size, height: size)
                .background(Circle().fill(Color.black.opacity(isOn || hovering ? 0.92 : 0.78)))
                .frame(width: DeckGeom.trayButton, height: DeckGeom.trayHeight)
                .padding(.top, DeckGeom.trayGap)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: isOn)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct TrayButton<Label: View>: View {
    let help: String
    let width: CGFloat
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label
                .font(.system(size: DeckGeom.trayFontSize, weight: .medium))
                .foregroundStyle(TrayInk.color.opacity(hovering ? 1 : 0.6))
                .lineLimit(1)
                .frame(width: width, height: DeckGeom.trayItemHeight)
                .background(
                    Capsule(style: .continuous).fill(TrayInk.color.opacity(hovering ? 0.10 : 0))
                )
                .frame(height: DeckGeom.trayHeight)
                .padding(.top, DeckGeom.trayGap)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Tabs

/// A tab keeps its colour and carries its label turned on its side.
///
/// Tabs overlap, so the label is pinned to the top of the tab — the part that
/// stays uncovered. Hovering lifts the whole tab clear to reveal the rest of it.
struct VerticalTab: View {
    let note: Note
    let isOpen: Bool
    let height: CGFloat
    let strip: CGFloat          // the part of this tab the next one does not cover
    let edge: DeckEdge
    var lifted: Bool = false
    let action: () -> Void
    var onDragChanged: (CGFloat) -> Void = { _ in }
    var onHoverChanged: (Bool) -> Void = { _ in }
    var onDragEnded: (CGFloat) -> Void = { _ in }

    @State private var hovering = false
    @State private var dragging = false
    /// Held here rather than on the column: the dragged tab has to follow the
    /// pointer every frame, and keeping that state local means one small view
    /// redraws instead of every tab, its shadow and its material.
    @State private var travel: CGFloat = 0

    /// Past this much travel along the edge it is a reorder, not a tap.
    private static let slop: CGFloat = 5

    /// One gesture, not a tap competing with a long-press. A press that never
    /// travels is a tap; anything that travels is a drag — and once it is a drag
    /// the tap can no longer fire, so dragging a tab cannot also open its note.
    private var press: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if !dragging, abs(edge.alongTravel(v.translation)) > Self.slop { dragging = true }
                guard dragging else { return }
                travel = edge.alongTravel(v.translation)
                onDragChanged(travel)          // the column only reacts if the slot changed
            }
            .onEnded { v in
                if dragging {
                    onDragEnded(edge.alongTravel(v.translation))
                } else if abs(edge.alongTravel(v.translation)) <= Self.slop {
                    action()
                }
                dragging = false
                travel = 0
            }
    }

    var body: some View {
        let shadow = edge.inward(3)
        let bleed = edge.inward(-DeckGeom.bleed)
        let full = edge.size(along: height, depth: DeckGeom.tabWidth + DeckGeom.bleed)
        let label = edge.size(along: strip, depth: DeckGeom.tabWidth)
        ZStack(alignment: .top) {
            edgeTabShape(edge)
                .fill(note.palette.tab)
                .shadow(color: .black.opacity(lifted ? 0.42 : (isOpen || hovering ? 0.32 : 0.22)),
                        radius: lifted ? 16 : (isOpen || hovering ? 9 : 6),
                        x: shadow.width, y: lifted ? 6 : 2)
            Text(note.displayTitle.uppercased())
                .font(Ink.tabFont)
                .tracking(Ink.tabTracking)
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(note.palette.ink.opacity(0.85))
                .frame(width: max(20, strip - DeckGeom.labelInset),
                       height: DeckGeom.tabWidth)
                .rotationEffect(edge.labelAngle)
                .frame(width: label.width, height: label.height)
                .offset(edge.inward(DeckGeom.bleed / 2))
        }
        .frame(width: full.width, height: full.height, alignment: .top)
        .scaleEffect(lifted ? 1.04 : 1, anchor: edge.anchor)
        .rotationEffect(.degrees(DeckGeom.lean(edge)), anchor: edge.anchor)
        .offset(bleed)
        .frame(width: DeckGeom.tabWidth)
        // Deliberately not animated: the dragged tab must track the pointer
        // exactly. A spring here reads as lag.
        .offset(y: travel)
        .contentShape(Rectangle())
        .overlay(alignment: edge.origin) {
            if note.pinned {
                Circle()
                    .fill(note.palette.dash)
                    .frame(width: 5, height: 5)
                    .padding(.top, 7)
                    .padding(edge.docked, 9)
            }
        }
        .gesture(press)
        .onHover { hovering = $0; onHoverChanged($0) }
        .animation(.spring(response: 0.28, dampingFraction: 0.8), value: isOpen)
        .animation(.easeOut(duration: 0.14), value: hovering)
        .animation(.spring(response: 0.26, dampingFraction: 0.75), value: lifted)
        .noteContextMenu(note)
        .help(note.displayTitle)
    }
}

/// Compact style — colour only, so the deck barely touches the screen.
struct ChipTab: View {
    let note: Note
    let isOpen: Bool
    let edge: DeckEdge
    let action: () -> Void
    var onHoverChanged: (Bool) -> Void = { _ in }

    var body: some View {
        let size = edge.size(along: DeckGeom.chipHeight, depth: DeckGeom.chipWidth)
        Button(action: action) {
            edgeTabShape(edge, radius: 7)
                .fill(note.palette.dash)
                .frame(width: size.width, height: size.height)
                .shadow(color: .black.opacity(isOpen ? 0.34 : 0.22), radius: isOpen ? 8 : 5,
                        x: edge.inward(2).width, y: 1)
                .rotationEffect(.degrees(DeckGeom.lean(edge) * 0.6), anchor: edge.anchor)
                .offset(edge.inward(-DeckGeom.bleed / 2))
                .contentShape(Rectangle())
        }
        .buttonStyle(TabPressStyle())
        .animation(.spring(response: 0.26, dampingFraction: 0.8), value: isOpen)
        .onHover { onHoverChanged($0) }
        .noteContextMenu(note)
        .help(note.displayTitle)
    }
}

/// Flyout preview card showing a note's title, checklist progress, and body snippet on tab hover.
struct NotePreviewCard: View {
    let note: Note
    let edge: DeckEdge
    var onHoverChanged: ((Bool) -> Void)? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(edge.isTop ? note.palette.chip : note.palette.dash)
                        .frame(width: 7, height: 7)
                    Text(note.displayTitle)
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(note.palette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let prog = note.taskProgress {
                        Text("\(prog.done)/\(prog.total)")
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(note.palette.ink.opacity(0.65))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(note.palette.ink.opacity(0.12)))
                    }
                    if note.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8.5))
                            .foregroundStyle(note.palette.ink.opacity(0.7))
                    }
                }

                let lines = note.body.split(whereSeparator: \.isNewline).map(String.init)
                let previewLines = Array((note.hasCustomTitle ? lines : Array(lines.dropFirst())).prefix(4))
                if !previewLines.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(previewLines.enumerated()), id: \.offset) { _, line in
                            if Tasks.isTask(line) {
                                let isDone = Tasks.marker(of: line) == Tasks.done
                                HStack(spacing: 4) {
                                    // Done tasks dim in the note's own ink, exactly as the
                                    // editor draws them. Color.secondary follows the system
                                    // appearance, not the paper — near-white in dark mode.
                                    Image(systemName: isDone ? "checkmark.square.fill" : "square")
                                        .font(.system(size: 8.5))
                                        .foregroundStyle(note.palette.ink.opacity(isDone ? 0.45 : 0.75))
                                    Text(Tasks.stripped(line))
                                        .font(.system(size: 10.5))
                                        .strikethrough(isDone, color: note.palette.ink.opacity(0.45))
                                        .foregroundStyle(note.palette.ink.opacity(isDone ? 0.45 : 0.85))
                                        .lineLimit(1)
                                }
                            } else {
                                Text(line)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(note.palette.ink.opacity(0.8))
                                    .lineLimit(1)
                            }
                        }
                    }
                } else {
                    Text(L10n.text("note.empty"))
                        .font(.system(size: 10).italic())
                        .foregroundStyle(note.palette.ink.opacity(0.45))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(width: DeckGeom.previewWidth, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(note.palette.paper)
                    .shadow(color: .black.opacity(0.26), radius: 9, x: edge.inward(3).width, y: 2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(note.palette.ink.opacity(0.12), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { onHoverChanged?($0) }
    }
}

struct MoreTab: View {
    let count: Int
    let height: CGFloat
    let edge: DeckEdge
    let isOpen: Bool
    let help: String
    let action: () -> Void

    var body: some View {
        let size = edge.size(along: height, depth: DeckGeom.tabWidth)
        Button(action: action) {
            ZStack {
                edgeTabShape(edge, radius: 9)
                    .fill(.ultraThinMaterial)
                    .shadow(color: .black.opacity(0.18), radius: 5, x: edge.inward(2).width, y: 1)
                Group { if isOpen { Image(systemName: "chevron.up") } else { Text("+\(count)") } }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(TabPressStyle())
        .help(help)
    }
}

struct EmptyTab: View {
    let height: CGFloat
    let strip: CGFloat
    let edge: DeckEdge
    let action: () -> Void

    var body: some View {
        let full = edge.size(along: height, depth: DeckGeom.tabWidth)
        let label = edge.size(along: strip, depth: DeckGeom.tabWidth)
        Button(action: action) {
            ZStack(alignment: .topLeading) {
                edgeTabShape(edge).fill(.ultraThinMaterial)
                Text(L10n.text("note.new_tab").uppercased())
                    .font(Ink.tabFont)
                    .tracking(Ink.tabTracking)
                    .foregroundStyle(.secondary)
                    .frame(width: max(20, strip - DeckGeom.labelInset),
                           height: DeckGeom.tabWidth)
                    .rotationEffect(edge.labelAngle)
                    .frame(width: label.width, height: label.height)
            }
            .frame(width: full.width, height: full.height, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(TabPressStyle())
    }
}

struct PlusButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.75))
                .frame(width: DeckGeom.plusSize, height: DeckGeom.plusSize)
                .background(Circle().fill(.regularMaterial)
                    .shadow(color: .black.opacity(0.22), radius: 5, y: 1))
                .scaleEffect(hovering ? 1.08 : 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .help(L10n.text("help.new_note"))
    }
}

/// Settings, one step below the new-note button. The pill's context menu still
/// has everything; this is just the door people can find.
struct CogButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "gearshape")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.primary.opacity(hovering ? 0.8 : 0.5))
                .frame(width: DeckGeom.cogSize, height: DeckGeom.cogSize)
                .background(Circle().fill(.regularMaterial)
                    .shadow(color: .black.opacity(0.18), radius: 4, y: 1))
                .scaleEffect(hovering ? 1.08 : 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .help(L10n.text("help.settings"))
    }
}

// MARK: - Shared bits

/// A single menu for cards, tabs, floating notes, and the library.
struct NoteColorMenu: View {
    let note: Note

    var body: some View {
        Menu(L10n.text("action.marker_colour")) {
            ForEach(NoteColor.choices, id: \.markerID) { color in
                Toggle(color.localizedName, isOn: Binding(
                    get: { note.palette.markerID == color.markerID },
                    set: { selected in
                        if selected { NoteStore.shared.setColor(id: note.id, color: color.markerID) }
                    }
                ))
            }
        }
    }
}

extension View {
    func noteContextMenu(_ note: Note) -> some View {
        contextMenu {
            Button(note.pinned ? L10n.text("action.unpin") : L10n.text("action.pin")) { NoteStore.shared.togglePin(id: note.id) }
            Button(L10n.text("action.archive")) { NoteStore.shared.setArchived(id: note.id, true) }
            NoteColorMenu(note: note)
            Divider()
            Button(L10n.text("action.delete")) { NoteStore.shared.delete(id: note.id) }
        }
    }
}

// MARK: - Staging (the 45 ms shingle)

private struct Staged: ViewModifier {
    let index: Int
    let totalCount: Int
    let revealed: Bool
    let edge: DeckEdge

    func body(content: Content) -> some View {
        let delay = revealed
            ? Double(index) * 0.042
            : Double(max(0, totalCount - 1 - index)) * 0.030
        content
            .offset(revealed ? .zero : edge.inward(-(DeckGeom.tabWidth + 24)))
            .opacity(revealed ? 1 : 0)
            .animation(.spring(response: 0.34, dampingFraction: 0.84)
                        .delay(delay), value: revealed)
    }
}

private extension View {
    func staged(index: Int, total: Int = 1, revealed: Bool, edge: DeckEdge) -> some View {
        modifier(Staged(index: index, totalCount: total, revealed: revealed, edge: edge))
    }
}

struct TabPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
