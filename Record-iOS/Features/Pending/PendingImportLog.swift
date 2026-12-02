import Foundation

nonisolated enum PendingImportLog {
    private static let queue = DispatchQueue(label: "record.pending-import.log")

    private static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("pending-import.log")
    }

    static func write(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = Data("[\(stamp)] \(message)\n".utf8)
        queue.async {
            let url = url
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            if let size = try? handle.seekToEnd(), size > 128_000 {
                try? handle.seek(toOffset: size - 64_000)
                if let tail = try? handle.readToEnd() {
                    try? handle.truncate(atOffset: 0)
                    try? handle.seek(toOffset: 0)
                    try? handle.write(contentsOf: tail)
                }
            }
            try? handle.write(contentsOf: line)
        }
    }
}
