import Foundation
import Combine

/// Observable in-memory model. SQLite is written through on every mutation;
/// the array is the single source of truth for every window and deck.
final class NoteStore: ObservableObject {
    static let shared = NoteStore()

    @Published private(set) var notes: [Note] = []
    /// Deleted notes, newest first. Kept apart from `notes`, so nothing that lists,
    /// searches or exports notes has to know about them.
    @Published private(set) var trash: [Note] = []
    /// Why the notes could not be read. Nothing is shown or saved while it is set.
    private(set) var loadError: Error?
    /// Set when a note is deleted, cleared after the 10 s undo window elapses.
    @Published var pendingUndo: PendingDelete?

    private let store: Store
    private let support: URL
    private var undoTimer: Timer?

    struct PendingDelete: Equatable {
        let note: Note
        let deadline: Date
    }

    static let trashDays = 30

    /// Anything but the shared store is for tests, on a folder of their own.
    init(support: URL = Paths.support) {
        let database = support.appendingPathComponent("notes.db")
        let crypto = support == Paths.support ? Crypto.shared
            : Crypto(keyURL: support.appendingPathComponent("note.key")) { !Store.holdsNotes(at: database) }
        self.support = support
        store = Store(dbURL: database, crypto: crypto)
        do {
            do { try read() } catch let error as StorageError where error.isAboutKey {
                guard KeyRecovery.restoreCopy(in: support) else { throw error }
                crypto.forget()
                try read()
            }
        } catch {
            NSLog("Noty: notes not loaded — \(error.localizedDescription)")
            loadError = error
            store.isReadOnly = true
            return
        }
        migrateIndependentTitles()
        purgeTrash()
        if notes.isEmpty, trash.isEmpty, store.unreadable.isEmpty { seedWelcomeNote() }
        if store.unreadable.isEmpty { KeyRecovery.saveCopy(in: support) }
    }

    private func read() throws {
        let all = try store.load()
        notes = all.filter { $0.deletedAt == nil }
        trash = all.filter { $0.deletedAt != nil }.sorted { $0.deletedAt! > $1.deletedAt! }
    }

    /// Notes that are in the database but would not open.
    var unreadable: Set<String> { store.unreadable }

    func close() { store.close() }

    // MARK: Derived collections

    var active: [Note] { notes.filter { !$0.archived }.sorted { $0.order < $1.order } }
    var archived: [Note] { notes.filter { $0.archived }.sorted { $0.modified > $1.modified } }

    func note(id: String) -> Note? { notes.first { $0.id == id } }
    func trashed(id: String) -> Note? { trash.first { $0.id == id } }

    private func migrateIndependentTitles() {
        let key = "independentTitlesV1"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        var converted = notes
        for i in converted.indices { converted[i].separateLegacyTitle() }
        guard converted != notes else {
            UserDefaults.standard.set(true, forKey: key)
            return
        }
        // The backup uses the existing encrypted database format and includes
        // archived notes. If it cannot be written, leave the live data alone.
        do {
            let directory = support.appendingPathComponent("Backups", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try store.backup(to: directory.appendingPathComponent("before-independent-titles-\(UUID().uuidString).db"))
        } catch {
            NSLog("Noty: title migration skipped: \(error.localizedDescription)")
            return
        }
        let changed = zip(notes, converted).compactMap { old, new in old != new ? new : nil }
        guard store.upsertAtomically(changed) else {
            NSLog("Noty: title migration rolled back")
            return
        }
        notes = converted
        UserDefaults.standard.set(true, forKey: key)
    }

    // MARK: Mutations

    @discardableResult
    func create(body: String = "", title: String = "", color: Int? = nil) -> Note {
        var n = Note()
        n.order = (active.map(\.order).min() ?? 0) - 1   // newest sits at the top of the deck
        if let color { n.color = color }
        n.body = body
        n.title = title
        // Imported full Markdown documents commonly begin with their title.
        // Plain text entered into a new blank card remains body text.
        if body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("# ") {
            n.separateLegacyTitle()
        }
        notes.append(n)
        store.upsert(n)
        return n
    }

    func updateTitle(id: String, title: String) {
        if let i = trash.firstIndex(where: { $0.id == id }), trash[i].title != title {
            trash[i].title = title
            store.upsert(trash[i])
        }
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        guard notes[i].title != title else { return }
        notes[i].title = title
        notes[i].modified = Date()
        store.upsert(notes[i])
    }

    func updateBody(id: String, body: String) {
        // The editor saves as it closes, which is after its note was deleted.
        if let i = trash.firstIndex(where: { $0.id == id }), trash[i].body != body {
            trash[i].body = body
            store.upsert(trash[i])
        }
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        guard notes[i].body != body else { return }
        notes[i].body = body
        notes[i].modified = Date()
        store.upsert(notes[i])
    }

    func toggleTask(id: String, line: Int) {
        guard let note = note(id: id), let body = Tasks.toggling(line: line, in: note.body) else { return }
        updateBody(id: id, body: body)
    }

    func togglePin(id: String) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[i].pinned.toggle()
        store.upsert(notes[i])
    }

