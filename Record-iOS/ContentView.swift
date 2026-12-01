import PhotosUI
import SwiftUI
import SwiftData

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
    @Query private var categories: [CategoryItem]
    @Query private var banks: [Bank]
    @State private var tab: AppTab = .ledger
    @State private var showEditor = false
    @State private var showPendingBills = false
    @State private var showMediaPicker = false
    @State private var selectedMedia: [PhotosPickerItem] = []
    @State private var isImporting = false
    @State private var importProgress = ""
    @State private var recalcAdjustments: [SalaryTaxAdjustment] = []
    @State private var showRecalcAlert = false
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
            CustomTabBar(selection: $tab) {
                showEditor = true
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .overlay {
            if isImporting {
                Color.black.opacity(0.16)
                    .ignoresSafeArea()
                    .overlay {
                        VStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.large)
                            if !importProgress.isEmpty {
                                Text(importProgress)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(Theme.text2)
                            }
                        }
                        .padding(22)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if pendingBills.hasPending {
                pendingBillsButton
            }
        }
        .overlay {
            if showPendingBills {
                PendingBillsFloatingWindow(items: pendingBills.items) {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showPendingBills = false
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .zIndex(20)
            }
        }
        .overlay { ToastHost() }
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .preferredColorScheme(preferredScheme)
        .sheet(isPresented: $showEditor) {
            RecordEditorView()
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
        .onChange(of: appRouter.importRequest) { _, request in
            guard request != nil else { return }
            presentImportRequest()
        }
        .onReceive(NotificationCenter.default.publisher(for: .importBillRequested)) { _ in
            presentImportRequest()
        }
        .onReceive(NotificationCenter.default.publisher(for: .pendingReviewRequested)) { _ in
            presentPendingReviewRequest()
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
        .onChange(of: tab) { _, newTab in
            if newTab != .ledger, showPendingBills {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showPendingBills = false
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                pendingBills.syncWithCloud()
                CategoryLearningStore.shared.syncWithCloud()
                prunePendingDuplicates()
                SyncFolderService.autoBackupIfNeeded(context: context)
                PendingImportLog.write("scene active import=\(appRouter.importRequest != nil)")
                presentImportRequest()
            }
        }
        .task {
            pendingBills.syncWithCloud()
            CategoryLearningStore.shared.syncWithCloud()
            prunePendingDuplicates()
            PendingImportLog.write("content task import=\(appRouter.importRequest != nil)")
            presentImportRequest()
            presentPendingReviewRequest()
            CategorySeed.seedIfNeeded(context, existing: categories)
            BankSeed.seedIfNeeded(context, existing: banks)
            var currentBanks = (try? context.fetch(FetchDescriptor<Bank>())) ?? banks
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
            if CommandLine.arguments.contains("-openPending") {
                showPendingBills = true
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

    private func presentPendingReviewRequest() {
        guard appRouter.pendingReviewRequest != nil else { return }
        appRouter.consumePendingReviewRequest()
        guard pendingBills.hasPending else { return }
        tab = .ledger
        withAnimation(.easeInOut(duration: 0.18)) {
            showPendingBills = true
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
            isImporting = true
            defer {
                isImporting = false
                importProgress = ""
                selectedMedia = []
            }

            var recognizedCount = 0
            for (index, item) in items.enumerated() {
                importProgress = L10n.Pending.importing("\(index + 1)/\(items.count)")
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
                    importProgress = L10n.Pending.aiCorrecting
                    let corrected = await AIClassificationService.shared.correct(recognized.bills, lines: recognized.lines)
                    recognizedCount += corrected.count
                    pendingBills.add(corrected)
                    prunePendingDuplicates()
                } catch {
                    toast.show(error.localizedDescription, style: .error)
                }
            }

            if recognizedCount == 0 {
                toast.show(L10n.Pending.parseEmpty, style: .error)
            } else if pendingBills.hasPending {
                tab = .ledger
                withAnimation(.easeInOut(duration: 0.18)) {
                    showPendingBills = true
                }
            } else {
                toast.show(L10n.Pending.noNew)
            }
        }
    }

    private var pendingBillsButton: some View {
        Button {
            prunePendingDuplicates()
            tab = .ledger
            withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) {
                showPendingBills = true
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "tray.and.arrow.down.fill")
                Text(L10n.Pending.count(pendingBills.count))
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(Theme.brandGradient, in: Capsule())
            .shadow(color: .black.opacity(0.18), radius: 10, y: 5)
        }
        .buttonStyle(.plain)
        .padding(.trailing, 16)
        .padding(.bottom, 78)
        .transition(.scale.combined(with: .opacity))
        .animation(.easeInOut(duration: 0.2), value: pendingBills.count)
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
