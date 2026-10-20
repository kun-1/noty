import Foundation

/// File-backed diagnostic log. NSLog → syslog was not surfacing in `log show`
/// for this sandboxed/LSUIElement binary, so we write directly to disk and let
/// the user tail the file. Append-only, line-buffered, no allocations on the
/// hot path beyond the message itself.
enum NotyDiag {
    private static let queue = DispatchQueue(label: "app.noty.diag", qos: .utility)
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private static var logURL: URL? = {
        guard let support = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        let dir = support.appendingPathComponent("Noty", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir,
                                                 withIntermediateDirectories: true)
        return dir.appendingPathComponent("diag.log")
    }()

    static func log(_ message: @autoclosure @escaping () -> String,
                    file: String = #fileID, line: Int = #line) {
        guard let url = logURL else { return }
        let stamp = formatter.string(from: Date())
        let text = "[\(stamp)] \(file):\(line) \(message())\n"
        queue.async {
            if let data = text.data(using: .utf8) {
                if FileManager.default.fileExists(atPath: url.path) {
                    if let handle = try? FileHandle(forWritingTo: url) {
                        defer { try? handle.close() }
                        _ = try? handle.seekToEnd()
                        try? handle.write(contentsOf: data)
                    }
                } else {
                    try? data.write(to: url)
                }
            }
        }
    }

    /// Truncate the log on app launch so a stale tail does not confuse a fresh
    /// diagnostic pass.
    static func reset() {
        guard let url = logURL else { return }
        queue.sync {
            try? "".write(to: url, atomically: true, encoding: .utf8)
        }
        log("diag reset")
    }
}
