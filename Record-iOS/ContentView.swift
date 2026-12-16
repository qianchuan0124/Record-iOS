import Foundation
import os
import PhotosUI
import SwiftUI
import SwiftData
import UIKit
import UniformTypeIdentifiers

enum AppTab: String, CaseIterable, Identifiable {
    case ledger
    case analysis
    case assets
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ledger: L10n.Tab.ledger
        case .analysis: L10n.Tab.analysis
        case .assets: L10n.Tab.assets
        case .settings: L10n.Tab.settings
        }
    }

    var icon: String {
        switch self {
        case .ledger: "list.bullet.rectangle"
        case .analysis: "chart.pie"
        case .assets: "building.columns"
        case .settings: "slider.horizontal.3"
        }
    }
}

private let tabSwitchLogger = Logger(
    subsystem: "com.chuanqianpersonalteam.RecordiOS",
    category: "TabSwitch"
)

private enum TabSwitchTiming {
    private static var startedAt: CFAbsoluteTime = 0
    private static var target: AppTab?

    static func tap(_ tab: AppTab) {
        startedAt = CFAbsoluteTimeGetCurrent()
        target = tab
        tabSwitchLogger.notice("tap \(tab.rawValue, privacy: .public)")
    }

    @discardableResult
    static func changed(_ tab: AppTab) -> Double? {
        guard target == tab else { return nil }
        let elapsed = (CFAbsoluteTimeGetCurrent() - startedAt) * 1000
        tabSwitchLogger.notice("changed \(tab.rawValue, privacy: .public) \(String(format: "%.1f", elapsed), privacy: .public)ms")
        target = nil
        return elapsed
    }

    static func appeared(_ tab: AppTab) {
        tabSwitchLogger.notice("appeared \(tab.rawValue, privacy: .public)")
    }
}

private struct PendingScenePresentation: Identifiable {
    let id = UUID()
    let recordID: UUID?
}

private struct PendingSourceSelection: Identifiable {
    let id = UUID()
    let sources: [SceneRecognitionRecord]
}