    func cycleColor(id: String) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[i].color = NoteColor.nextIndex(after: notes[i].color)
        notes[i].modified = Date()
        store.upsert(notes[i])
    }

    func setColor(id: String, color: Int) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[i].color = color
        notes[i].modified = Date()
        store.upsert(notes[i])
    }

    func setTextDirection(id: String, direction: NoteTextDirection) {
        guard let i = notes.firstIndex(where: { $0.id == id }),
              notes[i].textDirection != direction else { return }
        notes[i].textDirection = direction
        notes[i].modified = Date()
        store.upsert(notes[i])
    }

    func setArchived(id: String, _ archived: Bool) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[i].archived = archived
        notes[i].modified = Date()
        if !archived { notes[i].order = (active.map(\.order).min() ?? 0) - 1 }
        store.upsert(notes[i])
    }

    /// Moves the note to the trash, with ten seconds to undo on the spot. A note
    /// with nothing in it is simply gone; it would only be litter there.
    func delete(id: String) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        let doomed = notes[i]
        notes.remove(at: i)
        if doomed.isEmpty {
            store.delete(id: id)
        } else {
            var note = doomed
            note.deletedAt = Date()
            trash.insert(note, at: 0)
            store.upsert(note)
        }
        purgeTrash()
        pendingUndo = PendingDelete(note: doomed, deadline: Date().addingTimeInterval(10))
        undoTimer?.invalidate()
        undoTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
            DispatchQueue.main.async { self?.pendingUndo = nil }
        }
    }

    func undoDelete() {
        guard let p = pendingUndo else { return }
        undoTimer?.invalidate()
        pendingUndo = nil
        guard trashed(id: p.note.id) == nil else { return restore(id: p.note.id) }
        notes.append(p.note)
        store.upsert(p.note)
    }

    // MARK: Trash

    /// Back to where it was, in the deck or in the archive.
    func restore(id: String) {
        guard let i = trash.firstIndex(where: { $0.id == id }) else { return }
        var note = trash.remove(at: i)
        note.deletedAt = nil
        notes.append(note)
        store.upsert(note)
        if pendingUndo?.note.id == id { pendingUndo = nil }
    }

    func deleteForever(_ ids: [String]) {
        if let pending = pendingUndo, ids.contains(pending.note.id) { pendingUndo = nil }
        trash.removeAll { ids.contains($0.id) }
        ids.forEach { store.delete(id: $0) }
    }

    private func purgeTrash() {
        let old = trash.filter { $0.trashDaysLeft <= 0 }.map(\.id)
        if !old.isEmpty { deleteForever(old) }
    }

    /// Move a note `slots` positions up or down the deck, rewriting the order
    /// column densely so repeated drags cannot drift the values apart.
    func reorder(id: String, by slots: Int) {
        var list = active
        guard slots != 0, let from = list.firstIndex(where: { $0.id == id }) else { return }
        let to = min(max(0, from + slots), list.count - 1)
        guard to != from else { return }
        let moved = list.remove(at: from)
        list.insert(moved, at: to)
        for (rank, n) in list.enumerated() {
            guard let i = notes.firstIndex(where: { $0.id == n.id }),
                  notes[i].order != Double(rank) else { continue }
            notes[i].order = Double(rank)
            store.upsert(notes[i])
        }
    }

    func move(id: String, before otherID: String?) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        let list = active
        let newOrder: Double
        if let otherID, let target = list.firstIndex(where: { $0.id == otherID }) {
            let upper = list[target].order
            let lower = target > 0 ? list[target - 1].order : upper - 2
            newOrder = (upper + lower) / 2
        } else {
            newOrder = (list.map(\.order).max() ?? 0) + 1
        }
        notes[i].order = newOrder
        store.upsert(notes[i])
    }

    /// Bulk insert used by import — returns how many notes landed.
    @discardableResult
    func ingest(_ incoming: [Note]) -> Int {
        var added = 0
        var base = (notes.map(\.order).min() ?? 0) - 1
        for var n in incoming {
            n.separateLegacyTitle()
            if note(id: n.id) != nil || trashed(id: n.id) != nil || unreadable.contains(n.id) {
                n.id = UUID().uuidString
            }
            n.order = base
            base -= 1
            notes.append(n)
            store.upsert(n)
            added += 1
        }
        return added
    }

    private func seedWelcomeNote() {
        create(body: L10n.text("welcome.note_body"))
    }
}

extension Note {
    /// Whole days until the trash lets go of it.
    var trashDaysLeft: Int {
        guard let deletedAt else { return NoteStore.trashDays }
        return Int(ceil(Double(NoteStore.trashDays) - Date().timeIntervalSince(deletedAt) / 86400))
    }
}
