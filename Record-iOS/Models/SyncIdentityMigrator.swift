import Foundation
import SwiftData

@MainActor
enum SyncIdentityMigrator {
    private static let startupVersionKey = "record.sync.identityMigrationVersion"
    private static let startupVersion = 3

    @discardableResult
    static func migrateIfNeeded(context: ModelContext) -> Int {
        let savedVersion = UserDefaults.standard.integer(forKey: startupVersionKey)
        guard savedVersion < startupVersion else { return 0 }
        let changed = migrate(context: context)
        UserDefaults.standard.set(startupVersion, forKey: startupVersionKey)
        return changed
    }

    @discardableResult
    static func migrate(context: ModelContext) -> Int {
        var changed = 0

        if let records = try? context.fetch(FetchDescriptor<RecordItem>()) {
            for item in records where item.syncID == nil {
                item.syncID = SyncStableID.record(
                    date: item.date,
                    amount: item.amount,
                    typeRaw: item.typeRaw,
                    category: item.category,
                    subCategory: item.subCategory,
                    remark: item.remark,
                    countInBudget: item.countInBudget
                )
                item.updatedAt = item.createdAt
                item.originPlatform = item.originPlatform ?? SyncPlatform.ios.rawValue
                changed += 1
            }
        }

        if let categories = try? context.fetch(FetchDescriptor<CategoryItem>()) {
            for item in categories where item.syncID == nil {
                item.syncID = SyncStableID.category(name: item.name, parent: item.parentName)
                item.updatedAt = item.updatedAt ?? .now
                item.originPlatform = item.originPlatform ?? SyncPlatform.ios.rawValue
                changed += 1
            }
        }

        if let banks = try? context.fetch(FetchDescriptor<Bank>()) {
            for item in banks where item.syncID == nil {
                item.syncID = SyncStableID.bank(name: item.name)
                item.updatedAt = item.updatedAt ?? .now
                item.originPlatform = item.originPlatform ?? SyncPlatform.ios.rawValue
                changed += 1
            }
        }

        let bankSyncIDsByName = Dictionary(
            ((try? context.fetch(FetchDescriptor<Bank>())) ?? []).compactMap { bank in
                bank.syncID.map { (bank.name, $0) }
            },
            uniquingKeysWith: { first, _ in first }
        )
        if let deposits = try? context.fetch(FetchDescriptor<DepositRecord>()) {
            for item in deposits {
                if item.bankSyncID == nil, let bankSyncID = bankSyncIDsByName[item.bankName] {
                    item.bankSyncID = bankSyncID
                    changed += 1
                }
                if item.syncID == nil {
                    item.syncID = SyncStableID.deposit(
                        bankName: item.bankName,
                        amount: item.amount,
                        startDate: item.startDate,
                        years: item.years,
                        rate: item.rate,
                        interest: item.interest,
                        order: item.order
                    )
                    item.updatedAt = item.updatedAt ?? .now
                    item.originPlatform = item.originPlatform ?? SyncPlatform.ios.rawValue
                    changed += 1
                }
            }
        }

        if let salaries = try? context.fetch(FetchDescriptor<SalaryRecord>()) {
            for item in salaries where item.syncID == nil {
                item.syncID = SyncStableID.salary(
                    date: item.date,
                    baseSalary: item.baseSalary,
                    overtimePay: item.overtimePay,
                    oneTimeBonus: item.oneTimeBonus,
                    socialInsurance: item.socialInsurance,
                    tax: item.tax,
                    taxRate: item.taxRate
                )
                item.updatedAt = item.updatedAt ?? .now
                item.originPlatform = item.originPlatform ?? SyncPlatform.ios.rawValue
                changed += 1
            }
        }

        if let bonuses = try? context.fetch(FetchDescriptor<AnnualBonus>()) {
            for item in bonuses where item.syncID == nil {
                item.syncID = SyncStableID.bonus(
                    date: item.date,
                    bonus: item.bonus,
                    tax: item.tax,
                    taxRate: item.taxRate
                )
                item.updatedAt = item.updatedAt ?? .now
                item.originPlatform = item.originPlatform ?? SyncPlatform.ios.rawValue
                changed += 1
            }
        }

        if let budgets = try? context.fetch(FetchDescriptor<BudgetItem>()) {
            for item in budgets where item.syncID == nil {
                item.syncID = SyncStableID.budget(name: item.name, amount: item.amount)
                item.updatedAt = item.updatedAt ?? .now
                item.originPlatform = item.originPlatform ?? SyncPlatform.ios.rawValue
                changed += 1
            }
        }

        // 旧版本迁移时用"字段派生"补 syncID，同一天两笔相同消费会得到同一个 ID；这里修复已存在的重复。
        changed += repairDuplicateSyncIDs(context: context)

        // Existing v2 rows may already have a syncID but no origin marker.
        if let records = try? context.fetch(FetchDescriptor<RecordItem>()) {
            for item in records where item.originPlatform == nil {
                item.originPlatform = SyncPlatform.ios.rawValue
                changed += 1
            }
        }
        if let categories = try? context.fetch(FetchDescriptor<CategoryItem>()) {
            for item in categories where item.originPlatform == nil {
                item.originPlatform = SyncPlatform.ios.rawValue
                changed += 1
            }
        }
        if let banks = try? context.fetch(FetchDescriptor<Bank>()) {
            for item in banks where item.originPlatform == nil {
                item.originPlatform = SyncPlatform.ios.rawValue
                changed += 1
            }
        }
        if let deposits = try? context.fetch(FetchDescriptor<DepositRecord>()) {
            for item in deposits where item.originPlatform == nil {
                item.originPlatform = SyncPlatform.ios.rawValue
                changed += 1
            }
        }
        if let salaries = try? context.fetch(FetchDescriptor<SalaryRecord>()) {
            for item in salaries where item.originPlatform == nil {
                item.originPlatform = SyncPlatform.ios.rawValue
                changed += 1
            }
        }
        if let bonuses = try? context.fetch(FetchDescriptor<AnnualBonus>()) {
            for item in bonuses where item.originPlatform == nil {
                item.originPlatform = SyncPlatform.ios.rawValue
                changed += 1
            }
        }
        if let budgets = try? context.fetch(FetchDescriptor<BudgetItem>()) {
            for item in budgets where item.originPlatform == nil {
                item.originPlatform = SyncPlatform.ios.rawValue
                changed += 1
            }
        }

        if changed > 0 {
            try? context.save()
            PendingImportLog.write("sync identity migrated=\(changed)")
        }
        return changed
    }

