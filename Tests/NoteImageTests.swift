import AppKit
import SwiftUI

enum NoteImageTests {
    private struct Provider: EmbeddedImageProvider {
        let directory: URL
        func fingerprint() -> AnyHashable { directory.path }
        func image(for reference: EmbeddedImageRequest) -> NSImage? {
            guard let data = try? NotyImages.data(for: reference.name, in: directory) else { return nil }
            guard let image = NSImage(data: data) else { return nil }
            image.size = NotyImages.previewSize(for: image.size, requestedWidth: NotyImages.requestedWidth(in: reference.name))
            return image
        }
    }

    static func run(check: (Bool, String) -> Void) {
        check(NotyImages.previewSize(for: NSSize(width: 2000, height: 1000)) == NSSize(width: 200, height: 100),
              "landscape images must fit the compact preview width without distortion")
        check(NotyImages.previewSize(for: NSSize(width: 1000, height: 2000)) == NSSize(width: 70, height: 140),
              "portrait screenshots must fit the compact preview height without distortion")
        check(NotyImages.previewSize(for: NSSize(width: 40, height: 20)) == NSSize(width: 40, height: 20),
              "small images must retain their natural size")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("noty-image-tests-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 120, pixelsHigh: 60,
                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                          isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            for x in 0..<120 { for y in 0..<60 { bitmap.setColor(NSColor(deviceRed: 0.2, green: 0.5, blue: 0.9, alpha: 1), atX: x, y: y) } }
            let png = bitmap.representation(using: .png, properties: [:])!
            let reference = try NotyImages.store(png, in: directory)
            check(try NotyImages.store(png, in: directory) == reference, "identical image imports must share an immutable attachment")
            let stored = try Data(contentsOf: directory.appendingPathComponent(NotyImages.id(in: reference)!))
            check(stored != png && !stored.starts(with: png.prefix(8)), "image attachments must be encrypted at rest")
            let decoded = try NotyImages.data(for: reference, in: directory)
            check(NSImage(data: decoded)?.size == NSSize(width: 120, height: 60), "stored image must decrypt at its original dimensions")
            check(NotyImages.id(in: "noty-image:../../notes.db") == nil, "image references must reject filesystem traversal")
            do { _ = try NotyImages.store(Data("broken".utf8), in: directory); check(false, "invalid image must fail") }
            catch { }

            let markdown = "before\n![Image](\(reference))\nafter"
            let portable = try NotyImages.portable(markdown, directory: directory)
            check(portable.contains("data:image/png;base64,") && !portable.contains(NotyImages.prefix), "export must include image bytes rather than local paths")
            let secondDirectory = directory.appendingPathComponent("imported")
            let imported = try NotyImages.importing(portable, directory: secondDirectory)
            check(imported == markdown, "portable Markdown must import back with the same image reference")
            check(try NotyImages.data(for: reference, in: secondDirectory) == decoded, "image import must recreate its independent attachment")
            let resizedReference = NotyImages.resizedReference(reference, width: 320)!
            check(NotyImages.id(in: resizedReference) == NotyImages.id(in: reference), "resizing must keep the original immutable image")
            check(NotyImages.requestedWidth(in: resizedReference) == 320, "resized width must persist in the Markdown reference")
            let resizedMarkdown = "![Image](\(resizedReference))"
            check(try NotyImages.importing(NotyImages.portable(resizedMarkdown, directory: directory), directory: secondDirectory) == resizedMarkdown,
                  "resized image dimensions must survive portable export/import")
            var note = Note()
            note.body = portable
            let archive = StickyArchive(notes: [StickyNote(note)])
            let restored = try JSONDecoder().decode(StickyArchive.self, from: JSONEncoder().encode(archive))
            check(restored.notes.first?.body == portable, "existing note archive must round-trip embedded image bytes")

            let pb = NSPasteboard.withUniqueName()
            defer { pb.releaseGlobally() }
            pb.setData(png, forType: .png)
            check(PasteboardImageReader.canPasteImage(from: pb), "raw screenshot PNG must be recognized")
            let file = directory.appendingPathComponent("截图 中文.png")
            try png.write(to: file)
            pb.clearContents()
            pb.writeObjects([file as NSURL])
            check(NotyImages.fileURLs(from: pb) == [file], "Finder image URLs with Chinese names must be recognized")

            var value = "前文\n后文"
            var configuration = MarkdownEditorConfiguration.default
            configuration.services.images = Provider(directory: directory)
            configuration.imageEmbed.minimumWidth = 1
            let root = NativeTextViewWrapper(text: Binding(get: { value }, set: { value = $0 }),
                                            configuration: configuration, documentId: "image-test",
                                            onPasteImage: { _ in "![Image](\(reference))" })
            let hosting = NSHostingView(rootView: root)
            hosting.frame = NSRect(x: 0, y: 0, width: 400, height: 320)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            defer { window.close() }
            hosting.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            func find(_ view: NSView) -> NativeTextView? {
                if let text = view as? NativeTextView { return text }
                return view.subviews.lazy.compactMap { find($0) }.first
            }
            guard let tv = find(hosting), let storage = tv.textStorage else { check(false, "image test must mount native editor"); return }
            check(tv.insertDroppedImage(from: pb, at: 3), "image drop must insert through the native edit path")
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            check(value.hasPrefix("前文\n![Image](") && value.hasSuffix("\n后文"), "drop must preserve surrounding text at the requested location")
            var imageBounds: NSRect?
            storage.enumerateAttribute(.latexBounds, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
                if let rect = value as? NSValue { imageBounds = rect.rectValue }
            }
            check(imageBounds?.width == 120 && imageBounds?.height == 60, "inserted image must receive actual rendering bounds")
            let resizer = NoteImageResizeController(editor: tv)
            defer { resizer.detach() }
            resizer.update()
            guard let target = resizer.targets().first else { check(false, "rendered image must expose its actual resize geometry"); return }
            check(target.rect.width == 120 && target.rect.height == 60, "resize target must match rendered image bounds")
            check(tv.subviews.contains { $0 is NoteImageResizeHandle }, "each visible image must expose a native resize handle")
            check(resizer.applyWidth(180, to: target) != nil, "resize must edit the image's existing reference")
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            check(value.contains("#width=180"), "resize must reach the saved note binding")
            let resizedTarget = resizer.targets().first
            check(resizedTarget?.rect.width == 180 && resizedTarget?.rect.height == 90,
                  "resizing must update actual TextKit geometry and preserve aspect ratio")
            // AppKit only registers typing undo in a real application event.
            // Verify Cmd+Z / Shift+Cmd+Z separately in the installed app; this
            // command-line fixture verifies insertion, binding and rendering.
        } catch { check(false, "image regression failed: \(error)") }
    }
}
