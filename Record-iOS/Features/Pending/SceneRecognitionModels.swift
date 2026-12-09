import Foundation
import Observation

nonisolated enum SceneDirection: String, Codable, CaseIterable, Identifiable, Sendable {
    case above
    case below
    case nearest

    var id: String { rawValue }

    var title: String {
        switch self {
        case .above: "上方"
        case .below: "下方"
        case .nearest: "最近"
        }
    }
}

nonisolated struct SceneRecognitionProfile: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var name: String
    var keywords: [String]
    var excludeKeywords: [String]
    var dateDirection: SceneDirection
    var merchantDirection: SceneDirection
    var maxDistance: Double
    var ignoreWords: [String]
    var ignoreRegex: [String]
    var isEnabled: Bool
    var priority: Int?
    var source: String?
    var version: Int?
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        keywords: [String] = [],
        excludeKeywords: [String] = [],
        dateDirection: SceneDirection = .nearest,
        merchantDirection: SceneDirection = .nearest,
        maxDistance: Double = 0.18,
        ignoreWords: [String] = [],
        ignoreRegex: [String] = [],
        isEnabled: Bool = true,
        priority: Int? = nil,
        source: String? = nil,
        version: Int? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.keywords = keywords
        self.excludeKeywords = excludeKeywords
        self.dateDirection = dateDirection
        self.merchantDirection = merchantDirection
        self.maxDistance = maxDistance
        self.ignoreWords = ignoreWords
        self.ignoreRegex = ignoreRegex
        self.isEnabled = isEnabled
        self.priority = priority
        self.source = source
        self.version = version
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    static func manual() -> SceneRecognitionProfile {
        SceneRecognitionProfile(
            name: "自定义场景",
            ignoreWords: ["未出账单", "本期账单", "可用额度", "信用额度", "最低还款", "还款日", "人民币", "尾号"]
        )
    }
}

nonisolated struct SceneIgnoredLine: Identifiable, Codable, Sendable {
    let id: UUID
    let text: String
    let reason: String
    let bill: PendingBill?

    init(id: UUID = UUID(), text: String, reason: String, bill: PendingBill? = nil) {
        self.id = id
        self.text = text
        self.reason = reason
        self.bill = bill
    }
}

nonisolated struct SceneParseResult: Sendable {
    let bills: [PendingBill]
    let ignored: [SceneIgnoredLine]
}

nonisolated struct SceneProfileTombstone: Codable, Equatable, Sendable {
    var id: UUID
    var deletedAt: Date
}

nonisolated struct SceneProfileFile: Codable, Equatable, Sendable {
    var version: Int
    var profiles: [SceneRecognitionProfile]
    var tombstones: [SceneProfileTombstone]

    init(
        version: Int = 1,
        profiles: [SceneRecognitionProfile] = [],
        tombstones: [SceneProfileTombstone] = []
    ) {
        self.version = version
        self.profiles = profiles
        self.tombstones = tombstones
    }
}

@MainActor
@Observable
final class SceneProfileStore {
    static let shared = SceneProfileStore()

    private static let filename = "scene-profiles.json"
    nonisolated private static let cloudFilename = "record-scene-profiles.json"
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

    private(set) var profiles: [SceneRecognitionProfile] = []
    private var tombstones: [UUID: Date] = [:]
    @ObservationIgnored private var isSyncingCloud = false

    init() {
        load()
    }

