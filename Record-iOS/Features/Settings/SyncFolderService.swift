import Foundation
import SwiftData
#if canImport(UIKit)
import UIKit
#endif
#if canImport(Darwin)
import Darwin
#endif

struct SyncDataCounts: Equatable {
    var records: Int
    var deposits: Int
    var payroll: Int
    var budgets: Int

    var text: String {
        L10n.Sync.backupCounts(records, deposits, payroll, budgets)
    }
}

nonisolated enum CloudJSON {
    static func encode<T: Encodable>(_ value: T) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }
}

nonisolated enum CloudFileWriter {
    private static let queue = DispatchQueue(label: "record.cloud.file.writer")

    static func enqueue(_ data: Data, filename: String) {
        queue.async {
            CloudFileIO.write(data, filename: filename)
        }
    }
}

nonisolated enum CloudFileIO {
    static func read(filename: String) -> Data? {
        guard let folder = SyncFolderService.resolveFolder() else { return nil }
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        let url = folder.appendingPathComponent(filename)
        return try? Data(contentsOf: url)
    }

    static func write(_ data: Data, filename: String) {
        guard let folder = SyncFolderService.resolveFolder() else { return }
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        let url = folder.appendingPathComponent(filename)
        try? data.write(to: url, options: .atomic)
    }
}

struct SyncBackupInfo: Identifiable {
    let url: URL
    let createdAt: Date
    let deviceName: String
    let isDesktop: Bool
    let records: Int
    let deposits: Int
    let payroll: Int
    let budgets: Int
    let byteSize: Int
    let schemaVersion: Int
    let platform: SyncPlatform

    var id: URL { url }
    var isMergeable: Bool { schemaVersion >= 2 }

    var counts: SyncDataCounts {
        SyncDataCounts(records: records, deposits: deposits, payroll: payroll, budgets: budgets)
    }

    var countsText: String { counts.text }

    private static let displayDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter
    }()

    var dateText: String {
        Self.displayDateFormatter.string(from: createdAt)
    }

    var sizeText: String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(byteSize))
    }
}

enum SyncFolderService {
    nonisolated private static let folderLock = NSRecursiveLock()
    nonisolated static let folderBookmarkKey = "record.sync.folderBookmark"
    nonisolated static let folderNameKey = "record.sync.folderName"
    static let autoBackupKey = "record.sync.autoBackup"
    nonisolated static let lastBackupAtKey = "record.sync.lastBackupAt"
    nonisolated static let lastBackupTextKey = "record.sync.lastBackupText"

    nonisolated private static let prefix = "record-backup-"
    nonisolated private static let statePrefix = ".record-state-"
    nonisolated private static let legacyStatePrefix = "record-state-"

