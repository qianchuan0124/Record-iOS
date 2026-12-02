import CryptoKit
import Foundation
import Observation

nonisolated enum SceneRecognitionSource: String, Codable, Sendable {
    case sceneLab
    case mainImport
    case shortcut

    var title: String {
        switch self {
        case .sceneLab: "场景识别"
        case .mainImport: "账单导入"
        case .shortcut: "快捷指令"
        }
    }
}

nonisolated enum SceneRecordMediaKind: String, Codable, Sendable {
    case image
    case video
}

nonisolated struct SceneRecognitionRecord: Codable, Identifiable, Sendable {
    var id: UUID
    var createdAt: Date
    var source: SceneRecognitionSource
    var mediaKind: SceneRecordMediaKind
    var mediaFilename: String
    var bills: [PendingBill]
    var ignored: [SceneIgnoredLine]? = nil
    var lineTexts: [String]
    var storedLines: [SceneStoredLine]?
    var profileName: String?
    var profile: SceneRecognitionProfile?
    var mediaHash: String?
    var lastAIInstruction: String?
    var lastAIBills: [PendingBill]?
    var lastAIUpdatedAt: Date?
    var processedAt: Date?
}

@MainActor
@Observable
final class SceneRecognitionRecordStore {
    static let shared = SceneRecognitionRecordStore()

    private static let filename = "scene-recognition-records.json"
    private static let mediaDirectoryName = "scene-recognition-media"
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

    private(set) var records: [SceneRecognitionRecord] = []

    var unprocessedBillCount: Int {
        records
            .filter { $0.processedAt == nil }
            .reduce(0) { $0 + $1.bills.count }
    }

    init() {
        load()
    }

    func record(
        mediaData: Data?,
        fileExtension: String,
        mediaKind: SceneRecordMediaKind,
        source: SceneRecognitionSource,
        bills: [PendingBill],
        ignored: [SceneIgnoredLine]? = nil,
        lineTexts: [String],
        storedLines: [SceneStoredLine]? = nil,
        profileName: String? = nil,
        profile: SceneRecognitionProfile? = nil
    ) -> SceneRecognitionRecord? {
        let mediaHash = mediaData.map { data in
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }

        if let mediaHash,
           let index = records.firstIndex(where: { $0.mediaHash == mediaHash }) {
            var updated = records[index]
            updated.createdAt = Date()
            updated.source = source
            updated.mediaKind = mediaKind
            updated.bills = bills
            updated.ignored = ignored
            updated.lineTexts = lineTexts
            updated.storedLines = storedLines
            updated.profileName = profileName
            updated.profile = profile
            updated.lastAIInstruction = nil
            updated.lastAIBills = nil
            updated.lastAIUpdatedAt = nil
            updated.processedAt = nil
            records.remove(at: index)
            records.insert(updated, at: 0)
            trim()
            persist()
            return updated
        }

        var filename = ""
        if let mediaData, !mediaData.isEmpty {
            let ext = fileExtension.isEmpty ? (mediaKind == .image ? "jpg" : "mov") : fileExtension
            filename = "\(UUID().uuidString).\(ext)"
            let url = mediaDirectory.appendingPathComponent(filename)
            do {
                try FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
                try mediaData.write(to: url, options: .atomic)
            } catch {
                return nil
            }
        }

        let record = SceneRecognitionRecord(
            id: UUID(),
            createdAt: Date(),
            source: source,
            mediaKind: mediaKind,
            mediaFilename: filename,
            bills: bills,
            ignored: ignored,
            lineTexts: lineTexts,
            storedLines: storedLines,
            profileName: profileName,
            profile: profile,
            mediaHash: mediaHash
        )
        records.insert(record, at: 0)
        trim()
        persist()
        return record
    }

    func markProcessed(recordID: UUID) {
        guard let index = records.firstIndex(where: { $0.id == recordID }) else { return }
        records[index].processedAt = Date()
        persist()
    }

    func updateAIMemory(recordID: UUID, instruction: String, bills: [PendingBill]) {
        guard let index = records.firstIndex(where: { $0.id == recordID }) else { return }
        records[index].lastAIInstruction = instruction
        records[index].lastAIBills = bills
        records[index].lastAIUpdatedAt = Date()
        persist()
    }

    func update(
        recordID: UUID,
        bills: [PendingBill],
        ignored: [SceneIgnoredLine]?,
        profileName: String?,
        profile: SceneRecognitionProfile?
    ) {
        guard let index = records.firstIndex(where: { $0.id == recordID }) else { return }
        records[index].bills = bills
        records[index].ignored = ignored
        records[index].profileName = profileName
        if let profile { records[index].profile = profile }
        persist()
    }

    func mediaURL(for record: SceneRecognitionRecord) -> URL? {
        guard !record.mediaFilename.isEmpty else { return nil }
        return mediaDirectory.appendingPathComponent(record.mediaFilename)
    }

    func delete(_ record: SceneRecognitionRecord) {
        records.removeAll { $0.id == record.id }
        if !record.mediaFilename.isEmpty {
            try? FileManager.default.removeItem(at: mediaDirectory.appendingPathComponent(record.mediaFilename))
        }
        persist()
    }

    private var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent(Self.filename)
    }

    private var mediaDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent(Self.mediaDirectoryName, isDirectory: true)
    }

    private func load() {
        guard let data = try? Data(contentsOf: url),
              let saved = try? Self.decoder.decode([SceneRecognitionRecord].self, from: data) else {
            return
        }
        records = saved.sorted { $0.createdAt > $1.createdAt }
    }

    private func persist() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? Self.encoder.encode(records) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func trim() {
        let stale = records.dropFirst(10)
        for record in stale where !record.mediaFilename.isEmpty {
            try? FileManager.default.removeItem(at: mediaDirectory.appendingPathComponent(record.mediaFilename))
        }
        records = Array(records.prefix(10))
    }
}
