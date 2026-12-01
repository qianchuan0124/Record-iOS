import Foundation

nonisolated enum PendingImportLog {
    private static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("pending-import.log")
    }

    static func write(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        var data = (try? Data(contentsOf: url)) ?? Data()
        if data.count > 128_000 {
            data = data.suffix(64_000)
        }
        data.append(Data("[\(stamp)] \(message)\n".utf8))
        try? data.write(to: url, options: .atomic)
    }
}