    nonisolated private static var bookmarkFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("record-sync-folder.bookmark")
    }

    nonisolated private static func loadBookmark() -> Data? {
        if let data = try? Data(contentsOf: bookmarkFileURL) { return data }
        return UserDefaults.standard.data(forKey: folderBookmarkKey)
    }

    nonisolated(unsafe) private static var heldFolder: URL?
    nonisolated(unsafe) private static var holdingAccess = false

    nonisolated private static func releaseHeldFolder() {
        if holdingAccess {
            heldFolder?.stopAccessingSecurityScopedResource()
        }
        heldFolder = nil
        holdingAccess = false
    }

    nonisolated private static func storeBookmark(_ data: Data) {
        try? FileManager.default.createDirectory(at: bookmarkFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: bookmarkFileURL, options: .atomic)
        UserDefaults.standard.set(data, forKey: folderBookmarkKey)
    }

    nonisolated static func saveFolder(_ url: URL) throws {
        folderLock.lock()
        defer { folderLock.unlock() }
        let data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        releaseHeldFolder()
        storeBookmark(data)
        UserDefaults.standard.set(url.lastPathComponent, forKey: folderNameKey)
    }

    nonisolated static func clearFolder() {
        folderLock.lock()
        defer { folderLock.unlock() }
        releaseHeldFolder()
        try? FileManager.default.removeItem(at: bookmarkFileURL)
        UserDefaults.standard.removeObject(forKey: folderBookmarkKey)
        UserDefaults.standard.removeObject(forKey: folderNameKey)
    }

    nonisolated static func resolveFolder() -> URL? {
        folderLock.lock()
        defer { folderLock.unlock() }
        if let heldFolder { return heldFolder }
        guard let data = loadBookmark() else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            clearFolder()
            return nil
        }

        let accessing = url.startAccessingSecurityScopedResource()
        if accessing {
            if let refreshed = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
                storeBookmark(refreshed)
            }
            heldFolder = url
            holdingAccess = true
        } else if stale {
            clearFolder()
            return nil
        } else {
            heldFolder = url
        }
        return url
    }

    static func displayName(for url: URL) -> String {
        if url.pathExtension.lowercased() == "db" {
            return "\(L10n.Sync.desktopBadge) · \(desktopDateText(url))"
        }
        let name = url.deletingPathExtension().lastPathComponent
        if name.hasPrefix(statePrefix) || name.hasPrefix(legacyStatePrefix) {
            return L10n.Sync.latestState
        }
        return name.replacingOccurrences(of: "record-backup-", with: "")
    }

    private static let desktopStampParser: DateFormatter = {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyyMMddHHmmss"
        return parser
    }()

    private static let desktopDisplayFormatter: DateFormatter = {
        let display = DateFormatter()
        display.locale = Locale(identifier: "zh_CN")
        display.dateFormat = "M月d日 HH:mm"
        return display
    }()

    private static func desktopDateText(_ url: URL) -> String {
        let parts = url.deletingPathExtension().lastPathComponent.split(separator: "_")
        guard parts.count >= 3 else { return url.deletingPathExtension().lastPathComponent }
        let stamp = String(parts[1]) + String(parts[2])
        guard let date = desktopStampParser.date(from: stamp) else { return url.deletingPathExtension().lastPathComponent }
        return desktopDisplayFormatter.string(from: date)
    }

    @discardableResult
    @MainActor
    static func writeBackup(context: ModelContext) throws -> URL {
        let data = try SyncSnapshot.makeData(context: context)
        return try writeBackupData(data, deviceSuffix: SyncDeviceIdentity.current)
    }

    nonisolated static func writeBackupData(_ data: Data, deviceSuffix: String) throws -> URL {
        guard let folder = resolveFolder() else {
            throw SyncError.noFolder
        }

        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }

        migrateLegacyStates(in: folder)
        let stateURL = folder.appendingPathComponent("\(statePrefix)\(deviceSuffix).json")
        try data.write(to: stateURL, options: .atomic)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        var url = folder.appendingPathComponent("\(prefix)\(stamp)-\(deviceSuffix).json")
        var index = 1
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(prefix)\(stamp)-\(deviceSuffix)-\(index).json")
            index += 1
        }
        try data.write(to: url, options: .atomic)

        let display = DateFormatter()
        display.locale = Locale(identifier: "zh_CN")
        display.dateFormat = "M月d日 HH:mm"
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastBackupAtKey)
        UserDefaults.standard.set(display.string(from: Date()), forKey: lastBackupTextKey)

        prune(in: folder)
        return url
    }

    nonisolated static func listBackups() -> [URL] {
        (try? loadBackups()) ?? []
    }

    static func peerStates() -> [URL] {
        guard let folder = resolveFolder() else { return [] }
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        migrateLegacyStates(in: folder)
        let own = SyncDeviceIdentity.current
        return stateURLs(in: folder).filter { !$0.lastPathComponent.contains(own) }
    }

    static func latestPeerState() -> URL? {
        peerStates().first
    }

    private static func stateURLs(in folder: URL) -> [URL] {
        var files: [URL] = []
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .withoutChanges, error: &coordinationError) { coordinated in
            files = (try? FileManager.default.contentsOfDirectory(
                at: coordinated,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: []
            )) ?? []
        }
        guard coordinationError == nil else { return [] }
        return files
            .filter { url in
                let name = url.lastPathComponent
                return (name.hasPrefix(statePrefix) || name.hasPrefix(legacyStatePrefix)) &&
                    url.pathExtension.lowercased() == "json"
            }
            .sorted { lhs, rhs in
                let l = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let r = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return l > r
            }
    }

    nonisolated private static func migrateLegacyStates(in folder: URL) {
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: folder, options: .forMerging, error: &coordinationError) { coordinated in
            let files = (try? FileManager.default.contentsOfDirectory(
                at: coordinated,
                includingPropertiesForKeys: nil,
                options: []
            )) ?? []
            for url in files where url.lastPathComponent.hasPrefix(legacyStatePrefix) {
                let hidden = coordinated.appendingPathComponent(".\(url.lastPathComponent)")
                if FileManager.default.fileExists(atPath: hidden.path) {
                    let legacyDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    let hiddenDate = (try? hidden.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    if legacyDate > hiddenDate {
                        try? FileManager.default.removeItem(at: hidden)
                        try? FileManager.default.moveItem(at: url, to: hidden)
                    } else {
                        try? FileManager.default.removeItem(at: url)
                    }
                } else {
                    try? FileManager.default.moveItem(at: url, to: hidden)
                }
            }
        }
    }

    #if DEBUG
    static func migrateLegacyStatesForTesting(in folder: URL) {
        migrateLegacyStates(in: folder)
    }

    static func stateURLsForTesting(in folder: URL) -> [URL] {
        stateURLs(in: folder)
    }
    #endif

    static func backupInfo(for url: URL) -> SyncBackupInfo {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let fallbackDate = values?.contentModificationDate ?? .distantPast
        let size = values?.fileSize ?? 0

        if url.pathExtension.lowercased() == "db" {
            let info = DesktopSnapshot.info(for: url)
            return SyncBackupInfo(
                url: url,
                createdAt: fallbackDate,
                deviceName: L10n.Sync.desktopSource,
                isDesktop: true,
                records: info?.records ?? 0,
                deposits: info?.deposits ?? 0,
                payroll: (info?.salaries ?? 0) + (info?.bonuses ?? 0),
                budgets: info?.budgets ?? 0,
                byteSize: size,
                schemaVersion: 0,
                platform: .desktop
            )
        }

        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return SyncBackupInfo(
                url: url,
                createdAt: fallbackDate,
                deviceName: L10n.Sync.iosSource,
                isDesktop: false,
                records: 0,
                deposits: 0,
                payroll: 0,
                budgets: 0,
                byteSize: size,
                schemaVersion: 0,
                platform: .desktop
            )
        }

        let device = (object["device"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? L10n.Sync.iosSource
        let platform = SyncPlatform(rawValue: object["platform"] as? String ?? "") ?? .ios
        let isDesktop = platform == .desktop
        let createdAt: Date = {
            if let raw = object["createdAt"] as? String,
               let date = ISO8601DateFormatter().date(from: raw) {
                return date
            }
            return fallbackDate
        }()

        return SyncBackupInfo(
            url: url,
            createdAt: createdAt,
            deviceName: device,
            isDesktop: isDesktop,
            records: (object["records"] as? [Any])?.count ?? 0,
            deposits: (object["deposits"] as? [Any])?.count ?? 0,
            payroll: ((object["salaries"] as? [Any])?.count ?? 0) + ((object["bonuses"] as? [Any])?.count ?? 0),
            budgets: (object["budgets"] as? [Any])?.count ?? 0,
            byteSize: size,
            schemaVersion: (object["schemaVersion"] as? Int) ?? 1,
            platform: platform
        )
    }

    nonisolated static func loadBackups() throws -> [URL] {
        guard let folder = resolveFolder() else { throw SyncError.noFolder }
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }

        migrateLegacyStates(in: folder)

        var coordinationError: NSError?
        var listed: [URL] = []
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .withoutChanges, error: &coordinationError) { coordinated in
            var directories = [coordinated]
            let desktopDirectory = coordinated.appendingPathComponent("记账清单", isDirectory: true)
            if FileManager.default.fileExists(atPath: desktopDirectory.path) {
                directories.append(desktopDirectory)
            }

            let rootChildren = (try? FileManager.default.contentsOfDirectory(
                at: coordinated,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: .skipsHiddenFiles
            )) ?? []
            for child in rootChildren where child.lastPathComponent.hasPrefix("Record备份-") {
                let isDirectory = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDirectory {
                    directories.append(child)
                }
            }

            for directory in directories {
                listed += (try? FileManager.default.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: [.contentModificationDateKey],
                    options: .skipsHiddenFiles
                )) ?? []
            }
        }
        if coordinationError != nil {
            clearFolder()
            throw SyncError.folderAccessDenied
        }

        return listed
            .filter { url in
                let name = url.lastPathComponent
                let isIOSSnapshot = name.hasPrefix(prefix) && url.pathExtension.lowercased() == "json"
                let isDesktopSnapshot = name.hasPrefix("record_") && url.pathExtension.lowercased() == "db"
                return isIOSSnapshot || isDesktopSnapshot
            }
            .sorted { lhs, rhs in
                let l = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let r = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return l > r
            }
    }

    @MainActor
    static func merge(
        from url: URL,
        context: ModelContext,
        backupBefore: Bool = true
    ) throws -> SyncMergeReport {
        if backupBefore {
            try backupBeforeSync(context: context)
        }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let report = try SyncV2Merge.merge(data: data, context: context)
        if report.conflicts.isEmpty {
            SalaryDuplicateReviewCenter.shared.scan(context: context)
        }
        return report
    }

    @MainActor
    static func restore(from url: URL, context: ModelContext) throws {
        if url.pathExtension.lowercased() == "db" {
            try DesktopSnapshot.restore(dbURL: url, context: context)
            SalaryDuplicateReviewCenter.shared.resetReviewedIDs()
            SalaryDuplicateReviewCenter.shared.scan(context: context)
            return
        }

        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        let data = try Data(contentsOf: url)
        try SyncSnapshot.restore(data: data, context: context)
        SalaryDuplicateReviewCenter.shared.resetReviewedIDs()
        SalaryDuplicateReviewCenter.shared.scan(context: context)
    }

    @MainActor
    static func backupBeforeSync(context: ModelContext) throws {
        do {
            _ = try writeBackup(context: context)
        } catch let error as SyncError {
            throw error
        } catch {
            throw SyncError.backupFailed
        }
    }

    @MainActor
    static func autoBackupIfNeeded(context: ModelContext) {
        guard !AppEnvironment.isUITesting else { return }
        guard UserDefaults.standard.bool(forKey: autoBackupKey) else { return }
        guard resolveFolder() != nil else { return }
        let last = UserDefaults.standard.double(forKey: lastBackupAtKey)
        guard Date().timeIntervalSince1970 - last > 300 else { return }
        _ = try? writeBackup(context: context)
    }

    nonisolated private static func prune(in folder: URL) {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        )) ?? []

        let backups = files
            .filter { $0.lastPathComponent.hasPrefix(prefix) }
            .sorted { lhs, rhs in
                let l = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let r = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return l > r
            }

        for url in backups.dropFirst(5) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

