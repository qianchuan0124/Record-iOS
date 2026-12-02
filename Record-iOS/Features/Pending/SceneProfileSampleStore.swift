import Foundation

nonisolated struct SceneStoredLine: Codable, Sendable {
    let text: String
    let midY: Double
    let minX: Double
    let maxX: Double

    init(_ line: OCRLine) {
        text = line.text
        midY = Double(line.midY)
        minX = Double(line.minX)
        maxX = Double(line.maxX)
    }

    var ocrLine: OCRLine {
        OCRLine(
            text: text,
            midY: CGFloat(midY),
            minX: CGFloat(minX),
            maxX: CGFloat(maxX)
        )
    }
}

nonisolated struct SceneStoredSample: Codable, Sendable {
    let lines: [SceneStoredLine]
    let fallbackDate: Date
    var updatedAt: Date?
}

@MainActor
final class SceneProfileSampleStore {
    static let shared = SceneProfileSampleStore()

    private static let filename = "scene-profile-samples.json"
    private static let cloudFilename = "record-scene-profile-samples.json"
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private var samples: [String: SceneStoredSample] = [:]

    init() {
        load()
    }

    func load(profileID: UUID) -> SceneStoredSample? {
        samples[profileID.uuidString]
    }

    func save(profileID: UUID, lines: [OCRLine], fallbackDate: Date) {
        guard !lines.isEmpty else { return }
        samples[profileID.uuidString] = SceneStoredSample(
            lines: lines.map(SceneStoredLine.init),
            fallbackDate: fallbackDate,
            updatedAt: Date()
        )
        persist()
    }

    func delete(profileID: UUID) {
        samples.removeValue(forKey: profileID.uuidString)
        persist()
    }

    func snapshot() -> [String: SceneStoredSample] {
        samples
    }

    func replace(_ value: [String: SceneStoredSample]) {
        samples = value
        persistLocal()
        writeCloud()
    }

    func syncWithCloud() {
        guard let remote = readCloud() else {
            writeCloud()
            return
        }
        var merged = samples
        for (key, value) in remote {
            guard let existing = merged[key] else {
                merged[key] = value
                continue
            }
            let existingDate = existing.updatedAt ?? .distantPast
            let remoteDate = value.updatedAt ?? .distantPast
            if remoteDate > existingDate {
                merged[key] = value
            }
        }
        samples = merged
        persistLocal()
        writeCloud()
    }

    private var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent(Self.filename)
    }

    private var cloudURL: URL? {
        SyncFolderService.resolveFolder()?.appendingPathComponent(Self.cloudFilename)
    }

    private func load() {
        guard let data = try? Data(contentsOf: url),
              let saved = try? Self.decoder.decode([String: SceneStoredSample].self, from: data) else {
            return
        }
        samples = saved
    }

    private func persist() {
        persistLocal()
        writeCloud()
    }

    private func persistLocal() {
        guard let data = try? Self.encoder.encode(samples) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func readCloud() -> [String: SceneStoredSample]? {
        guard let url = cloudURL else { return nil }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let saved = try? Self.decoder.decode([String: SceneStoredSample].self, from: data) else {
            return nil
        }
        return saved
    }

    private func writeCloud() {
        guard let data = try? Self.encoder.encode(samples),
              let url = cloudURL else { return }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        try? data.write(to: url, options: .atomic)
    }
}
