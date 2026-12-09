import Foundation
import Observation
import os

@MainActor
@Observable
final class PendingBillStore {
    static let shared = PendingBillStore()

    private static let localFilename = "pending-bills.json"
    nonisolated private static let cloudFilename = "record-pending-bills.json"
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

    private(set) var items: [PendingBill] = []
    private(set) var isAnalyzing = false
    private var tombstones: [UUID: Date] = [:]
    @ObservationIgnored private var isSyncingCloud = false

    var count: Int { items.count }
    var hasPending: Bool { !items.isEmpty }

    init() {
        PendingImportLog.write("store init")
        loadLocal()
    }

    func beginAnalyzing() {
        guard !isAnalyzing else { return }
        isAnalyzing = true
    }

    func endAnalyzing() {
        isAnalyzing = false
    }

    func add(_ newItems: [PendingBill]) {
        let logger = Logger(subsystem: "com.chuanqianpersonalteam.RecordiOS", category: "PendingBillStore")
        guard !newItems.isEmpty else { return }
        let learned = CategoryLearningStore.shared.apply(to: newItems)
        items = Self.deduplicate(items + learned)
        persist()
        logger.notice("added total=\(self.items.count) local=\(self.localURL.path, privacy: .public)")
    }

    func update(_ item: PendingBill) {
        update([item])
    }

    func update(_ newItems: [PendingBill]) {
        guard !newItems.isEmpty else { return }
        let now = Date()
        var indexByID = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($1.id, $0) })
        var changed = false
        for item in newItems {
            guard let index = indexByID[item.id] else { continue }
            var updated = item
            updated.updatedAt = now
            items[index] = updated
            indexByID[item.id] = index
            changed = true
        }
        guard changed else { return }
        persist()
    }

    func remove(ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let now = Date()
        for id in ids {
            tombstones[id] = now
        }
        let removing = Set(ids)
        items.removeAll { removing.contains($0.id) }
        persist()
    }

    func removeExisting(records: [RecordItem]) {
        guard !items.isEmpty, !records.isEmpty else { return }
        let calendar = Calendar.current
        let existing = Set(records.map {
            ExistingRecordKey(
                day: calendar.startOfDay(for: $0.date),
                typeRaw: $0.typeRaw,
                cents: Int(($0.amount * 100).rounded())
            )
        })
        let ids = items.filter {
            existing.contains(ExistingRecordKey(
                day: calendar.startOfDay(for: $0.date),
                typeRaw: $0.typeRaw,
                cents: Int(($0.amount * 100).rounded())
            ))
        }
        .map(\.id)
        guard !ids.isEmpty else { return }
        remove(ids: ids)
        PendingImportLog.write("pruned existing=\(ids.count)")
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
                if let data = CloudJSON.encode(local) {
                    CloudFileWriter.enqueue(data, filename: Self.cloudFilename)
                }
                return
            }
            apply(merged)
            persistLocal()
            if let data = CloudJSON.encode(merged) {
                CloudFileWriter.enqueue(data, filename: Self.cloudFilename)
            }
        }
    }

    nonisolated private static func syncCloudFile(local: PendingBillFile) -> PendingBillFile? {
        guard let remoteData = CloudFileIO.read(filename: cloudFilename) else {
            return nil
        }
        guard let remote = CloudJSON.decode(PendingBillFile.self, from: remoteData) else {
            return nil
        }
        return merge(local: local, remote: remote)
    }

    private var currentFile: PendingBillFile {
        PendingBillFile(
            items: items,
            tombstones: tombstones
                .map { PendingBillTombstone(id: $0.key, deletedAt: $0.value) }
                .sorted { $0.deletedAt > $1.deletedAt }
        )
    }

    private func apply(_ file: PendingBillFile) {
        items = Self.deduplicate(file.items)
        tombstones = Dictionary(uniqueKeysWithValues: file.tombstones.map { ($0.id, $0.deletedAt) })
    }

    nonisolated private static func deduplicate(_ items: [PendingBill]) -> [PendingBill] {
        var byFingerprint: [String: PendingBill] = [:]
        for item in items {
            if let existing = byFingerprint[item.fingerprint], existing.updatedAt >= item.updatedAt {
                continue
            }
            byFingerprint[item.fingerprint] = item
        }
        return byFingerprint.values.sorted { $0.date > $1.date }
    }

    nonisolated private static func merge(local: PendingBillFile, remote: PendingBillFile) -> PendingBillFile {
        var itemByID: [UUID: PendingBill] = [:]
        for item in local.items + remote.items {
            if let existing = itemByID[item.id], existing.updatedAt >= item.updatedAt {
                continue
            }
            itemByID[item.id] = item
        }

        var tombstoneByID: [UUID: Date] = [:]
        for tombstone in local.tombstones + remote.tombstones {
            if let existing = tombstoneByID[tombstone.id], existing >= tombstone.deletedAt {
                continue
            }
            tombstoneByID[tombstone.id] = tombstone.deletedAt
        }

        itemByID = itemByID.filter { id, item in
            guard let deletedAt = tombstoneByID[id] else { return true }
            return item.updatedAt > deletedAt
        }

        let cutoff = Date().addingTimeInterval(-90 * 24 * 60 * 60)
        let tombstones = tombstoneByID
            .filter { $0.value >= cutoff }
            .map { PendingBillTombstone(id: $0.key, deletedAt: $0.value) }
            .sorted { $0.deletedAt > $1.deletedAt }

        return PendingBillFile(
            items: Self.deduplicate(Array(itemByID.values)),
            tombstones: tombstones
        )
    }

    private var localURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent(Self.localFilename)
    }

    private func loadLocal() {
        guard let data = try? Data(contentsOf: localURL),
              let file = try? Self.decoder.decode(PendingBillFile.self, from: data) else {
            return
        }
        let originalCount = file.items.count
        apply(file)
        if items.count != originalCount {
            persistLocal()
        }
    }

    private func persist() {
        persistLocal()
        writeCloud()
    }

    private func persistLocal() {
        guard let data = try? Self.encoder.encode(currentFile) else { return }
        try? data.write(to: localURL, options: .atomic)
    }

    private func readCloud() -> PendingBillFile? {
        guard let url = cloudURL else { return nil }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let file = try? Self.decoder.decode(PendingBillFile.self, from: data) else {
            return nil
        }
        return file
    }

    private func writeCloud() {
        guard let data = try? Self.encoder.encode(currentFile) else { return }
        CloudFileWriter.enqueue(data, filename: Self.cloudFilename)
    }

    private var cloudURL: URL? {
        SyncFolderService.resolveFolder()?.appendingPathComponent(Self.cloudFilename)
    }
}

private struct ExistingRecordKey: Hashable {
    let day: Date
    let typeRaw: String
    let cents: Int
}