enum SyncError: LocalizedError {
    case noFolder
    case folderAccessDenied
    case invalidDesktopBackup
    case notMergeable
    case backupFailed

    var errorDescription: String? {
        switch self {
        case .noFolder: L10n.Sync.noFolder
        case .folderAccessDenied: L10n.Sync.accessLost
        case .invalidDesktopBackup: L10n.Sync.invalidDesktop
        case .notMergeable: L10n.Sync.badBackup
        case .backupFailed: L10n.Sync.backupFailedMessage
        }
    }
}

enum SyncSnapshot {
    nonisolated struct Payload: Codable, Sendable {
        var schemaVersion: Int?
        var deviceID: String?
        var platform: String?
        var createdAt: Date
        var device: String
        var hardware: HardwareInfo?
        var records: [RecordDTO]
        var categories: [CategoryDTO]
        var customBanks: [BankDTO]?
        var deposits: [DepositDTO]
        var salaries: [SalaryDTO]
        var bonuses: [BonusDTO]
        var budgets: [BudgetDTO]
        var budgetSettings: BudgetSettingsDTO?
        var payrollSettings: PayrollSettingsDTO?
        var sceneProfiles: [SceneRecognitionProfile]?
        var sceneSamples: [String: SceneStoredSample]?
        var tombstones: [TombstoneDTO]?
    }

