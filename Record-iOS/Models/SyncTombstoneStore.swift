import Foundation

private struct StoredSyncTombstone: Codable, Equatable {
    var type: String
    var syncID: UUID
    var deletedAt: Date
}

enum SyncTombstoneStore {
    private static let fileName = "record-sync-tombstones.json"
    private static let retention: TimeInterval = 5 * 365 * 24 * 60 * 60
    nonisolated(unsafe) private static var stagedItems: [StoredSyncTombstone]?

    #if DEBUG
    nonisolated(unsafe) static var testBaseDirectory: URL?
    #endif

    private static var url: URL {
        #if DEBUG
        if let testBaseDirectory {
            try? FileManager.default.createDirectory(at: testBaseDirectory, withIntermediateDirectories: true)
            return testBaseDirectory.appendingPathComponent(fileName)
        }
        #endif
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent(fileName)
    }

    static func all() -> [SyncSnapshot.TombstoneDTO] {
        current().map {
            SyncSnapshot.TombstoneDTO(type: $0.type, syncID: $0.syncID, deletedAt: $0.deletedAt)
        }
    }

    static func record(type: String, syncID: UUID, at date: Date = .now) {
        var items = current()
        items.removeAll { $0.type == type && $0.syncID == syncID }
        items.append(StoredSyncTombstone(type: type, syncID: syncID, deletedAt: date))
        update(items)
    }

    static func remove(type: String, syncID: UUID) {
        var items = current()
        let before = items.count
        items.removeAll { $0.type == type && $0.syncID == syncID }
        if items.count != before {
            update(items)
        }
    }

    static func clear() {
        if stagedItems != nil {
            stagedItems = []
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    static func replaceAll(_ tombstones: [SyncSnapshot.TombstoneDTO]) {
        let items = tombstones.map {
            StoredSyncTombstone(type: $0.type, syncID: $0.syncID, deletedAt: $0.deletedAt)
        }
        update(items, force: true)
    }

    static func prune() {
        let cutoff = Date().addingTimeInterval(-retention)
        update(current().filter { $0.deletedAt > cutoff })
    }

    static func beginStaging() {
        guard stagedItems == nil else { return }
        stagedItems = load()
    }

    static func commitStaging() {
        guard let items = stagedItems else { return }
        stagedItems = nil
        save(items)
    }

    static func discardStaging() {
        stagedItems = nil
    }

    private static func current() -> [StoredSyncTombstone] {
        stagedItems ?? load()
    }

    private static func update(_ items: [StoredSyncTombstone], force: Bool = false) {
        if stagedItems != nil {
            stagedItems = items
        } else if force || items != (try? load()) {
            save(items)
        }
    }

    private static func load() -> [StoredSyncTombstone] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([StoredSyncTombstone].self, from: data)) ?? []
    }

    private static func save(_ items: [StoredSyncTombstone]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(items) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
