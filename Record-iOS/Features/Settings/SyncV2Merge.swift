import Foundation
import SwiftData

enum SyncConflictValue: Equatable {
    case text(String)
    case number(Double)
    case integer(Int)
    case flag(Bool)
    case date(Date)

    var displayText: String {
        switch self {
        case .text(let value): return value
        case .number(let value): return String(format: "%.2f", value)
        case .integer(let value): return String(value)
        case .flag(let value): return value ? "是" : "否"
        case .date(let value): return value.formatted(date: .numeric, time: .omitted)
        }
    }
}

enum SyncConflictTarget {
    case record(UUID, field: String)
    case category(UUID, field: String)
    case bank(UUID, field: String)
    case deposit(UUID, field: String)
    case salary(UUID, field: String)
    case bonus(UUID, field: String)
    case budget(UUID, field: String)
    case budgetSettings(field: String)
    case payrollSettings(field: String)
}

struct SyncConflict: Identifiable {
    private static let budgetSettingsID = UUID(uuidString: "00000000-0000-0000-0000-0000000000B1")!
    private static let payrollSettingsID = UUID(uuidString: "00000000-0000-0000-0000-0000000000B2")!
    let id = UUID()
    let target: SyncConflictTarget
    let label: String
    let field: String
    let local: SyncConflictValue
    let remote: SyncConflictValue
    var localPlatform: SyncPlatform = .unknown
    var remotePlatform: SyncPlatform = .unknown
    var entityTitle: String = ""
    var entityMeta: String = ""
    var remoteEntityTitle: String = ""
    var remoteEntityMeta: String = ""
    var localEntityValues: [String: String] = [:]
    var remoteEntityValues: [String: String] = [:]

    var targetID: UUID {
        switch target {
        case .record(let id, _), .category(let id, _), .bank(let id, _),
             .deposit(let id, _), .salary(let id, _), .bonus(let id, _),
             .budget(let id, _):
            return id
        case .budgetSettings:
            return Self.budgetSettingsID
        case .payrollSettings:
            return Self.payrollSettingsID
        }
    }
}

final class SyncMergePlan {
    let mergedData: Data
    let localData: Data
    let tombstones: [SyncSnapshot.TombstoneDTO]
    let localTombstones: [SyncSnapshot.TombstoneDTO]
    let remotePayload: SyncSnapshot.Payload
    let budgetSettings: BudgetPreferences?
    let payrollSettings: PayrollPreferences?
    let localBudgetSettings: BudgetPreferences
    let localPayrollSettings: PayrollPreferences

    init(
        mergedData: Data,
        localData: Data,
        tombstones: [SyncSnapshot.TombstoneDTO],
        localTombstones: [SyncSnapshot.TombstoneDTO],
        remotePayload: SyncSnapshot.Payload,
        budgetSettings: BudgetPreferences?,
        payrollSettings: PayrollPreferences?,
        localBudgetSettings: BudgetPreferences,
        localPayrollSettings: PayrollPreferences
    ) {
        self.mergedData = mergedData
        self.localData = localData
        self.tombstones = tombstones
        self.localTombstones = localTombstones
        self.remotePayload = remotePayload
        self.budgetSettings = budgetSettings
        self.payrollSettings = payrollSettings
        self.localBudgetSettings = localBudgetSettings
        self.localPayrollSettings = localPayrollSettings
    }
}

struct SyncMergeReport: Identifiable {
    let id = UUID()
    var insertedRecords = 0
    var updatedRecords = 0
    var deletedRecords = 0
    var insertedCategories = 0
    var insertedBanks = 0
    var insertedDeposits = 0
    var insertedPayroll = 0
    var insertedBudgets = 0
    var conflicts: [SyncConflict] = []
    var warnings: [String] = []
    var localPlatform: SyncPlatform = .ios
    var remotePlatform: SyncPlatform = .unknown
    var remoteDeviceName: String = ""
    var remotePayload: SyncSnapshot.Payload?
    var autosaveWasEnabled: Bool = true
    var mergedBudgetSettings: BudgetPreferences?
    var mergedPayrollSettings: PayrollPreferences?
    var plan: SyncMergePlan?

    var totalChanges: Int {
        insertedRecords + updatedRecords + deletedRecords + insertedCategories +
            insertedBanks + insertedDeposits + insertedPayroll + insertedBudgets
    }
}

@MainActor
enum SyncV2Merge {
    nonisolated(unsafe) private(set) static var hasStagedMerge = false
    private static let basePrefix = "record-sync-base-v2-"

    #if DEBUG
    nonisolated(unsafe) static var testBaseDirectory: URL?
    #endif