    nonisolated struct RecordDTO: Codable, Sendable {
        var syncID: UUID?
        var updatedAt: Date?
        var deletedAt: Date?
        var originPlatform: String?
        var date: Date
        var amount: Double
        var typeRaw: String
        var category: String
        var subCategory: String
        var remark: String
        var countInBudget: Bool
    }

    nonisolated struct CategoryDTO: Codable, Sendable {
        var syncID: UUID?
        var updatedAt: Date?
        var deletedAt: Date?
        var originPlatform: String?
        var name: String
        var icon: String
        var colorHex: String
        var order: Int
        var parentName: String?
        var isArchived: Bool
        var isSystem: Bool
    }

    nonisolated struct BankDTO: Codable, Sendable {
        var syncID: UUID?
        var updatedAt: Date?
        var deletedAt: Date?
        var originPlatform: String?
        var name: String
        var icon: String
        var colorHex: String
        var order: Int
    }

    nonisolated struct DepositDTO: Codable, Sendable {
        var syncID: UUID?
        var bankSyncID: UUID?
        var updatedAt: Date?
        var deletedAt: Date?
        var originPlatform: String?
        var bankName: String
        var amount: Double
        var startDate: Date
        var years: Double
        var rate: Double
        var interest: Double
        var order: Int
    }

