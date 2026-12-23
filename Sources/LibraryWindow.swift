import AppKit
import SwiftUI
import Combine

enum LibraryMode: String, CaseIterable, Identifiable {
    case all = "All Notes"
    case archive = "Archive"
    case trash = "Trash"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: L10n.text("library.all_notes")
        case .archive: L10n.text("library.archive")
        case .trash: L10n.text("library.trash")
        }
    }
}

final class LibraryModel: ObservableObject {
    @Published var mode: LibraryMode = .all
    @Published var query = ""
    @Published var selection: String?
    @Published var titleFocusNoteID: String?
    let bridge = EditorBridge()
}

/// "⌥⌘A opens every note in one window" — plus the archive, on ⌥⌘L.
final class LibraryWindow: NSObject, NSWindowDelegate {
    static let shared = LibraryWindow()
    private var window: NSWindow?
    private let model = LibraryModel()

    var isOpen: Bool { window?.isVisible ?? false }

    func show(mode: LibraryMode, selecting id: String? = nil, at word: String? = nil) {
        model.mode = mode
        if let id {
            model.query = ""
            model.selection = id
            model.bridge.landOn = word
        }
        if model.selection == nil { model.selection = currentList().first?.id }

        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 580),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Noty"
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 720, height: 420)
            w.delegate = self
            w.contentView = NSHostingView(rootView: LibraryView(model: model))
            w.center()
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        if let id { land(on: id, attempts: 60) }
    }

    /// The editor for a newly selected note mounts some frames later.
    private func land(on id: String, attempts: Int) {
        let bridge = model.bridge
        if bridge.noteID == id, bridge.textView?.window === window, bridge.textView?.string.isEmpty == false {
            return bridge.focusText()
        }
        guard attempts > 0, model.selection == id else { bridge.landOn = nil; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in
            self?.land(on: id, attempts: attempts - 1)
        }
    }

    private func currentList() -> [Note] {
        NoteStore.shared.list(model.mode)
    }

    func windowWillClose(_ notification: Notification) {
        // Back to a menu-bar-less agent so the dock icon disappears again —
        // unless Settings is still up.
        DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
    }
}

// MARK: - View

struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var store = NoteStore.shared

    private var source: [Note] { store.list(model.mode) }

    private var filtered: [Note] {
        let q = model.query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return source }
        return source.filter {
            $0.displayTitle.lowercased().contains(q) || $0.body.lowercased().contains(q)
        }
    }

    private var selected: Note? {
        guard let id = model.selection else { return nil }
        return model.mode == .trash ? store.trashed(id: id) : store.note(id: id)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 300)
                .background(.regularMaterial)
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 720, minHeight: 420)
        .onChange(of: model.mode) { _, _ in
            // Opened on a particular note, the selection is already right.
            if !filtered.contains(where: { $0.id == model.selection }) { model.selection = filtered.first?.id }
        }
        .onAppear {
            if selected == nil {
                model.selection = filtered.first?.id
            }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            Picker("", selection: $model.mode) {
                ForEach(LibraryMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.top, 34)
            .padding(.bottom, 8)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                TextField(L10n.text("library.search_placeholder"), text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if !model.query.isEmpty {
                    Button { model.query = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 11))
                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            if filtered.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: model.mode == .all ? "note.text" : (model.mode == .trash ? "trash" : "archivebox"))
                        .font(.system(size: 22)).foregroundStyle(.quaternary)
                    Text(model.query.isEmpty
                         ? (model.mode == .all
                            ? L10n.text("library.no_notes")
                            : L10n.text(model.mode == .trash ? "library.no_trash" : "library.no_archive"))
                         : L10n.text("library.no_matches"))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filtered, selection: $model.selection) { note in
                    row(note).tag(note.id)
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            }

            if model.mode == .trash, !store.trash.isEmpty {
                Divider()
                HStack {
                    Text(L10n.format("trash.note", NoteStore.trashDays))
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.text("trash.empty")) { confirmDeletion(of: store.trash.map(\.id)) }
                        .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
            }
            Divider()
            HStack(spacing: 12) {
                Button {
                    let note = NoteStore.shared.create()
                    model.mode = .all
                    model.query = ""
                    model.titleFocusNoteID = note.id
                    model.selection = note.id
                } label: {
                    Label(L10n.text("menu.new_note"), systemImage: "plus").font(.system(size: 11.5))
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)

                Menu {
                    Button(L10n.text("export.markdown_per_note")) {
                        Transfer.export(.markdown, notes: NoteStore.shared.notes)
                    }
                    Button(L10n.text("export.plain_per_note")) {
                        Transfer.export(.plainText, notes: NoteStore.shared.notes)
                    }
                    Button(L10n.text("export.single_document")) {
                        Transfer.export(.singleFile, notes: NoteStore.shared.notes)
                    }
                    Button(L10n.text("export.sticky_archive")) {
                        Transfer.export(.stickies, notes: NoteStore.shared.notes)
                    }
                    Divider()
                    Button(L10n.text("menu.import")) { Transfer.importFiles() }
                } label: {
                    Label(L10n.text("menu.export"), systemImage: "square.and.arrow.up").font(.system(size: 11.5))
                }
                .menuStyle(.borderlessButton)
                .foregroundStyle(.secondary)
                .fixedSize()

                Spacer()
                Text("\(filtered.count)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .frame(height: 32)
        }
    }

    private func row(_ note: Note) -> some View {
        HStack(spacing: 9) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(note.palette.dash)
                .frame(width: 3.5, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(note.displayTitle)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(note.deletedAt == nil ? Fmt.ago(note.modified) : L10n.format("trash.days_left", note.trashDaysLeft))
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                    if let p = note.taskProgress {
                        Label("\(p.done)/\(p.total)",
                              systemImage: p.done == p.total ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 9.5))
                            .foregroundStyle(p.done == p.total ? Color.green : .secondary)
                            .labelStyle(.titleAndIcon)
                    }
                    if !note.preview.isEmpty {
                        Text(note.preview)
                            .font(.system(size: 10)).foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .contextMenu {
            if note.deletedAt != nil {
                Button(L10n.text("action.restore")) { NoteStore.shared.restore(id: note.id) }
                Divider()
                Button(L10n.text("trash.delete_forever")) { confirmDeletion(of: [note.id]) }
            } else {
                if note.archived {
                    Button(L10n.text("action.restore")) { NoteStore.shared.setArchived(id: note.id, false) }
                } else {
                    Button(L10n.text("action.archive")) { NoteStore.shared.setArchived(id: note.id, true) }
                }
                Divider()
                Button(L10n.text("action.delete")) { NoteStore.shared.delete(id: note.id) }
            }
        }
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        if let note = selected, note.deletedAt != nil {
            TrashDetail(note: note).id(note.id)
        } else if let note = selected {
            LibraryDetail(note: note, bridge: model.bridge,
                          focusTitleOnAppear: model.titleFocusNoteID == note.id) {
                if model.titleFocusNoteID == note.id { model.titleFocusNoteID = nil }
            }
                .id(note.id)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "sidebar.right").font(.system(size: 26)).foregroundStyle(.quaternary)
                Text(L10n.text("library.select_note")).font(.system(size: 13)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
    }
}

/// The one deletion that cannot be undone, so the only one that asks.
private func confirmDeletion(of ids: [String]) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = L10n.text(ids.count > 1 ? "trash.confirm_empty" : "trash.confirm_one")
    alert.informativeText = L10n.text("trash.confirm_body")
    alert.addButton(withTitle: L10n.text("trash.delete_forever")).hasDestructiveAction = true
    alert.addButton(withTitle: L10n.text("action.cancel"))
    if alert.runModal() == .alertFirstButtonReturn { NoteStore.shared.deleteForever(ids) }
}

extension NoteStore {
    func list(_ mode: LibraryMode) -> [Note] {
        switch mode {
        case .all: active
        case .archive: archived
        case .trash: trash
        }
    }
}

// MARK: - Detail pane

/// A deleted note can be read, but has to be put back before it can be edited.
struct TrashDetail: View {
    let note: Note
    private var pal: NoteColor { note.palette }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Circle().fill(pal.dash).frame(width: 12, height: 12)
                Text(note.displayTitle).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(pal.ink).lineLimit(1)
                Spacer()
                Text(L10n.format("trash.days_left", note.trashDaysLeft))
                    .font(.system(size: 10.5)).foregroundStyle(pal.ink.opacity(0.65))
                Button(L10n.text("action.restore")) { NoteStore.shared.restore(id: note.id) }
                    .controlSize(.small)
                Button(L10n.text("trash.delete_forever")) { confirmDeletion(of: [note.id]) }
                    .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.top, 34)
            .padding(.bottom, 10)
            ScrollView { NoteReading(note: note, content: PreviewBlock.parse(note.body, limit: 5000)) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(pal.paper)
        .environment(\.colorScheme, .light)
    }
}

