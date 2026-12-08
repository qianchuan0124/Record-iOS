#if DEBUG
import Foundation
import SwiftData

enum DuplicateReviewSeed {
    private static let key = "record.duplicateReview.seeded.v1"

    @MainActor
    static func seedIfNeeded(_ context: ModelContext) {
        if AppEnvironment.isUITesting {
            UserDefaults.standard.removeObject(forKey: key)
        }
        guard !UserDefaults.standard.bool(forKey: key) else { return }

        let calendar = Calendar.current
        let now = Date()
        let recordDate = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) ?? now
        let salaryDate = calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12)) ?? now
        let bonusDate = calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 12)) ?? now
        let depositDate = calendar.date(from: DateComponents(year: 2025, month: 12, day: 1, hour: 12)) ?? now

        for index in 0..<2 {
            context.insert(RecordItem(
                date: recordDate,
                amount: 88.88,
                type: .expense,
                category: "餐饮",
                subCategory: "三餐",
                remark: "同步重复测试",
                countInBudget: true,
                updatedAt: now.addingTimeInterval(TimeInterval(-index * 60))
            ))
        }

        for index in 0..<2 {
            context.insert(SalaryRecord(
                date: salaryDate,
                baseSalary: 20_000,
                overtimePay: 500,
                oneTimeBonus: 0,
                socialInsurance: 3_540,
                tax: index == 0 ? 100 : 200,
                taxRate: 10,
                updatedAt: now.addingTimeInterval(TimeInterval(-index * 60))
            ))
        }

        for index in 0..<2 {
            context.insert(AnnualBonus(
                date: bonusDate,
                bonus: 52_790,
                tax: 4_790,
                taxRate: 10,
                updatedAt: now.addingTimeInterval(TimeInterval(-index * 60))
            ))
        }

        for index in 0..<2 {
            context.insert(BudgetItem(
                name: "重复预算",
                amount: 1_000,
                updatedAt: now.addingTimeInterval(TimeInterval(-index * 60))
            ))
        }

        for index in 0..<2 {
            context.insert(Bank(
                name: "重复测试银行",
                icon: "重",
                colorHex: "8A6A4F",
                order: 999,
                isSystem: false,
                updatedAt: now.addingTimeInterval(TimeInterval(-index * 60))
            ))
        }

        for index in 0..<2 {
            context.insert(DepositRecord(
                bankName: "重复测试银行",
                amount: 50_000,
                startDate: depositDate,
                years: 1,
                rate: 1.75,
                interest: 875,
                order: 90 + index,
                updatedAt: now.addingTimeInterval(TimeInterval(-index * 60))
            ))
        }

        try? context.save()
        UserDefaults.standard.set(true, forKey: key)
    }
}
#endif