struct ContentView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Environment(ToastCenter.self) private var toast
    @Environment(PendingBillStore.self) private var pendingBills
    @Environment(AppRouter.self) private var appRouter
    @Environment(AppLockManager.self) private var appLock
    @State private var sceneRecords = SceneRecognitionRecordStore.shared
    @State private var tab: AppTab = .ledger
    @State private var mountedTabs: Set<AppTab> = Set(AppTab.allCases)
    @State private var isPrewarmingTabs = true
    @State private var launchMilliseconds: Double?
    @State private var lastTabSwitchTab: String = ""
    @State private var lastTabSwitchMilliseconds: Double = 0
    @State private var showEditor = false
    @State private var showMediaPicker = false
    @State private var selectedMediaItems: [PhotosPickerItem] = []
    @State private var autoSync = AutoSyncCoordinator.shared
    @State private var salaryReview = SalaryDuplicateReviewCenter.shared
    @State private var recalcAdjustments: [SalaryTaxAdjustment] = []
    @State private var showRecalcAlert = false
    @State private var pendingScenePresentation: PendingScenePresentation?
    @State private var pendingSourceSelection: PendingSourceSelection?
    @State private var pendingSourcePickerDetent: PresentationDetent = .medium
    @State private var debugShowScene = false
    @State private var sceneRecordsSyncTask: Task<Void, Never>?
    @State private var hasDeferredUnlockWork = false
    @State private var didEvaluateStartupSalary = false
    @State private var isSceneActive = true
    @AppStorage("record.appearance") private var appearance = "system"
    @AppStorage("record.lastPendingNoticeTime") private var lastPendingNoticeTime = 0.0

    var body: some View {
        @Bindable var bindableReview = salaryReview
        return ZStack {
            LedgerView()
                .onAppear { TabSwitchTiming.appeared(.ledger) }
                .opacity(tab == .ledger ? 1 : 0)
                .allowsHitTesting(tab == .ledger)
                .accessibilityHidden(tab != .ledger)
                .zIndex(tab == .ledger ? 1 : 0)

            if mountedTabs.contains(.analysis) || tab == .analysis {
                AnalysisView()
                    .onAppear { TabSwitchTiming.appeared(.analysis) }
                    .opacity(tab == .analysis ? 1 : 0)
                    .allowsHitTesting(tab == .analysis)
                    .accessibilityHidden(tab != .analysis)
                    .zIndex(tab == .analysis ? 1 : 0)
            }

            if mountedTabs.contains(.assets) || tab == .assets {
                AssetsView()
                    .onAppear { TabSwitchTiming.appeared(.assets) }
                    .opacity(tab == .assets ? 1 : 0)
                    .allowsHitTesting(tab == .assets)
                    .accessibilityHidden(tab != .assets)
                    .zIndex(tab == .assets ? 1 : 0)
            }

            if mountedTabs.contains(.settings) || tab == .settings {
                SettingsView()
                    .onAppear { TabSwitchTiming.appeared(.settings) }
                    .opacity(tab == .settings ? 1 : 0)
                    .allowsHitTesting(tab == .settings)
                    .accessibilityHidden(tab != .settings)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .zIndex(tab == .settings ? 1 : 0)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            CustomTabBar(
                selection: $tab,
                onAdd: { showEditor = true }
            )
        }
        .background(Theme.background.ignoresSafeArea())
        .overlay {
            GeometryReader { geo in
                let unprocessed = sceneRecords.unprocessedBillCount
                if unprocessed > 0 || pendingBills.isAnalyzing {
                    PendingBillsFloatingButton(
                        count: unprocessed,
                        isAnalyzing: pendingBills.isAnalyzing,
                        containerSize: geo.size
                    ) {
                        openPendingScene()
                    }
                }
            }
        }
        .overlay { ToastHost() }
        .overlay {
            if isPrewarmingTabs {
                ZStack {
                    Theme.background.ignoresSafeArea()
                    ProgressView()
                        .tint(Theme.brand)
                }
                .zIndex(100)
            }
        }
        .overlay(alignment: .topTrailing) {
            #if DEBUG
            if CommandLine.arguments.contains("-performanceProbe") {
                VStack(alignment: .leading, spacing: 2) {
                    Text(launchMilliseconds.map { String(format: "%.1fms", $0) } ?? "measuring")
                        .accessibilityIdentifier("perf.launch")
                    Text("\(lastTabSwitchTab) \(String(format: "%.1fms", lastTabSwitchMilliseconds))")
                        .accessibilityIdentifier("perf.tab")
                }
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.white)
                .padding(5)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
                .padding(.trailing, 8)
                .padding(.top, 4)
            }
            #endif
        }
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .preferredColorScheme(preferredScheme)
        .blur(radius: shouldShowPrivacyVeil ? 14 : 0)
        .overlay {
            if shouldShowPrivacyVeil {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: shouldShowPrivacyVeil)
        .sensoryFeedback(.selection, trigger: tab)
        .sensoryFeedback(.impact(weight: .light), trigger: showEditor)
        .onChange(of: tab) { _, newTab in
            mountedTabs.insert(newTab)
            if let milliseconds = TabSwitchTiming.changed(newTab) {
                lastTabSwitchTab = newTab.rawValue
                lastTabSwitchMilliseconds = milliseconds
            }
        }
        .sheet(isPresented: $showEditor) {
            RecordEditorView()
        }
        .fullScreenCover(item: $pendingScenePresentation) { presentation in
            if let recordID = presentation.recordID {
                SceneRecordEditorHost(recordID: recordID)
            } else {
                NavigationStack {
                    SceneRecognitionListView()
                }
            }
        }
        .sheet(item: $pendingSourceSelection) { selection in
            PendingSourcePickerSheet(
                sources: selection.sources,
                onSelect: { recordID in
                    pendingSourceSelection = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        presentScene(recordID: recordID)
                    }
                },
                onDelete: { recordID in
                    guard let record = sceneRecords.records.first(where: { $0.id == recordID }) else { return }
                    sceneRecords.delete(record)
                },
                onClose: {
                    pendingSourceSelection = nil
                }
            )
            .presentationDetents([.medium, .large], selection: $pendingSourcePickerDetent)
            .presentationBackground(Theme.background)
            .presentationDragIndicator(.visible)
        }
        .photosPicker(
            isPresented: $showMediaPicker,
            selection: $selectedMediaItems,
            maxSelectionCount: 1,
            matching: .any(of: [.images, .videos]),
            photoLibrary: .shared()
        )
        .fullScreenCover(item: Binding(
            get: { autoSync.pendingConflict },
            set: { autoSync.pendingConflict = $0 }
        )) { report in
            SyncConflictView(report: report, onCancel: {
                autoSync.cancel(context: context, report: report)
            }) { choices in
                autoSync.resolve(choices, report: report, context: context)
            }
        }
        .sheet(item: $bindableReview.pending) { review in
            SalaryDuplicateReviewView(
                review: review,
                onCancel: {
                    salaryReview.pending = nil
                },
                onApply: { choices in
                    try salaryReview.apply(review, choices: choices, context: context)
                    toast.show(L10n.Sync.salaryReviewDone)
                }
            )
        }
        .onChange(of: selectedMediaItems) { _, items in
            guard let item = items.first else { return }
            selectedMediaItems = []
            loadImportMedia(item)
        }
        #if DEBUG
        .task {
            if CommandLine.arguments.contains("-sceneRoot") {
                debugShowScene = true
            }
        }
        .fullScreenCover(isPresented: $debugShowScene) {
            NavigationStack {
                SceneRecognitionListView()
            }
        }
        #endif
        .onChange(of: appRouter.importRequest) { _, request in
            guard request != nil else { return }
            presentImportRequest()
        }
        .onReceive(NotificationCenter.default.publisher(for: .importBillRequested)) { _ in
            presentImportRequest()
        }
        .onReceive(NotificationCenter.default.publisher(for: .sceneReviewRequested)) { _ in
            presentSceneReviewRequest()
        }
        .alert(L10n.Assets.recalcTitle, isPresented: $showRecalcAlert) {
            Button(L10n.Assets.recalcKeep, role: .cancel) {
                SalaryTaxTable.markPreserved()
                recalcAdjustments = []
                toast.show(L10n.Toast.taxPreserved)
                scanDuplicateReviewAfterAlert()
            }
            Button(L10n.Assets.recalcAction) {
                let count = recalcAdjustments.count
                applySalaryTaxAdjustments(recalcAdjustments)
                try? context.save()
                SalaryTaxTable.markPreserved()
                recalcAdjustments = []
                toast.show(L10n.Toast.taxRecalculated(count))
                scanDuplicateReviewAfterAlert()
            }
        } message: {
            Text(L10n.Assets.recalcMessage(recalcAdjustments.count))
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            guard !appLock.isLocked else {
                hasDeferredUnlockWork = true
                return
            }
            checkPendingAfterForeground()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            isSceneActive = false
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            isSceneActive = false
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            isSceneActive = true
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                guard !appLock.isLocked else {
                    hasDeferredUnlockWork = true
                    return
                }
                runForegroundActiveWork()
            }
        }
        .onChange(of: appLock.isLocked) { _, isLocked in
            guard !isLocked, hasDeferredUnlockWork else { return }
            hasDeferredUnlockWork = false
            runForegroundActiveWork()
            evaluateStartupSalaryAndSyncIfNeeded()
        }
        .task {
            await prewarmTabs()
        }
        .task {
            if appLock.isLocked {
                hasDeferredUnlockWork = true
            } else {
                checkPendingAfterForeground()
                PendingImportLog.write("content task import=\(appRouter.importRequest != nil)")
                presentImportRequest()
                presentSceneReviewRequest()

                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !AppEnvironment.isUITesting, !appLock.isLocked else { return }
                    pendingBills.syncWithCloud()
                    await Task.yield()
                    CategoryLearningStore.shared.syncWithCloud()
                    await Task.yield()
                    SceneProfileStore.shared.syncWithCloud()
                    SceneProfileSampleStore.shared.syncWithCloud()
                    prunePendingDuplicates()
                    await ScenePublicProfileService.sync()
                }
            }

            let initialCategories = (try? context.fetch(FetchDescriptor<CategoryItem>())) ?? []
            let initialBanks = (try? context.fetch(FetchDescriptor<Bank>())) ?? []
            CategorySeed.seedIfNeeded(context, existing: initialCategories)
            await Task.yield()
            let categoryRepair = CategoryRepair.runIfNeeded(context: context)
            var didRepairText = !categoryRepair.isEmpty
            let textRepairKey = "legacyTextRepair.v1"
            if !UserDefaults.standard.bool(forKey: textRepairKey) {
                didRepairText = CategoryRepair.repairCorruptedRemarks(context: context) > 0 || didRepairText
                UserDefaults.standard.set(true, forKey: textRepairKey)
            }
            if didRepairText {
                try? context.save()
            }
            _ = SyncIdentityMigrator.migrateIfNeeded(context: context)
            await Task.yield()
            BankSeed.seedIfNeeded(context, existing: initialBanks)
            var currentBanks = (try? context.fetch(FetchDescriptor<Bank>())) ?? initialBanks
            BankSeed.repairDefaultBanksIfNeeded(context, existing: currentBanks)
            currentBanks = (try? context.fetch(FetchDescriptor<Bank>())) ?? currentBanks
            BankSeed.seedFullCatalogIfNeeded(context, existing: currentBanks)
            await Task.yield()
            #if DEBUG
            if CommandLine.arguments.contains("-openMediaPicker") {
                showMediaPicker = true
            }
            if CommandLine.arguments.contains("-seedDemo") {
                DemoSeed.seedIfNeeded(context)
            }
            if CommandLine.arguments.contains("-seedDuplicateReview") {
                DuplicateReviewSeed.seedIfNeeded(context)
            }
            if CommandLine.arguments.contains("-openEditor") {
                showEditor = true
            }
            if CommandLine.arguments.contains("-dark") {
                appearance = "dark"
            }
            if CommandLine.arguments.contains("-light") {
                appearance = "light"
            }
            if let index = CommandLine.arguments.firstIndex(of: "-tab"),
               CommandLine.arguments.indices.contains(index + 1),
               let requested = AppTab(rawValue: CommandLine.arguments[index + 1]) {
                tab = requested
            }
            #endif

            #if DEBUG
            if CommandLine.arguments.contains("-testEnableAutoMerge") {
                UserDefaults.standard.set(true, forKey: "record.sync.autoMerge")
            }
            if let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
                if CommandLine.arguments.contains("-testSyncFolder") {
                    try? SyncFolderService.saveFolder(documents)
                    PendingImportLog.write("test sync folder=ready")
                }
                if CommandLine.arguments.contains("-testSyncBackup") {
                    try? SyncFolderService.saveFolder(documents)
                    if let url = try? SyncFolderService.writeBackup(context: context) {
                        PendingImportLog.write("test sync backup=\(url.lastPathComponent)")
                    }
                }
                if CommandLine.arguments.contains("-testSyncMerge"),
                   let url = SyncFolderService.listBackups().first {
                    try? SyncFolderService.saveFolder(documents)
                    if let report = try? SyncFolderService.merge(from: url, context: context) {
                        PendingImportLog.write("test sync merge inserted=\(report.insertedRecords) updated=\(report.updatedRecords) conflicts=\(report.conflicts.count)")
                    }
                }
                if CommandLine.arguments.contains("-testSyncMergeResolve"),
                   let url = SyncFolderService.listBackups().first {
                    try? SyncFolderService.saveFolder(documents)
                    if let report = try? SyncFolderService.merge(from: url, context: context) {
                        let choices = Dictionary(uniqueKeysWithValues: report.conflicts.map { ($0.id, true) })
                        let applied = (try? SyncV2Merge.applyPlan(choices, report: report, context: context)) ?? 0
                        PendingImportLog.write("test sync merge conflicts=\(report.conflicts.count) applied=\(applied)")
                    }
                }
            }
            #endif

            if appLock.isLocked {
                hasDeferredUnlockWork = true
            } else {
                evaluateStartupSalaryAndSyncIfNeeded()
            }
        }
    }

    private func runForegroundActiveWork() {
        checkPendingAfterForeground()
        pendingBills.syncWithCloud()
        CategoryLearningStore.shared.syncWithCloud()
        SceneProfileStore.shared.syncWithCloud()
        SceneProfileSampleStore.shared.syncWithCloud()
        Task { await ScenePublicProfileService.sync() }
        prunePendingDuplicates()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !appLock.isLocked else { return }
            if !SyncV2Merge.hasStagedMerge {
                SyncFolderService.autoBackupIfNeeded(context: context)
            }
            await autoSync.syncIfNeeded(context: context)
        }
        PendingImportLog.write("scene active import=\(appRouter.importRequest != nil)")
        presentImportRequest()
        presentSceneReviewRequest()
    }

    private func evaluateStartupSalaryAndSyncIfNeeded() {
        guard !didEvaluateStartupSalary else { return }
        didEvaluateStartupSalary = true
        let descriptor = FetchDescriptor<SalaryRecord>(sortBy: [SortDescriptor(\.date)])
        if let salaries = try? context.fetch(descriptor) {
            let mode = PayrollPreferences.load().salaryTaxMonthMode
            if normalizeSalaryTaxRates(salaries: salaries, mode: mode) > 0 {
                try? context.save()
            }
            let adjustments = salaryTaxAdjustments(
                salaries: salaries,
                mode: mode
            )
            #if DEBUG
            let skipPrompt = CommandLine.arguments.contains("-skipTaxRecalcPrompt")
            #else
            let skipPrompt = false
            #endif
            if !skipPrompt, !adjustments.isEmpty, SalaryTaxTable.preservedVersion < SalaryTaxTable.version {
                recalcAdjustments = adjustments
                showRecalcAlert = true
            }
        }

        if !showRecalcAlert {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                guard !showRecalcAlert, !appLock.isLocked else { return }
                SalaryDuplicateReviewCenter.shared.scan(context: context)
            }
        }

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !appLock.isLocked else { return }
            await autoSync.syncIfNeeded(context: context)
        }
    }

    private func scanDuplicateReviewAfterAlert() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard !showRecalcAlert else { return }
            SalaryDuplicateReviewCenter.shared.scan(context: context)
        }
    }

    private func checkPendingAfterForeground() {
        sceneRecordsSyncTask?.cancel()
        sceneRecordsSyncTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, !AppEnvironment.isUITesting else { return }
            await sceneRecords.syncWithCloud()
            notifyNewPendingIfNeeded()
        }
    }

    private func notifyNewPendingIfNeeded() {
        let unprocessed = sceneRecords.records.filter { $0.processedAt == nil }
        guard let newest = unprocessed.map(\.createdAt).max() else { return }
        let lastNotice = Date(timeIntervalSince1970: lastPendingNoticeTime)
        let newRecords = unprocessed.filter { $0.createdAt > lastNotice }
        guard !newRecords.isEmpty else { return }
        lastPendingNoticeTime = newest.timeIntervalSince1970
        let count = newRecords.reduce(0) { $0 + $1.bills.count }
        guard count > 0 else { return }
        if appRouter.suppressPendingNotice {
            return
        }
        toast.show("有 \(count) 笔新账单待处理", duration: 6)
    }

    private func presentImportRequest() {
        guard appRouter.importRequest != nil else { return }
        PendingImportLog.write("shortcut import presented")
        appRouter.consumeImportRequest()
        showMediaPicker = true
    }

    private func presentSceneReviewRequest() {
        guard let requestedID = appRouter.sceneReviewRequest else { return }
        appRouter.consumeSceneReviewRequest()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            defer { appRouter.suppressPendingNotice = false }
            await sceneRecords.syncWithCloud()
            let record = sceneRecords.records.first(where: { $0.id == requestedID })
                ?? sceneRecords.records.first
            guard let record else { return }
            presentScene(recordID: record.id)
        }
    }

    private func prunePendingDuplicates() {
        guard !pendingBills.items.isEmpty else { return }
        let descriptor = FetchDescriptor<RecordItem>()
        let records = (try? context.fetch(descriptor)) ?? []
        pendingBills.removeExisting(records: records)
    }

    private func loadImportMedia(_ item: PhotosPickerItem) {
        Task { @MainActor in
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw BillRecognitionError.unsupportedMedia
                }
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "dat"
                let isVideo = item.supportedContentTypes.contains { $0.conforms(to: .movie) }
                importMedia([ImportedMedia(data: data, fileExtension: ext, isVideo: isVideo)])
            } catch {
                toast.show(error.localizedDescription, style: .error)
            }
        }
    }

    private func importMedia(_ media: [ImportedMedia]) {
        guard !media.isEmpty else { return }
        Task { @MainActor in
            pendingBills.beginAnalyzing()
            defer {
                pendingBills.endAnalyzing()
            }

            var recognizedCount = 0
            for item in media {
                do {
                    let data = item.data
                    let fileExtension = item.fileExtension
                    let url = FileManager.default.temporaryDirectory
                        .appendingPathComponent("pending-import-\(UUID().uuidString).\(fileExtension)")
                    try data.write(to: url, options: .atomic)
                    defer { try? FileManager.default.removeItem(at: url) }

                    let recognized = try await BillVideoRecognizer.shared.recognizeDetailed(videoURL: url)
                    let localItems = recognized.bills
                    let isVideo = item.isVideo || SceneRecordMediaKind.videoExtensions.contains(fileExtension.lowercased())
                    _ = SceneRecognitionRecordStore.shared.record(
                        mediaData: data,
                        fileExtension: fileExtension,
                        mediaKind: isVideo ? .video : .image,
                        source: .mainImport,
                        bills: localItems,
                        lineTexts: recognized.lines
                    )
                    recognizedCount += localItems.count
                    prunePendingDuplicates()
                } catch {
                    toast.show(error.localizedDescription, style: .error)
                }
            }

            pendingBills.endAnalyzing()
            if recognizedCount == 0 {
                toast.show(L10n.Pending.parseEmpty, style: .error)
            } else {
                toast.show(L10n.Pending.count(recognizedCount))
            }
        }
    }

    private func openPendingScene() {
        let sources = sceneRecords.records.filter { $0.processedAt == nil }
        if sources.count > 1 {
            pendingSourceSelection = PendingSourceSelection(sources: sources)
            return
        }
        presentScene(recordID: sources.first?.id)
    }

    private func prewarmTabs() async {
        let shouldPrewarm = !AppEnvironment.isUITesting
            || CommandLine.arguments.contains("-performanceProbe")
        guard shouldPrewarm, !CommandLine.arguments.contains("-tab") else {
            finishPrewarm()
            return
        }

        for tab in [AppTab.analysis, .assets] {
            self.tab = tab
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(120))
        }
        self.tab = .settings
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(300))
        self.tab = .ledger
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(80))
        finishPrewarm()
    }

    private func finishPrewarm() {
        isPrewarmingTabs = false
        AppLaunchTiming.markFirstFrame()
        launchMilliseconds = AppLaunchTiming.elapsedMilliseconds
    }

    private func presentScene(recordID: UUID?) {
        pendingScenePresentation = PendingScenePresentation(recordID: recordID)
    }

    private var shouldShowPrivacyVeil: Bool {
        !isSceneActive && !appLock.isLocked
    }

    private var preferredScheme: ColorScheme? {
        switch appearance {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }
}