    nonisolated struct SalaryDTO: Codable, Sendable {
        var syncID: UUID?
        var updatedAt: Date?
        var deletedAt: Date?
        var originPlatform: String?
        var date: Date
        var baseSalary: Double
        var overtimePay: Double
        var oneTimeBonus: Double
        var socialInsurance: Double
        var tax: Double
        var taxRate: Double
        var taxManual: Bool?
    }

    nonisolated struct BonusDTO: Codable, Sendable {
        var syncID: UUID?
        var updatedAt: Date?
        var deletedAt: Date?
        var originPlatform: String?
        var date: Date
        var bonus: Double
        var tax: Double
        var taxRate: Double
    }

    nonisolated struct BudgetDTO: Codable, Sendable {
        var syncID: UUID?
        var updatedAt: Date?
        var deletedAt: Date?
        var originPlatform: String?
        var name: String
        var amount: Double
    }

    nonisolated struct TombstoneDTO: Codable, Sendable {
        var type: String
        var syncID: UUID
        var deletedAt: Date
    }

    nonisolated struct BudgetSettingsDTO: Codable, Sendable {
        var cycleEnabled: Bool?
        var startDay: Int?
        var endDay: Int?
        var incomeMode: String?
    }

    nonisolated struct PayrollSettingsDTO: Codable, Sendable {
        var salaryTaxMonthMode: String?
        var includePayroll: Bool?
    }

