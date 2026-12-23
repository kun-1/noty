import CryptoKit
import Darwin
import Foundation

enum StorageError: LocalizedError {
    case missingKey, invalidKey, wrongKey, corruptBody, database(String)

    /// The notes are intact and only the key is the problem.
    var isAboutKey: Bool {
        switch self {
        case .missingKey, .invalidKey, .wrongKey: true
        case .corruptBody, .database: false
        }
    }

    var errorDescription: String? {
        switch self {
        case .missingKey: L10n.text("storage.missing_key")
        case .invalidKey: L10n.text("storage.invalid_key")
        case .wrongKey: L10n.text("storage.wrong_key")
        case .corruptBody: L10n.text("storage.corrupt_body")
        case .database(let message): message
        }
    }
}

/// AES-GCM for note bodies and images. A key is only ever made while there is
/// nothing it would have to open, and one that is already there is never replaced:
/// either would leave every existing note unreadable.
final class Crypto {
    static let shared = Crypto(keyURL: Paths.key) { !Store.holdsNotes(at: Paths.db) }

    private let keyURL: URL
    private let mayCreate: () -> Bool
    private var cached: SymmetricKey?

    init(keyURL: URL, mayCreate: @escaping () -> Bool = { false }) {
        self.keyURL = keyURL
        self.mayCreate = mayCreate
    }

    /// Read the file again, after a key has been put back.
    func forget() { cached = nil }

    @discardableResult
    func key() throws -> SymmetricKey {
        if let cached { return cached }
        if !FileManager.default.fileExists(atPath: keyURL.path) {
            guard mayCreate() else { throw StorageError.missingKey }
            do {
                try Self.install(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }, at: keyURL)
            } catch let error as NSError where error.code == Int(EEXIST) {
                // Another copy of Noty got there first; its key is the one to use.
            }
        }
        let data = try Data(contentsOf: keyURL)
        guard data.count == 32 else { throw StorageError.invalidKey }
        let key = SymmetricKey(data: data)
        cached = key
        return key
    }

    func seal(_ data: Data) throws -> Data {
        guard let sealed = try AES.GCM.seal(data, using: key()).combined else { throw StorageError.corruptBody }
        return sealed
    }

    func open(_ data: Data) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key())
    }

    /// Written in full elsewhere first, then linked into place. The link fails if a
    /// key is already there, so this cannot overwrite one or leave half of one.
    static func install(_ data: Data, at destination: URL) throws {
        func failure() -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(errno == 0 ? EIO : errno)) }
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".note-key-\(UUID().uuidString)")
        let file = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard file >= 0 else { throw failure() }
        defer { Darwin.close(file); Darwin.unlink(temporary.path) }
        let count = data.withUnsafeBytes { Darwin.write(file, $0.baseAddress, $0.count) }
        guard count == data.count, fsync(file) == 0 else { throw failure() }
        guard Darwin.link(temporary.path, destination.path) == 0 else { throw failure() }
    }
}
