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
    var updatedAt: Date?

    var syncDate: Date {
        updatedAt ?? processedAt ?? createdAt
    }
}

nonisolated struct SceneRecognitionTombstone: Codable, Equatable, Sendable {
    var id: UUID
    var deletedAt: Date
}

nonisolated struct SceneRecognitionProcessedMarker: Codable, Equatable, Sendable {
    var id: UUID
    var processedAt: Date
}

nonisolated struct SceneRecognitionRecordFile: Codable, Sendable {
    var version: Int
    var records: [SceneRecognitionRecord]
    var tombstones: [SceneRecognitionTombstone]
    var processed: [SceneRecognitionProcessedMarker]? = nil

    init(
        version: Int = 1,
        records: [SceneRecognitionRecord] = [],
        tombstones: [SceneRecognitionTombstone] = [],
        processed: [SceneRecognitionProcessedMarker]? = nil
    ) {
        self.version = version
        self.records = records
        self.tombstones = tombstones
        self.processed = processed
    }
}

@MainActor
@Observable
final class SceneRecognitionRecordStore {
    static let shared = SceneRecognitionRecordStore()

    private static let filename = "scene-recognition-records.json"
    nonisolated private static let cloudFilename = "record-scene-records.json"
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
    private var tombstones: [UUID: Date] = [:]
    private var processedMarkers: [UUID: Date] = [:]
    @ObservationIgnored private var isSyncingCloud = false
    private var revision = 0

    var unprocessedBillCount: Int {
        records
            .filter { $0.processedAt == nil }
            .reduce(0) { $0 + $1.bills.count }
    }

