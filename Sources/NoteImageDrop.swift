import AppKit
import UniformTypeIdentifiers

extension NativeTextView {
    func registerImageDrops() {
        registerForDraggedTypes([.fileURL, .png, .tiff, .URL] +
            NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
    }

    private func imagePromises(on pasteboard: NSPasteboard) -> [NSFilePromiseReceiver] {
        (pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil)
            as? [NSFilePromiseReceiver] ?? []).filter { receiver in
                receiver.fileTypes.contains { UTType($0)?.conforms(to: .image) == true }
                || receiver.fileNames.contains { UTType(filenameExtension: ($0 as NSString).pathExtension)?.conforms(to: .image) == true }
            }
    }

    private func acceptsImage(_ pasteboard: NSPasteboard) -> Bool {
        guard isEditable, onPasteImage != nil else { return false }
        // Do not ask the source to materialize raw bytes during drag hover.
        return !imagePromises(on: pasteboard).isEmpty || !NotyImages.fileURLs(from: pasteboard).isEmpty
            || pasteboard.availableType(from: [.png, .tiff]) != nil
    }

    /// A link dragged out of a browser: its address bar, a tab, or on a page. A
    /// dragged selection carries text of its own and is left to the text view.
    private func link(on pasteboard: NSPasteboard) -> String? {
        guard isEditable, let url = pasteboard.string(forType: .URL),
              url.hasPrefix("http://") || url.hasPrefix("https://") else { return nil }
        let name = pasteboard.string(forType: NSPasteboard.PasteboardType("public.url-name"))
        return Clipper.link(title: name, url: url)
    }

    private func acceptsDrop(_ pasteboard: NSPasteboard) -> Bool {
        acceptsImage(pasteboard) || link(on: pasteboard) != nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        acceptsDrop(sender.draggingPasteboard) ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        acceptsDrop(sender.draggingPasteboard) ? .copy : super.draggingUpdated(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        acceptsDrop(sender.draggingPasteboard) || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let point = convert(sender.draggingLocation, from: nil)
        let location = min(characterIndexForInsertion(at: point), string.utf16.count)
        guard acceptsImage(sender.draggingPasteboard) else {
            guard let link = link(on: sender.draggingPasteboard) else { return super.performDragOperation(sender) }
            window?.makeFirstResponder(self)
            insertText(link, replacementRange: NSRange(location: location, length: 0))
            return true
        }
        let promises = imagePromises(on: sender.draggingPasteboard)
        // A screenshot thumbnail can advertise a future file URL. Receive its
        // promise before trying to read that not-yet-existing file.
        if !promises.isEmpty {
            receiveImagePromises(promises, at: location)
            return true
        }
        return insertDroppedImage(from: sender.draggingPasteboard, at: location)
    }

    @discardableResult
    func insertDroppedImage(from pasteboard: NSPasteboard, at location: Int) -> Bool {
        guard let markdown = onPasteImage?(pasteboard) else { return false }
        guard !markdown.isEmpty else { return false }
        window?.makeFirstResponder(self)
        setSelectedRange(NSRange(location: min(max(0, location), string.utf16.count), length: 0))
        insertBlockEmbed(markdown)
        return true
    }

    private func receiveImagePromises(_ promises: [NSFilePromiseReceiver], at location: Int) {
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("Noty-drop-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { NotyImages.report(error); return }
        let target = (delegate as? NativeTextViewCoordinator)?.documentId
        let original = string
        let group = DispatchGroup()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        var received: [(Int, String)] = []
        var failure: Error?
        for (index, promise) in promises.enumerated() {
            // Legacy promise receivers can deliver several files per receiver.
            let count = max(1, promise.fileNames.count)
            for _ in 0..<count { group.enter() }
            promise.receivePromisedFiles(atDestination: destination, options: [:], operationQueue: queue) { url, error in
                defer { group.leave() }
                do {
                    if let error { throw error }
                    let markdown = try NotyImages.markdown(for: Data(contentsOf: url))
                    DispatchQueue.main.sync { received.append((index, markdown)) }
                } catch { DispatchQueue.main.sync { failure = error } }
            }
        }
        group.notify(queue: .main) { [weak self] in
            defer { try? FileManager.default.removeItem(at: destination) }
            let markdown = received.sorted { $0.0 < $1.0 }.map(\.1).joined(separator: "\n\n")
            if !markdown.isEmpty {
                let editor = self.flatMap { view in
                    view.window != nil && (view.delegate as? NativeTextViewCoordinator)?.documentId == target ? view : nil
                } ?? Self.visibleImageEditor(for: target)
                if let editor {
                    // Preserve intervening edits; only reuse the drop offset
                    // when the source text has not changed while receiving.
                    editor.window?.makeFirstResponder(editor)
                    let offset = editor.string == original ? location : editor.selectedRange().location
                    editor.setSelectedRange(NSRange(location: min(offset, editor.string.utf16.count), length: 0))
                    editor.insertBlockEmbed(markdown)
                } else if let target, let note = NoteStore.shared.note(id: target) {
                    // Switching/closing a card while macOS writes the file must
                    // never send its screenshot into the newly selected note.
                    NoteStore.shared.updateBody(id: target, body: note.body + "\n\n" + markdown + "\n")
                }
            }
            if let failure { NotyImages.report(failure) }
        }
    }

    private static func visibleImageEditor(for id: String?) -> NativeTextView? {
        guard let id else { return nil }
        func find(in view: NSView) -> NativeTextView? {
            if let editor = view as? NativeTextView,
               (editor.delegate as? NativeTextViewCoordinator)?.documentId == id { return editor }
            return view.subviews.lazy.compactMap { find(in: $0) }.first
        }
        return NSApp.windows.filter(\.isVisible).compactMap(\.contentView).lazy.compactMap { find(in: $0) }.first
    }
}
