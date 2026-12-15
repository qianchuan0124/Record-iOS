import XCTest

final class RecordiOSUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    override func tearDownWithError() throws {
        app.terminate()
        app = nil
    }

    private func launch(_ arguments: [String]) {
        app.launchArguments = ["-uiTest", "-skipTaxRecalcPrompt"] + arguments
        app.launch()
    }

    func testDuplicateReviewCanMergeAllAndApply() {
        launch(["-seedDuplicateReview"])
        XCTAssertTrue(
            app.staticTexts["发现重复数据"].waitForExistence(timeout: 10),
            "重复审核弹窗未出现"
        )

        let mergeAll = app.buttons["全部合并"]
        XCTAssertTrue(mergeAll.waitForExistence(timeout: 3))
        mergeAll.tap()

        let apply = app.buttons["应用"]
        XCTAssertTrue(apply.waitForExistence(timeout: 3))
        apply.tap()

        XCTAssertFalse(
            app.staticTexts["发现重复数据"].waitForExistence(timeout: 3),
            "应用后重复审核弹窗未关闭"
        )
    }

    func testDuplicateReviewCanKeepAllAndApply() {
        launch(["-seedDuplicateReview"])
        XCTAssertTrue(
            app.staticTexts["发现重复数据"].waitForExistence(timeout: 10),
            "重复审核弹窗未出现"
        )

        let keepAll = app.buttons["保留全部"]
        XCTAssertTrue(keepAll.waitForExistence(timeout: 3))
        keepAll.tap()

        let apply = app.buttons["应用"]
        XCTAssertTrue(apply.waitForExistence(timeout: 3))
        apply.tap()

        XCTAssertFalse(
            app.staticTexts["发现重复数据"].waitForExistence(timeout: 3),
            "应用后重复审核弹窗未关闭"
        )
    }
    func testLedgerCanAddRecord() {
        launch(["-tab", "ledger"])

        let add = app.buttons["tab.addRecord"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        add.tap()

        XCTAssertTrue(
            app.navigationBars["记一笔"].waitForExistence(timeout: 5),
            "新增账单页未出现"
        )
        let amount = app.textFields["editor.amount"].firstMatch
        XCTAssertTrue(amount.waitForExistence(timeout: 3))
        amount.tap()
        amount.typeText("12.34")

        let save = app.buttons["editor.save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 3))
        XCTAssertTrue(save.isEnabled)
        save.tap()

        XCTAssertTrue(
            app.staticTexts["已添加账单"].waitForExistence(timeout: 5),
            "新增账单后未出现成功提示"
        )
    }

    func testLedgerPreservesMonthAndFilterAcrossTabs() {
        launch(["-seedDemo"])

        let calendar = Calendar.current
        let currentMonth = try! XCTUnwrap(calendar.date(from: calendar.dateComponents([.year, .month], from: Date())))
        let previousMonth = try! XCTUnwrap(calendar.date(byAdding: .month, value: -1, to: currentMonth))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月"
        let previousTitle = formatter.string(from: previousMonth)

        let monthPicker = app.buttons["ledger.monthPicker"].firstMatch
        XCTAssertTrue(monthPicker.waitForExistence(timeout: 8))
        monthPicker.tap()
        let previousButton = app.buttons["ledger.month.\(Int(previousMonth.timeIntervalSince1970))"].firstMatch
        XCTAssertTrue(previousButton.waitForExistence(timeout: 3))
        previousButton.tap()
        XCTAssertTrue(app.staticTexts[previousTitle].waitForExistence(timeout: 3))

        let filterButton = app.buttons["ledger.filter"].firstMatch
        XCTAssertTrue(filterButton.waitForExistence(timeout: 3))
        filterButton.tap()
        XCTAssertTrue(app.navigationBars["筛选"].waitForExistence(timeout: 3))
        app.buttons["支出"].firstMatch.tap()
        let apply = app.buttons.matching(NSPredicate(format: "label CONTAINS '查看'")).firstMatch
        XCTAssertTrue(apply.waitForExistence(timeout: 3))
        apply.tap()
        XCTAssertTrue(app.staticTexts["支出"].firstMatch.waitForExistence(timeout: 3))

        app.buttons["tab.assets"].tap()
        app.buttons["tab.ledger"].tap()

        XCTAssertTrue(app.staticTexts[previousTitle].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["支出"].firstMatch.waitForExistence(timeout: 3))
    }

    func testAnalysisAndAssetsKeepSubpageAndYearAcrossTabs() {
        launch(["-seedDemo"])

        let analysisTab = app.buttons["tab.analysis"].firstMatch
        XCTAssertTrue(analysisTab.waitForExistence(timeout: 8))
        analysisTab.tap()

        let currentYear = Calendar.current.component(.year, from: Date())
        let previousYear = currentYear - 1
        let previousYearLabel = "\(previousYear)年"

        let yearly = app.buttons["年度"].firstMatch
        XCTAssertTrue(yearly.waitForExistence(timeout: 8), "分析页年度入口未出现")
        yearly.tap()
        XCTAssertTrue(yearly.isSelected)
        XCTAssertTrue(app.staticTexts["近5年收支"].waitForExistence(timeout: 3))

        let analysisYear = app.buttons["analysis.yearPicker"].firstMatch
        XCTAssertTrue(analysisYear.waitForExistence(timeout: 3), "分析页年份按钮未出现")
        analysisYear.tap()
        let analysisWheel = app.pickerWheels.firstMatch
        XCTAssertTrue(analysisWheel.waitForExistence(timeout: 3), "分析页年份选择器未出现")
        analysisWheel.adjust(toPickerWheelValue: previousYearLabel)
        app.buttons["完成"].tap()
        let selectedAnalysisYear = app.buttons["analysis.yearPicker"].firstMatch
        XCTAssertTrue(selectedAnalysisYear.waitForExistence(timeout: 3))
        XCTAssertEqual(selectedAnalysisYear.label, "\(previousYear)")

        app.buttons["tab.assets"].tap()
        let salary = app.buttons["工资"].firstMatch
        XCTAssertTrue(salary.waitForExistence(timeout: 5), "资产页薪酬入口未出现")
        salary.tap()
        XCTAssertTrue(salary.isSelected)
        XCTAssertTrue(app.staticTexts["薪酬记录"].waitForExistence(timeout: 3))

        let assetsYear = app.buttons["assets.payrollYearPicker"].firstMatch
        XCTAssertTrue(assetsYear.waitForExistence(timeout: 3), "资产页年份按钮未出现")
        assetsYear.tap()
        let assetsWheel = app.pickerWheels.firstMatch
        XCTAssertTrue(assetsWheel.waitForExistence(timeout: 3), "资产页年份选择器未出现")
        assetsWheel.adjust(toPickerWheelValue: previousYearLabel)
        app.buttons["完成"].tap()
        let selectedAssetsYear = app.buttons["assets.payrollYearPicker"].firstMatch
        XCTAssertTrue(selectedAssetsYear.waitForExistence(timeout: 3))
        XCTAssertEqual(selectedAssetsYear.label, previousYearLabel)

        app.buttons["tab.analysis"].tap()
        XCTAssertTrue(yearly.isSelected)
        XCTAssertTrue(app.staticTexts["近5年收支"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons["analysis.yearPicker"].firstMatch.label, "\(previousYear)")

        app.buttons["tab.assets"].tap()
        XCTAssertTrue(salary.isSelected)
        XCTAssertTrue(app.staticTexts["薪酬记录"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons["assets.payrollYearPicker"].firstMatch.label, previousYearLabel)
    }

    func testDepositEditorCanAddDeposit() {
        launch(["-tab", "assets", "-openDepositEditor"])

        XCTAssertTrue(
            app.navigationBars["新增存款"].waitForExistence(timeout: 8),
            "新增存款页未出现"
        )
        let amount = app.textFields["assets.deposit.amount"].firstMatch
        XCTAssertTrue(amount.waitForExistence(timeout: 3))
        amount.tap()
        amount.typeText("1000")

        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 2), "金额输入键盘未出现")
        let done = app.buttons["完成"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 2), "键盘完成按钮未出现")
        done.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), "点击完成后键盘未收起")

        let save = app.buttons["assets.deposit.save.toolbar"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 3))
        XCTAssertTrue(save.isEnabled)
        save.tap()

        XCTAssertTrue(
            app.staticTexts["已添加存款"].waitForExistence(timeout: 5),
            "新增存款后未出现成功提示"
        )
    }

    func testBankEditorCanAddCustomBank() {
        launch(["-tab", "assets", "-openBanks", "-openAddBank"])

        XCTAssertTrue(
            app.navigationBars["增加自定义银行"].waitForExistence(timeout: 8),
            "新增银行页未出现"
        )
        let nameField = app.textFields["bank.name"].firstMatch
        XCTAssertTrue(nameField.waitForExistence(timeout: 3))
        nameField.tap()
        nameField.typeText("UITestBank")

        let save = app.buttons["bank.save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 3))
        save.tap()

        XCTAssertTrue(
            app.staticTexts["已添加银行"].waitForExistence(timeout: 5),
            "新增银行后未出现成功提示"
        )
    }

    func testImportDataCanImportExcelFixture() {
        launch(["-tab", "settings", "-openData", "-testExcelFixture"])

        XCTAssertTrue(
            app.alerts["导入 Excel？"].waitForExistence(timeout: 10),
            "Excel 导入预览未出现"
        )
        let merge = app.buttons["合并导入"].firstMatch
        XCTAssertTrue(merge.waitForExistence(timeout: 3))
        merge.tap()

        XCTAssertTrue(
            app.staticTexts["已导入账单 1 条、工资 0 条、年终奖 0 条、存款 0 条、预算 0 项、分类 0 项、银行 0 家。"].waitForExistence(timeout: 5),
            "Excel 导入结果未出现"
        )
    }

    func testSyncBackupKeepsVersionPickerOpen() {
        launch(["-tab", "settings", "-openSync", "-useLocalFolder", "-openSyncPicker"])

        let picker = app.navigationBars["选择要同步到的版本"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "同步版本选择页未出现")

        let backup = app.buttons["备份本机数据到云端"].firstMatch
        XCTAssertTrue(backup.waitForExistence(timeout: 5), "版本选择页备份按钮未出现")
        backup.tap()

        XCTAssertTrue(
            app.staticTexts["备份完成"].waitForExistence(timeout: 8),
            "备份完成后未出现 Toast 提示"
        )
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "备份完成后不应退出版本选择页")
        XCTAssertTrue(
            app.buttons["备份本机数据到云端"].firstMatch.waitForExistence(timeout: 8),
            "备份完成后版本选择页应仍可操作"
        )
    }

    func testLaunchPerformanceUnderTwoSeconds() {
        launch(["-performanceProbe"])
        waitForLaunchMeasurement()

        let launch = app.staticTexts["perf.launch"]
        let milliseconds = try! XCTUnwrap(parseMilliseconds(launch.label))
        print("PERF launch \(milliseconds)ms")
        XCTAssertGreaterThan(milliseconds, 0, "启动计时无效")
        XCTAssertLessThan(milliseconds, 2_000, "启动耗时超过 2 秒")
    }

    func testFirstTabSwitchUnderTwentyMilliseconds() {
        launch(["-performanceProbe"])
        waitForLaunchMeasurement()

        for tab in ["analysis", "assets", "settings"] {
            let button = app.buttons["tab.\(tab)"].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 8), "\(tab) Tab 未出现")
            button.tap()

            let probe = app.staticTexts["perf.tab"]
            let predicate = NSPredicate(format: "label BEGINSWITH %@", tab)
            let expectation = XCTNSPredicateExpectation(predicate: predicate, object: probe)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed)
            let milliseconds = try! XCTUnwrap(parseMilliseconds(probe.label))
            print("PERF tab \(tab) \(milliseconds)ms")
            XCTAssertGreaterThan(milliseconds, 0, "\(tab) 切换计时无效")
            XCTAssertLessThan(milliseconds, 20, "\(tab) 首次切换超过 20ms")
        }
    }

    private func waitForLaunchMeasurement() {
        let launch = app.staticTexts["perf.launch"]
        XCTAssertTrue(launch.waitForExistence(timeout: 10), "启动耗时探针未出现")
        let measured = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label ENDSWITH 'ms'"),
            object: launch
        )
        XCTAssertEqual(XCTWaiter.wait(for: [measured], timeout: 10), .completed, "启动计时未完成")
    }

    private func parseMilliseconds(_ label: String) -> Double? {
        Double(label.replacingOccurrences(of: "ms", with: "").split(separator: " ").last.map(String.init) ?? "")
    }

}
