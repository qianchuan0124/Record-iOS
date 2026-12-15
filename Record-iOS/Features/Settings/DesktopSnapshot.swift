import Foundation
import SwiftData
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

@MainActor
enum DesktopSnapshot {
    private static let presetBanks: [String: String] = {
        guard let url = Bundle.main.url(forResource: "bank-presets", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let names = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return names
    }()

    private struct CategoryFile: Decodable {
        struct Node: Decodable {
            let label: String?
            let value: String?
            let children: [Node]?
        }

        let defaultTree: [Node]?

        enum CodingKeys: String, CodingKey {
            case defaultTree = "default"
        }
    }

    private struct DesktopBudgetSettings: Decodable {
        var cycleEnabled: Bool?
        var startDay: Int?
        var endDay: Int?
        var incomeMode: String?
    }

    private struct DesktopPayrollSettings: Decodable {
        var salaryTaxMonthMode: String?
        var includePayroll: Bool?
    }

    struct BackupInfo {
        var records: Int
        var deposits: Int
        var salaries: Int
        var bonuses: Int
        var budgets: Int
    }

    static func info(for dbURL: URL) -> BackupInfo? {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = handle else {
            if let handle { sqlite3_close(handle) }
            return nil
        }
        defer { sqlite3_close(db) }

        func count(_ table: String) -> Int {
            guard tableExists(db, table) else { return 0 }
            var value = 0
            try? rows(db, "SELECT COUNT(*) FROM \(table) WHERE isDeleted = 0") { stmt in
                value = Int(sqlite3_column_int64(stmt, 0))
            }
            return value
        }

        return BackupInfo(
            records: count("record"),
            deposits: count("deposit_record"),
            salaries: count("salary_record"),
            bonuses: count("annual_bonus"),
            budgets: count("budget_item")
        )
    }

    static func restore(dbURL: URL, context: ModelContext) throws {
        let accessing = dbURL.startAccessingSecurityScopedResource()
        defer { if accessing { dbURL.stopAccessingSecurityScopedResource() } }

        var coordinationError: NSError?
        var copyError: Error?
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("desktop-restore-\(UUID().uuidString).db")
        NSFileCoordinator().coordinate(readingItemAt: dbURL, options: [], error: &coordinationError) { coordinated in
            do {
                try FileManager.default.copyItem(at: coordinated, to: tempURL)
            } catch {
                copyError = error
            }
        }
        defer { try? FileManager.default.removeItem(at: tempURL) }
        guard coordinationError == nil, copyError == nil else { throw SyncError.invalidDesktopBackup }

        var handle: OpaquePointer?
        guard sqlite3_open_v2(tempURL.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = handle else {
            if let handle { sqlite3_close(handle) }
            throw SyncError.invalidDesktopBackup
        }
        defer { sqlite3_close(db) }

        guard tableExists(db, "record") else { throw SyncError.invalidDesktopBackup }

        for item in try context.fetch(FetchDescriptor<RecordItem>()) { context.delete(item) }
        let existingCategories = try context.fetch(FetchDescriptor<CategoryItem>())
        let previousTopLevelNames = existingCategories.filter { $0.parentName == nil }.map(\.name)
        let previousChildNames = Dictionary(grouping: existingCategories.compactMap { item in
            item.parentName.map { ($0, item.name) }
        }, by: \.0).mapValues { $0.map(\.1) }
        for item in existingCategories { context.delete(item) }
        let existingBanks = try context.fetch(FetchDescriptor<Bank>())
        for item in existingBanks where !item.isSystem { context.delete(item) }
        for item in try context.fetch(FetchDescriptor<DepositRecord>()) { context.delete(item) }
        for item in try context.fetch(FetchDescriptor<SalaryRecord>()) { context.delete(item) }
        for item in try context.fetch(FetchDescriptor<AnnualBonus>()) { context.delete(item) }
        for item in try context.fetch(FetchDescriptor<BudgetItem>()) { context.delete(item) }

        var recordCategories = Set<String>()
        var banks: [Int64: String] = [:]
        var bankNames = Set(existingBanks.filter(\.isSystem).map(\.name))
        var bankSyncIDsByName = Dictionary(
            existingBanks.compactMap { bank in bank.syncID.map { (bank.name, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        var bankOrder = (existingBanks.map(\.order).max() ?? -1) + 1

        func insertBankIfNeeded(_ name: String, syncID: UUID) {
            guard !name.isEmpty, !bankNames.contains(name) else { return }
            let isSystem = BankSeed.isDefaultBank(name: name)
            let preset = BankSeed.entries.first { $0.name == name }
            context.insert(Bank(
                name: name,
                icon: preset?.icon ?? String(name.prefix(1)),
                colorHex: preset?.colorHex ?? "1B7F79",
                order: bankOrder,
                isSystem: isSystem,
                syncID: syncID,
                originPlatform: SyncPlatform.desktop.rawValue
            ))
            bankOrder += 1
            bankNames.insert(name)
            bankSyncIDsByName[name] = syncID
        }

        if tableExists(db, "deposit_bank") {
            let bankColumns = columns(db, "deposit_bank")
            let bankSyncColumn = bankColumns.contains("syncUuid") ? "syncUuid" : "''"
            try rows(db, "SELECT id, name, \(bankSyncColumn) FROM deposit_bank WHERE isDeleted = 0") { stmt in
                let id = sqlite3_column_int64(stmt, 0)
                let name = text(stmt, 1)
                guard !name.isEmpty else { return }
                let rawSyncID = text(stmt, 2).trimmingCharacters(in: .whitespacesAndNewlines)
                let syncID = UUID(uuidString: rawSyncID.uppercased())
                    ?? SyncStableID.bank(name: name)
                banks[id] = name
                insertBankIfNeeded(name, syncID: syncID)
            }
        }

        let recordColumns = columns(db, "record")
        let budgetColumn = recordColumns.contains("countInBudget") ? "countInBudget" : "1"
        let recordIDColumn = recordColumns.contains("id") ? "id" : "rowid"
        // 桌面端已经有一条记录一个 syncUuid，导入时优先沿用，避免"同一天两笔相同消费"被派生成同一个 ID
        let uuidColumn = recordColumns.contains("syncUuid") ? "syncUuid" : "''"
        var importedRecordIDs = Set<UUID>()
        func uniqueRecordID(_ candidate: UUID, rowID: Int64) -> UUID {
            if importedRecordIDs.insert(candidate).inserted {
                return candidate
            }
            let next = StableUUID.make("desktop|record|\(rowID)")
            importedRecordIDs.insert(next)
            return next
        }
        try rows(db, "SELECT \(recordIDColumn), amount, type, date, category, subCategory, remark, \(budgetColumn), \(uuidColumn) FROM record WHERE isDeleted = 0") { stmt in
            let rowID = sqlite3_column_int64(stmt, 0)
            let category = CategoryRepair.importedName(
                text(stmt, 4),
                parent: nil,
                extra: previousTopLevelNames
            )
            let subCategory = CategoryRepair.importedName(
                text(stmt, 5),
                parent: category,
                extra: previousChildNames[category] ?? []
            )
            recordCategories.insert("\(category)\u{1F}\(subCategory)")
            let recordDate = Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 3)) / 1000)
            let recordAmount = sqlite3_column_double(stmt, 1)
            let recordType = text(stmt, 2) == "收入" ? RecordType.income : RecordType.expense
            let recordRemark = text(stmt, 6)
            let recordCountInBudget = sqlite3_column_int(stmt, 7) != 0
            let rawUUID = text(stmt, 8).trimmingCharacters(in: .whitespacesAndNewlines)
            let candidateID = UUID(uuidString: rawUUID.uppercased())
                ?? SyncStableID.record(
                    date: recordDate,
                    amount: recordAmount,
                    typeRaw: recordType == .income ? "income" : "expense",
                    category: category,
                    subCategory: subCategory,
                    remark: recordRemark,
                    countInBudget: recordCountInBudget
                )
            context.insert(RecordItem(
                date: recordDate,
                amount: recordAmount,
                type: recordType,
                category: category,
                subCategory: subCategory,
                remark: recordRemark,
                countInBudget: recordCountInBudget,
                syncID: uniqueRecordID(candidateID, rowID: rowID),
                originPlatform: SyncPlatform.desktop.rawValue
            ))
        }

        if tableExists(db, "deposit_record") {
            let depositColumns = columns(db, "deposit_record")
            let amountColumn = depositColumns.contains("amount") ? "amount" : "0"
            let bankKeyColumn = depositColumns.contains("bankKey") ? "bankKey" : "''"
            let depositIDColumn = depositColumns.contains("id") ? "r.id" : "r.rowid"
            let depositSyncColumn = depositColumns.contains("syncUuid") ? "r.syncUuid" : "''"
            let sql = """
                SELECT r.startDate, r.\(amountColumn), r.years, r.rate, r.interest, r.sortOrder,
                       COALESCE(b.name, '') AS joinedBankName, r.\(bankKeyColumn) AS bankKey, r.bankId,
                       \(depositIDColumn), \(depositSyncColumn)
                FROM deposit_record r
                LEFT JOIN deposit_bank b ON b.id = r.bankId
                WHERE r.isDeleted = 0
                """
            var importedDepositIDs = Set<UUID>()
            func uniqueDepositID(_ candidate: UUID, rowID: Int64) -> UUID {
                if importedDepositIDs.insert(candidate).inserted {
                    return candidate
                }
                let next = StableUUID.make("desktop|deposit_record|\(rowID)")
                importedDepositIDs.insert(next)
                return next
            }
            try rows(db, sql) { stmt in
                let name = bankName(joined: text(stmt, 6), key: text(stmt, 7), bankId: sqlite3_column_int64(stmt, 8), banks: banks)
                insertBankIfNeeded(name, syncID: SyncStableID.bank(name: name))
                let startDate = Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 0)) / 1000)
                let amount = sqlite3_column_double(stmt, 1)
                let years = sqlite3_column_double(stmt, 2)
                let rate = sqlite3_column_double(stmt, 3)
                let interest = sqlite3_column_double(stmt, 4)
                let order = Int(sqlite3_column_int64(stmt, 5))
                let rowID = sqlite3_column_int64(stmt, 9)
                let rawSyncID = text(stmt, 10).trimmingCharacters(in: .whitespacesAndNewlines)
                let candidateID = UUID(uuidString: rawSyncID.uppercased())
                    ?? SyncStableID.deposit(
                        bankName: name,
                        amount: amount,
                        startDate: startDate,
                        years: years,
                        rate: rate,
                        interest: interest,
                        order: order
                    )
                context.insert(DepositRecord(
                    bankName: name,
                    bankSyncID: bankSyncIDsByName[name],
                    amount: amount,
                    startDate: startDate,
                    years: years,
                    rate: rate,
                    interest: interest,
                    order: order,
                    syncID: uniqueDepositID(candidateID, rowID: rowID),
                    originPlatform: SyncPlatform.desktop.rawValue
                ))
            }
        }

        if tableExists(db, "salary_record") {
            let salaryColumns = columns(db, "salary_record")
            let hasTaxManual = salaryColumns.contains("taxManual")
            let hasSyncUUID = salaryColumns.contains("syncUuid")
            let hasUpdatedAt = salaryColumns.contains("updatedAt")
            let hasOriginPlatform = salaryColumns.contains("originPlatform")
            let salaryIDColumn = salaryColumns.contains("id") ? "id" : "rowid"
            var salaryFields = ["date", "baseSalary", "overtimePay", "oneTimeBonus", "socialInsurance", "tax", "taxRate"]
            if hasTaxManual { salaryFields.append("taxManual") }
            if hasSyncUUID { salaryFields.append("syncUuid") }
            if hasUpdatedAt { salaryFields.append("updatedAt") }
            if hasOriginPlatform { salaryFields.append("originPlatform") }
            salaryFields.append(salaryIDColumn)
            let salarySql = "SELECT \(salaryFields.joined(separator: ", ")) FROM salary_record WHERE isDeleted = 0"
            var importedSalaryIDs = Set<UUID>()
            func uniqueSalaryID(_ candidate: UUID, rowID: Int64) -> UUID {
                if importedSalaryIDs.insert(candidate).inserted {
                    return candidate
                }
                let next = StableUUID.make("desktop|salary_record|\(rowID)")
                importedSalaryIDs.insert(next)
                return next
            }
            try rows(db, salarySql) { stmt in
                let date = Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 0)) / 1000)
                let baseSalary = sqlite3_column_double(stmt, 1)
                let overtimePay = sqlite3_column_double(stmt, 2)
                let oneTimeBonus = sqlite3_column_double(stmt, 3)
                let socialInsurance = sqlite3_column_double(stmt, 4)
                let tax = sqlite3_column_double(stmt, 5)
                let taxRate = sqlite3_column_double(stmt, 6)
                var index: Int32 = 7
                let taxManual = hasTaxManual ? sqlite3_column_int(stmt, index) != 0 : false
                if hasTaxManual { index += 1 }
                let rawSyncID = hasSyncUUID ? text(stmt, index).trimmingCharacters(in: .whitespacesAndNewlines) : ""
                if hasSyncUUID { index += 1 }
                let updatedAtValue = hasUpdatedAt ? sqlite3_column_int64(stmt, index) : 0
                if hasUpdatedAt { index += 1 }
                let originPlatform = hasOriginPlatform ? text(stmt, index).trimmingCharacters(in: .whitespacesAndNewlines) : ""
                if hasOriginPlatform { index += 1 }
                let rowID = sqlite3_column_int64(stmt, index)
                // 桌面端同步字段是毫秒；兼容极旧库里可能存在的秒级时间戳。
                let updatedAt = updatedAtValue > 0
                    ? Date(timeIntervalSince1970: Double(updatedAtValue) / (updatedAtValue > 10_000_000_000 ? 1000 : 1))
                    : nil
                let candidateID = UUID(uuidString: rawSyncID)
                    ?? SyncStableID.salary(
                        date: date,
                        baseSalary: baseSalary,
                        overtimePay: overtimePay,
                        oneTimeBonus: oneTimeBonus,
                        socialInsurance: socialInsurance,
                        tax: tax,
                        taxRate: taxRate
                    )
                let syncID = uniqueSalaryID(candidateID, rowID: rowID)
                context.insert(SalaryRecord(
                    date: date,
                    baseSalary: baseSalary,
                    overtimePay: overtimePay,
                    oneTimeBonus: oneTimeBonus,
                    socialInsurance: socialInsurance,
                    tax: tax,
                    taxRate: taxRate,
                    taxManual: taxManual,
                    syncID: syncID,
                    updatedAt: updatedAt,
                    originPlatform: originPlatform.isEmpty ? SyncPlatform.desktop.rawValue : originPlatform
                ))
            }
        }

        if tableExists(db, "annual_bonus") {
            let bonusColumns = columns(db, "annual_bonus")
            let bonusIDColumn = bonusColumns.contains("id") ? "id" : "rowid"
            let bonusSyncColumn = bonusColumns.contains("syncUuid") ? "syncUuid" : "''"
            var importedBonusIDs = Set<UUID>()
            func uniqueBonusID(_ candidate: UUID, rowID: Int64) -> UUID {
                if importedBonusIDs.insert(candidate).inserted {
                    return candidate
                }
                let next = StableUUID.make("desktop|annual_bonus|\(rowID)")
                importedBonusIDs.insert(next)
                return next
            }
            try rows(db, "SELECT date, bonus, tax, taxRate, \(bonusIDColumn), \(bonusSyncColumn) FROM annual_bonus WHERE isDeleted = 0") { stmt in
                let date = Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 0)) / 1000)
                let bonus = sqlite3_column_double(stmt, 1)
                let tax = sqlite3_column_double(stmt, 2)
                let taxRate = sqlite3_column_double(stmt, 3)
                let rowID = sqlite3_column_int64(stmt, 4)
                let rawSyncID = text(stmt, 5).trimmingCharacters(in: .whitespacesAndNewlines)
                let candidateID = UUID(uuidString: rawSyncID.uppercased())
                    ?? SyncStableID.bonus(date: date, bonus: bonus, tax: tax, taxRate: taxRate)
                context.insert(AnnualBonus(
                    date: date,
                    bonus: bonus,
                    tax: tax,
                    taxRate: taxRate,
                    syncID: uniqueBonusID(candidateID, rowID: rowID),
                    originPlatform: SyncPlatform.desktop.rawValue
                ))
            }
        }

        if tableExists(db, "budget_item") {
            let budgetColumns = columns(db, "budget_item")
            let budgetIDColumn = budgetColumns.contains("id") ? "id" : "rowid"
            let budgetSyncColumn = budgetColumns.contains("syncUuid") ? "syncUuid" : "''"
            var importedBudgetIDs = Set<UUID>()
            func uniqueBudgetID(_ candidate: UUID, rowID: Int64) -> UUID {
                if importedBudgetIDs.insert(candidate).inserted {
                    return candidate
                }
                let next = StableUUID.make("desktop|budget_item|\(rowID)")
                importedBudgetIDs.insert(next)
                return next
            }
            try rows(db, "SELECT name, amount, \(budgetIDColumn), \(budgetSyncColumn) FROM budget_item WHERE isDeleted = 0") { stmt in
                let name = text(stmt, 0)
                guard !name.isEmpty else { return }
                let amount = sqlite3_column_double(stmt, 1)
                let rowID = sqlite3_column_int64(stmt, 2)
                let rawSyncID = text(stmt, 3).trimmingCharacters(in: .whitespacesAndNewlines)
                let candidateID = UUID(uuidString: rawSyncID.uppercased())
                    ?? SyncStableID.budget(name: name, amount: amount)
                context.insert(BudgetItem(
                    name: name,
                    amount: amount,
                    syncID: uniqueBudgetID(candidateID, rowID: rowID),
                    originPlatform: SyncPlatform.desktop.rawValue
                ))
            }
        }

        if tableExists(db, "app_setting") {
            let currentBudget = BudgetPreferences.load()
            try rows(db, "SELECT value FROM app_setting WHERE key = 'budget' LIMIT 1") { stmt in
                let raw = text(stmt, 0)
                guard let data = raw.data(using: .utf8),
                      let value = try? JSONDecoder().decode(DesktopBudgetSettings.self, from: data) else { return }
                BudgetPreferences(
                    cycleEnabled: value.cycleEnabled ?? currentBudget.cycleEnabled,
                    startDay: value.startDay ?? currentBudget.startDay,
                    endDay: value.endDay ?? currentBudget.endDay,
                    incomeMode: value.incomeMode.flatMap { BudgetPreferences.IncomeMode(rawValue: $0) } ?? currentBudget.incomeMode
                ).save()
            }

            let currentPayroll = PayrollPreferences.load()
            var salaryTaxMonthMode = currentPayroll.salaryTaxMonthMode
            var includePayroll = currentPayroll.includePayroll
            try rows(db, "SELECT value FROM app_setting WHERE key = 'payroll' LIMIT 1") { stmt in
                let raw = text(stmt, 0)
                guard let data = raw.data(using: .utf8),
                      let value = try? JSONDecoder().decode(DesktopPayrollSettings.self, from: data) else { return }
                salaryTaxMonthMode = value.salaryTaxMonthMode.flatMap { SalaryTaxMonthMode(rawValue: $0) } ?? salaryTaxMonthMode
                includePayroll = value.includePayroll ?? includePayroll
            }
            try rows(db, "SELECT value FROM app_setting WHERE key = 'overview' LIMIT 1") { stmt in
                let raw = text(stmt, 0)
                guard let data = raw.data(using: .utf8),
                      let value = try? JSONDecoder().decode(DesktopPayrollSettings.self, from: data) else { return }
                includePayroll = value.includePayroll ?? includePayroll
            }
            PayrollPreferences(
                salaryTaxMonthMode: salaryTaxMonthMode,
                includePayroll: includePayroll
            ).save()
        }

        try restoreCategories(near: dbURL, recordCategories: recordCategories, context: context)
        try context.save()
        // Full desktop restore replaces the local ledger; old tombstones/base can no longer be trusted.
        // In particular, a preserved salary syncID must not be deleted by a stale local tombstone.
        SyncTombstoneStore.clear()
        SyncV2Merge.resetBase()
        _ = CategoryRepair.run(context: context)
        _ = CategoryRepair.repairCorruptedRemarks(context: context)
        _ = SyncIdentityMigrator.migrate(context: context)
        try context.save()
    }

    private static func restoreCategories(near dbURL: URL, recordCategories: Set<String>, context: ModelContext) throws {
        let sidecar = dbURL.deletingPathExtension().appendingPathExtension("categories.json")
        var imported = false

        if let data = try? Data(contentsOf: sidecar), let file = try? JSONDecoder().decode(CategoryFile.self, from: data) {
            let roots = file.defaultTree ?? []
            for (index, root) in roots.enumerated() {
                let rawName = root.label ?? root.value ?? ""
                let name = CategoryRepair.importedName(rawName, parent: nil)
                guard !name.isEmpty else { continue }
                imported = true
                context.insert(CategoryItem(
                    name: name,
                    icon: CategoryPalette.icon(name),
                    colorHex: CategoryPalette.hex(name),
                    order: index * 100,
                    isSystem: CategorySeed.entries.contains { $0.name == name && $0.parent == nil },
                    syncID: SyncStableID.category(name: name, parent: nil),
                    originPlatform: SyncPlatform.desktop.rawValue
                ))
                for (childIndex, child) in (root.children ?? []).enumerated() {
                    let rawChildName = child.label ?? child.value ?? ""
                    let childName = CategoryRepair.importedName(rawChildName, parent: name)
                    guard !childName.isEmpty else { continue }
                    context.insert(CategoryItem(
                        name: childName,
                        icon: CategoryPalette.icon(childName),
                        colorHex: CategoryPalette.hex(childName),
                        order: index * 100 + childIndex + 1,
                        parentName: name,
                        isSystem: CategorySeed.entries.contains { $0.name == childName && $0.parent == name },
                        syncID: SyncStableID.category(name: childName, parent: name),
                        originPlatform: SyncPlatform.desktop.rawValue
                    ))
                }
            }
        }

        if !imported {
            CategorySeed.seedIfNeeded(context, existing: [], originPlatform: SyncPlatform.desktop.rawValue)
        }

        let existing = try context.fetch(FetchDescriptor<CategoryItem>())
        var topLevel = Set(existing.filter { $0.parentName == nil }.map(\.name))
        var children = Set(existing.compactMap { item in item.parentName.map { "\($0)\u{1F}\(item.name)" } })
        var order = (existing.map(\.order).max() ?? 0) + 1

        for key in recordCategories.sorted() {
            let parts = key.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false)
            let category = String(parts[0])
            guard !category.isEmpty else { continue }
            if !topLevel.contains(category) {
                context.insert(CategoryItem(
                    name: category,
                    icon: CategoryPalette.icon(category),
                    colorHex: CategoryPalette.hex(category),
                    order: order,
                    syncID: SyncStableID.category(name: category, parent: nil),
                    originPlatform: SyncPlatform.desktop.rawValue
                ))
                topLevel.insert(category)
                order += 1
            }
            guard parts.count == 2 else { continue }
            let subCategory = String(parts[1])
            guard !subCategory.isEmpty else { continue }
            let pair = "\(category)\u{1F}\(subCategory)"
            if !children.contains(pair) {
                context.insert(CategoryItem(
                    name: subCategory,
                    icon: CategoryPalette.icon(subCategory),
                    colorHex: CategoryPalette.hex(subCategory),
                    order: order,
                    parentName: category,
                    syncID: SyncStableID.category(name: subCategory, parent: category),
                    originPlatform: SyncPlatform.desktop.rawValue
                ))
                children.insert(pair)
                order += 1
            }
        }
    }

    private static func bankName(joined: String, key: String, bankId: Int64, banks: [Int64: String]) -> String {
        if !joined.isEmpty { return joined }
        if key.hasPrefix("b:"), let name = presetBanks[String(key.dropFirst(2))] { return name }
        if key.hasPrefix("c:"), let id = Int64(key.dropFirst(2)), let name = banks[id] { return name }
        if let name = banks[bankId] { return name }
        return L10n.Assets.bankFallback
    }

    private static func tableExists(_ db: OpaquePointer, _ table: String) -> Bool {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1", -1, &stmt, nil) == SQLITE_OK else {
            return false
        }
        sqlite3_bind_text(stmt, 1, table, -1, SQLITE_TRANSIENT)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private static func columns(_ db: OpaquePointer, _ table: String) -> Set<String> {
        var result = Set<String>()
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &stmt, nil) == SQLITE_OK else {
            return result
        }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let name = sqlite3_column_text(stmt, 1) {
                result.insert(String(cString: name))
            }
        }
        return result
    }

    private static func rows(_ db: OpaquePointer, _ sql: String, body: (OpaquePointer) -> Void) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SyncError.invalidDesktopBackup
        }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            body(stmt!)
        }
    }

    private static func text(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let value = sqlite3_column_text(stmt, index) else { return "" }
        let count = Int(sqlite3_column_bytes(stmt, index))
        let data = Data(bytes: value, count: count)
        if let string = String(data: data, encoding: .utf8) { return string }
        // Old desktop backups can contain non-UTF-8 text. Prefer a
        // lossless fallback over importing U+FFFD replacement characters.
        if let string = String(data: data, encoding: String.Encoding(rawValue: 0x80000632)) {
            return string
        }
        return ""
    }
}
