import PhotosUI
import SwiftUI
import SwiftData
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

struct ContentView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Environment(ToastCenter.self) private var toast
    @Environment(PendingBillStore.self) private var pendingBills
    @Environment(AppRouter.self) private var appRouter
    @State private var sceneRecords = SceneRecognitionRecordStore.shared
    @State private var tab: AppTab = .ledger
    @State private var showEditor = false
    @State private var showMediaPicker = false
    @State private var selectedMedia: [PhotosPickerItem] = []
    @State private var recalcAdjustments: [SalaryTaxAdjustment] = []
    @State private var showRecalcAlert = false
    @State private var showSceneFromPending = false
    @State private var pendingSceneRecordID: UUID?
    @State private var pendingSceneSources: [SceneRecognitionRecord] = []
    @State private var showPendingSourcePicker = false
    @State private var debugShowScene = false
    @AppStorage("record.appearance") private var appearance = "system"

    var body: some View {
        ZStack {
            Group {
                switch tab {
                case .ledger: LedgerView()
                case .analysis: AnalysisView()
                case .assets: AssetsView()
                case .settings: SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .preferredColorScheme(preferredScheme)
        .sheet(isPresented: $showEditor) {
            RecordEditorView()
        }
        .fullScreenCover(isPresented: $showSceneFromPending) {
            NavigationStack {
                SceneRecognitionListView(initialRecordID: pendingSceneRecordID)
            }
        }
        .confirmationDialog(
            L10n.Pending.sourceTitle,
            isPresented: $showPendingSourcePicker,
            titleVisibility: .visible
        ) {
            ForEach(pendingSceneSources) { source in
                Button(pendingSourceLabel(source)) {
                    presentScene(recordID: source.id)
                }
            }
            Button(L10n.Common.cancel, role: .cancel) {}
        }
        .photosPicker(
            isPresented: $showMediaPicker,
            selection: $selectedMedia,
            maxSelectionCount: 20,
            selectionBehavior: .ordered,
            matching: .any(of: [.images, .videos]),
            photoLibrary: .shared()
        )
        .onChange(of: selectedMedia) { _, items in
            importMedia(items)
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
            }
            Button(L10n.Assets.recalcAction) {
                let count = recalcAdjustments.count
                applySalaryTaxAdjustments(recalcAdjustments)
                try? context.save()
                SalaryTaxTable.markPreserved()
                recalcAdjustments = []
                toast.show(L10n.Toast.taxRecalculated(count))
            }
        } message: {
            Text(L10n.Assets.recalcMessage(recalcAdjustments.count))
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                pendingBills.syncWithCloud()
                CategoryLearningStore.shared.syncWithCloud()
                SceneProfileStore.shared.syncWithCloud()
                SceneProfileSampleStore.shared.syncWithCloud()
                Task { await ScenePublicProfileService.sync() }
                prunePendingDuplicates()
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    SyncFolderService.autoBackupIfNeeded(context: context)
                }
                PendingImportLog.write("scene active import=\(appRouter.importRequest != nil)")
                presentImportRequest()
                presentSceneReviewRequest()
            }
        }
        .task {
            pendingBills.syncWithCloud()
            await Task.yield()
            CategoryLearningStore.shared.syncWithCloud()
            await Task.yield()
            SceneProfileStore.shared.syncWithCloud()
            SceneProfileSampleStore.shared.syncWithCloud()
            Task { await ScenePublicProfileService.sync() }
            prunePendingDuplicates()
            PendingImportLog.write("content task import=\(appRouter.importRequest != nil)")
            presentImportRequest()
            presentSceneReviewRequest()
            let initialCategories = (try? context.fetch(FetchDescriptor<CategoryItem>())) ?? []
            let initialBanks = (try? context.fetch(FetchDescriptor<Bank>())) ?? []
            CategorySeed.seedIfNeeded(context, existing: initialCategories)
            BankSeed.seedIfNeeded(context, existing: initialBanks)
            var currentBanks = (try? context.fetch(FetchDescriptor<Bank>())) ?? initialBanks
            BankSeed.repairDefaultBanksIfNeeded(context, existing: currentBanks)
            currentBanks = (try? context.fetch(FetchDescriptor<Bank>())) ?? currentBanks
            BankSeed.seedFullCatalogIfNeeded(context, existing: currentBanks)
            #if DEBUG
            if CommandLine.arguments.contains("-openMediaPicker") {
                showMediaPicker = true
            }
            if CommandLine.arguments.contains("-seedDemo") {
                DemoSeed.seedIfNeeded(context)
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
        }
    }

    private func presentImportRequest() {
        guard appRouter.importRequest != nil else { return }
        PendingImportLog.write("shortcut import presented")
        appRouter.consumeImportRequest()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            showMediaPicker = true
        }
    }

    private func presentSceneReviewRequest() {
        guard let recordID = appRouter.sceneReviewRequest else { return }
        appRouter.consumeSceneReviewRequest()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            presentScene(recordID: recordID)
        }
    }

    private func prunePendingDuplicates() {
        let descriptor = FetchDescriptor<RecordItem>()
        let records = (try? context.fetch(descriptor)) ?? []
        pendingBills.removeExisting(records: records)
    }

    private func importMedia(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task { @MainActor in
            pendingBills.beginAnalyzing()
            defer {
                pendingBills.endAnalyzing()
                selectedMedia = []
            }

            var recognizedCount = 0
            for item in items {
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else {
                        continue
                    }
                    let fileExtension = item.supportedContentTypes.first?.preferredFilenameExtension ?? "dat"
                    let url = FileManager.default.temporaryDirectory
                        .appendingPathComponent("pending-import-\(UUID().uuidString).\(fileExtension)")
                    try data.write(to: url, options: .atomic)
                    defer { try? FileManager.default.removeItem(at: url) }

                    let recognized = try await BillVideoRecognizer.shared.recognizeDetailed(videoURL: url)
                    let localItems = recognized.bills
                    let isVideoType = item.supportedContentTypes.contains { $0.conforms(to: .movie) }
                    let isVideo = isVideoType || SceneRecordMediaKind.videoExtensions.contains(fileExtension.lowercased())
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
            pendingSceneSources = sources
            showPendingSourcePicker = true
            return
        }
        presentScene(recordID: sources.first?.id)
    }

    private func presentScene(recordID: UUID?) {
        pendingSceneRecordID = recordID
        showSceneFromPending = true
    }

    private func pendingSourceLabel(_ source: SceneRecognitionRecord) -> String {
        "\(source.source.title) · \(source.createdAt.formatted(date: .numeric, time: .shortened)) · \(source.bills.count) 笔"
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
    }
}

#Preview {
    ContentView()
        .environment(ToastCenter())
        .environment(PendingBillStore.shared)
        .environment(AppRouter.shared)
        .modelContainer(for: [RecordItem.self, CategoryItem.self, Bank.self, DepositRecord.self, SalaryRecord.self, AnnualBonus.self, BudgetItem.self], inMemory: true)
}