    private static var supportDirectory: URL {
        #if DEBUG
        if let testBaseDirectory {
            try? FileManager.default.createDirectory(at: testBaseDirectory, withIntermediateDirectories: true)
            return testBaseDirectory
        }
        #endif
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private static func baseURL(for deviceID: String?) -> URL {
        supportDirectory.appendingPathComponent("\(basePrefix)\(deviceID ?? "unknown").json")
    }

    static func resetBase() {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: supportDirectory,
            includingPropertiesForKeys: nil
        )) ?? []
        for file in files where file.lastPathComponent.hasPrefix(basePrefix) {
            try? FileManager.default.removeItem(at: file)
        }
        UserDefaults.standard.removeObject(forKey: "record.sync.lastAutoMergeState")
        UserDefaults.standard.removeObject(forKey: "record.sync.lastAutoMergeStates")
    }

    static func merge(data: Data, context: ModelContext) throws -> SyncMergeReport {
        _ = SyncIdentityMigrator.migrate(context: context)
        let localData = try SyncSnapshot.makeData(context: context)
        let localTombstones = SyncTombstoneStore.all()
        let localBudget = BudgetPreferences.load()
        let localPayroll = PayrollPreferences.load()
        let scratch = try makeScratchContext()
        defer { SyncTombstoneStore.discardStaging() }
        try SyncSnapshot.restore(
            data: localData,
            context: scratch,
            clearSyncState: false,
            applyPreferences: false,
            applySceneData: false,
            repair: false
        )

        var report = try mergePayload(data: data, context: scratch, writeState: false)
        guard let remote = report.remotePayload else {
            throw SyncError.notMergeable
        }
        let plan = SyncMergePlan(
            mergedData: try SyncSnapshot.makeData(context: scratch),
            localData: localData,
            tombstones: SyncTombstoneStore.all(),
            localTombstones: localTombstones,
            remotePayload: remote,
            budgetSettings: report.mergedBudgetSettings,
            payrollSettings: report.mergedPayrollSettings,
            localBudgetSettings: localBudget,
            localPayrollSettings: localPayroll
        )
        SyncTombstoneStore.discardStaging()
        report.autosaveWasEnabled = context.autosaveEnabled

        if report.conflicts.isEmpty {
            report.plan = plan
            _ = try applyPlan([:], report: report, context: context)
            report.plan = nil
        } else {
            report.plan = plan
            hasStagedMerge = true
        }
        return report
    }

    private static func mergePayload(
        data: Data,
        context: ModelContext,
        writeState: Bool
    ) throws -> SyncMergeReport {
        let autosaveWasEnabled = context.autosaveEnabled
        context.autosaveEnabled = false
        do {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var remote = try decoder.decode(SyncSnapshot.Payload.self, from: data)
        guard (remote.schemaVersion ?? 0) >= 2 else { throw SyncError.notMergeable }
        var warnings: [String] = []
        assignMissingBankIDs(&remote)
        disambiguateDuplicateIds(&remote, warnings: &warnings)

        let localData = try SyncSnapshot.makeData(context: context)
        let local = try decoder.decode(SyncSnapshot.Payload.self, from: localData)
        let base: SyncSnapshot.Payload? = {
            let url = baseURL(for: remote.deviceID)
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? decoder.decode(SyncSnapshot.Payload.self, from: data)
        }()

        var report = SyncMergeReport()
        report.warnings = warnings
        report.remotePlatform = SyncPlatform(rawValue: remote.platform ?? "") ?? .ios
        report.remoteDeviceName = remote.device
        report.remotePayload = remote
        report.autosaveWasEnabled = autosaveWasEnabled
        let remoteTombstones = remote.tombstones ?? []
        let baseTombstones = base?.tombstones ?? []
        SyncTombstoneStore.beginStaging()
        let localTombstones = SyncTombstoneStore.all()
        let localTombstoneMap = tombstoneMap(localTombstones)
        let remoteTombstoneMap = tombstoneMap(remoteTombstones)

        try mergeRecords(
            remote: remote,
            base: base,
            context: context,
            localTombstones: localTombstoneMap,
            remoteTombstones: remoteTombstoneMap,
            baseTombstones: tombstoneMap(baseTombstones),
            report: &report
        )
        try applyEntityTombstones(Array(remoteTombstoneMap.values), baseTombstones: tombstoneMap(baseTombstones), context: context, report: &report)
        var categoryRenames: [(old: String, new: String, parent: String?)] = []
        try mergeCategories(
            remote: remote,
            base: base,
            context: context,
            localTombstones: localTombstoneMap,
            renames: &categoryRenames,
            report: &report
        )
        try applyCategoryRenames(categoryRenames, context: context)
        try mergeBanks(remote: remote, base: base, context: context, localTombstones: localTombstoneMap, report: &report)
        try mergeDeposits(remote: remote, base: base, context: context, localTombstones: localTombstoneMap, report: &report)
        refreshDepositBankNames(context: context)
        try mergePayroll(remote: remote, base: base, context: context, localTombstones: localTombstoneMap, report: &report)
        try mergeBudgets(remote: remote, base: base, context: context, localTombstones: localTombstoneMap, report: &report)
        mergeSettings(local: local, remote: remote, base: base, report: &report)
        enrichConflicts(report: &report, local: local, remote: remote)
        annotateConflictPlatforms(report: &report, local: local, remote: remote)

        SyncTombstoneStore.prune()
        if report.conflicts.isEmpty {
            try context.save()
            context.autosaveEnabled = autosaveWasEnabled
            if writeState {
                SyncTombstoneStore.commitStaging()
                report.mergedBudgetSettings?.save()
                report.mergedPayrollSettings?.save()
                try writeBase(remote)
            }
        }
        return report
        } catch {
            hasStagedMerge = false
            context.rollback()
            SyncTombstoneStore.discardStaging()
            context.autosaveEnabled = autosaveWasEnabled
            throw error
        }
    }

    static func applyPlan(
        _ choices: [UUID: Bool],
        report: SyncMergeReport,
        context: ModelContext
    ) throws -> Int {
        guard let plan = report.plan else {
            return try applyResolutions(
                choices,
                conflicts: report.conflicts,
                context: context,
                remotePayload: report.remotePayload,
                autosaveWasEnabled: report.autosaveWasEnabled,
                mergedBudgetSettings: report.mergedBudgetSettings,
                mergedPayrollSettings: report.mergedPayrollSettings
            )
        }

        let autosave = context.autosaveEnabled
        context.autosaveEnabled = false
        do {
            try SyncSnapshot.restore(
                data: plan.mergedData,
                context: context,
                clearSyncState: false,
                applyPreferences: false,
                applySceneData: false,
                repair: false,
                preserveCreatedAt: true
            )
            SyncTombstoneStore.beginStaging()
            SyncTombstoneStore.replaceAll(plan.tombstones)
            let applied = try applyResolutions(
                choices,
                conflicts: report.conflicts,
                context: context,
                remotePayload: plan.remotePayload,
                autosaveWasEnabled: autosave,
                mergedBudgetSettings: plan.budgetSettings,
                mergedPayrollSettings: plan.payrollSettings
            )
            hasStagedMerge = false
            return applied
        } catch {
            SyncTombstoneStore.discardStaging()
            try? SyncSnapshot.restore(
                data: plan.localData,
                context: context,
                clearSyncState: false,
                applyPreferences: false,
                applySceneData: false,
                repair: false,
                preserveCreatedAt: true
            )
            SyncTombstoneStore.discardStaging()
            SyncTombstoneStore.replaceAll(plan.localTombstones)
            plan.localBudgetSettings.save()
            plan.localPayrollSettings.save()
            context.autosaveEnabled = autosave
            hasStagedMerge = false
            throw error
        }
    }

    static func discardPlan(_ report: SyncMergeReport) {
        hasStagedMerge = false
        SyncTombstoneStore.discardStaging()
    }

    private static func makeScratchContext() throws -> ModelContext {
        let schema = Schema([
            RecordItem.self,
            CategoryItem.self,
            Bank.self,
            DepositRecord.self,
            SalaryRecord.self,
            AnnualBonus.self,
            BudgetItem.self
        ])
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
    }

    private static func writeBase(_ remote: SyncSnapshot.Payload) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let baseData = try encoder.encode(remote)
        try baseData.write(to: baseURL(for: remote.deviceID), options: .atomic)
    }

    private static func assignMissingBankIDs(_ payload: inout SyncSnapshot.Payload) {
        guard var banks = payload.customBanks else { return }
        for index in banks.indices where banks[index].syncID == nil && banks[index].deletedAt == nil {
            let name = banks[index].name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            banks[index].syncID = SyncStableID.bank(name: name)
        }
        payload.customBanks = banks
    }

    // 旧版本用"字段哈希"派生 syncID，同一天两笔完全相同的消费会算出同一个 ID；
    // 以前直接 throw 会让整份快照都合不进来。这里按出现顺序重新分配稳定后缀 ID。
    private static func disambiguateDuplicateIds(
        _ payload: inout SyncSnapshot.Payload,
        warnings: inout [String]
    ) {
        func dedupe<T>(_ list: inout [T], type: String, id: (T) -> UUID?, setId: (inout T, UUID) -> Void) {
            var seen: [UUID: Int] = [:]
            for index in list.indices {
                guard let current = id(list[index]) else { continue }
                let count = (seen[current] ?? 0) + 1
                seen[current] = count
                if count > 1 {
                    let next = StableUUID.make("\(type)|duplicate|\(count)|\(current.uuidString)")
                    setId(&list[index], next)
                    warnings.append("\(type): syncID \(current.uuidString) 第 \(count) 次出现，已重新分配为 \(next.uuidString)")
                }
            }
        }
        dedupe(&payload.records, type: "record", id: { $0.syncID }, setId: { $0.syncID = $1 })
        dedupe(&payload.categories, type: "category", id: { $0.syncID }, setId: { $0.syncID = $1 })
        if var banks = payload.customBanks {
            dedupe(&banks, type: "bank", id: { $0.syncID }, setId: { $0.syncID = $1 })
            payload.customBanks = banks
        }
        dedupe(&payload.deposits, type: "deposit", id: { $0.syncID }, setId: { $0.syncID = $1 })
        dedupe(&payload.salaries, type: "salary", id: { $0.syncID }, setId: { $0.syncID = $1 })
        dedupe(&payload.bonuses, type: "bonus", id: { $0.syncID }, setId: { $0.syncID = $1 })
        dedupe(&payload.budgets, type: "budget", id: { $0.syncID }, setId: { $0.syncID = $1 })
    }

    private static func mergeRecords(
        remote: SyncSnapshot.Payload,
        base: SyncSnapshot.Payload?,
        context: ModelContext,
        localTombstones: [UUID: SyncSnapshot.TombstoneDTO],
        remoteTombstones: [UUID: SyncSnapshot.TombstoneDTO],
        baseTombstones: [UUID: SyncSnapshot.TombstoneDTO],
        report: inout SyncMergeReport
    ) throws {
        let localRecords = try context.fetch(FetchDescriptor<RecordItem>())
        var localByID: [UUID: RecordItem] = [:]
        for record in localRecords {
            guard let id = record.syncID else { continue }
            localByID[id] = record
        }
        let remoteByID = dictionary(remote.records.filter { $0.deletedAt == nil }, id: \.syncID)
        let baseByID = dictionary(base?.records ?? [], id: \.syncID)

        for (id, remoteRecord) in remoteByID {
            if let tombstone = localTombstones[id] {
                if tombstone.deletedAt >= (remoteRecord.updatedAt ?? .distantPast) {
                    continue
                }
                SyncTombstoneStore.remove(type: "record", syncID: id)
            }
            if let tombstone = remoteTombstones[id] {
                if let local = localByID[id] {
                    if isKeepLocalResolution(id, remote: tombstone, base: baseTombstones) {
                        continue
                    }
                    if (local.updatedAt ?? .distantPast) > tombstone.deletedAt {
                        report.conflicts.append(SyncConflict(
                            target: .record(id, field: "deleted"),
                            label: "账单删除",
                            field: "删除",
                            local: .text("保留本机修改"),
                            remote: .text("删除")
                        ))
                    } else {
                        SyncTombstoneStore.record(
                            type: "record",
                            syncID: id,
                            at: tombstone.deletedAt
                        )
                        context.delete(local)
                        report.deletedRecords += 1
                    }
                } else {
                    SyncTombstoneStore.record(
                        type: "record",
                        syncID: id,
                        at: tombstone.deletedAt
                    )
                }
                continue
            }
            if let local = localByID[id] {
                let merged = mergeRecord(
                    local: local,
                    remote: remoteRecord,
                    base: baseByID[id],
                    syncID: id,
                    report: &report
                )
                if recordDiffers(local, from: merged) {
                    apply(merged, to: local)
                    report.updatedRecords += 1
                } else {
                    local.updatedAt = merged.updatedAt
                }
            } else {
                context.insert(RecordItem(
                    date: remoteRecord.date,
                    amount: remoteRecord.amount,
                    type: RecordType(rawValue: remoteRecord.typeRaw) ?? .expense,
                    category: remoteRecord.category,
                    subCategory: remoteRecord.subCategory,
                    remark: remoteRecord.remark,
                    countInBudget: remoteRecord.countInBudget,
                    syncID: id,
                    updatedAt: remoteRecord.updatedAt ?? .now,
                    originPlatform: remoteRecord.originPlatform ?? SyncPlatform.ios.rawValue
                ))
                report.insertedRecords += 1
            }
        }

        for (id, local) in localByID where remoteByID[id] == nil {
            if let tombstone = remoteTombstones[id] {
                if isKeepLocalResolution(id, remote: tombstone, base: baseTombstones) {
                    continue
                }
                if (local.updatedAt ?? .distantPast) > tombstone.deletedAt {
                    report.conflicts.append(SyncConflict(
                        target: .record(id, field: "deleted"),
                        label: "账单删除",
                        field: "删除",
                        local: .text("保留本机修改"),
                        remote: .text("删除")
                    ))
                } else {
                    SyncTombstoneStore.record(
                        type: "record",
                        syncID: id,
                        at: tombstone.deletedAt
                    )
                    context.delete(local)
                    report.deletedRecords += 1
                }
            }
        }
    }

    private static func mergeRecord(
        local: RecordItem,
        remote: SyncSnapshot.RecordDTO,
        base: SyncSnapshot.RecordDTO?,
        syncID: UUID,
        report: inout SyncMergeReport
    ) -> SyncSnapshot.RecordDTO {
        let label = "账单 \(local.date.formatted(date: .numeric, time: .omitted))"
        return SyncSnapshot.RecordDTO(
            syncID: remote.syncID,
            updatedAt: maxDate(local.updatedAt, remote.updatedAt),
            deletedAt: nil,
            originPlatform: local.originPlatform ?? remote.originPlatform,
            date: merge(local.date, remote.date, base?.date, target: .record(syncID, field: "date"), label: label, field: "日期", value: { .date($0) }, report: &report),
            amount: merge(local.amount, remote.amount, base?.amount, target: .record(syncID, field: "amount"), label: label, field: "金额", value: { .number($0) }, report: &report),
            typeRaw: merge(local.typeRaw, remote.typeRaw, base?.typeRaw, target: .record(syncID, field: "typeRaw"), label: label, field: "类型", value: { .text($0) }, report: &report),
            category: merge(local.category, remote.category, base?.category, target: .record(syncID, field: "category"), label: label, field: "分类", value: { .text($0) }, report: &report),
            subCategory: merge(local.subCategory, remote.subCategory, base?.subCategory, target: .record(syncID, field: "subCategory"), label: label, field: "子分类", value: { .text($0) }, report: &report),
            remark: merge(local.remark, remote.remark, base?.remark, target: .record(syncID, field: "remark"), label: label, field: "备注", value: { .text($0) }, report: &report),
            countInBudget: merge(local.countInBudget, remote.countInBudget, base?.countInBudget, target: .record(syncID, field: "countInBudget"), label: label, field: "计入预算", value: { .flag($0) }, report: &report)
        )
    }

    private static func recordDiffers(_ local: RecordItem, from remote: SyncSnapshot.RecordDTO) -> Bool {
        local.date != remote.date ||
            local.amount != remote.amount ||
            local.typeRaw != remote.typeRaw ||
            local.category != remote.category ||
            local.subCategory != remote.subCategory ||
            local.remark != remote.remark ||
            local.countInBudget != remote.countInBudget
    }

    private static func apply(_ remote: SyncSnapshot.RecordDTO, to local: RecordItem) {
        local.date = remote.date
        local.amount = remote.amount
        local.typeRaw = remote.typeRaw
        local.category = remote.category
        local.subCategory = remote.subCategory
        local.remark = remote.remark
        local.countInBudget = remote.countInBudget
        local.updatedAt = remote.updatedAt
        local.originPlatform = local.originPlatform ?? remote.originPlatform
    }

    private static func mergeCategories(
        remote: SyncSnapshot.Payload,
        base: SyncSnapshot.Payload?,
        context: ModelContext,
        localTombstones: [UUID: SyncSnapshot.TombstoneDTO],
        renames: inout [(old: String, new: String, parent: String?)],
        report: inout SyncMergeReport
    ) throws {
        let local = try context.fetch(FetchDescriptor<CategoryItem>())
        let localByID = dictionary(local, id: \.syncID)
        let baseByID = dictionary(base?.categories ?? [], id: \.syncID)

        for remoteItem in remote.categories {
            guard remoteItem.deletedAt == nil else { continue }
            guard let id = remoteItem.syncID else {
                if !local.contains(where: { $0.name == remoteItem.name && $0.parentName == remoteItem.parentName }) {
                    context.insert(CategoryItem(
                        name: remoteItem.name,
                        icon: remoteItem.icon,
                        colorHex: remoteItem.colorHex,
                        order: remoteItem.order,
                        parentName: remoteItem.parentName,
                        isArchived: remoteItem.isArchived,
                        isSystem: remoteItem.isSystem,
                        syncID: UUID(),
                        updatedAt: remoteItem.updatedAt ?? .now
                    ))
                    report.insertedCategories += 1
                }
                continue
            }
            if let tombstone = localTombstones[id] {
                if tombstone.deletedAt >= (remoteItem.updatedAt ?? .distantPast) {
                    continue
                }
                SyncTombstoneStore.remove(type: "category", syncID: id)
            }
            if let existing = localByID[id] {
                let oldName = existing.name
                let mergedName = merge(existing.name, remoteItem.name, baseByID[id]?.name, target: .category(id, field: "name"), label: "分类", field: "名称", value: { .text($0) }, report: &report)
                existing.name = mergedName
                if oldName != mergedName {
                    renames.append((old: oldName, new: mergedName, parent: existing.parentName))
                }
                existing.icon = mergeCategoryMeta(
                    existing.icon,
                    remoteItem.icon,
                    baseByID[id]?.icon,
                    isBlank: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                )
                existing.colorHex = mergeCategoryMeta(
                    existing.colorHex,
                    remoteItem.colorHex,
                    baseByID[id]?.colorHex,
                    isBlank: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                )
                existing.order = mergeCategoryMeta(
                    existing.order,
                    remoteItem.order,
                    baseByID[id]?.order,
                    isBlank: { $0 == 0 }
                )
                let parentName = merge(
                    existing.parentName ?? "",
                    remoteItem.parentName ?? "",
                    baseByID[id]?.parentName ?? "",
                    target: .category(id, field: "parentName"),
                    label: "分类",
                    field: "父分类",
                    value: { .text($0) },
                    report: &report
                )
                existing.parentName = parentName.isEmpty ? nil : parentName
                existing.isArchived = remoteItem.isArchived
                existing.updatedAt = maxDate(existing.updatedAt, remoteItem.updatedAt)
                existing.originPlatform = existing.originPlatform ?? remoteItem.originPlatform
            } else if let existing = local.first(where: {
                $0.name == remoteItem.name && $0.parentName == remoteItem.parentName
            }) {
                existing.syncID = id
                existing.icon = mergeCategoryMeta(
                    existing.icon,
                    remoteItem.icon,
                    baseByID[id]?.icon,
                    isBlank: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                )
                existing.colorHex = mergeCategoryMeta(
                    existing.colorHex,
                    remoteItem.colorHex,
                    baseByID[id]?.colorHex,
                    isBlank: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                )
                existing.order = mergeCategoryMeta(
                    existing.order,
                    remoteItem.order,
                    baseByID[id]?.order,
                    isBlank: { $0 == 0 }
                )
                existing.isArchived = remoteItem.isArchived
                existing.updatedAt = maxDate(existing.updatedAt, remoteItem.updatedAt)
                existing.originPlatform = existing.originPlatform ?? remoteItem.originPlatform
            } else {
                context.insert(CategoryItem(
                    name: remoteItem.name,
                    icon: remoteItem.icon,
                    colorHex: remoteItem.colorHex,
                    order: remoteItem.order,
                    parentName: remoteItem.parentName,
                    isArchived: remoteItem.isArchived,
                    isSystem: remoteItem.isSystem,
                    syncID: id,
                    updatedAt: remoteItem.updatedAt ?? .now,
                    originPlatform: remoteItem.originPlatform ?? SyncPlatform.ios.rawValue
                ))
                report.insertedCategories += 1
            }
        }
    }

    private static func enrichConflicts(
        report: inout SyncMergeReport,
        local: SyncSnapshot.Payload,
        remote: SyncSnapshot.Payload
    ) {
        for index in report.conflicts.indices {
            let conflict = report.conflicts[index]
            let localDetails = entityDetails(for: conflict.target, payload: local)
            let remoteDetails = entityDetails(for: conflict.target, payload: remote)
            report.conflicts[index].entityTitle = localDetails.title
            report.conflicts[index].entityMeta = localDetails.meta
            report.conflicts[index].remoteEntityTitle = remoteDetails.title
            report.conflicts[index].remoteEntityMeta = remoteDetails.meta
            report.conflicts[index].localEntityValues = entityFieldValues(for: conflict.target, payload: local)
            report.conflicts[index].remoteEntityValues = entityFieldValues(for: conflict.target, payload: remote)
        }
    }

    private static func entityDetails(
        for target: SyncConflictTarget,
        payload: SyncSnapshot.Payload
    ) -> (title: String, meta: String) {
        let id: UUID
        switch target {
        case .record(let value, _), .category(let value, _), .bank(let value, _),
             .deposit(let value, _), .salary(let value, _), .bonus(let value, _),
             .budget(let value, _):
            id = value
        case .budgetSettings, .payrollSettings:
            id = UUID()
        }

        switch target {
        case .budgetSettings:
            return ("预算设置", "周期、起止日、收入口径")
        case .payrollSettings:
            return ("工资设置", "个税归属月")
        case .record:
            guard let item = payload.records.first(where: { $0.syncID == id }) else {
                return ("", "")
            }
            let type = item.typeRaw == RecordType.income.rawValue ? L10n.Common.income : L10n.Common.expense
            let title = "账单 · \(item.date.formatted(date: .numeric, time: .omitted)) · \(type) \(money(item.amount))"
            let meta = [item.category, item.subCategory, item.remark]
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .joined(separator: " / ")
            return (title, meta)
        case .category:
            guard let item = payload.categories.first(where: { $0.syncID == id }) else {
                return ("", "")
            }
            let parent = item.parentName ?? "顶级分类"
            return ("分类 · \(item.name)", "父分类 \(parent) · 排序 \(item.order)")
        case .bank:
            guard let item = (payload.customBanks ?? []).first(where: { $0.syncID == id }) else {
                return ("", "")
            }
            return ("银行 · \(item.name)", "颜色 \(item.colorHex.isEmpty ? "默认" : item.colorHex) · 排序 \(item.order)")
        case .deposit:
            guard let item = payload.deposits.first(where: { $0.syncID == id }) else {
                return ("", "")
            }
            return ("存款 · \(item.bankName)", "\(money(item.amount)) · 起存 \(item.startDate.formatted(date: .numeric, time: .omitted)) · \(item.years) 年")
        case .salary:
            guard let item = payload.salaries.first(where: { $0.syncID == id }) else {
                return ("", "")
            }
            let net = item.baseSalary + item.overtimePay + item.oneTimeBonus - item.socialInsurance - item.tax
            return ("工资 · \(item.date.formatted(date: .numeric, time: .omitted))", "基本 \(money(item.baseSalary)) · 实发 \(money(net))")
        case .bonus:
            guard let item = payload.bonuses.first(where: { $0.syncID == id }) else {
                return ("", "")
            }
            return ("年终奖 · \(item.date.formatted(date: .numeric, time: .omitted))", "奖金 \(money(item.bonus)) · 个税 \(money(item.tax))")
        case .budget:
            guard let item = payload.budgets.first(where: { $0.syncID == id }) else {
                return ("", "")
            }
            return ("预算 · \(item.name)", "金额 \(money(item.amount))")
        }
    }

    private static func entityFieldValues(
        for target: SyncConflictTarget,
        payload: SyncSnapshot.Payload
    ) -> [String: String] {
        let id: UUID
        switch target {
        case .record(let value, _), .category(let value, _), .bank(let value, _),
             .deposit(let value, _), .salary(let value, _), .bonus(let value, _),
             .budget(let value, _):
            id = value
        case .budgetSettings, .payrollSettings:
            id = UUID()
        }

        switch target {
        case .budgetSettings, .payrollSettings:
            return [:]
        case .record:
            guard let item = payload.records.first(where: { $0.syncID == id }) else { return [:] }
            return [
                "date": isoString(item.date),
                "amount": String(item.amount),
                "typeRaw": item.typeRaw,
                "category": item.category,
                "subCategory": item.subCategory,
                "remark": item.remark,
                "countInBudget": item.countInBudget ? "1" : "0"
            ]
        case .category:
            guard let item = payload.categories.first(where: { $0.syncID == id }) else { return [:] }
            return [
                "name": item.name,
                "parentName": item.parentName ?? "",
                "icon": item.icon,
                "colorHex": item.colorHex,
                "order": String(item.order),
                "isArchived": item.isArchived ? "1" : "0",
                "isSystem": item.isSystem ? "1" : "0"
            ]
        case .bank:
            guard let item = (payload.customBanks ?? []).first(where: { $0.syncID == id }) else { return [:] }
            return ["name": item.name, "icon": item.icon, "colorHex": item.colorHex, "order": String(item.order)]
        case .deposit:
            guard let item = payload.deposits.first(where: { $0.syncID == id }) else { return [:] }
            return [
                "bankName": item.bankName,
                "bankSyncID": item.bankSyncID?.uuidString ?? "",
                "amount": String(item.amount),
                "startDate": isoString(item.startDate),
                "years": String(item.years),
                "rate": String(item.rate),
                "interest": String(item.interest),
                "order": String(item.order)
            ]
        case .salary:
            guard let item = payload.salaries.first(where: { $0.syncID == id }) else { return [:] }
            return [
                "date": isoString(item.date),
                "baseSalary": String(item.baseSalary),
                "overtimePay": String(item.overtimePay),
                "oneTimeBonus": String(item.oneTimeBonus),
                "socialInsurance": String(item.socialInsurance),
                "tax": String(item.tax),
                "taxRate": String(item.taxRate)
            ]
        case .bonus:
            guard let item = payload.bonuses.first(where: { $0.syncID == id }) else { return [:] }
            return ["date": isoString(item.date), "bonus": String(item.bonus), "tax": String(item.tax), "taxRate": String(item.taxRate)]
        case .budget:
            guard let item = payload.budgets.first(where: { $0.syncID == id }) else { return [:] }
            return ["name": item.name, "amount": String(item.amount)]
        }
    }

    private static func isoString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func money(_ value: Double) -> String {
        String(format: "¥%.2f", value)
    }

    private static func annotateConflictPlatforms(
        report: inout SyncMergeReport,
        local: SyncSnapshot.Payload,
        remote: SyncSnapshot.Payload
    ) {
        var localOrigins: [UUID: String] = [:]
        var remoteOrigins: [UUID: String] = [:]

        func add(_ id: UUID?, _ platform: String?, to map: inout [UUID: String]) {
            guard let id, let platform else { return }
            map[id] = platform
        }
        for item in local.records { add(item.syncID, item.originPlatform, to: &localOrigins) }
        for item in local.categories { add(item.syncID, item.originPlatform, to: &localOrigins) }
        for item in local.customBanks ?? [] { add(item.syncID, item.originPlatform, to: &localOrigins) }
        for item in local.deposits { add(item.syncID, item.originPlatform, to: &localOrigins) }
        for item in local.salaries { add(item.syncID, item.originPlatform, to: &localOrigins) }
        for item in local.bonuses { add(item.syncID, item.originPlatform, to: &localOrigins) }
        for item in local.budgets { add(item.syncID, item.originPlatform, to: &localOrigins) }

        for item in remote.records { add(item.syncID, item.originPlatform, to: &remoteOrigins) }
        for item in remote.categories { add(item.syncID, item.originPlatform, to: &remoteOrigins) }
        for item in remote.customBanks ?? [] { add(item.syncID, item.originPlatform, to: &remoteOrigins) }
        for item in remote.deposits { add(item.syncID, item.originPlatform, to: &remoteOrigins) }
        for item in remote.salaries { add(item.syncID, item.originPlatform, to: &remoteOrigins) }
        for item in remote.bonuses { add(item.syncID, item.originPlatform, to: &remoteOrigins) }
        for item in remote.budgets { add(item.syncID, item.originPlatform, to: &remoteOrigins) }

        for index in report.conflicts.indices {
            let id = report.conflicts[index].targetID
            report.conflicts[index].localPlatform = SyncPlatform(rawValue: localOrigins[id] ?? "") ?? report.localPlatform
            report.conflicts[index].remotePlatform = SyncPlatform(rawValue: remoteOrigins[id] ?? "") ?? report.remotePlatform
        }
    }

    private static func applyEntityTombstones(
        _ tombstones: [SyncSnapshot.TombstoneDTO],
        baseTombstones: [UUID: SyncSnapshot.TombstoneDTO],
        context: ModelContext,
        report: inout SyncMergeReport
    ) throws {
        guard !tombstones.isEmpty else { return }
        let groups = Dictionary(grouping: tombstones, by: \.type)

        if let items = groups["bank"] {
            let local = try context.fetch(FetchDescriptor<Bank>())
            let byID = dictionary(local, id: \.syncID)
            for tombstone in items {
                guard let item = byID[tombstone.syncID] else {
                    SyncTombstoneStore.record(type: "bank", syncID: tombstone.syncID, at: tombstone.deletedAt)
                    continue
                }
                if isKeepLocalResolution(tombstone.syncID, remote: tombstone, base: baseTombstones) {
                    continue
                }
                if (item.updatedAt ?? .distantPast) > tombstone.deletedAt {
                    report.conflicts.append(SyncConflict(
                        target: .bank(tombstone.syncID, field: "deleted"),
                        label: "银行删除",
                        field: "删除",
                        local: .text("保留本机修改"),
                        remote: .text("删除")
                    ))
                    continue
                }
                SyncTombstoneStore.record(type: "bank", syncID: tombstone.syncID, at: tombstone.deletedAt)
                context.delete(item)
            }
        }
        if let items = groups["deposit"] {
            let local = try context.fetch(FetchDescriptor<DepositRecord>())
            let byID = dictionary(local, id: \.syncID)
            for tombstone in items {
                guard let item = byID[tombstone.syncID] else {
                    SyncTombstoneStore.record(type: "deposit", syncID: tombstone.syncID, at: tombstone.deletedAt)
                    continue
                }
                if isKeepLocalResolution(tombstone.syncID, remote: tombstone, base: baseTombstones) {
                    continue
                }
                if (item.updatedAt ?? .distantPast) > tombstone.deletedAt {
                    report.conflicts.append(SyncConflict(
                        target: .deposit(tombstone.syncID, field: "deleted"),
                        label: "存款删除",
                        field: "删除",
                        local: .text("保留本机修改"),
                        remote: .text("删除")
                    ))
                    continue
                }
                SyncTombstoneStore.record(type: "deposit", syncID: tombstone.syncID, at: tombstone.deletedAt)
                context.delete(item)
            }
        }
        if let items = groups["salary"] {
            let local = try context.fetch(FetchDescriptor<SalaryRecord>())
            let byID = dictionary(local, id: \.syncID)
            for tombstone in items {
                guard let item = byID[tombstone.syncID] else {
                    SyncTombstoneStore.record(type: "salary", syncID: tombstone.syncID, at: tombstone.deletedAt)
                    continue
                }
                if isKeepLocalResolution(tombstone.syncID, remote: tombstone, base: baseTombstones) {
                    continue
                }
                if (item.updatedAt ?? .distantPast) > tombstone.deletedAt {
                    report.conflicts.append(SyncConflict(
                        target: .salary(tombstone.syncID, field: "deleted"),
                        label: "工资删除",
                        field: "删除",
                        local: .text("保留本机修改"),
                        remote: .text("删除")
                    ))
                    continue
                }
                SyncTombstoneStore.record(type: "salary", syncID: tombstone.syncID, at: tombstone.deletedAt)
                context.delete(item)
            }
        }
        if let items = groups["bonus"] {
            let local = try context.fetch(FetchDescriptor<AnnualBonus>())
            let byID = dictionary(local, id: \.syncID)
            for tombstone in items {
                guard let item = byID[tombstone.syncID] else {
                    SyncTombstoneStore.record(type: "bonus", syncID: tombstone.syncID, at: tombstone.deletedAt)
                    continue
                }
                if isKeepLocalResolution(tombstone.syncID, remote: tombstone, base: baseTombstones) {
                    continue
                }
                if (item.updatedAt ?? .distantPast) > tombstone.deletedAt {
                    report.conflicts.append(SyncConflict(
                        target: .bonus(tombstone.syncID, field: "deleted"),
                        label: "年终奖删除",
                        field: "删除",
                        local: .text("保留本机修改"),
                        remote: .text("删除")
                    ))
                    continue
                }
                SyncTombstoneStore.record(type: "bonus", syncID: tombstone.syncID, at: tombstone.deletedAt)
                context.delete(item)
            }
        }
        if let items = groups["budget"] {
            let local = try context.fetch(FetchDescriptor<BudgetItem>())
            let byID = dictionary(local, id: \.syncID)
            for tombstone in items {
                guard let item = byID[tombstone.syncID] else {
                    SyncTombstoneStore.record(type: "budget", syncID: tombstone.syncID, at: tombstone.deletedAt)
                    continue
                }
                if isKeepLocalResolution(tombstone.syncID, remote: tombstone, base: baseTombstones) {
                    continue
                }
                if (item.updatedAt ?? .distantPast) > tombstone.deletedAt {
                    report.conflicts.append(SyncConflict(
                        target: .budget(tombstone.syncID, field: "deleted"),
                        label: "预算删除",
                        field: "删除",
                        local: .text("保留本机修改"),
                        remote: .text("删除")
                    ))
                    continue
                }
                SyncTombstoneStore.record(type: "budget", syncID: tombstone.syncID, at: tombstone.deletedAt)
                context.delete(item)
            }
        }
        if let items = groups["category"] {
            let local = try context.fetch(FetchDescriptor<CategoryItem>())
            let byID = dictionary(local, id: \.syncID)
            for tombstone in items {
                guard let item = byID[tombstone.syncID] else {
                    SyncTombstoneStore.record(type: "category", syncID: tombstone.syncID, at: tombstone.deletedAt)
                    continue
                }
                if isKeepLocalResolution(tombstone.syncID, remote: tombstone, base: baseTombstones) {
                    continue
                }
                if (item.updatedAt ?? .distantPast) > tombstone.deletedAt {
                    report.conflicts.append(SyncConflict(
                        target: .category(tombstone.syncID, field: "deleted"),
                        label: "分类删除",
                        field: "删除",
                        local: .text("保留本机修改"),
                        remote: .text("删除")
                    ))
                    continue
                }
                SyncTombstoneStore.record(type: "category", syncID: tombstone.syncID, at: tombstone.deletedAt)
                context.delete(item)
            }
        }
    }

    private static func applyCategoryRenames(
        _ renames: [(old: String, new: String, parent: String?)],
        context: ModelContext
    ) throws {
        guard !renames.isEmpty else { return }
        let records = try context.fetch(FetchDescriptor<RecordItem>())
        let categories = try context.fetch(FetchDescriptor<CategoryItem>())
        let budgets = try context.fetch(FetchDescriptor<BudgetItem>())

        for rename in renames where rename.old != rename.new {
            if let parent = rename.parent {
                for record in records where record.category == parent && record.subCategory == rename.old {
                    record.subCategory = rename.new
                    record.updatedAt = .now
                }
            } else {
                for record in records where record.category == rename.old {
                    record.category = rename.new
                    record.updatedAt = .now
                }
                for category in categories where category.parentName == rename.old {
                    category.parentName = rename.new
                    category.updatedAt = .now
                }
                for budget in budgets where budget.name == rename.old {
                    budget.name = rename.new
                    budget.updatedAt = .now
                }
            }
        }
    }

    private static func mergeBanks(
        remote: SyncSnapshot.Payload,
        base: SyncSnapshot.Payload?,
        context: ModelContext,
        localTombstones: [UUID: SyncSnapshot.TombstoneDTO],
        report: inout SyncMergeReport
    ) throws {
        let local = try context.fetch(FetchDescriptor<Bank>())
        let localByID = dictionary(local, id: \.syncID)
        let baseByID = dictionary(base?.customBanks ?? [], id: \.syncID)
        for item in remote.customBanks ?? [] {
            guard item.deletedAt == nil, let id = item.syncID else { continue }
            let remoteName = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if remoteName.isEmpty, localByID[id] == nil { continue }
            if let tombstone = localTombstones[id] {
                if tombstone.deletedAt >= (item.updatedAt ?? .distantPast) { continue }
                SyncTombstoneStore.remove(type: "bank", syncID: id)
            }
            let label = "银行 \(localByID[id]?.name ?? remoteName)"
            if let local = localByID[id] {
                let name = remoteName.isEmpty
                    ? local.name
                    : merge(local.name, item.name, baseByID[id]?.name, target: .bank(id, field: "name"), label: label, field: "名称", value: { .text($0) }, report: &report)
                let merged = SyncSnapshot.BankDTO(
                    syncID: id,
                    updatedAt: maxDate(local.updatedAt, item.updatedAt),
                    deletedAt: nil,
                    originPlatform: local.originPlatform ?? item.originPlatform,
                    name: name,
                    icon: merge(local.icon, item.icon, baseByID[id]?.icon, target: .bank(id, field: "icon"), label: label, field: "图标", value: { .text($0) }, report: &report),
                    colorHex: merge(local.colorHex, item.colorHex, baseByID[id]?.colorHex, target: .bank(id, field: "colorHex"), label: label, field: "颜色", value: { .text($0) }, report: &report),
                    order: merge(local.order, item.order, baseByID[id]?.order, target: .bank(id, field: "order"), label: label, field: "排序", value: { .integer($0) }, report: &report, blank: { $0 == 0 })
                )
                if bankDiffers(local, from: merged) {
                    local.name = merged.name
                    local.icon = merged.icon
                    local.colorHex = merged.colorHex
                    local.order = merged.order
                    local.updatedAt = merged.updatedAt
                    local.originPlatform = local.originPlatform ?? merged.originPlatform
                } else {
                    local.updatedAt = merged.updatedAt
                    local.originPlatform = local.originPlatform ?? merged.originPlatform
                }
            } else {
                context.insert(Bank(
                    name: item.name,
                    icon: item.icon,
                    colorHex: item.colorHex,
                    order: item.order,
                    isSystem: false,
                    syncID: id,
                    updatedAt: item.updatedAt ?? .now,
                    originPlatform: item.originPlatform ?? SyncPlatform.ios.rawValue
                ))
                report.insertedBanks += 1
            }
        }
    }

    private static func mergeDeposits(
        remote: SyncSnapshot.Payload,
        base: SyncSnapshot.Payload?,
        context: ModelContext,
        localTombstones: [UUID: SyncSnapshot.TombstoneDTO],
        report: inout SyncMergeReport
    ) throws {
        let local = try context.fetch(FetchDescriptor<DepositRecord>())
        let localByID = dictionary(local, id: \.syncID)
        let baseByID = dictionary(base?.deposits ?? [], id: \.syncID)
        for item in remote.deposits {
            guard item.deletedAt == nil, let id = item.syncID else { continue }
            if let tombstone = localTombstones[id] {
                if tombstone.deletedAt >= (item.updatedAt ?? .distantPast) { continue }
                SyncTombstoneStore.remove(type: "deposit", syncID: id)
            }
            let label = "存款 \(localByID[id]?.bankName ?? item.bankName)"
            if let local = localByID[id] {
                let remoteBankName = item.bankName.trimmingCharacters(in: .whitespacesAndNewlines)
                let bankName: String
                if remoteBankName.isEmpty {
                    bankName = local.bankName
                } else {
                    bankName = merge(local.bankName, item.bankName, baseByID[id]?.bankName, target: .deposit(id, field: "bankName"), label: label, field: "银行", value: { .text($0) }, report: &report)
                }
                let bankSyncID = mergeBankSyncID(
                    local.bankSyncID,
                    item.bankSyncID,
                    baseByID[id]?.bankSyncID,
                    target: .deposit(id, field: "bankSyncID"),
                    label: label,
                    report: &report
                )
                let mergedAmount: Double = merge(local.amount, item.amount, baseByID[id]?.amount, target: .deposit(id, field: "amount"), label: label, field: "本金", value: { .number($0) }, report: &report)
                let mergedStartDate = merge(local.startDate, item.startDate, baseByID[id]?.startDate, target: .deposit(id, field: "startDate"), label: label, field: "起存日", value: { .date($0) }, report: &report)
                let mergedYears = merge(local.years, item.years, baseByID[id]?.years, target: .deposit(id, field: "years"), label: label, field: "存期", value: { .number($0) }, report: &report, blank: { $0 == 0 })
                let mergedRate = merge(local.rate, item.rate, baseByID[id]?.rate, target: .deposit(id, field: "rate"), label: label, field: "利率", value: { .number($0) }, report: &report, blank: { $0 == 0 })
                let mergedInterest = merge(local.interest, item.interest, baseByID[id]?.interest, target: .deposit(id, field: "interest"), label: label, field: "利息", value: { .number($0) }, report: &report)
                let mergedOrder = merge(local.order, item.order, baseByID[id]?.order, target: .deposit(id, field: "order"), label: label, field: "排序", value: { .integer($0) }, report: &report, blank: { $0 == 0 })
                let merged = SyncSnapshot.DepositDTO(
                    syncID: id,
                    bankSyncID: bankSyncID,
                    updatedAt: maxDate(local.updatedAt, item.updatedAt),
                    deletedAt: nil,
                    originPlatform: local.originPlatform ?? item.originPlatform,
                    bankName: bankName,
                    amount: mergedAmount,
                    startDate: mergedStartDate,
                    years: mergedYears,
                    rate: mergedRate,
                    interest: mergedInterest,
                    order: mergedOrder
                )
                if depositDiffers(local, from: merged) {
                    local.bankName = merged.bankName
                    local.bankSyncID = merged.bankSyncID
                    local.amount = merged.amount
                    local.startDate = merged.startDate
                    local.years = merged.years
                    local.rate = merged.rate
                    local.interest = merged.interest
                    local.order = merged.order
                    local.updatedAt = merged.updatedAt
                    local.originPlatform = local.originPlatform ?? merged.originPlatform
                } else {
                    local.updatedAt = merged.updatedAt
                    local.originPlatform = local.originPlatform ?? merged.originPlatform
                }
            } else {
                context.insert(DepositRecord(
                    bankName: item.bankName,
                    bankSyncID: item.bankSyncID,
                    amount: item.amount,
                    startDate: item.startDate,
                    years: item.years,
                    rate: item.rate,
                    interest: item.interest,
                    order: item.order,
                    syncID: id,
                    updatedAt: item.updatedAt ?? .now,
                    originPlatform: item.originPlatform ?? SyncPlatform.ios.rawValue
                ))
                report.insertedDeposits += 1
            }
        }
    }

    private static func mergePayroll(
        remote: SyncSnapshot.Payload,
        base: SyncSnapshot.Payload?,
        context: ModelContext,
        localTombstones: [UUID: SyncSnapshot.TombstoneDTO],
        report: inout SyncMergeReport
    ) throws {
        let localSalaries = try context.fetch(FetchDescriptor<SalaryRecord>())
        let localSalariesByID = dictionary(localSalaries, id: \.syncID)
        let baseSalariesByID = dictionary(base?.salaries ?? [], id: \.syncID)
        for item in remote.salaries {
            guard item.deletedAt == nil, let id = item.syncID else { continue }
            if let tombstone = localTombstones[id] {
                if tombstone.deletedAt >= (item.updatedAt ?? .distantPast) { continue }
                SyncTombstoneStore.remove(type: "salary", syncID: id)
            }
            let label = "工资 \(item.date.formatted(date: .numeric, time: .omitted))"
            if let local = localSalariesByID[id] {
                let taxManual = mergeTaxManual(local.taxManual, item.taxManual, baseSalariesByID[id]?.taxManual)
                let merged = SyncSnapshot.SalaryDTO(
                    syncID: id,
                    updatedAt: maxDate(local.updatedAt, item.updatedAt),
                    deletedAt: nil,
                    originPlatform: local.originPlatform ?? item.originPlatform,
                    date: merge(local.date, item.date, baseSalariesByID[id]?.date, target: .salary(id, field: "date"), label: label, field: "日期", value: { .date($0) }, report: &report),
                    baseSalary: merge(local.baseSalary, item.baseSalary, baseSalariesByID[id]?.baseSalary, target: .salary(id, field: "baseSalary"), label: label, field: "基本工资", value: { .number($0) }, report: &report),
                    overtimePay: merge(local.overtimePay, item.overtimePay, baseSalariesByID[id]?.overtimePay, target: .salary(id, field: "overtimePay"), label: label, field: "加班费", value: { .number($0) }, report: &report),
                    oneTimeBonus: merge(local.oneTimeBonus, item.oneTimeBonus, baseSalariesByID[id]?.oneTimeBonus, target: .salary(id, field: "oneTimeBonus"), label: label, field: "一次性奖金", value: { .number($0) }, report: &report),
                    socialInsurance: merge(local.socialInsurance, item.socialInsurance, baseSalariesByID[id]?.socialInsurance, target: .salary(id, field: "socialInsurance"), label: label, field: "五险一金", value: { .number($0) }, report: &report),
                    tax: merge(local.tax, item.tax, baseSalariesByID[id]?.tax, target: .salary(id, field: "tax"), label: label, field: "个税", value: { .number($0) }, report: &report),
                    taxRate: merge(local.taxRate, item.taxRate, baseSalariesByID[id]?.taxRate, target: .salary(id, field: "taxRate"), label: label, field: "税率", value: { .number($0) }, report: &report, blank: { $0 == 0 }),
                    taxManual: taxManual
                )
                if salaryDiffers(local, from: merged) {
                    local.date = merged.date
                    local.baseSalary = merged.baseSalary
                    local.overtimePay = merged.overtimePay
                    local.oneTimeBonus = merged.oneTimeBonus
                    local.socialInsurance = merged.socialInsurance
                    local.tax = merged.tax
                    local.taxRate = merged.taxRate
                    local.taxManual = merged.taxManual ?? taxManual
                    local.updatedAt = merged.updatedAt
                    local.originPlatform = local.originPlatform ?? merged.originPlatform
                } else {
                    local.updatedAt = merged.updatedAt
                    local.originPlatform = local.originPlatform ?? merged.originPlatform
                }
            } else {
                context.insert(SalaryRecord(
                    date: item.date,
                    baseSalary: item.baseSalary,
                    overtimePay: item.overtimePay,
                    oneTimeBonus: item.oneTimeBonus,
                    socialInsurance: item.socialInsurance,
                    tax: item.tax,
                    taxRate: item.taxRate,
                    taxManual: item.taxManual ?? false,
                    syncID: id,
                    updatedAt: item.updatedAt ?? .now,
                    originPlatform: item.originPlatform ?? SyncPlatform.ios.rawValue
                ))
                report.insertedPayroll += 1
            }
        }

        let localBonuses = try context.fetch(FetchDescriptor<AnnualBonus>())
        let localBonusesByID = dictionary(localBonuses, id: \.syncID)
        let baseBonusesByID = dictionary(base?.bonuses ?? [], id: \.syncID)
        for item in remote.bonuses {
            guard item.deletedAt == nil, let id = item.syncID else { continue }
            if let tombstone = localTombstones[id] {
                if tombstone.deletedAt >= (item.updatedAt ?? .distantPast) { continue }
                SyncTombstoneStore.remove(type: "bonus", syncID: id)
            }
            let label = "年终奖 \(item.date.formatted(date: .numeric, time: .omitted))"
            if let local = localBonusesByID[id] {
                let merged = SyncSnapshot.BonusDTO(
                    syncID: id,
                    updatedAt: maxDate(local.updatedAt, item.updatedAt),
                    deletedAt: nil,
                    originPlatform: local.originPlatform ?? item.originPlatform,
                    date: merge(local.date, item.date, baseBonusesByID[id]?.date, target: .bonus(id, field: "date"), label: label, field: "日期", value: { .date($0) }, report: &report),
                    bonus: merge(local.bonus, item.bonus, baseBonusesByID[id]?.bonus, target: .bonus(id, field: "bonus"), label: label, field: "奖金", value: { .number($0) }, report: &report),
                    tax: merge(local.tax, item.tax, baseBonusesByID[id]?.tax, target: .bonus(id, field: "tax"), label: label, field: "个税", value: { .number($0) }, report: &report),
                    taxRate: merge(local.taxRate, item.taxRate, baseBonusesByID[id]?.taxRate, target: .bonus(id, field: "taxRate"), label: label, field: "税率", value: { .number($0) }, report: &report, blank: { $0 == 0 })
                )
                if bonusDiffers(local, from: merged) {
                    local.date = merged.date
                    local.bonus = merged.bonus
                    local.tax = merged.tax
                    local.taxRate = merged.taxRate
                    local.updatedAt = merged.updatedAt
                    local.originPlatform = local.originPlatform ?? merged.originPlatform
                } else {
                    local.updatedAt = merged.updatedAt
                    local.originPlatform = local.originPlatform ?? merged.originPlatform
                }
            } else {
                context.insert(AnnualBonus(
                    date: item.date,
                    bonus: item.bonus,
                    tax: item.tax,
                    taxRate: item.taxRate,
                    syncID: id,
                    updatedAt: item.updatedAt ?? .now,
                    originPlatform: item.originPlatform ?? SyncPlatform.ios.rawValue
                ))
                report.insertedPayroll += 1
            }
        }
    }

    private static func mergeBudgets(
        remote: SyncSnapshot.Payload,
        base: SyncSnapshot.Payload?,
        context: ModelContext,
        localTombstones: [UUID: SyncSnapshot.TombstoneDTO],
        report: inout SyncMergeReport
    ) throws {
        let local = try context.fetch(FetchDescriptor<BudgetItem>())
        let localByID = dictionary(local, id: \.syncID)
        let baseByID = dictionary(base?.budgets ?? [], id: \.syncID)
        for item in remote.budgets {
            guard item.deletedAt == nil, let id = item.syncID else { continue }
            if let tombstone = localTombstones[id] {
                if tombstone.deletedAt >= (item.updatedAt ?? .distantPast) { continue }
                SyncTombstoneStore.remove(type: "budget", syncID: id)
            }
            let label = "预算 \(localByID[id]?.name ?? item.name)"
            if let local = localByID[id] {
                let merged = SyncSnapshot.BudgetDTO(
                    syncID: id,
                    updatedAt: maxDate(local.updatedAt, item.updatedAt),
                    deletedAt: nil,
                    originPlatform: local.originPlatform ?? item.originPlatform,
                    name: merge(local.name, item.name, baseByID[id]?.name, target: .budget(id, field: "name"), label: label, field: "名称", value: { .text($0) }, report: &report),
                    amount: merge(local.amount, item.amount, baseByID[id]?.amount, target: .budget(id, field: "amount"), label: label, field: "金额", value: { .number($0) }, report: &report)
                )
                if budgetDiffers(local, from: merged) {
                    local.name = merged.name
                    local.amount = merged.amount
                    local.updatedAt = merged.updatedAt
                    local.originPlatform = local.originPlatform ?? merged.originPlatform
                } else {
                    local.updatedAt = merged.updatedAt
                    local.originPlatform = local.originPlatform ?? merged.originPlatform
                }
            } else {
                context.insert(BudgetItem(
                    name: item.name,
                    amount: item.amount,
                    syncID: id,
                    updatedAt: item.updatedAt ?? .now,
                    originPlatform: item.originPlatform ?? SyncPlatform.ios.rawValue
                ))
                report.insertedBudgets += 1
            }
        }
    }

    private static func mergeSettings(
        local: SyncSnapshot.Payload,
        remote: SyncSnapshot.Payload,
        base: SyncSnapshot.Payload?,
        report: inout SyncMergeReport
    ) {
        if let remoteBudget = remote.budgetSettings {
            let localPayload = local.budgetSettings
            let localBudget = BudgetPreferences(
                cycleEnabled: localPayload?.cycleEnabled ?? false,
                startDay: localPayload?.startDay ?? 26,
                endDay: localPayload?.endDay ?? 25,
                incomeMode: localPayload?.incomeMode.flatMap { BudgetPreferences.IncomeMode(rawValue: $0) } ?? .current
            )
            let baseBudget = base?.budgetSettings
            let cycleEnabled = remoteBudget.cycleEnabled.map {
                merge(
                    localBudget.cycleEnabled,
                    $0,
                    baseBudget?.cycleEnabled,
                    target: .budgetSettings(field: "cycleEnabled"),
                    label: "预算设置",
                    field: "启用周期",
                    value: { .flag($0) },
                    report: &report
                )
            } ?? localBudget.cycleEnabled
            let startDay = remoteBudget.startDay.map {
                merge(
                    localBudget.startDay,
                    $0,
                    baseBudget?.startDay,
                    target: .budgetSettings(field: "startDay"),
                    label: "预算设置",
                    field: "开始日",
                    value: { .integer($0) },
                    report: &report,
                    blank: { $0 == 0 }
                )
            } ?? localBudget.startDay
            let endDay = remoteBudget.endDay.map {
                merge(
                    localBudget.endDay,
                    $0,
                    baseBudget?.endDay,
                    target: .budgetSettings(field: "endDay"),
                    label: "预算设置",
                    field: "结束日",
                    value: { .integer($0) },
                    report: &report,
                    blank: { $0 == 0 }
                )
            } ?? localBudget.endDay
            let incomeModeRaw = remoteBudget.incomeMode.map {
                merge(
                    localBudget.incomeMode.rawValue,
                    $0,
                    baseBudget?.incomeMode,
                    target: .budgetSettings(field: "incomeMode"),
                    label: "预算设置",
                    field: "收入口径",
                    value: { .text($0) },
                    report: &report
                )
            } ?? localBudget.incomeMode.rawValue
            report.mergedBudgetSettings = BudgetPreferences(
                cycleEnabled: cycleEnabled,
                startDay: startDay,
                endDay: endDay,
                incomeMode: BudgetPreferences.IncomeMode(rawValue: incomeModeRaw) ?? .current
            )
        }

        if let remotePayroll = remote.payrollSettings {
            let localMode = local.payrollSettings?.salaryTaxMonthMode ?? SalaryTaxMonthMode.current.rawValue
            let mode: String
            if let remoteMode = remotePayroll.salaryTaxMonthMode {
                mode = merge(
                    localMode,
                    remoteMode,
                    base?.payrollSettings?.salaryTaxMonthMode,
                    target: .payrollSettings(field: "salaryTaxMonthMode"),
                    label: "工资设置",
                    field: "归属月",
                    value: { .text($0) },
                    report: &report
                )
            } else {
                mode = localMode
            }
            let localIncludeValue = local.payrollSettings?.includePayroll
            let localInclude = localIncludeValue ?? true
            let remoteInclude = remotePayroll.includePayroll
            let baseInclude = base?.payrollSettings?.includePayroll
            var includePayroll = localIncludeValue
            if let remoteInclude {
                if baseInclude == nil || baseInclude == localInclude {
                    includePayroll = remoteInclude
                } else if baseInclude == remoteInclude {
                    includePayroll = localInclude
                }
            }
            report.mergedPayrollSettings = PayrollPreferences(
                salaryTaxMonthMode: SalaryTaxMonthMode(rawValue: mode) ?? .current,
                includePayroll: includePayroll
            )
        }
    }

    @discardableResult
    static func applyResolutions(
        _ choices: [UUID: Bool],
        conflicts: [SyncConflict],
        context: ModelContext,
        remotePayload: SyncSnapshot.Payload? = nil,
        autosaveWasEnabled: Bool = true,
        mergedBudgetSettings: BudgetPreferences? = nil,
        mergedPayrollSettings: PayrollPreferences? = nil
    ) throws -> Int {
        defer { context.autosaveEnabled = autosaveWasEnabled }
        var budgetSettings = mergedBudgetSettings
        var payrollSettings = mergedPayrollSettings
        let records = try context.fetch(FetchDescriptor<RecordItem>())
        let categories = try context.fetch(FetchDescriptor<CategoryItem>())
        let banks = try context.fetch(FetchDescriptor<Bank>())
        let deposits = try context.fetch(FetchDescriptor<DepositRecord>())
        let salaries = try context.fetch(FetchDescriptor<SalaryRecord>())
        let bonuses = try context.fetch(FetchDescriptor<AnnualBonus>())
        let budgets = try context.fetch(FetchDescriptor<BudgetItem>())
        let recordsByID = dictionary(records, id: \.syncID)
        let categoriesByID = dictionary(categories, id: \.syncID)
        let banksByID = dictionary(banks, id: \.syncID)
        let depositsByID = dictionary(deposits, id: \.syncID)
        let salariesByID = dictionary(salaries, id: \.syncID)
        let bonusesByID = dictionary(bonuses, id: \.syncID)
        let budgetsByID = dictionary(budgets, id: \.syncID)
        var applied = 0

        for conflict in conflicts where choices[conflict.id] == true {
            switch conflict.target {
            case .record(let id, let field):
                guard let record = recordsByID[id] else { continue }
                if field == "deleted" {
                    if let syncID = record.syncID {
                        SyncTombstoneStore.record(type: "record", syncID: syncID)
                    }
                    context.delete(record)
                    applied += 1
                    continue
                }
                switch (field, conflict.remote) {
                case ("date", .date(let value)): record.date = value
                case ("amount", .number(let value)): record.amount = value
                case ("typeRaw", .text(let value)): record.typeRaw = value
                case ("category", .text(let value)): record.category = value
                case ("subCategory", .text(let value)): record.subCategory = value
                case ("remark", .text(let value)): record.remark = value
                case ("countInBudget", .flag(let value)): record.countInBudget = value
                default: continue
                }
                record.updatedAt = .now
                applied += 1

            case .category(let id, let field):
                guard let category = categoriesByID[id] else { continue }
                if field == "deleted" {
                    if let syncID = category.syncID {
                        SyncTombstoneStore.record(type: "category", syncID: syncID)
                    }
                    context.delete(category)
                    applied += 1
                    continue
                }
                switch (field, conflict.remote) {
                case ("name", .text(let value)):
                    let oldName = category.name
                    category.name = value
                    if oldName != value, let parent = category.parentName {
                        for record in records where record.category == parent && record.subCategory == oldName {
                            record.subCategory = value
                            record.updatedAt = .now
                        }
                    } else if oldName != value {
                        for record in records where record.category == oldName {
                            record.category = value
                            record.updatedAt = .now
                        }
                        for child in categories where child.parentName == oldName {
                            child.parentName = value
                            child.updatedAt = .now
                        }
                        for budget in budgets where budget.name == oldName {
                            budget.name = value
                            budget.updatedAt = .now
                        }
                    }
                case ("icon", .text(let value)): category.icon = value
                case ("colorHex", .text(let value)): category.colorHex = value
                case ("order", .integer(let value)): category.order = value
                case ("parentName", .text(let value)): category.parentName = value
                case ("isArchived", .flag(let value)): category.isArchived = value
                default: continue
                }
                category.updatedAt = .now
                applied += 1

            case .bank(let id, let field):
                guard let bank = banksByID[id] else { continue }
                if field == "deleted" {
                    if let syncID = bank.syncID {
                        SyncTombstoneStore.record(type: "bank", syncID: syncID)
                    }
                    context.delete(bank)
                    applied += 1
                    continue
                }
                switch (field, conflict.remote) {
                case ("name", .text(let value)):
                    let oldName = bank.name
                    bank.name = value
                    if oldName != value, let bankID = bank.syncID {
                        updateDepositBankReferences(
                            bankID: bankID,
                            oldName: oldName,
                            newName: value,
                            context: context
                        )
                    }
                case ("icon", .text(let value)): bank.icon = value
                case ("colorHex", .text(let value)): bank.colorHex = value
                case ("order", .integer(let value)): bank.order = value
                default: continue
                }
                bank.updatedAt = .now
                applied += 1

            case .deposit(let id, let field):
                guard let deposit = depositsByID[id] else { continue }
                if field == "deleted" {
                    if let syncID = deposit.syncID {
                        SyncTombstoneStore.record(type: "deposit", syncID: syncID)
                    }
                    context.delete(deposit)
                    applied += 1
                    continue
                }
                switch (field, conflict.remote) {
                case ("bankName", .text(let value)): deposit.bankName = value
                case ("bankSyncID", .text(let value)):
                    if let bankID = UUID(uuidString: value) {
                        deposit.bankSyncID = bankID
                        if let bank = banksByID[bankID] {
                            deposit.bankName = bank.name
                        }
                    }
                case ("amount", .number(let value)): deposit.amount = value
                case ("startDate", .date(let value)): deposit.startDate = value
                case ("years", .number(let value)): deposit.years = value
                case ("rate", .number(let value)): deposit.rate = value
                case ("interest", .number(let value)): deposit.interest = value
                case ("order", .integer(let value)): deposit.order = value
                default: continue
                }
                deposit.updatedAt = .now
                applied += 1

            case .salary(let id, let field):
                guard let salary = salariesByID[id] else { continue }
                if field == "deleted" {
                    if let syncID = salary.syncID {
                        SyncTombstoneStore.record(type: "salary", syncID: syncID)
                    }
                    context.delete(salary)
                    applied += 1
                    continue
                }
                switch (field, conflict.remote) {
                case ("date", .date(let value)): salary.date = value
                case ("baseSalary", .number(let value)): salary.baseSalary = value
                case ("overtimePay", .number(let value)): salary.overtimePay = value
                case ("oneTimeBonus", .number(let value)): salary.oneTimeBonus = value
                case ("socialInsurance", .number(let value)): salary.socialInsurance = value
                case ("tax", .number(let value)): salary.tax = value
                case ("taxRate", .number(let value)): salary.taxRate = value
                default: continue
                }
                salary.updatedAt = .now
                applied += 1

            case .bonus(let id, let field):
                guard let bonus = bonusesByID[id] else { continue }
                if field == "deleted" {
                    if let syncID = bonus.syncID {
                        SyncTombstoneStore.record(type: "bonus", syncID: syncID)
                    }
                    context.delete(bonus)
                    applied += 1
                    continue
                }
                switch (field, conflict.remote) {
                case ("date", .date(let value)): bonus.date = value
                case ("bonus", .number(let value)): bonus.bonus = value
                case ("tax", .number(let value)): bonus.tax = value
                case ("taxRate", .number(let value)): bonus.taxRate = value
                default: continue
                }
                bonus.updatedAt = .now
                applied += 1

            case .budget(let id, let field):
                guard let budget = budgetsByID[id] else { continue }
                if field == "deleted" {
                    if let syncID = budget.syncID {
                        SyncTombstoneStore.record(type: "budget", syncID: syncID)
                    }
                    context.delete(budget)
                    applied += 1
                    continue
                }
                switch (field, conflict.remote) {
                case ("name", .text(let value)): budget.name = value
                case ("amount", .number(let value)): budget.amount = value
                default: continue
                }
                budget.updatedAt = .now
                applied += 1

            case .budgetSettings(let field):
                switch (field, conflict.remote) {
                case ("cycleEnabled", .flag(let value)): budgetSettings?.cycleEnabled = value
                case ("startDay", .integer(let value)): budgetSettings?.startDay = value
                case ("endDay", .integer(let value)): budgetSettings?.endDay = value
                case ("incomeMode", .text(let value)):
                    budgetSettings?.incomeMode = BudgetPreferences.IncomeMode(rawValue: value) ?? .current
                default: continue
                }
                applied += 1

            case .payrollSettings(let field):
                guard field == "salaryTaxMonthMode", case .text(let value) = conflict.remote else { continue }
                payrollSettings?.salaryTaxMonthMode = SalaryTaxMonthMode(rawValue: value) ?? .current
                applied += 1
            }
        }

        if context.hasChanges {
            try context.save()
        }
        SyncTombstoneStore.commitStaging()
        budgetSettings?.save()
        payrollSettings?.save()
        if let remotePayload {
            try writeBase(remotePayload)
        }
        hasStagedMerge = false
        return applied
    }

    private static func isKeepLocalResolution(
        _ id: UUID,
        remote: SyncSnapshot.TombstoneDTO,
        base: [UUID: SyncSnapshot.TombstoneDTO]
    ) -> Bool {
        _ = remote
        return base[id] != nil
    }

    private static func isTombstoned(
        _ id: UUID,
        remoteUpdatedAt: Date?,
        tombstones: [UUID: SyncSnapshot.TombstoneDTO]
    ) -> Bool {
        guard let tombstone = tombstones[id] else { return false }
        return tombstone.deletedAt >= (remoteUpdatedAt ?? .distantPast)
    }

    private static func bankDiffers(_ local: Bank, from remote: SyncSnapshot.BankDTO) -> Bool {
        local.name != remote.name ||
            local.icon != remote.icon ||
            local.colorHex != remote.colorHex ||
            local.order != remote.order
    }

    private static func depositDiffers(_ local: DepositRecord, from remote: SyncSnapshot.DepositDTO) -> Bool {
        local.bankName != remote.bankName ||
            local.bankSyncID != remote.bankSyncID ||
            local.amount != remote.amount ||
            local.startDate != remote.startDate ||
            local.years != remote.years ||
            local.rate != remote.rate ||
            local.interest != remote.interest ||
            local.order != remote.order
    }

    private static func salaryDiffers(_ local: SalaryRecord, from remote: SyncSnapshot.SalaryDTO) -> Bool {
        local.date != remote.date ||
            local.baseSalary != remote.baseSalary ||
            local.overtimePay != remote.overtimePay ||
            local.oneTimeBonus != remote.oneTimeBonus ||
            local.socialInsurance != remote.socialInsurance ||
            local.tax != remote.tax ||
            local.taxRate != remote.taxRate ||
            local.taxManual != (remote.taxManual ?? local.taxManual)
    }

    private static func bonusDiffers(_ local: AnnualBonus, from remote: SyncSnapshot.BonusDTO) -> Bool {
        local.date != remote.date ||
            local.bonus != remote.bonus ||
            local.tax != remote.tax ||
            local.taxRate != remote.taxRate
    }

    private static func budgetDiffers(_ local: BudgetItem, from remote: SyncSnapshot.BudgetDTO) -> Bool {
        local.name != remote.name || local.amount != remote.amount
    }

    private static func mergeBankSyncID(
        _ local: UUID?,
        _ remote: UUID?,
        _ base: UUID?,
        target: SyncConflictTarget,
        label: String,
        report: inout SyncMergeReport
    ) -> UUID? {
        if local == remote { return local }
        guard let remote else { return local }
        guard let local else { return remote }
        if let base {
            if local == base { return remote }
            if remote == base { return local }
        }
        report.conflicts.append(SyncConflict(
            target: target,
            label: label,
            field: "银行ID",
            local: .text(local.uuidString),
            remote: .text(remote.uuidString)
        ))
        return local
    }

    private static func refreshDepositBankNames(context: ModelContext) {
        let banks = (try? context.fetch(FetchDescriptor<Bank>())) ?? []
        let namesByID = Dictionary(
            banks.compactMap { bank in bank.syncID.map { ($0, bank.name) } },
            uniquingKeysWith: { first, _ in first }
        )
        let idsByName = Dictionary(
            banks.compactMap { bank in bank.syncID.map { (bank.name, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        let deposits = (try? context.fetch(FetchDescriptor<DepositRecord>())) ?? []
        for deposit in deposits where deposit.deletedAt == nil {
            if let id = deposit.bankSyncID, let name = namesByID[id] {
                if deposit.bankName != name {
                    deposit.bankName = name
                    deposit.updatedAt = .now
                }
            } else if deposit.bankSyncID == nil, let id = idsByName[deposit.bankName] {
                deposit.bankSyncID = id
                deposit.updatedAt = .now
            }
        }
    }

    private static func updateDepositBankReferences(
        bankID: UUID,
        oldName: String,
        newName: String,
        context: ModelContext
    ) {
        guard oldName != newName else { return }
        let deposits = (try? context.fetch(FetchDescriptor<DepositRecord>())) ?? []
        for deposit in deposits where deposit.deletedAt == nil &&
            (deposit.bankSyncID == bankID || (deposit.bankSyncID == nil && deposit.bankName == oldName)) {
            deposit.bankName = newName
            deposit.bankSyncID = bankID
            deposit.updatedAt = .now
        }
    }

    private static func merge<T: Equatable>(
        _ local: T,
        _ remote: T,
        _ base: T?,
        target: SyncConflictTarget?,
        label: String,
        field: String,
        value: (T) -> SyncConflictValue,
        report: inout SyncMergeReport,
        blank: (T) -> Bool = { _ in false }
    ) -> T {
        if local == remote { return local }
        func appendConflict() {
            guard let target else { return }
            report.conflicts.append(SyncConflict(
                target: target,
                label: label,
                field: field,
                local: value(local),
                remote: value(remote)
            ))
        }
        guard let base else {
            if blank(local) && !blank(remote) { return remote }
            if blank(remote) && !blank(local) { return local }
            appendConflict()
            return local
        }
        if local == base { return remote }
        if remote == base { return local }
        appendConflict()
        return local
    }

    private static func mergeTaxManual(_ local: Bool, _ remote: Bool?, _ base: Bool?) -> Bool {
        guard let remote else { return local }
        if remote == local { return local }
        guard let base else { return local || remote }
        if local == base { return remote }
        if remote == base { return local }
        return local
    }

    private static func mergeCategoryMeta<T: Equatable>(
        _ local: T,
        _ remote: T,
        _ base: T?,
        isBlank: (T) -> Bool
    ) -> T {
        if local == remote { return local }
        if let base {
            if local == base { return remote }
            if remote == base { return local }
            return local
        }
        if isBlank(local) && !isBlank(remote) { return remote }
        return local
    }

    private static func maxDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case let (lhs?, rhs?): return max(lhs, rhs)
        case let (lhs?, nil): return lhs
        case let (nil, rhs?): return rhs
        case (nil, nil): return nil
        }
    }

    private static func dictionary<T, K: Hashable>(_ values: [T], id: (T) -> K?) -> [K: T] {
        var result: [K: T] = [:]
        for value in values {
            if let key = id(value) {
                result[key] = value
            }
        }
        return result
    }

    private static func tombstoneMap(_ values: [SyncSnapshot.TombstoneDTO]) -> [UUID: SyncSnapshot.TombstoneDTO] {
        var result: [UUID: SyncSnapshot.TombstoneDTO] = [:]
        for value in values {
            if let old = result[value.syncID], old.deletedAt >= value.deletedAt {
                continue
            }
            result[value.syncID] = value
        }
        return result
    }
}
