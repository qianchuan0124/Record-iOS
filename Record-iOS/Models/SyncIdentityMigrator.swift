import Foundation
import SwiftData

@MainActor
enum SyncIdentityMigrator {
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

        if let deposits = try? context.fetch(FetchDescriptor<DepositRecord>()) {
            for item in deposits where item.syncID == nil {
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
}
