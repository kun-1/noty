import AppKit

/// What to do when the notes are there but the key that opens them is not. A
/// second copy of the key is tried first, without asking. Failing that the user
/// chooses, and no choice deletes anything.
enum KeyRecovery {
    static func copyURL(in support: URL) -> URL { support.appendingPathComponent("Backups/note.key") }

    /// Keep a second copy of a key known to open the notes.
    static func saveCopy(in support: URL = Paths.support) {
        let copy = copyURL(in: support)
        guard let key = try? Data(contentsOf: support.appendingPathComponent("note.key")), key.count == 32,
              (try? Data(contentsOf: copy)) != key else { return }
        do {
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: copy)
            try Crypto.install(key, at: copy)
        } catch { NSLog("Noty: could not copy the key — \(error.localizedDescription)") }
    }

    /// True when the copy opened the notes and is back in place.
    static func restoreCopy(in support: URL = Paths.support) -> Bool {
        do {
            try putBack(copyURL(in: support), in: support)
            NSLog("Noty: note.key restored from its copy")
            return true
        } catch { return false }
    }

    /// Install `candidate` as the key, once it has proved to open the notes. A key
    /// that does not is kept under another name rather than overwritten.
    static func putBack(_ candidate: URL, in support: URL = Paths.support) throws {
        let data = try Data(contentsOf: candidate)
        guard data.count == 32 else { throw StorageError.invalidKey }
        _ = try Store(dbURL: support.appendingPathComponent("notes.db"), crypto: Crypto(keyURL: candidate)).load()
        let key = support.appendingPathComponent("note.key")
        if FileManager.default.fileExists(atPath: key.path) {
            try FileManager.default.moveItem(at: key, to: support.appendingPathComponent("note.key.replaced-\(stamp())"))
        }
        try Crypto.install(data, at: key)
    }

    /// Move everything that belongs to the locked notes into a dated folder. If a
    /// move fails, what already moved goes back.
    @discardableResult
    static func setAside(in support: URL = Paths.support) throws -> URL {
        let files = FileManager.default
        let folder = support.appendingPathComponent("Locked notes \(stamp())", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        var moved: [(from: URL, to: URL)] = []
        do {
            for name in ["notes.db", "notes.db-wal", "notes.db-shm", "Images", "note.key", "Backups/note.key"] {
                let from = support.appendingPathComponent(name)
                guard files.fileExists(atPath: from.path) else { continue }
                let to = folder.appendingPathComponent(name.replacingOccurrences(of: "Backups/", with: "copy of "))
                try files.moveItem(at: from, to: to)
                moved.append((from, to))
            }
        } catch {
            for item in moved.reversed() { try? files.moveItem(at: item.to, to: item.from) }
            rmdir(folder.path)      // refuses unless it is empty
            throw error
        }
        return folder
    }

    private static func stamp() -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH.mm.ss.SSS"
        return format.string(from: Date())
    }

    // MARK: Asking

    static func present(_ error: Error) {
        guard (error as? StorageError)?.isAboutKey == true else {
            // Nothing the user can choose would help, and carrying on would show an
            // empty deck over notes that are still there.
            _ = ask(L10n.text("storage.error_title"), error.localizedDescription, [L10n.text("menu.quit")])
            return NSApp.terminate(nil)
        }
        switch ask(L10n.text("storage.key_title"),
                   error.localizedDescription + "\n\n" + L10n.text("storage.key_body"),
                   [L10n.text("storage.key_locate"), L10n.text("storage.start_over"), L10n.text("menu.quit")]) {
        case .alertFirstButtonReturn: locate(error)
        case .alertSecondButtonReturn: startOver(error)
        default: NSApp.terminate(nil)
        }
    }

    private static func locate(_ original: Error) {
        let panel = NSOpenPanel()
        panel.message = L10n.text("storage.key_locate_message")
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return again(original) }
        do {
            try putBack(url)
            relaunch()
        } catch {
            _ = ask(L10n.text("storage.key_rejected"), L10n.text("storage.key_rejected_body"), [])
            again(original)
        }
    }

    private static func startOver(_ original: Error) {
        guard ask(L10n.text("storage.start_over"), L10n.text("storage.start_over_body"),
                  [L10n.text("storage.start_over"), L10n.text("action.cancel")]) == .alertFirstButtonReturn
        else { return again(original) }
        do {
            // An open database would tidy up its files by name on the way out, and
            // by then those names belong to the new one.
            NoteStore.shared.close()
            try setAside()
            relaunch()
        } catch {
            _ = ask(L10n.text("storage.error_title"), error.localizedDescription, [])
            NSApp.terminate(nil)
        }
    }

    private static func again(_ error: Error) { DispatchQueue.main.async { present(error) } }

    private static func ask(_ title: String, _ body: String, _ buttons: [String]) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        alert.alertStyle = .warning
        buttons.forEach { alert.addButton(withTitle: $0) }
        NSApp.activate()
        return alert.runModal()
    }

    private static func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            // Even if that failed this process is done; opening Noty again picks up
            // from the recovered files.
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