    private static func repairDuplicateSyncIDs(context: ModelContext) -> Int {
        var changed = 0
        func repair<T: PersistentModel>(
            _ items: [T],
            table: String,
            id: (T) -> UUID?,
            setID: (T, UUID) -> Void
        ) -> Int {
            var count = 0
            var seen = Set<UUID>()
            let ordered = items.sorted {
                String(describing: $0.persistentModelID) < String(describing: $1.persistentModelID)
            }
            for item in ordered {
                guard let current = id(item) else { continue }
                if seen.insert(current).inserted { continue }
                let next = StableUUID.make(
                    "\(table)|legacy-duplicate|\(String(describing: item.persistentModelID))|\(current.uuidString)"
                )
                setID(item, next)
                seen.insert(next)
                count += 1
            }
            return count
        }
        if let records = try? context.fetch(FetchDescriptor<RecordItem>()) {
            changed += repair(records, table: "record", id: { $0.syncID }, setID: { $0.syncID = $1 })
        }
        if let categories = try? context.fetch(FetchDescriptor<CategoryItem>()) {
            changed += repair(categories, table: "category", id: { $0.syncID }, setID: { $0.syncID = $1 })
        }
        if let banks = try? context.fetch(FetchDescriptor<Bank>()) {
            changed += repair(banks, table: "bank", id: { $0.syncID }, setID: { $0.syncID = $1 })
        }
        if let deposits = try? context.fetch(FetchDescriptor<DepositRecord>()) {
            changed += repair(deposits, table: "deposit", id: { $0.syncID }, setID: { $0.syncID = $1 })
        }
        if let salaries = try? context.fetch(FetchDescriptor<SalaryRecord>()) {
            changed += repair(salaries, table: "salary", id: { $0.syncID }, setID: { $0.syncID = $1 })
        }
        if let bonuses = try? context.fetch(FetchDescriptor<AnnualBonus>()) {
            changed += repair(bonuses, table: "bonus", id: { $0.syncID }, setID: { $0.syncID = $1 })
        }
        if let budgets = try? context.fetch(FetchDescriptor<BudgetItem>()) {
            changed += repair(budgets, table: "budget", id: { $0.syncID }, setID: { $0.syncID = $1 })
        }
        return changed
    }
}