struct LibraryDetail: View {
    let note: Note
    let bridge: EditorBridge
    var focusTitleOnAppear = false
    var didFocusTitle: () -> Void = {}

    @State private var text = ""
    @State private var title = ""
    @State private var saveWork: DispatchWorkItem?
    @State private var titleSaveWork: DispatchWorkItem?

    private var pal: NoteColor { note.palette }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { NoteStore.shared.cycleColor(id: note.id) } label: {
                    Circle().fill(pal.dash).frame(width: 12, height: 12)
                        .padding(3).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L10n.text("help.pick_colour"))
                .contextMenu { NoteColorMenu(note: note) }

                NoteTitleField(text: $title, bridge: bridge, noteID: note.id,
                               fontSize: 13, ink: NSColor(pal.ink),
                               requestInitialFocus: focusTitleOnAppear,
                               didFocus: didFocusTitle) {
                            titleSaveWork?.cancel()
                            NoteStore.shared.updateTitle(id: note.id, title: title)
                }
                .contextMenu {
                    if note.hasCustomTitle {
                        Button(L10n.text("note.title_reset")) {
                            title = ""
                            NoteStore.shared.updateTitle(id: note.id, title: "")
                        }
                    }
                }

                Spacer()
                Text(L10n.format("note.edited", Fmt.ago(note.modified)))
                    .font(.system(size: 10.5)).foregroundStyle(pal.ink.opacity(0.65))

                NoteTextDirectionMenu(direction: note.textDirection,
                                      foreground: pal.ink.opacity(0.65)) {
                    NoteStore.shared.setTextDirection(id: note.id, direction: $0)
                }

                if note.archived {
                    Button(L10n.text("action.restore")) { NoteStore.shared.setArchived(id: note.id, false) }
                        .controlSize(.small)
                } else {
                    Button(L10n.text("action.archive")) { NoteStore.shared.setArchived(id: note.id, true) }
                        .controlSize(.small)
                }
                Button {
                    NoteStore.shared.delete(id: note.id)
                } label: {
                    Image(systemName: "trash").font(.system(size: 11))
                }
                .buttonStyle(.plain).foregroundStyle(pal.ink.opacity(0.65))
            }
            .padding(.horizontal, 16)
            .padding(.top, 34)
            .padding(.bottom, 10)
            .background(pal.paper)

            NoteTextView(text: $text, ink: NSColor(pal.ink), bridge: bridge, noteID: note.id,
                         autofocus: false, fontSize: Settings.noteFontSize,
                         markdownEnabled: Settings.markdownStyling,
                         textDirection: note.textDirection,
                         styleToken: "\(note.color)|\(Settings.noteFontSize)|\(Settings.noteFontName)|\(Settings.markdownStyling)")
                .background(pal.paper)
        }
        .environment(\.colorScheme, .light)
        .onAppear {
            text = note.body
            title = note.title
        }
        .onChange(of: note.id) { _, _ in
            text = note.body
            title = note.title
        }
        .onChange(of: text) { _, v in
            let document = Note.splitDocumentTitle(title: title, body: v)
            if document.body != v {
                title = document.title
                text = document.body
                return
            }
            saveWork?.cancel()
            let w = DispatchWorkItem { NoteStore.shared.updateBody(id: note.id, body: v) }
            saveWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
        }
        .onChange(of: title) { _, v in
            titleSaveWork?.cancel()
            let w = DispatchWorkItem { NoteStore.shared.updateTitle(id: note.id, title: v) }
            titleSaveWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
        }
        .onDisappear {
            saveWork?.cancel()
            titleSaveWork?.cancel()
            NoteStore.shared.updateBody(id: note.id, body: text)
            NoteStore.shared.updateTitle(id: note.id, title: title)
        }
    }
}