    @MainActor
    static func makePayload(context: ModelContext) throws -> Payload {
        let banks = try context.fetch(FetchDescriptor<Bank>())
        let bankSyncIDByName = Dictionary(
            banks.compactMap { bank in bank.syncID.map { (bank.name, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        let payload = Payload(
            schemaVersion: 2,
            deviceID: SyncDeviceIdentity.current,
            platform: SyncPlatform.ios.rawValue,
            createdAt: Date(),
            device: UIDeviceName.current,
            hardware: DeviceHardware.current,
            records: try context.fetch(FetchDescriptor<RecordItem>()).map {
                RecordDTO(syncID: $0.syncID, updatedAt: $0.updatedAt, deletedAt: $0.deletedAt,
                          originPlatform: $0.originPlatform,
                          date: $0.date, amount: $0.amount, typeRaw: $0.typeRaw,
                          category: $0.category, subCategory: $0.subCategory,
                          remark: $0.remark, countInBudget: $0.countInBudget)
            },
            categories: try context.fetch(FetchDescriptor<CategoryItem>()).map {
                CategoryDTO(syncID: $0.syncID, updatedAt: $0.updatedAt, deletedAt: $0.deletedAt,
                            originPlatform: $0.originPlatform,
                            name: $0.name, icon: $0.icon, colorHex: $0.colorHex,
                            order: $0.order, parentName: $0.parentName,
                            isArchived: $0.isArchived, isSystem: $0.isSystem)
            },
            customBanks: banks
                .filter { !$0.isSystem }
                .map {
                    BankDTO(syncID: $0.syncID, updatedAt: $0.updatedAt, deletedAt: $0.deletedAt,
                            originPlatform: $0.originPlatform,
                            name: $0.name, icon: $0.icon, colorHex: $0.colorHex, order: $0.order)
                },
            deposits: try context.fetch(FetchDescriptor<DepositRecord>()).map {
                DepositDTO(syncID: $0.syncID, bankSyncID: $0.bankSyncID ?? bankSyncIDByName[$0.bankName],
                           updatedAt: $0.updatedAt, deletedAt: $0.deletedAt,
                           originPlatform: $0.originPlatform,
                           bankName: $0.bankName, amount: $0.amount, startDate: $0.startDate,
                           years: $0.years, rate: $0.rate, interest: $0.interest, order: $0.order)
            },
            salaries: try context.fetch(FetchDescriptor<SalaryRecord>()).map {
                SalaryDTO(syncID: $0.syncID, updatedAt: $0.updatedAt, deletedAt: $0.deletedAt,
                          originPlatform: $0.originPlatform,
                          date: $0.date, baseSalary: $0.baseSalary, overtimePay: $0.overtimePay,
                          oneTimeBonus: $0.oneTimeBonus, socialInsurance: $0.socialInsurance,
                          tax: $0.tax, taxRate: $0.taxRate, taxManual: $0.taxManual)
            },
            bonuses: try context.fetch(FetchDescriptor<AnnualBonus>()).map {
                BonusDTO(syncID: $0.syncID, updatedAt: $0.updatedAt, deletedAt: $0.deletedAt,
                         originPlatform: $0.originPlatform,
                         date: $0.date, bonus: $0.bonus, tax: $0.tax, taxRate: $0.taxRate)
            },
            budgets: try context.fetch(FetchDescriptor<BudgetItem>()).map {
                BudgetDTO(syncID: $0.syncID, updatedAt: $0.updatedAt, deletedAt: $0.deletedAt,
                          originPlatform: $0.originPlatform,
                          name: $0.name, amount: $0.amount)
            },
            budgetSettings: {
                let value = BudgetPreferences.load()
                return BudgetSettingsDTO(
                    cycleEnabled: value.cycleEnabled,
                    startDay: value.startDay,
                    endDay: value.endDay,
                    incomeMode: value.incomeMode.rawValue
                )
            }(),
            payrollSettings: {
                let value = PayrollPreferences.load()
                return PayrollSettingsDTO(
                    salaryTaxMonthMode: value.salaryTaxMonthMode.rawValue,
                    includePayroll: value.includePayroll
                )
            }(),
            sceneProfiles: SceneProfileStore.shared.userSnapshot(),
            sceneSamples: SceneProfileSampleStore.shared.snapshot(),
            tombstones: SyncTombstoneStore.all()
        )

        return payload
    }

    nonisolated static func encodePayload(_ payload: Payload) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(payload)
    }

    @MainActor
    static func makeData(context: ModelContext) throws -> Data {
        try encodePayload(makePayload(context: context))
    }

    @MainActor
    static func restore(
        data: Data,
        context: ModelContext,
        clearSyncState: Bool = true,
        applyPreferences: Bool = true,
        applySceneData: Bool = true,
        repair: Bool = true,
        preserveCreatedAt: Bool = false
    ) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload = try decoder.decode(Payload.self, from: data)
        var existingCreatedAt: [UUID: Date] = [:]
        if preserveCreatedAt {
            for record in try context.fetch(FetchDescriptor<RecordItem>()) {
                if let syncID = record.syncID {
                    existingCreatedAt[syncID] = record.createdAt
                }
            }
        }
        var existingTaxManual: [UUID: Bool] = [:]
        for salary in try context.fetch(FetchDescriptor<SalaryRecord>()) {
            if let syncID = salary.syncID {
                existingTaxManual[syncID] = salary.taxManual
            }
        }

        if clearSyncState {
            SyncTombstoneStore.clear()
            SyncV2Merge.resetBase()
        }
        for item in try context.fetch(FetchDescriptor<RecordItem>()) { context.delete(item) }
        for item in try context.fetch(FetchDescriptor<CategoryItem>()) { context.delete(item) }
        if payload.customBanks != nil {
            for item in try context.fetch(FetchDescriptor<Bank>()) where !item.isSystem {
                context.delete(item)
            }
        }
        for item in try context.fetch(FetchDescriptor<DepositRecord>()) { context.delete(item) }
        for item in try context.fetch(FetchDescriptor<SalaryRecord>()) { context.delete(item) }
        for item in try context.fetch(FetchDescriptor<AnnualBonus>()) { context.delete(item) }
        for item in try context.fetch(FetchDescriptor<BudgetItem>()) { context.delete(item) }

        for item in payload.records {
            let syncID = item.syncID ?? SyncStableID.record(
                date: item.date,
                amount: item.amount,
                typeRaw: item.typeRaw,
                category: item.category,
                subCategory: item.subCategory,
                remark: item.remark,
                countInBudget: item.countInBudget
            )
            let record = RecordItem(
                date: item.date,
                amount: item.amount,
                type: RecordType(rawValue: item.typeRaw) ?? .expense,
                category: item.category,
                subCategory: item.subCategory,
                remark: item.remark,
                countInBudget: item.countInBudget,
                syncID: syncID,
                updatedAt: item.updatedAt,
                deletedAt: item.deletedAt,
                originPlatform: item.originPlatform ?? SyncPlatform.ios.rawValue
            )
            if let createdAt = existingCreatedAt[syncID] {
                record.createdAt = createdAt
            }
            context.insert(record)
        }
        for item in payload.categories {
            context.insert(CategoryItem(
                name: item.name,
                icon: item.icon,
                colorHex: item.colorHex,
                order: item.order,
                parentName: item.parentName,
                isArchived: item.isArchived,
                isSystem: item.isSystem,
                syncID: item.syncID ?? SyncStableID.category(name: item.name, parent: item.parentName),
                updatedAt: item.updatedAt,
                deletedAt: item.deletedAt,
                originPlatform: item.originPlatform ?? SyncPlatform.ios.rawValue
            ))
        }
        for item in payload.customBanks ?? [] {
            context.insert(Bank(
                name: item.name,
                icon: item.icon,
                colorHex: item.colorHex,
                order: item.order,
                isSystem: false,
                syncID: item.syncID ?? SyncStableID.bank(name: item.name),
                updatedAt: item.updatedAt,
                deletedAt: item.deletedAt,
                originPlatform: item.originPlatform ?? SyncPlatform.ios.rawValue
            ))
        }
        var bankNameBySyncID: [UUID: String] = [:]
        var bankSyncIDByName: [String: UUID] = [:]
        for bank in (try? context.fetch(FetchDescriptor<Bank>())) ?? [] {
            if let syncID = bank.syncID {
                bankNameBySyncID[syncID] = bank.name
                bankSyncIDByName[bank.name] = bankSyncIDByName[bank.name] ?? syncID
            }
        }
        for item in payload.customBanks ?? [] {
            if let syncID = item.syncID {
                bankNameBySyncID[syncID] = item.name
                bankSyncIDByName[item.name] = bankSyncIDByName[item.name] ?? syncID
            }
        }
        for item in payload.deposits {
            let bankName = item.bankSyncID.flatMap { bankNameBySyncID[$0] } ?? item.bankName
            let bankSyncID = item.bankSyncID ?? bankSyncIDByName[bankName]
            context.insert(DepositRecord(
                bankName: bankName,
                bankSyncID: bankSyncID,
                amount: item.amount,
                startDate: item.startDate,
                years: item.years,
                rate: item.rate,
                interest: item.interest,
                order: item.order,
                syncID: item.syncID ?? SyncStableID.deposit(
                    bankName: bankName,
                    amount: item.amount,
                    startDate: item.startDate,
                    years: item.years,
                    rate: item.rate,
                    interest: item.interest,
                    order: item.order
                ),
                updatedAt: item.updatedAt,
                deletedAt: item.deletedAt,
                originPlatform: item.originPlatform ?? SyncPlatform.ios.rawValue
            ))
        }
        for item in payload.salaries {
            let syncID = item.syncID ?? SyncStableID.salary(
                date: item.date,
                baseSalary: item.baseSalary,
                overtimePay: item.overtimePay,
                oneTimeBonus: item.oneTimeBonus,
                socialInsurance: item.socialInsurance,
                tax: item.tax,
                taxRate: item.taxRate
            )
            context.insert(SalaryRecord(
                date: item.date,
                baseSalary: item.baseSalary,
                overtimePay: item.overtimePay,
                oneTimeBonus: item.oneTimeBonus,
                socialInsurance: item.socialInsurance,
                tax: item.tax,
                taxRate: item.taxRate,
                taxManual: item.taxManual ?? existingTaxManual[syncID] ?? false,
                syncID: syncID,
                updatedAt: item.updatedAt,
                deletedAt: item.deletedAt,
                originPlatform: item.originPlatform ?? SyncPlatform.ios.rawValue
            ))
        }
        for item in payload.bonuses {
            context.insert(AnnualBonus(
                date: item.date,
                bonus: item.bonus,
                tax: item.tax,
                taxRate: item.taxRate,
                syncID: item.syncID ?? SyncStableID.bonus(
                    date: item.date,
                    bonus: item.bonus,
                    tax: item.tax,
                    taxRate: item.taxRate
                ),
                updatedAt: item.updatedAt,
                deletedAt: item.deletedAt,
                originPlatform: item.originPlatform ?? SyncPlatform.ios.rawValue
            ))
        }
        for item in payload.budgets {
            context.insert(BudgetItem(
                name: item.name,
                amount: item.amount,
                syncID: item.syncID ?? SyncStableID.budget(name: item.name, amount: item.amount),
                updatedAt: item.updatedAt,
                deletedAt: item.deletedAt,
                originPlatform: item.originPlatform ?? SyncPlatform.ios.rawValue
            ))
        }

        if applyPreferences, let budgetSettings = payload.budgetSettings {
            let current = BudgetPreferences.load()
            BudgetPreferences(
                cycleEnabled: budgetSettings.cycleEnabled ?? current.cycleEnabled,
                startDay: budgetSettings.startDay ?? current.startDay,
                endDay: budgetSettings.endDay ?? current.endDay,
                incomeMode: budgetSettings.incomeMode.flatMap { BudgetPreferences.IncomeMode(rawValue: $0) } ?? current.incomeMode
            ).save()
        }

        if applyPreferences, let payrollSettings = payload.payrollSettings {
            let current = PayrollPreferences.load()
            let mode = payrollSettings.salaryTaxMonthMode.flatMap { SalaryTaxMonthMode(rawValue: $0) } ?? current.salaryTaxMonthMode
            PayrollPreferences(
                salaryTaxMonthMode: mode,
                includePayroll: payrollSettings.includePayroll ?? current.includePayroll
            ).save()
        }

        if applySceneData, let sceneProfiles = payload.sceneProfiles {
            SceneProfileStore.shared.replaceUserProfiles(sceneProfiles)
        }
        if applySceneData, let sceneSamples = payload.sceneSamples {
            SceneProfileSampleStore.shared.replace(sceneSamples)
        }

        try context.save()
        if repair {
            _ = CategoryRepair.run(context: context)
            _ = CategoryRepair.repairCorruptedRemarks(context: context)
            _ = SyncIdentityMigrator.migrate(context: context)
            try context.save()
        }
    }
}

nonisolated struct HardwareInfo: Codable, Sendable {
    var identifier: String
    var name: String
}

private enum DeviceHardware {
    static var current: HardwareInfo? {
        var systemInfo = utsname()
        guard uname(&systemInfo) == 0 else { return nil }

        let identifier = withUnsafeBytes(of: &systemInfo.machine) { rawBuffer -> String in
            let data = Data(rawBuffer)
            let end = data.firstIndex(of: 0) ?? data.endIndex
            return String(decoding: data[..<end], as: UTF8.self)
        }
        guard !identifier.isEmpty else { return nil }

        return HardwareInfo(identifier: identifier, name: names[identifier] ?? fallbackName(for: identifier))
    }

    private static func fallbackName(for identifier: String) -> String {
        if identifier == "arm64" || identifier == "x86_64" {
            return "iOS Simulator"
        }
        return identifier
    }

    private static let names: [String: String] = [
        "iPhone12,1": "iPhone 11",
        "iPhone12,3": "iPhone 11 Pro",
        "iPhone12,4": "iPhone 11 Pro Max",
        "iPhone12,8": "iPhone SE (2nd generation)",
        "iPhone13,1": "iPhone 12 mini",
        "iPhone13,2": "iPhone 12",
        "iPhone13,3": "iPhone 12 Pro",
        "iPhone13,4": "iPhone 12 Pro Max",
        "iPhone14,2": "iPhone 13 Pro",
        "iPhone14,3": "iPhone 13 Pro Max",
        "iPhone14,4": "iPhone 13 mini",
        "iPhone14,5": "iPhone 13",
        "iPhone14,6": "iPhone SE (3rd generation)",
        "iPhone14,7": "iPhone 14",
        "iPhone14,8": "iPhone 14 Plus",
        "iPhone15,2": "iPhone 14 Pro",
        "iPhone15,3": "iPhone 14 Pro Max",
        "iPhone15,4": "iPhone 15",
        "iPhone15,5": "iPhone 15 Plus",
        "iPhone16,1": "iPhone 15 Pro",
        "iPhone16,2": "iPhone 15 Pro Max",
        "iPhone17,1": "iPhone 16 Pro",
        "iPhone17,2": "iPhone 16 Pro Max",
        "iPhone17,3": "iPhone 16",
        "iPhone17,4": "iPhone 16 Plus",
        "iPhone17,5": "iPhone 16e"
    ]
}

private enum UIDeviceName {
    static var current: String {
        #if canImport(UIKit)
        return UIDevice.current.name
        #else
        return "iOS"
        #endif
    }
}
