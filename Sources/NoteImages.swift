import AppKit
import CryptoKit
import UniformTypeIdentifiers

/// Immutable, encrypted attachments. References travel with the Markdown;
/// exports embed their bytes so they do not depend on this Mac's files.
enum NotyImages {
    static let directory = Paths.support.appendingPathComponent("Images", isDirectory: true)
    static let previewLimit = NSSize(width: 200, height: 140)
    static let prefix = "noty-image:"
    private static let references = try! NSRegularExpression(pattern: "noty-image:([a-f0-9]{64})")
    private static let embedded = try! NSRegularExpression(pattern: "data:image/png;base64,([A-Za-z0-9+/=]+)")
    private static let cache = NSCache<NSString, NSImage>()

    enum ImageError: LocalizedError {
        case unreadable
        var errorDescription: String? { L10n.text("image.unreadable") }
    }

    static func id(in reference: String) -> String? {
        guard reference.hasPrefix(prefix) else { return nil }
        let parts = reference.dropFirst(prefix.count).split(separator: "#", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        if parts.count == 2 {
            guard parts[1].hasPrefix("width="), let width = Int(parts[1].dropFirst(6)), (1...4096).contains(width) else { return nil }
        }
        let id = String(parts[0])
        guard id.count == 64, id.allSatisfy({ $0.isASCII && ("0123456789abcdef".contains($0)) }) else { return nil }
        return id
    }

    static func requestedWidth(in reference: String) -> CGFloat? {
        guard id(in: reference) != nil, let suffix = reference.split(separator: "#").dropFirst().first,
              let width = Double(suffix.dropFirst(6)) else { return nil }
        return CGFloat(width)
    }

    static func resizedReference(_ reference: String, width: CGFloat) -> String? {
        guard let id = id(in: reference), width.isFinite else { return nil }
        return prefix + id + "#width=\(Int(min(4096, max(1, width)).rounded()))"
    }

    @discardableResult
    static func store(_ data: Data, in directory: URL = directory) throws -> String {
        guard let bitmap = NSBitmapImageRep(data: data), bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0 else { throw ImageError.unreadable }
        // Keep PNG bytes stable across export/import. AppKit can change PNG
        // metadata on each re-encode, which would otherwise change its hash.
        let signature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        guard let png = data.starts(with: signature) ? data : bitmap.representation(using: .png, properties: [:]) else {
            throw ImageError.unreadable
        }
        let id = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent(id)
        if !FileManager.default.fileExists(atPath: url.path) {
            try Crypto.shared.seal(png).write(to: url, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        return prefix + id
    }

    static func data(for reference: String, in directory: URL = directory) throws -> Data {
        guard let id = id(in: reference) else { throw ImageError.unreadable }
        return try Crypto.shared.open(Data(contentsOf: directory.appendingPathComponent(id)))
    }

    static func image(for reference: String) -> NSImage? {
        if let image = cache.object(forKey: reference as NSString) { return image }
        guard let data = try? data(for: reference), let image = NSImage(data: data) else { return nil }
        let originalSize = image.size
        image.size = previewSize(for: originalSize, requestedWidth: requestedWidth(in: reference))
        cache.totalCostLimit = 64 * 1024 * 1024
        cache.countLimit = 32
        cache.setObject(image, forKey: reference as NSString,
                        cost: Int(originalSize.width * originalSize.height * 4))
        return image
    }

    static func previewSize(for size: NSSize, requestedWidth: CGFloat? = nil) -> NSSize {
        guard size.width > 0, size.height > 0 else { return .zero }
        if let width = requestedWidth, width > 0 {
            return NSSize(width: width, height: size.height * width / size.width)
        }
        let scale = min(1, previewLimit.width / size.width, previewLimit.height / size.height)
        return NSSize(width: size.width * scale, height: size.height * scale)
    }

    static func markdown(for data: Data) throws -> String {
        "![\(L10n.text("image.alt"))](\(try store(data)))"
    }

    static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? [])
            .filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }
    }

    static func paste(_ pasteboard: NSPasteboard) -> String? {
        do {
            let urls = fileURLs(from: pasteboard)
            if !urls.isEmpty {
                return try urls.map { url in
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try markdown(for: Data(contentsOf: url))
                }.joined(separator: "\n\n")
            }
            guard let data = PasteboardImageReader.imageData(from: pasteboard) else { return nil }
            return try markdown(for: data)
        } catch {
            report(error)
            // Consume a failed image paste without inserting a temporary path.
            return ""
        }
    }

    /// A self-contained Markdown representation also keeps the existing JSON
    /// archive format backward compatible, without a separate asset manifest.
    static func portable(_ source: String, directory: URL = directory) throws -> String {
        let ns = source as NSString
        let output = NSMutableString(string: source)
        for match in references.matches(in: source, range: NSRange(location: 0, length: ns.length)).reversed() {
            let bytes = try data(for: ns.substring(with: match.range), in: directory)
            output.replaceCharacters(in: match.range, with: "data:image/png;base64," + bytes.base64EncodedString())
        }
        return output as String
    }

    static func importing(_ source: String, directory: URL = directory) throws -> String {
        let ns = source as NSString
        let output = NSMutableString(string: source)
        for match in embedded.matches(in: source, range: NSRange(location: 0, length: ns.length)).reversed() {
            guard let bytes = Data(base64Encoded: ns.substring(with: match.range(at: 1))) else { throw ImageError.unreadable }
            output.replaceCharacters(in: match.range, with: try store(bytes, in: directory))
        }
        return output as String
    }

    static func report(_ error: Error) {
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = L10n.text("image.failed")
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}

struct NotyImageProvider: EmbeddedImageProvider {
    func image(for reference: EmbeddedImageRequest) -> NSImage? { NotyImages.image(for: reference.name) }
    func fingerprint() -> AnyHashable { "noty-local-images-v1" }
}
