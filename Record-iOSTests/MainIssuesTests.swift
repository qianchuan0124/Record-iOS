import SwiftData
import SQLite3
import XCTest
@testable import Record_iOS

@MainActor
final class MainIssuesTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!
    private var originalReviewedIDs: [String]?
    private var syncBaseDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        originalReviewedIDs = UserDefaults.standard.stringArray(forKey: "record.salary.reviewedIDs")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Record-iOS-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        syncBaseDirectory = directory
        #if DEBUG
        SyncV2Merge.testBaseDirectory = directory
        SyncTombstoneStore.testBaseDirectory = directory
        #endif
        SyncTombstoneStore.beginStaging()
        SyncV2Merge.resetBase()
        let schema = Schema([
            RecordItem.self,
            CategoryItem.self,
            Bank.self,
            DepositRecord.self,
            SalaryRecord.self,
            AnnualBonus.self,
            BudgetItem.self,
        ])
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        container = try ModelContainer(for: schema, configurations: [configuration])
        context = ModelContext(container)
        SalaryDuplicateReviewCenter.shared.resetReviewedIDs()
    }

    override func tearDownWithError() throws {
        SalaryDuplicateReviewCenter.shared.resetReviewedIDs()
        SyncTombstoneStore.discardStaging()
        if syncBaseDirectory != nil {
            SyncV2Merge.resetBase()
        }
        #if DEBUG
        SyncV2Merge.testBaseDirectory = nil
        SyncTombstoneStore.testBaseDirectory = nil
        #endif
        if let syncBaseDirectory {
            try? FileManager.default.removeItem(at: syncBaseDirectory)
        }
        syncBaseDirectory = nil
        if let originalReviewedIDs {
            UserDefaults.standard.set(originalReviewedIDs, forKey: "record.salary.reviewedIDs")
        } else {
            UserDefaults.standard.removeObject(forKey: "record.salary.reviewedIDs")
        }
        context = nil
        container = nil
        try super.tearDownWithError()
    }

    func testSnapshotWritesBankSyncID() throws {
        let bankID = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
        let depositID = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
        context.insert(Bank(
            name: "测试银行",
            icon: "测",
            colorHex: "123456",
            syncID: bankID
        ))
        context.insert(DepositRecord(
            bankName: "测试银行",
            amount: 10000,
            startDate: Date(timeIntervalSince1970: 1_767_225_600),
            years: 1,
            rate: 2.5,
            interest: 250,
            syncID: depositID
        ))
        try context.save()

        let data = try SyncSnapshot.makeData(context: context)
        let payload = try decode(data)
        XCTAssertEqual(payload.deposits.first?.bankSyncID, bankID)
        XCTAssertEqual(payload.deposits.first?.bankName, "测试银行")
    }

    func testRestorePrefersBankSyncIDOverBankName() throws {
        let bankID = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!
        context.insert(Bank(
            name: "旧银行",
            icon: "旧",
            colorHex: "123456",
            syncID: bankID
        ))
        context.insert(DepositRecord(
            bankName: "旧银行",
            amount: 10000,
            startDate: Date(timeIntervalSince1970: 1_767_225_600),
            years: 1,
            rate: 2.5,
            interest: 250,
            syncID: UUID()
        ))
        try context.save()

        var payload = try decode(try SyncSnapshot.makeData(context: context))
        payload.customBanks?[0].name = "新银行"
        let data = try encode(payload)

        let restored = try makeEmptyContext()
        try SyncSnapshot.restore(
            data: data,
            context: restored,
            clearSyncState: false,
            applyPreferences: false,
            applySceneData: false,
            repair: false
        )
        let deposits = try restored.fetch(FetchDescriptor<DepositRecord>())
        XCTAssertEqual(deposits.first?.bankName, "新银行")
    }

    func testOldSnapshotWithoutBankSyncIDFallsBackToBankName() throws {
        let bankID = UUID(uuidString: "44444444-4444-4444-8444-444444444444")!
        context.insert(Bank(name: "旧银行", icon: "旧", colorHex: "123456", syncID: bankID))
        context.insert(DepositRecord(
            bankName: "旧银行",
            amount: 10000,
            startDate: Date(timeIntervalSince1970: 1_767_225_600),
            years: 1,
            rate: 2.5,
            interest: 250,
            syncID: UUID()
        ))
        try context.save()

        var payload = try decode(try SyncSnapshot.makeData(context: context))
        payload.deposits[0].bankSyncID = nil
        let data = try encode(payload)

        let restored = try makeEmptyContext()
        try SyncSnapshot.restore(
            data: data,
            context: restored,
            clearSyncState: false,
            applyPreferences: false,
            applySceneData: false,
            repair: false
        )
        let deposits = try restored.fetch(FetchDescriptor<DepositRecord>())
        XCTAssertEqual(deposits.first?.bankName, "旧银行")
    }

    func testBankRenameKeepsPersistedBankSyncID() throws {
        let bankID = UUID(uuidString: "45454545-4545-4454-8454-454545454545")!
        context.insert(Bank(name: "改名后银行", icon: "改", colorHex: "123456", syncID: bankID))
        context.insert(DepositRecord(
            bankName: "旧银行",
            bankSyncID: bankID,
            amount: 10000,
            startDate: Date(timeIntervalSince1970: 1_767_225_600),
            years: 1,
            rate: 2.5,
            interest: 250
        ))
        try context.save()

        let payload = try decode(try SyncSnapshot.makeData(context: context))
        XCTAssertEqual(payload.deposits.first?.bankSyncID, bankID)
    }

    func testResetReviewedIDsClearsPendingReview() throws {
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        for id in [
            "55555555-5555-4555-8555-555555555551",
            "55555555-5555-4555-8555-555555555552",
        ] {
            context.insert(RecordItem(
                date: date,
                amount: 88.88,
                type: .expense,
                category: "餐饮",
                subCategory: "三餐",
                remark: "重复审核测试",
                syncID: UUID(uuidString: id)!
            ))
        }
        try context.save()

        let center = SalaryDuplicateReviewCenter.shared
        center.scan(context: context)
        XCTAssertNotNil(center.pending)

        center.resetReviewedIDs()
        XCTAssertNil(center.pending)
    }

    func testMergeReviewRemovesDuplicateRecord() throws {
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        for id in [
            "66666666-6666-4666-8666-666666666661",
            "66666666-6666-4666-8666-666666666662",
        ] {
            context.insert(RecordItem(
                date: date,
                amount: 88.88,
                type: .expense,
                category: "餐饮",
                subCategory: "三餐",
                remark: "合并审核测试",
                syncID: UUID(uuidString: id)!
            ))
        }
        try context.save()

        let center = SalaryDuplicateReviewCenter.shared
        center.scan(context: context)
        let review = try XCTUnwrap(center.pending)
        let group = try XCTUnwrap(review.groups.first)
        try center.apply(review, choices: [group.id: .merge], context: context)

        let records = try context.fetch(FetchDescriptor<RecordItem>())
        XCTAssertEqual(records.count, 1)
        XCTAssertNil(center.pending)
    }

    func testApplyRejectsStaleReview() throws {
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        for id in [
            "12121212-1212-4212-8212-121212121211",
            "12121212-1212-4212-8212-121212121212",
        ] {
            context.insert(RecordItem(
                date: date, amount: 70, type: .expense,
                category: "餐饮", subCategory: "三餐", remark: "旧 review",
                syncID: UUID(uuidString: id)!
            ))
        }
        try context.save()
        let center = SalaryDuplicateReviewCenter.shared
        center.scan(context: context)
        let staleReview = try XCTUnwrap(center.pending)

        context.insert(RecordItem(
            date: date, amount: 80, type: .expense,
            category: "餐饮", subCategory: "三餐", remark: "新 review",
            syncID: UUID(uuidString: "12121212-1212-4212-8212-121212121213")!
        ))
        context.insert(RecordItem(
            date: date, amount: 80, type: .expense,
            category: "餐饮", subCategory: "三餐", remark: "新 review",
            syncID: UUID(uuidString: "12121212-1212-4212-8212-121212121214")!
        ))
        try context.save()
        center.scan(context: context)

        XCTAssertThrowsError(
            try center.apply(staleReview, choices: [:], context: context)
        ) { error in
            XCTAssertTrue(error is SalaryDuplicateReviewError)
        }
    }

    func testSnapshotRoundTripKeepsAllEntityIDs() throws {
        let recordID = UUID(uuidString: "77777777-7777-4777-8777-777777777771")!
        let categoryID = UUID(uuidString: "77777777-7777-4777-8777-777777777772")!
        let bankID = UUID(uuidString: "77777777-7777-4777-8777-777777777773")!
        let depositID = UUID(uuidString: "77777777-7777-4777-8777-777777777774")!
        let salaryID = UUID(uuidString: "77777777-7777-4777-8777-777777777775")!
        let bonusID = UUID(uuidString: "77777777-7777-4777-8777-777777777776")!
        let budgetID = UUID(uuidString: "77777777-7777-4777-8777-777777777777")!
        let date = Date(timeIntervalSince1970: 1_767_225_600)

        context.insert(RecordItem(
            date: date, amount: 88.88, type: .expense,
            category: "餐饮", subCategory: "三餐", remark: "快照回环",
            syncID: recordID
        ))
        context.insert(CategoryItem(
            name: "餐饮", icon: "餐", colorHex: "123456", order: 1,
            syncID: categoryID
        ))
        context.insert(Bank(
            name: "测试银行", icon: "测", colorHex: "123456", syncID: bankID
        ))
        context.insert(DepositRecord(
            bankName: "测试银行", amount: 10000, startDate: date,
            years: 1, rate: 2.5, interest: 250, syncID: depositID
        ))
        context.insert(SalaryRecord(
            date: date, baseSalary: 20000, overtimePay: 0, oneTimeBonus: 0,
            socialInsurance: 0, tax: 1000, taxRate: 5, syncID: salaryID
        ))
        context.insert(AnnualBonus(
            date: date, bonus: 5000, tax: 150, taxRate: 3, syncID: bonusID
        ))
        context.insert(BudgetItem(
            name: "测试预算", amount: 1000, syncID: budgetID
        ))
        try context.save()

        let data = try SyncSnapshot.makeData(context: context)
        let restored = try makeEmptyContext()
        try SyncSnapshot.restore(
            data: data,
            context: restored,
            clearSyncState: false,
            applyPreferences: false,
            applySceneData: false,
            repair: false
        )

        let records = try restored.fetch(FetchDescriptor<RecordItem>())
        let categories = try restored.fetch(FetchDescriptor<CategoryItem>())
        let banks = try restored.fetch(FetchDescriptor<Bank>())
        let deposits = try restored.fetch(FetchDescriptor<DepositRecord>())
        let salaries = try restored.fetch(FetchDescriptor<SalaryRecord>())
        let bonuses = try restored.fetch(FetchDescriptor<AnnualBonus>())
        let budgets = try restored.fetch(FetchDescriptor<BudgetItem>())

        XCTAssertEqual(records.compactMap(\.syncID), [recordID])
        XCTAssertEqual(categories.compactMap(\.syncID), [categoryID])
        XCTAssertEqual(banks.compactMap(\.syncID), [bankID])
        XCTAssertEqual(deposits.compactMap(\.syncID), [depositID])
        XCTAssertEqual(deposits.first?.bankSyncID, bankID)
        XCTAssertEqual(salaries.compactMap(\.syncID), [salaryID])
        XCTAssertEqual(bonuses.compactMap(\.syncID), [bonusID])
        XCTAssertEqual(budgets.compactMap(\.syncID), [budgetID])
    }

    func testKeepReviewHidesGroupWithoutDeletingRecords() throws {
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        for id in [
            "88888888-8888-4888-8888-888888888881",
            "88888888-8888-4888-8888-888888888882",
        ] {
            context.insert(RecordItem(
                date: date, amount: 88.88, type: .expense,
                category: "餐饮", subCategory: "三餐", remark: "保留审核测试",
                syncID: UUID(uuidString: id)!
            ))
        }
        try context.save()

        let center = SalaryDuplicateReviewCenter.shared
        center.scan(context: context)
        let review = try XCTUnwrap(center.pending)
        let group = try XCTUnwrap(review.groups.first)
        try center.apply(review, choices: [group.id: .keep], context: context)

        XCTAssertEqual(try context.fetch(FetchDescriptor<RecordItem>()).count, 2)
        center.scan(context: context)
        XCTAssertNil(center.pending)
    }

    func testDuplicateGroupingUsesNaturalDay() throws {
        let calendar = Calendar.current
        let morning = try XCTUnwrap(calendar.date(bySettingHour: 9, minute: 1, second: 0, of: Date(timeIntervalSince1970: 1_767_225_600)))
        let evening = try XCTUnwrap(calendar.date(bySettingHour: 21, minute: 2, second: 0, of: Date(timeIntervalSince1970: 1_767_225_600)))
        for (index, date) in [morning, evening].enumerated() {
            context.insert(RecordItem(
                date: date, amount: 88.88, type: .expense,
                category: "餐饮", subCategory: "三餐", remark: "自然日分组测试",
                syncID: UUID(uuidString: "99999999-9999-4999-8999-99999999999\(index)")!
            ))
        }
        try context.save()

        SalaryDuplicateReviewCenter.shared.scan(context: context)
        let group = try XCTUnwrap(SalaryDuplicateReviewCenter.shared.pending?.groups.first)
        XCTAssertEqual(group.count, 2)
    }

    func testSalaryTaxDifferenceStaysInSameGroup() throws {
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        for (index, tax) in [100.0, 200.0].enumerated() {
            context.insert(SalaryRecord(
                date: date, baseSalary: 20000, overtimePay: 0, oneTimeBonus: 0,
                socialInsurance: 1000, tax: tax, taxRate: 5,
                syncID: UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa\(index)")!
            ))
        }
        try context.save()

        SalaryDuplicateReviewCenter.shared.scan(context: context)
        let group = try XCTUnwrap(SalaryDuplicateReviewCenter.shared.pending?.groups.first)
        XCTAssertEqual(group.count, 2)
    }

    func testBudgetDifferentAmountsAreNotGrouped() throws {
        context.insert(BudgetItem(name: "预算", amount: 100, syncID: UUID()))
        context.insert(BudgetItem(name: "预算", amount: 200, syncID: UUID()))
        context.insert(BudgetItem(name: "预算", amount: 100, syncID: UUID()))
        try context.save()

        SalaryDuplicateReviewCenter.shared.scan(context: context)
        let budgetGroups = SalaryDuplicateReviewCenter.shared.pending?.groups.filter { $0.entity == .budget } ?? []
        XCTAssertEqual(budgetGroups.count, 1)
        XCTAssertEqual(budgetGroups.first?.count, 2)
    }

    func testMixedKeepAndMergeActions() throws {
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        let groupA = ["bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1", "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2"]
        let groupB = ["cccccccc-cccc-4ccc-8ccc-ccccccccccc1", "cccccccc-cccc-4ccc-8ccc-ccccccccccc2"]
        for id in groupA {
            context.insert(RecordItem(date: date, amount: 10, type: .expense, category: "餐饮", subCategory: "三餐", remark: "组A", syncID: UUID(uuidString: id)!))
        }
        for id in groupB {
            context.insert(RecordItem(date: date, amount: 20, type: .expense, category: "餐饮", subCategory: "三餐", remark: "组B", syncID: UUID(uuidString: id)!))
        }
        try context.save()

        let center = SalaryDuplicateReviewCenter.shared
        center.scan(context: context)
        let review = try XCTUnwrap(center.pending)
        let groups = review.groups
        let a = try XCTUnwrap(groups.first { $0.title.contains("10.00") })
        let b = try XCTUnwrap(groups.first { $0.title.contains("20.00") })
        try center.apply(review, choices: [a.id: .merge, b.id: .keep], context: context)

        let records = try context.fetch(FetchDescriptor<RecordItem>())
        XCTAssertEqual(records.filter { $0.amount == 10 }.count, 1)
        XCTAssertEqual(records.filter { $0.amount == 20 }.count, 2)
    }

    func testThreePlusDuplicatesKeepOnlyNewest() throws {
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        let ids = [
            "dddddddd-dddd-4ddd-8ddd-ddddddddddd1",
            "dddddddd-dddd-4ddd-8ddd-ddddddddddd2",
            "dddddddd-dddd-4ddd-8ddd-ddddddddddd3",
        ]
        for (index, id) in ids.enumerated() {
            context.insert(RecordItem(
                date: date, amount: 30, type: .expense,
                category: "餐饮", subCategory: "三餐", remark: "三条重复",
                syncID: UUID(uuidString: id)!,
                updatedAt: date.addingTimeInterval(TimeInterval(index))
            ))
        }
        try context.save()

        let center = SalaryDuplicateReviewCenter.shared
        center.scan(context: context)
        let review = try XCTUnwrap(center.pending)
        let group = try XCTUnwrap(review.groups.first)
        XCTAssertEqual(group.count, 3)
        try center.apply(review, choices: [group.id: .merge], context: context)

        let records = try context.fetch(FetchDescriptor<RecordItem>())
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.syncID, UUID(uuidString: ids[2]))
    }

    func testDepositDuplicateGrouping() throws {
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        for id in [
            "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeee1",
            "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeee2",
        ] {
            context.insert(DepositRecord(
                bankName: "测试银行", amount: 10000, startDate: date,
                years: 1, rate: 2.5, interest: 250,
                syncID: UUID(uuidString: id)!
            ))
        }
        try context.save()

        let center = SalaryDuplicateReviewCenter.shared
        center.scan(context: context)
        let review = try XCTUnwrap(center.pending)
        let group = try XCTUnwrap(review.groups.first { $0.entity == .deposit })
        XCTAssertEqual(group.count, 2)
        try center.apply(review, choices: [group.id: .merge], context: context)

        XCTAssertEqual(try context.fetch(FetchDescriptor<DepositRecord>()).count, 1)
    }

    func testDepositDuplicateGroupingUsesBankSyncID() throws {
        let bankID = UUID(uuidString: "aeaeaeae-aeae-4eae-8eae-aeaeaeaeae01")!
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        context.insert(Bank(name: "新名称", icon: "新", colorHex: "111111", syncID: bankID))
        for (index, name) in ["旧名称", "新名称"].enumerated() {
            context.insert(DepositRecord(
                bankName: name, bankSyncID: bankID, amount: 10000,
                startDate: date, years: 1, rate: 2, interest: 200,
                syncID: UUID(uuidString: String(format: "aeaeaeae-aeae-4eae-8eae-aeaeaeaeae%02d", index + 2))!
            ))
        }
        try context.save()

        SalaryDuplicateReviewCenter.shared.scan(context: context)
        let groups = SalaryDuplicateReviewCenter.shared.pending?.groups.filter { $0.entity == .deposit } ?? []
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.count, 2)
    }

    func testExcelImportParserParsesCoreSheets() {
        let sheets: [String: [[String]]] = [
            "账单": [
                ["日期", "类型", "分类", "子分类", "金额", "备注", "计入预算"],
                ["2026-12-08", "支出", "餐饮", "三餐", "12.34", "UI 导入", "是"]
            ],
            "预算": [["预算名称", "预算金额"], ["餐饮预算", "1000"]],
            "设置": [["设置项", "值"], ["算税月份", "上月"]]
        ]
        let payload = ExcelImportParser.payload(from: sheets)
        XCTAssertEqual(payload.records.count, 1)
        XCTAssertEqual(payload.records.first?.amount, 12.34)
        XCTAssertEqual(payload.budgets.count, 1)
        XCTAssertEqual(payload.taxMonthMode, .previous)
    }

    func testXLSXWorkbookRoundTripsThroughReader() throws {
        let data = XLSXWorkbook.make(sheets: [
            XLSXSheet(name: "账单", rows: [
                [.text("日期"), .text("类型"), .text("金额")],
                [.text("2026-12-08"), .text("支出"), .number(12.34)]
            ])
        ])
        let sheets = try XLSXReader.sheets(from: data)
        let rows = try XCTUnwrap(sheets["账单"])
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[1][0], "2026-12-08")
        XCTAssertEqual(rows[1][1], "支出")
    }

    func testCategoryRepairFixesCorruptedName() throws {
        let category = CategoryItem(
            name: "餐\u{FFFD}",
            icon: "餐",
            colorHex: "123456",
            order: 1
        )
        context.insert(category)
        try context.save()

        let report = CategoryRepair.run(context: context)
        XCTAssertGreaterThan(report.renamedCategories + report.mergedCategories, 0)
        let categories = try context.fetch(FetchDescriptor<CategoryItem>())
        XCTAssertFalse(categories.contains { CategoryRepair.isCorrupted($0.name) })
    }

    func testBudgetPreferencesBuildsCycleAndNextIncomeRanges() throws {
        let calendar = Calendar.current
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 10)))
        let preferences = BudgetPreferences(
            cycleEnabled: true,
            startDay: 26,
            endDay: 25,
            incomeMode: .next
        )
        let expense = preferences.expenseRange(now: now)
        XCTAssertEqual(calendar.component(.month, from: expense.lowerBound), 11)
        XCTAssertEqual(calendar.component(.day, from: expense.lowerBound), 26)
        XCTAssertEqual(calendar.component(.month, from: expense.upperBound), 12)
        XCTAssertEqual(calendar.component(.day, from: expense.upperBound), 25)

        let income = preferences.incomeRange(now: now)
        XCTAssertEqual(calendar.component(.year, from: income.lowerBound), 2027)
        XCTAssertEqual(calendar.component(.month, from: income.lowerBound), 1)
    }

    func testSalaryTaxCalculation() {
        let input = SalaryTaxInput(
            date: Date(timeIntervalSince1970: 1_767_225_600),
            baseSalary: 20000,
            overtimePay: 0,
            oneTimeBonus: 0,
            socialInsurance: 0
        )
        let result = calculateSalaryTax(
            current: input,
            currentID: nil,
            salaries: [SalaryRecord](),
            mode: .current
        )
        XCTAssertEqual(result.tax, 450, accuracy: 0.01)
        XCTAssertEqual(result.taxRate, 3, accuracy: 0.01)
        XCTAssertEqual(result.netPay, 19550, accuracy: 0.01)
    }

    func testSalaryTaxUsesCumulativeBrackets() {
        let calendar = Calendar.current
        let january = calendar.date(from: DateComponents(year: 2024, month: 1, day: 15))!
        let february = calendar.date(from: DateComponents(year: 2024, month: 2, day: 15))!
        let march = calendar.date(from: DateComponents(year: 2024, month: 3, day: 15))!
        let januaryRecord = SalaryRecord(
            date: january, baseSalary: 20000, overtimePay: 0, oneTimeBonus: 0,
            socialInsurance: 0, tax: 450, taxRate: 3
        )
        let februaryRecord = SalaryRecord(
            date: february, baseSalary: 20000, overtimePay: 0, oneTimeBonus: 0,
            socialInsurance: 0, tax: 450, taxRate: 3
        )
        let result = calculateSalaryTax(
            current: SalaryTaxInput(
                date: march, baseSalary: 20000, overtimePay: 0,
                oneTimeBonus: 0, socialInsurance: 0
            ),
            currentID: nil,
            salaries: [januaryRecord, februaryRecord],
            mode: .current
        )
        XCTAssertEqual(result.tax, 1080, accuracy: 0.01)
        XCTAssertEqual(result.taxRate, 10, accuracy: 0.01)
    }

    func testBonusTaxCalculation() {
        let result = calculateBonusTax(30000)
        XCTAssertEqual(result.tax, 900, accuracy: 0.01)
        XCTAssertEqual(result.taxRate, 3, accuracy: 0.01)
        XCTAssertEqual(result.netPay, 29100, accuracy: 0.01)
    }

    func testIdentityMigratorAssignsDistinctStableIDs() throws {
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        for _ in 0..<2 {
            let record = RecordItem(
                date: date, amount: 40, type: .expense,
                category: "餐饮", subCategory: "三餐", remark: "迁移重复",
                syncID: UUID()
            )
            record.syncID = nil
            context.insert(record)
        }
        try context.save()

        _ = SyncIdentityMigrator.migrate(context: context)
        let ids = try context.fetch(FetchDescriptor<RecordItem>()).compactMap(\.syncID)
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(Set(ids).count, 2)
    }

    func testMergeInsertsRemoteRecord() throws {
        let remoteContext = try makeEmptyContext()
        let remoteID = UUID(uuidString: "ffffffff-ffff-4fff-8fff-ffffffffffff")!
        remoteContext.insert(RecordItem(
            date: Date(timeIntervalSince1970: 1_767_225_600),
            amount: 50, type: .expense,
            category: "餐饮", subCategory: "三餐", remark: "远端插入",
            syncID: remoteID
        ))
        try remoteContext.save()
        let remoteData = try SyncSnapshot.makeData(context: remoteContext)

        let report = try SyncV2Merge.merge(data: remoteData, context: context)
        XCTAssertTrue(report.conflicts.isEmpty)
        let records = try context.fetch(FetchDescriptor<RecordItem>())
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.syncID, remoteID)
    }

    func testConflictResolutionAppliesChosenRemoteValue() throws {
        let localID = UUID(uuidString: "cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd")!
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        context.insert(RecordItem(
            date: date, amount: 10, type: .expense,
            category: "餐饮", subCategory: "三餐", remark: "冲突测试",
            syncID: localID,
            updatedAt: date
        ))
        try context.save()

        var remotePayload = try decode(try SyncSnapshot.makeData(context: context))
        remotePayload.deviceID = "remote-conflict-device"
        remotePayload.records[0].amount = 20
        remotePayload.records[0].updatedAt = date.addingTimeInterval(10)
        let data = try encode(remotePayload)

        let report = try SyncV2Merge.merge(data: data, context: context)
        XCTAssertFalse(report.conflicts.isEmpty)
        let conflict = try XCTUnwrap(report.conflicts.first {
            if case .record(localID, "amount") = $0.target { return true }
            return false
        })
        _ = try SyncV2Merge.applyPlan([conflict.id: true], report: report, context: context)

        let records = try context.fetch(FetchDescriptor<RecordItem>())
        XCTAssertEqual(records.first?.amount, 20)
    }

    func testBankSyncIDConflictRequiresResolution() throws {
        let bankA = UUID(uuidString: "abababab-abab-4bab-8bab-ababababab01")!
        let bankB = UUID(uuidString: "abababab-abab-4bab-8bab-ababababab02")!
        let depositID = UUID(uuidString: "abababab-abab-4bab-8bab-ababababab03")!
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        context.insert(Bank(name: "银行A", icon: "A", colorHex: "111111", syncID: bankA))
        context.insert(Bank(name: "银行B", icon: "B", colorHex: "222222", syncID: bankB))
        context.insert(DepositRecord(
            bankName: "银行A", bankSyncID: bankA, amount: 10000,
            startDate: date, years: 1, rate: 2, interest: 200,
            syncID: depositID, updatedAt: date
        ))
        try context.save()

        var remotePayload = try decode(try SyncSnapshot.makeData(context: context))
        remotePayload.deviceID = "remote-bank-conflict"
        remotePayload.deposits[0].bankSyncID = bankB
        remotePayload.deposits[0].updatedAt = date.addingTimeInterval(10)
        let report = try SyncV2Merge.merge(data: try encode(remotePayload), context: context)

        let conflict = try XCTUnwrap(report.conflicts.first {
            if case .deposit(depositID, "bankSyncID") = $0.target { return true }
            return false
        })
        _ = try SyncV2Merge.applyPlan([conflict.id: true], report: report, context: context)
        let deposits = try context.fetch(FetchDescriptor<DepositRecord>())
        XCTAssertEqual(deposits.first?.bankSyncID, bankB)
    }

    func testBankRenameUpdatesDepositReference() throws {
        let bankID = UUID(uuidString: "acacacac-acac-4cac-8cac-acacacacac01")!
        let depositID = UUID(uuidString: "acacacac-acac-4cac-8cac-acacacacac02")!
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        context.insert(Bank(name: "旧银行", icon: "旧", colorHex: "111111", syncID: bankID, updatedAt: date))
        context.insert(DepositRecord(
            bankName: "旧银行", bankSyncID: bankID, amount: 10000,
            startDate: date, years: 1, rate: 2, interest: 200,
            syncID: depositID, updatedAt: date
        ))
        try context.save()

        var remotePayload = try decode(try SyncSnapshot.makeData(context: context))
        remotePayload.deviceID = "remote-bank-rename"
        remotePayload.customBanks?[0].name = "新银行"
        remotePayload.customBanks?[0].updatedAt = date.addingTimeInterval(10)
        let report = try SyncV2Merge.merge(data: try encode(remotePayload), context: context)
        let conflict = try XCTUnwrap(report.conflicts.first {
            if case .bank(bankID, "name") = $0.target { return true }
            return false
        })
        _ = try SyncV2Merge.applyPlan([conflict.id: true], report: report, context: context)

        let deposits = try context.fetch(FetchDescriptor<DepositRecord>())
        XCTAssertEqual(deposits.first?.bankName, "新银行")
        XCTAssertEqual(deposits.first?.bankSyncID, bankID)
    }

    func testTaxManualDifferenceIsNotTreatedAsDuplicate() throws {
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        for (index, manual) in [false, true].enumerated() {
            context.insert(SalaryRecord(
                date: date, baseSalary: 20000, overtimePay: 0, oneTimeBonus: 0,
                socialInsurance: 0, tax: 450, taxRate: 3,
                taxManual: manual,
                syncID: UUID(uuidString: String(format: "adadadad-adad-4dad-8dad-adadadadad%02d", index + 1))!
            ))
        }
        try context.save()

        SalaryDuplicateReviewCenter.shared.scan(context: context)
        let salaryGroups = SalaryDuplicateReviewCenter.shared.pending?.groups.filter { $0.entity == .salary } ?? []
        XCTAssertTrue(salaryGroups.isEmpty)
    }

    func testLegacyBankWithoutSyncIDUsesStableID() throws {
        var remotePayload = try decode(try SyncSnapshot.makeData(context: context))
        remotePayload.deviceID = "remote-legacy-bank"
        remotePayload.customBanks = [
            SyncSnapshot.BankDTO(
                syncID: nil,
                updatedAt: Date(timeIntervalSince1970: 1_767_225_600),
                deletedAt: nil,
                originPlatform: SyncPlatform.desktop.rawValue,
                name: "旧版银行",
                icon: "旧",
                colorHex: "123456",
                order: 1
            )
        ]
        _ = try SyncV2Merge.merge(data: try encode(remotePayload), context: context)

        let banks = try context.fetch(FetchDescriptor<Bank>())
        XCTAssertEqual(banks.first?.syncID, SyncStableID.bank(name: "旧版银行"))
    }

    func testRemoteTombstonesDeleteAllEntityTypes() throws {
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        let recordID = UUID(uuidString: "f0f0f0f0-f0f0-4f0f-8f0f-f0f0f0f0f001")!
        let bankID = UUID(uuidString: "f0f0f0f0-f0f0-4f0f-8f0f-f0f0f0f0f002")!
        let depositID = UUID(uuidString: "f0f0f0f0-f0f0-4f0f-8f0f-f0f0f0f0f003")!
        let salaryID = UUID(uuidString: "f0f0f0f0-f0f0-4f0f-8f0f-f0f0f0f0f004")!
        let bonusID = UUID(uuidString: "f0f0f0f0-f0f0-4f0f-8f0f-f0f0f0f0f005")!
        let budgetID = UUID(uuidString: "f0f0f0f0-f0f0-4f0f-8f0f-f0f0f0f0f006")!
        context.insert(RecordItem(date: date, amount: 10, type: .expense, category: "餐饮", subCategory: "三餐", syncID: recordID, updatedAt: date))
        context.insert(Bank(name: "墓碑银行", icon: "墓", colorHex: "123456", syncID: bankID, updatedAt: date))
        context.insert(DepositRecord(bankName: "墓碑银行", bankSyncID: bankID, amount: 1000, startDate: date, years: 1, rate: 2, interest: 20, syncID: depositID, updatedAt: date))
        context.insert(SalaryRecord(date: date, baseSalary: 10000, overtimePay: 0, oneTimeBonus: 0, socialInsurance: 0, tax: 0, taxRate: 3, syncID: salaryID, updatedAt: date))
        context.insert(AnnualBonus(date: date, bonus: 5000, tax: 150, taxRate: 3, syncID: bonusID, updatedAt: date))
        context.insert(BudgetItem(name: "墓碑预算", amount: 100, syncID: budgetID, updatedAt: date))
        try context.save()

        let remoteContext = try makeEmptyContext()
        var payload = try decode(try SyncSnapshot.makeData(context: remoteContext))
        payload.deviceID = "remote-all-tombstones"
        let deletedAt = date.addingTimeInterval(100)
        payload.tombstones = [
            SyncSnapshot.TombstoneDTO(type: "record", syncID: recordID, deletedAt: deletedAt),
            SyncSnapshot.TombstoneDTO(type: "bank", syncID: bankID, deletedAt: deletedAt),
            SyncSnapshot.TombstoneDTO(type: "deposit", syncID: depositID, deletedAt: deletedAt),
            SyncSnapshot.TombstoneDTO(type: "salary", syncID: salaryID, deletedAt: deletedAt),
            SyncSnapshot.TombstoneDTO(type: "bonus", syncID: bonusID, deletedAt: deletedAt),
            SyncSnapshot.TombstoneDTO(type: "budget", syncID: budgetID, deletedAt: deletedAt)
        ]
        _ = try SyncV2Merge.merge(data: try encode(payload), context: context)

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<RecordItem>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bank>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DepositRecord>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<SalaryRecord>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<AnnualBonus>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BudgetItem>()), 0)
    }

    func testSyncFolderMigratesLegacyStateFile() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sync-state-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let legacy = directory.appendingPathComponent("record-state-test.json")
        try Data("{}".utf8).write(to: legacy)
        SyncFolderService.migrateLegacyStatesForTesting(in: directory)

        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        let hidden = directory.appendingPathComponent(".record-state-test.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: hidden.path))
        let states = SyncFolderService.stateURLsForTesting(in: directory)
        XCTAssertEqual(states.map(\.lastPathComponent), [".record-state-test.json"])
    }

    func testDesktopSnapshotImportsAllEntityTypesAndBankID() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("desktop-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dbURL = directory.appendingPathComponent("record.db")
        var db: OpaquePointer?
        guard sqlite3_open(dbURL.path, &db) == SQLITE_OK, let db else {
            XCTFail("无法创建 SQLite fixture")
            return
        }
        defer { sqlite3_close(db) }

        func exec(_ sql: String) throws {
            var message: UnsafeMutablePointer<Int8>?
            guard sqlite3_exec(db, sql, nil, nil, &message) == SQLITE_OK else {
                let text = message.map { String(cString: $0) } ?? "unknown"
                sqlite3_free(message)
                throw NSError(domain: "DesktopFixture", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
            }
        }

        try exec("""
        CREATE TABLE record (id INTEGER PRIMARY KEY, amount REAL, type TEXT, date INTEGER, category TEXT, subCategory TEXT, remark TEXT, countInBudget INTEGER, syncUuid TEXT, isDeleted INTEGER);
        CREATE TABLE deposit_bank (id INTEGER PRIMARY KEY, name TEXT, syncUuid TEXT, isDeleted INTEGER);
        CREATE TABLE deposit_record (id INTEGER PRIMARY KEY, bankId INTEGER, bankKey TEXT, startDate INTEGER, amount REAL, years REAL, rate REAL, interest REAL, sortOrder INTEGER, syncUuid TEXT, isDeleted INTEGER);
        CREATE TABLE salary_record (id INTEGER PRIMARY KEY, date INTEGER, baseSalary REAL, overtimePay REAL, oneTimeBonus REAL, socialInsurance REAL, tax REAL, taxRate REAL, taxManual INTEGER, syncUuid TEXT, updatedAt INTEGER, originPlatform TEXT, isDeleted INTEGER);
        CREATE TABLE annual_bonus (id INTEGER PRIMARY KEY, date INTEGER, bonus REAL, tax REAL, taxRate REAL, syncUuid TEXT, isDeleted INTEGER);
        CREATE TABLE budget_item (id INTEGER PRIMARY KEY, name TEXT, amount REAL, syncUuid TEXT, isDeleted INTEGER);
        """)

        let bankID = UUID(uuidString: "dddddddd-dddd-4ddd-8ddd-dddddddddddd")!
        let recordID = UUID(uuidString: "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee")!
        let depositID = UUID(uuidString: "ffffffff-ffff-4fff-8fff-ffffffffffff")!
        let salaryID = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!
        let bonusID = UUID(uuidString: "22222222-3333-4444-8555-666666666666")!
        let budgetID = UUID(uuidString: "33333333-4444-4555-8666-777777777777")!
        let dateMS = Int64(Date(timeIntervalSince1970: 1_767_225_600).timeIntervalSince1970 * 1000)

        try exec("""
        INSERT INTO deposit_bank VALUES (1, '桌面银行', '\(bankID.uuidString)', 0);
        INSERT INTO record VALUES (1, 12.34, '支出', \(dateMS), '餐饮', '三餐', '桌面导入', 1, '\(recordID.uuidString)', 0);
        INSERT INTO deposit_record VALUES (1, 1, '', \(dateMS), 10000, 1, 2, 200, 0, '\(depositID.uuidString)', 0);
        INSERT INTO salary_record VALUES (1, \(dateMS), 20000, 0, 0, 0, 450, 3, 1, '\(salaryID.uuidString)', \(dateMS), 'desktop', 0);
        INSERT INTO annual_bonus VALUES (1, \(dateMS), 5000, 150, 3, '\(bonusID.uuidString)', 0);
        INSERT INTO budget_item VALUES (1, '桌面预算', 1000, '\(budgetID.uuidString)', 0);
        """)

        try DesktopSnapshot.restore(dbURL: dbURL, context: context)
        let records = try context.fetch(FetchDescriptor<RecordItem>())
        let banks = try context.fetch(FetchDescriptor<Bank>())
        let deposits = try context.fetch(FetchDescriptor<DepositRecord>())
        let salaries = try context.fetch(FetchDescriptor<SalaryRecord>())
        let bonuses = try context.fetch(FetchDescriptor<AnnualBonus>())
        let budgets = try context.fetch(FetchDescriptor<BudgetItem>())
        XCTAssertEqual(records.first?.syncID, recordID)
        XCTAssertEqual(banks.first?.syncID, bankID)
        XCTAssertEqual(deposits.first?.bankSyncID, bankID)
        XCTAssertEqual(salaries.first?.syncID, salaryID)
        XCTAssertEqual(bonuses.first?.syncID, bonusID)
        XCTAssertEqual(budgets.first?.syncID, budgetID)
        XCTAssertEqual(deposits.first?.bankName, "桌面银行")
    }

    func testRemoteTombstoneDeletesLocalRecord() throws {
        let localID = UUID(uuidString: "abababab-abab-4bab-8bab-abababababab")!
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        context.insert(RecordItem(
            date: date, amount: 60, type: .expense,
            category: "餐饮", subCategory: "三餐", remark: "墓碑删除",
            syncID: localID,
            updatedAt: date
        ))
        try context.save()

        let remoteContext = try makeEmptyContext()
        var payload = try decode(try SyncSnapshot.makeData(context: remoteContext))
        payload.tombstones = [SyncSnapshot.TombstoneDTO(
            type: "record",
            syncID: localID,
            deletedAt: date.addingTimeInterval(10)
        )]
        let data = try encode(payload)

        _ = try SyncV2Merge.merge(data: data, context: context)
        let records = try context.fetch(FetchDescriptor<RecordItem>())
        XCTAssertTrue(records.isEmpty)
    }

    func testFaceIDEnabledLocksAtStartup() throws {
        let suite = "Record-iOS-faceID-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: AppLockManager.enabledKey)

        let manager = AppLockManager(
            defaults: defaults,
            authenticator: TestBiometricAuthenticator(available: true, succeeds: true)
        )

        XCTAssertTrue(manager.isEnabled)
        XCTAssertTrue(manager.isLocked)
    }

    func testFaceIDEnableAndUnlockFlow() async throws {
        let suite = "Record-iOS-faceID-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let manager = AppLockManager(
            defaults: defaults,
            authenticator: TestBiometricAuthenticator(available: true, succeeds: true)
        )

        XCTAssertFalse(manager.isEnabled)
        let enabled = await manager.enableFaceID()
        XCTAssertTrue(enabled)
        XCTAssertTrue(manager.isEnabled)
        XCTAssertFalse(manager.isLocked)
        XCTAssertTrue(defaults.bool(forKey: AppLockManager.enabledKey))

        manager.lockIfNeeded()
        XCTAssertTrue(manager.isLocked)
        await manager.unlockIfNeeded()
        XCTAssertFalse(manager.isLocked)

        manager.disableFaceID()
        XCTAssertFalse(manager.isEnabled)
        XCTAssertFalse(manager.isLocked)
        XCTAssertFalse(defaults.bool(forKey: AppLockManager.enabledKey))
    }

    func testFaceIDUnavailableKeepsLockDisabled() async throws {
        let suite = "Record-iOS-faceID-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let manager = AppLockManager(
            defaults: defaults,
            authenticator: TestBiometricAuthenticator(available: false, succeeds: true)
        )

        let enabled = await manager.enableFaceID()
        XCTAssertFalse(enabled)
        XCTAssertFalse(manager.isEnabled)
        XCTAssertFalse(manager.isLocked)
        XCTAssertNotNil(manager.errorMessage)
    }

    func testFaceIDFailureDoesNotAutoRetryUntilManualUnlock() async throws {
        let suite = "Record-iOS-faceID-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: AppLockManager.enabledKey)
        let authenticator = CountingBiometricAuthenticator(available: true, succeeds: false)
        let manager = AppLockManager(defaults: defaults, authenticator: authenticator)

        await manager.unlockIfNeeded()
        XCTAssertTrue(manager.isLocked)
        XCTAssertNotNil(manager.errorMessage)
        await manager.unlockIfNeeded()
        XCTAssertEqual(authenticator.calls, 1)

        await manager.unlock()
        XCTAssertEqual(authenticator.calls, 2)
        XCTAssertTrue(manager.isLocked)
    }

    func testManualTaxIsSkippedByAdjustmentsAndBumpsUpdatedAt() throws {
        let context = try makeEmptyContext()
        let janDate = DateComponents(calendar: .current, year: 2026, month: 1, day: 15).date!
        let febDate = DateComponents(calendar: .current, year: 2026, month: 2, day: 15).date!
        let oldUpdatedAt = Date(timeIntervalSince1970: 1_700_000_000)

        let manualJan = SalaryRecord(
            date: janDate,
            baseSalary: 15_000,
            overtimePay: 0,
            oneTimeBonus: 0,
            socialInsurance: 2_000,
            tax: 500,
            taxRate: 3,
            taxManual: true,
            updatedAt: oldUpdatedAt
        )
        let autoFeb = SalaryRecord(
            date: febDate,
            baseSalary: 15_000,
            overtimePay: 0,
            oneTimeBonus: 0,
            socialInsurance: 2_000,
            tax: 999,
            taxRate: 10,
            taxManual: false,
            updatedAt: oldUpdatedAt
        )
        context.insert(manualJan)
        context.insert(autoFeb)
        try context.save()

        let adjustments = salaryTaxAdjustments(salaries: [manualJan, autoFeb], mode: .current)
        XCTAssertEqual(adjustments.count, 1)
        XCTAssertEqual(adjustments.first?.record.id, autoFeb.id)
        // Cumulative taxable for Jan+Feb = (15000-2000-5000)*2 = 16000 -> 16000*0.03 = 480;
        // since Jan manual tax is 500, Feb tax is max(0, 480 - 500) = 0.
        XCTAssertEqual(adjustments.first?.newTax, 0)

        applySalaryTaxAdjustments(adjustments)
        XCTAssertEqual(manualJan.tax, 500)
        XCTAssertEqual(manualJan.updatedAt, oldUpdatedAt)
        XCTAssertEqual(autoFeb.tax, 0)
        XCTAssertGreaterThan(autoFeb.updatedAt ?? .distantPast, oldUpdatedAt)
    }

    func testRecordTemplateStoreSaveAndDelete() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("record-templates-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let store = RecordTemplateStore(fileURL: tempURL)
        XCTAssertTrue(store.templates.isEmpty)

        let template = RecordTemplate(
            title: "咖啡",
            typeRaw: RecordType.expense.rawValue,
            category: "餐饮",
            subCategory: "咖啡",
            amount: 28.5,
            remark: "咖啡",
            countInBudget: true
        )
        store.add(template)
        XCTAssertEqual(store.templates.count, 1)

        let reloaded = RecordTemplateStore(fileURL: tempURL)
        XCTAssertEqual(reloaded.templates.first?.title, "咖啡")
        XCTAssertEqual(reloaded.templates.first?.amount, 28.5)

        reloaded.delete(id: template.id)
        XCTAssertTrue(reloaded.templates.isEmpty)
    }

    func testPrivacyMaskFormatting() {
        XCTAssertEqual(PrivacyMask.amount(123.45, hidden: true), "****")
        XCTAssertEqual(PrivacyMask.signed(123.45, type: .expense, hidden: true), "-****")
        XCTAssertEqual(PrivacyMask.signed(123.45, type: .income, hidden: true), "+****")
        XCTAssertEqual(PrivacyMask.amount(123.45, hidden: false), Money.string(123.45))
    }

    private func decode(_ data: Data) throws -> SyncSnapshot.Payload {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SyncSnapshot.Payload.self, from: data)
    }

    private func encode(_ payload: SyncSnapshot.Payload) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(payload)
    }

    private func makeEmptyContext() throws -> ModelContext {
        let schema = Schema([
            RecordItem.self,
            CategoryItem.self,
            Bank.self,
            DepositRecord.self,
            SalaryRecord.self,
            AnnualBonus.self,
            BudgetItem.self,
        ])
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
    }
}

private struct TestBiometricAuthenticator: BiometricAuthenticating {
    let available: Bool
    let succeeds: Bool

    func canAuthenticate() -> Bool { available }

    func authenticate(reason: String) async -> Result<Void, Error> {
        succeeds ? .success(()) : .failure(NSError(domain: "test", code: 1))
    }
}

private final class CountingBiometricAuthenticator: BiometricAuthenticating {
    let available: Bool
    let succeeds: Bool
    private(set) var calls = 0

    init(available: Bool, succeeds: Bool) {
        self.available = available
        self.succeeds = succeeds
    }

    func canAuthenticate() -> Bool { available }

    func authenticate(reason: String) async -> Result<Void, Error> {
        calls += 1
        return succeeds ? .success(()) : .failure(NSError(domain: "test", code: 1))
    }
}