    init() {
        load()
        cleanupOrphanMedia()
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
            updated.updatedAt = Date()
            tombstones.removeValue(forKey: updated.id)
            processedMarkers.removeValue(forKey: updated.id)
            records.remove(at: index)
            records.insert(updated, at: 0)
            trim()
            revision += 1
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
            mediaHash: mediaHash,
            updatedAt: Date()
        )
        records.insert(record, at: 0)
        trim()
        revision += 1
        persist()
        return record
    }

    func markProcessed(recordID: UUID) {
        guard let index = records.firstIndex(where: { $0.id == recordID }) else { return }
        let now = Date()
        records[index].processedAt = now
        records[index].updatedAt = now
        processedMarkers[recordID] = now
        revision += 1
        persist()
    }

    func updateAIMemory(recordID: UUID, instruction: String, bills: [PendingBill]) {
        guard let index = records.firstIndex(where: { $0.id == recordID }) else { return }
        records[index].lastAIInstruction = instruction
        records[index].lastAIBills = bills
        records[index].lastAIUpdatedAt = Date()
        records[index].updatedAt = Date()
        revision += 1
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
        records[index].updatedAt = Date()
        revision += 1
        persist()
    }

    func mediaURL(for record: SceneRecognitionRecord) -> URL? {
        guard !record.mediaFilename.isEmpty else { return nil }
        let url = mediaDirectory.appendingPathComponent(record.mediaFilename)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func delete(_ record: SceneRecognitionRecord) {
        tombstones[record.id] = Date()
        processedMarkers.removeValue(forKey: record.id)
        records.removeAll { $0.id == record.id }
        removeMedia(named: record.mediaFilename)
        revision += 1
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
        guard let data = try? Data(contentsOf: url) else { return }
        if let file = try? Self.decoder.decode(SceneRecognitionRecordFile.self, from: data) {
            records = file.records.sorted { $0.createdAt > $1.createdAt }
            tombstones = Dictionary(uniqueKeysWithValues: file.tombstones.map { ($0.id, $0.deletedAt) })
            processedMarkers = Dictionary(uniqueKeysWithValues: (file.processed ?? []).map { ($0.id, $0.processedAt) })
        } else if let saved = try? Self.decoder.decode([SceneRecognitionRecord].self, from: data) {
            records = saved.sorted { $0.createdAt > $1.createdAt }
        }
        for record in records {
            if let processedAt = record.processedAt {
                processedMarkers[record.id] = processedMarkers[record.id] ?? processedAt
            }
        }
        pruneTombstones()
    }

    private func persist() {
        persistLocal()
        writeCloud()
    }

    private func persistLocal() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? Self.encoder.encode(currentFile) else { return }
        try? data.write(to: url, options: .atomic)
    }

    func syncWithCloud() async {
        guard !isSyncingCloud else { return }
        isSyncingCloud = true
        defer { isSyncingCloud = false }
        let local = currentFile
        let localRevision = revision

        let merged = await Task.detached(priority: .utility) {
            Self.syncCloudFile(local: local)
        }.value
        guard revision == localRevision else { return }
        guard let merged else {
            if let data = CloudJSON.encode(Self.cloudPayload(from: local)) {
                CloudFileWriter.enqueue(data, filename: Self.cloudFilename)
            }
            return
        }
        let mergedIDs = Set(merged.records.map(\.id))
        for record in records where !mergedIDs.contains(record.id) {
            removeMedia(named: record.mediaFilename)
        }
        records = merged.records
        tombstones = Dictionary(uniqueKeysWithValues: merged.tombstones.map { ($0.id, $0.deletedAt) })
        processedMarkers = Dictionary(uniqueKeysWithValues: (merged.processed ?? []).map { ($0.id, $0.processedAt) })
        revision += 1
        persistLocal()
        if let data = CloudJSON.encode(Self.cloudPayload(from: merged)) {
            CloudFileWriter.enqueue(data, filename: Self.cloudFilename)
        }
    }

    nonisolated private static func syncCloudFile(local: SceneRecognitionRecordFile) -> SceneRecognitionRecordFile? {
        guard let remoteData = CloudFileIO.read(filename: cloudFilename) else {
            return nil
        }
        guard let remote = CloudJSON.decode(SceneRecognitionRecordFile.self, from: remoteData) else {
            return nil
        }
        return merge(local: local, remote: remote)
    }

    nonisolated private static func cloudPayload(from file: SceneRecognitionRecordFile) -> SceneRecognitionRecordFile {
        SceneRecognitionRecordFile(
            records: file.records.filter { $0.processedAt == nil },
            tombstones: file.tombstones,
            processed: file.processed
        )
    }

    private var currentFile: SceneRecognitionRecordFile {
        SceneRecognitionRecordFile(
            records: records,
            tombstones: tombstones
                .map { SceneRecognitionTombstone(id: $0.key, deletedAt: $0.value) }
                .sorted { $0.deletedAt > $1.deletedAt },
            processed: processedMarkers
                .map { SceneRecognitionProcessedMarker(id: $0.key, processedAt: $0.value) }
                .sorted { $0.processedAt > $1.processedAt }
        )
    }

    private var cloudFile: SceneRecognitionRecordFile {
        SceneRecognitionRecordFile(
            records: records.filter { $0.processedAt == nil },
            tombstones: currentFile.tombstones,
            processed: currentFile.processed
        )
    }

    nonisolated private static func merge(
        local: SceneRecognitionRecordFile,
        remote: SceneRecognitionRecordFile
    ) -> SceneRecognitionRecordFile {
        var processedByID = Dictionary(uniqueKeysWithValues: (local.processed ?? []).map { ($0.id, $0.processedAt) })
        for marker in remote.processed ?? [] {
            processedByID[marker.id] = max(processedByID[marker.id] ?? .distantPast, marker.processedAt)
        }
        for record in local.records {
            if let processedAt = record.processedAt {
                processedByID[record.id] = max(processedByID[record.id] ?? .distantPast, processedAt)
            }
        }
        for record in remote.records {
            if let processedAt = record.processedAt {
                processedByID[record.id] = max(processedByID[record.id] ?? .distantPast, processedAt)
            }
        }

        var recordByID = Dictionary(uniqueKeysWithValues: local.records.map { ($0.id, $0) })
        for record in remote.records {
            if let localRecord = recordByID[record.id] {
                if localRecord.processedAt != nil { continue }
                if record.processedAt != nil { continue }
                if record.syncDate > localRecord.syncDate {
                    recordByID[record.id] = record
                }
            } else if record.processedAt == nil {
                recordByID[record.id] = record
            }
        }

        recordByID = recordByID.filter { id, record in
            if record.processedAt == nil, processedByID[id] != nil { return false }
            return true
        }

        var tombstoneByID: [UUID: Date] = [:]
        for tombstone in local.tombstones + remote.tombstones {
            if let existing = tombstoneByID[tombstone.id], existing >= tombstone.deletedAt {
                continue
            }
            tombstoneByID[tombstone.id] = tombstone.deletedAt
        }

        recordByID = recordByID.filter { id, record in
            guard let deletedAt = tombstoneByID[id] else { return true }
            return record.syncDate > deletedAt
        }

        let cutoff = Date().addingTimeInterval(-90 * 24 * 60 * 60)
        let tombstones = tombstoneByID
            .filter { $0.value >= cutoff }
            .map { SceneRecognitionTombstone(id: $0.key, deletedAt: $0.value) }
            .sorted { $0.deletedAt > $1.deletedAt }
        let processed = processedByID
            .filter { $0.value >= cutoff }
            .map { SceneRecognitionProcessedMarker(id: $0.key, processedAt: $0.value) }
            .sorted { $0.processedAt > $1.processedAt }

        return SceneRecognitionRecordFile(
            records: recordByID.values.sorted { $0.createdAt > $1.createdAt },
            tombstones: tombstones,
            processed: processed
        )
    }

    private func trim() {
        let stale = records.dropFirst(10).filter { $0.processedAt != nil }
        guard !stale.isEmpty else { return }
        let staleIDs = Set(stale.map(\.id))
        for record in stale {
            tombstones[record.id] = Date()
            processedMarkers[record.id] = record.processedAt ?? Date()
            removeMedia(named: record.mediaFilename)
        }
        records.removeAll { staleIDs.contains($0.id) }
        pruneTombstones()
    }

    private func pruneTombstones() {
        let cutoff = Date().addingTimeInterval(-90 * 24 * 60 * 60)
        tombstones = tombstones.filter { $0.value >= cutoff }
        processedMarkers = processedMarkers.filter { $0.value >= cutoff }
    }

    func cleanupOrphanMedia(olderThan age: TimeInterval = 24 * 60 * 60) {
        let referenced = Set(records.map(\.mediaFilename).filter { !$0.isEmpty })
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: mediaDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ) else { return }
        let cutoff = Date().addingTimeInterval(-age)
        for file in files where !referenced.contains(file.lastPathComponent) {
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            if date < cutoff {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private func removeMedia(named filename: String) {
        guard !filename.isEmpty else { return }
        try? FileManager.default.removeItem(at: mediaDirectory.appendingPathComponent(filename))
    }

    private var cloudURL: URL? {
        SyncFolderService.resolveFolder()?.appendingPathComponent(Self.cloudFilename)
    }

    private func readCloud() -> SceneRecognitionRecordFile? {
        guard let url = cloudURL else { return nil }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let file = try? Self.decoder.decode(SceneRecognitionRecordFile.self, from: data) else {
            return nil
        }
        return file
    }

    private func writeCloud() {
        guard let data = try? Self.encoder.encode(cloudFile) else { return }
        CloudFileWriter.enqueue(data, filename: Self.cloudFilename)
    }
}
