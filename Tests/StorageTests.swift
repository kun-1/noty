import Foundation

/// The key and the trash, each on a folder of its own.
enum StorageTests {
    static func run(check: (Bool, String) -> Void) {
        let files = FileManager.default
        func folder(_ body: (URL) throws -> Void) {
            let url = files.temporaryDirectory.appendingPathComponent("noty-storage-\(UUID().uuidString)", isDirectory: true)
            defer { try? files.removeItem(at: url) }
            do {
                try files.createDirectory(at: url, withIntermediateDirectories: true)
                try body(url)
            } catch { check(false, "storage test threw \(error)") }
        }
        func key(_ url: URL) -> URL { url.appendingPathComponent("note.key") }
        func copy(_ url: URL) -> URL { KeyRecovery.copyURL(in: url) }
        /// A deck with one note, closed again.
        func seed(_ url: URL) -> String {
            let store = NoteStore(support: url)
            let id = store.create(body: "秘密", title: "t").id
            store.close()
            return id
        }

        folder { url in
            let id = seed(url), original = try Data(contentsOf: key(url))
            check(original.count == 32 && (try? Data(contentsOf: copy(url))) == original, "first run makes a key and a copy")
            let mode = try files.attributesOfItem(atPath: copy(url).path)[.posixPermissions] as? Int
            check(mode == 0o600, "the copy is as private as the key")

            // Lost, then damaged, then replaced: the copy puts it right each time.
            for (what, damage) in [("lost", { try files.removeItem(at: key(url)) }),
                                   ("damaged", { try Data([1, 2]).write(to: key(url)) }),
                                   ("replaced", { try Data(repeating: 7, count: 32).write(to: key(url)) })] as [(String, () throws -> Void)] {
                try damage()
                let store = NoteStore(support: url)
                check(store.loadError == nil && store.note(id: id)?.body == "秘密", "a \(what) key comes back from its copy")
                check((try? Data(contentsOf: key(url))) == original, "and is the \(what) one's original")
                store.close()
            }

            // Without the copy either, nothing may be made up or written.
            for damage in [{ try files.removeItem(at: key(url)) }, { try Data(repeating: 7, count: 32).write(to: key(url)) }] as [() throws -> Void] {
                let good = url.appendingPathComponent("kept.key")
                try original.write(to: good)
                try? files.removeItem(at: copy(url))
                try damage()
                let had = files.fileExists(atPath: key(url).path)
                let store = NoteStore(support: url)
                check(store.loadError != nil && store.notes.isEmpty, "locked notes are reported, not shown as an empty deck")
                _ = store.create(body: "must not be saved")
                store.delete(id: id)
                store.close()
                check(files.fileExists(atPath: key(url).path) == had, "no new key appears over locked notes")
                check(!files.fileExists(atPath: copy(url).path), "a key that does not fit is not copied")
                let wrong = url.appendingPathComponent("wrong.key")
                try Data(repeating: 9, count: 32).write(to: wrong)
                check((try? KeyRecovery.putBack(wrong, in: url)) == nil, "a key that does not fit is refused")
                try KeyRecovery.putBack(good, in: url)
                let again = NoteStore(support: url)
                check(again.loadError == nil && again.note(id: id)?.body == "秘密" && !again.notes.contains { $0.body == "must not be saved" },
                      "the right key brings everything back untouched")
                again.close()
            }

            // One bad note among good ones is hidden, kept, and cannot be written over.
            let database = url.appendingPathComponent("notes.db")
            let foreign = Store(dbURL: database, crypto: Crypto(keyURL: url.appendingPathComponent("wrong.key")))
            check(foreign.upsert(Note(id: "bad", body: "x")), "fixture")
            foreign.close()
            let store = NoteStore(support: url)
            check(store.loadError == nil && store.unreadable == ["bad"] && store.note(id: id) != nil, "one unreadable note does not lock the rest")
            store.ingest([Note(id: "bad", title: "z", body: "imported")])
            check(store.notes.contains { $0.body == "imported" && $0.id != "bad" }, "importing under its id makes a new note")
            store.close()
            let still = try Store(dbURL: database, crypto: Crypto(keyURL: key(url)))
            _ = try still.load()
            check(still.unreadable == ["bad"], "the unreadable note is still there")
            still.close()

            // Starting over keeps every file.
            let aside = try KeyRecovery.setAside(in: url)
            check(!files.fileExists(atPath: database.path) && !files.fileExists(atPath: key(url).path), "starting over clears the way")
            let kept = try Store(dbURL: aside.appendingPathComponent("notes.db"),
                                 crypto: Crypto(keyURL: aside.appendingPathComponent("note.key"))).load()
            check(kept.contains { $0.id == id && $0.body == "秘密" }, "and the notes set aside still open with their key")
            let fresh = NoteStore(support: url)
            check(fresh.loadError == nil && fresh.notes.count == 1 && (try? Data(contentsOf: key(url))) != original, "a new deck gets a new key")
            fresh.close()
        }

        folder { url in
            var store = NoteStore(support: url)
            func reopen() { store.close(); store = NoteStore(support: url) }
            store.notes.map(\.id).forEach { store.delete(id: $0) }
            store.deleteForever(store.trash.map(\.id))
            let a = store.create(body: "甲", title: "a").id, b = store.create(body: "乙", title: "b").id
            store.setArchived(id: b, true)
            store.delete(id: a); store.delete(id: b)
            check(store.notes.isEmpty && store.trash.map(\.id) == [b, a], "deleted notes go to the trash, newest first")
            store.updateBody(id: a, body: "甲，最后一句")
            reopen()
            check(store.notes.isEmpty && store.trash.map(\.id) == [b, a], "and are still there after a relaunch, with no welcome note")
            check(store.trashed(id: a)?.body == "甲，最后一句", "what was typed just before deleting is kept")
            check(store.trash[0].trashDaysLeft == NoteStore.trashDays, "with the full time left")
            store.restore(id: a); store.restore(id: b)
            reopen()
            check(store.active.map(\.id) == [a] && store.archived.map(\.id) == [b] && store.trash.isEmpty, "each goes back where it came from")

            store.delete(id: a); store.undoDelete()
            check(store.active.map(\.id) == [a] && store.trash.isEmpty && store.pendingUndo == nil, "undo takes it out of the trash")
            let blank = store.create().id
            store.delete(id: blank)
            check(store.trash.isEmpty, "an empty note is not worth keeping")
            store.undoDelete()
            check(store.note(id: blank) != nil, "but can still be undone")

            store.delete(id: a)
            store.ingest([Note(id: a, title: "z", body: "copy")])
            check(store.trashed(id: a)?.body == "甲，最后一句" && store.active.contains { $0.body == "copy" }, "an import does not overwrite a trashed note")
            store.deleteForever([a])
            reopen()
            check(store.trash.isEmpty && store.note(id: a) == nil && store.pendingUndo == nil, "deleting forever does")

            store.close()
            let raw = Store(dbURL: url.appendingPathComponent("notes.db"), crypto: Crypto(keyURL: key(url)))
            _ = raw.upsert(Note(id: "old", body: "o", deletedAt: Date().addingTimeInterval(-30 * 86400 - 60)))
            _ = raw.upsert(Note(id: "new", body: "n", deletedAt: Date().addingTimeInterval(-29 * 86400)))
            raw.close()
            store = NoteStore(support: url)
            check(store.trash.map(\.id) == ["new"] && store.trash[0].trashDaysLeft == 1, "the trash lets go after thirty days, not before")
            store.close()
        }
    }
}