    func upsert(_ profile: SceneRecognitionProfile) {
        var updated = profile
        updated.updatedAt = Date()
        tombstones.removeValue(forKey: updated.id)
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = updated
        } else {
            profiles.append(updated)
        }
        profiles.sort { $0.updatedAt > $1.updatedAt }
        persist()
    }

    func delete(_ id: UUID) {
        if let profile = profiles.first(where: { $0.id == id }), profile.source != "remote" {
            tombstones[id] = Date()
        }
        profiles.removeAll { $0.id == id }
        persist()
    }

    func userSnapshot() -> [SceneRecognitionProfile] {
        profiles.filter { $0.source != "remote" }
    }

    func replaceUserProfiles(_ items: [SceneRecognitionProfile]) {
        let publicProfiles = profiles.filter { $0.source == "remote" }
        profiles = Self.deduplicate(items + publicProfiles)
        tombstones = [:]
        persistLocal()
        writeCloud()
    }

    func syncWithCloud() {
        guard !isSyncingCloud else { return }
        isSyncingCloud = true
        let local = currentFile

        Task { @MainActor in
            defer { isSyncingCloud = false }
            let merged = await Task.detached(priority: .utility) {
                Self.syncCloudFile(local: local)
            }.value
            guard currentFile == local else { return }
            guard let merged else {
                if let data = CloudJSON.encode(Self.cloudPayload(from: local)) {
                    CloudFileWriter.enqueue(data, filename: Self.cloudFilename)
                }
                return
            }
            apply(merged)
            persistLocal()
            if let data = CloudJSON.encode(Self.cloudPayload(from: merged)) {
                CloudFileWriter.enqueue(data, filename: Self.cloudFilename)
            }
        }
    }

    nonisolated private static func syncCloudFile(local: SceneProfileFile) -> SceneProfileFile? {
        guard let remoteData = CloudFileIO.read(filename: cloudFilename) else {
            return nil
        }
        guard let remote = CloudJSON.decode(SceneProfileFile.self, from: remoteData) else {
            return nil
        }
        return merge(local: local, remote: remote)
    }

    nonisolated private static func cloudPayload(from file: SceneProfileFile) -> SceneProfileFile {
        SceneProfileFile(
            profiles: file.profiles.filter { $0.source != "remote" },
            tombstones: file.tombstones
        )
    }

    func replaceRemoteProfiles(_ remote: [SceneRecognitionProfile]) {
        let localProfiles = profiles.filter { $0.source != "remote" }
        let existingRemote = Dictionary(uniqueKeysWithValues:
            profiles.filter { $0.source == "remote" }.map { ($0.id, $0) }
        )
        let mergedRemote = remote.map { incoming -> SceneRecognitionProfile in
            guard let current = existingRemote[incoming.id] else { return incoming }
            return (current.version ?? 1) > (incoming.version ?? 1) ? current : incoming
        }
        profiles = Self.deduplicate(localProfiles + mergedRemote)
        persistLocal()
        writeCloud()
    }

    @discardableResult
    func mergeRemote(_ remote: [SceneRecognitionProfile]) -> Int {
        var applied = 0
        for var profile in remote {
            profile.source = "remote"
            if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
                let currentVersion = profiles[index].version ?? 1
                let remoteVersion = profile.version ?? 1
                guard remoteVersion > currentVersion else { continue }
                profiles[index] = profile
                applied += 1
            } else {
                profiles.append(profile)
                applied += 1
            }
        }
        guard applied > 0 else { return 0 }
        profiles.sort { $0.updatedAt > $1.updatedAt }
        persist()
        return applied
    }

    private var currentFile: SceneProfileFile {
        SceneProfileFile(
            profiles: profiles.filter { $0.source != "remote" },
            tombstones: tombstones
                .map { SceneProfileTombstone(id: $0.key, deletedAt: $0.value) }
                .sorted { $0.deletedAt > $1.deletedAt }
        )
    }

    private func apply(_ file: SceneProfileFile) {
        let publicProfiles = profiles.filter { $0.source == "remote" }
        profiles = Self.deduplicate(file.profiles + publicProfiles)
        tombstones = Dictionary(uniqueKeysWithValues: file.tombstones.map { ($0.id, $0.deletedAt) })
    }

    nonisolated private static func deduplicate(_ items: [SceneRecognitionProfile]) -> [SceneRecognitionProfile] {
        var byID: [UUID: SceneRecognitionProfile] = [:]
        for item in items {
            if let existing = byID[item.id], existing.updatedAt >= item.updatedAt {
                continue
            }
            byID[item.id] = item
        }
        return byID.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    nonisolated private static func merge(local: SceneProfileFile, remote: SceneProfileFile) -> SceneProfileFile {
        var byID: [UUID: SceneRecognitionProfile] = [:]
        for item in local.profiles + remote.profiles {
            if let existing = byID[item.id], existing.updatedAt >= item.updatedAt {
                continue
            }
            byID[item.id] = item
        }
        var tombstoneByID: [UUID: Date] = [:]
        for tombstone in local.tombstones + remote.tombstones {
            if let existing = tombstoneByID[tombstone.id], existing >= tombstone.deletedAt {
                continue
            }
            tombstoneByID[tombstone.id] = tombstone.deletedAt
        }
        byID = byID.filter { id, item in
            guard let deletedAt = tombstoneByID[id] else { return true }
            return item.updatedAt > deletedAt
        }
        let cutoff = Date().addingTimeInterval(-90 * 24 * 60 * 60)
        let tombstones = tombstoneByID
            .filter { $0.value >= cutoff }
            .map { SceneProfileTombstone(id: $0.key, deletedAt: $0.value) }
            .sorted { $0.deletedAt > $1.deletedAt }
        return SceneProfileFile(
            profiles: Self.deduplicate(Array(byID.values)),
            tombstones: tombstones
        )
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
        guard let data = try? Data(contentsOf: url) else { return }
        if let file = try? Self.decoder.decode(SceneProfileFile.self, from: data) {
            profiles = Self.deduplicate(file.profiles)
            tombstones = Dictionary(uniqueKeysWithValues: file.tombstones.map { ($0.id, $0.deletedAt) })
        } else if let saved = try? Self.decoder.decode([SceneRecognitionProfile].self, from: data) {
            profiles = Self.deduplicate(saved)
        }
    }

    private func persist() {
        persistLocal()
        writeCloud()
    }

    private func persistLocal() {
        guard let data = try? Self.encoder.encode(SceneProfileFile(
            profiles: profiles,
            tombstones: tombstones
                .map { SceneProfileTombstone(id: $0.key, deletedAt: $0.value) }
                .sorted { $0.deletedAt > $1.deletedAt }
        )) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func readCloud() -> SceneProfileFile? {
        guard let url = cloudURL else { return nil }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let file = try? Self.decoder.decode(SceneProfileFile.self, from: data) else {
            return nil
        }
        return file
    }

    private func writeCloud() {
        guard let data = try? Self.encoder.encode(currentFile) else { return }
        CloudFileWriter.enqueue(data, filename: Self.cloudFilename)
    }
}