private struct CustomTabBar: View {
    @Binding var selection: AppTab
    let onAdd: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            tabButton(.ledger)
            tabButton(.analysis)
            addButton
            tabButton(.assets)
            tabButton(.settings)
        }
        .padding(.top, 9)
        .padding(.bottom, 5)
        .background {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(Theme.border)
                        .frame(height: 0.5)
                }
                .ignoresSafeArea(edges: .bottom)
        }
    }

    private func tabButton(_ item: AppTab) -> some View {
        Button {
            TabSwitchTiming.tap(item)
            selection = item
        } label: {
            VStack(spacing: 3) {
                Image(systemName: item.icon)
                    .font(.system(size: 22, weight: .regular))
                    .frame(height: 25)
                Text(item.title)
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(selection == item ? Theme.brand : Theme.text3)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("tab.\(item.rawValue)")
    }

    private var addButton: some View {
        Button(action: onAdd) {
            Image(systemName: "plus")
                .font(.system(size: 23, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 54, height: 54)
                .background(Theme.brandGradient, in: Circle())
                .shadow(color: Theme.brand.opacity(0.32), radius: 10, y: 6)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .frame(height: 40)
        .offset(y: -17)
        .zIndex(1)
        .accessibilityLabel(L10n.Tab.addRecord)
        .accessibilityIdentifier("tab.addRecord")
    }
}

private struct PendingSourcePickerSheet: View {
    let onSelect: (UUID) -> Void
    let onDelete: (UUID) -> Void
    let onClose: () -> Void

    @State private var sources: [SceneRecognitionRecord]

    init(
        sources: [SceneRecognitionRecord],
        onSelect: @escaping (UUID) -> Void,
        onDelete: @escaping (UUID) -> Void,
        onClose: @escaping () -> Void
    ) {
        _sources = State(initialValue: sources)
        self.onSelect = onSelect
        self.onDelete = onDelete
        self.onClose = onClose
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text("共 \(sources.count) 条待处理记录")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.text3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 4)

                List {
                    ForEach(Array(sources.enumerated()), id: \.element.id) { index, source in
                        Button {
                            onSelect(source.id)
                        } label: {
                            sourceRow(source, isNewest: index == 0)
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                delete(source)
                            } label: {
                                Image(systemName: "trash")
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
            .background(Theme.background)
            .navigationTitle(L10n.Pending.sourceTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L10n.Common.close, action: onClose)
                }
            }
        }
    }

    private func delete(_ source: SceneRecognitionRecord) {
        onDelete(source.id)
        withAnimation(.easeInOut(duration: 0.2)) {
            sources.removeAll { $0.id == source.id }
        }
        if sources.isEmpty {
            onClose()
        }
    }

    private func sourceRow(_ source: SceneRecognitionRecord, isNewest: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: source.mediaKind == .video ? "video.fill" : "photo.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.brand)
                .frame(width: 36, height: 36)
                .background(Theme.brandSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(source.source.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    if isNewest {
                        Text("最新")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.brand)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.brandSoft, in: Capsule())
                    }
                }

                Text("\(source.createdAt.formatted(date: .numeric, time: .shortened)) · \(source.bills.count) 笔")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.text3)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.text3)
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        }
        .contentShape(Rectangle())
    }
}

private struct ImportedMedia {
    let data: Data
    let fileExtension: String
    let isVideo: Bool
}

#Preview {
    ContentView()
        .environment(ToastCenter())
        .environment(PendingBillStore.shared)
        .environment(AppRouter.shared)
        .environment(AppLockManager.shared)
        .modelContainer(for: [RecordItem.self, CategoryItem.self, Bank.self, DepositRecord.self, SalaryRecord.self, AnnualBonus.self, BudgetItem.self], inMemory: true)
}
