import AVKit
import PhotosUI
import UniformTypeIdentifiers
import SwiftData
import SwiftUI
import UIKit

private struct SceneEditorContext: Identifiable {
    let id = UUID()
    let profile: SceneRecognitionProfile
    let lines: [OCRLine]
    let fallbackDate: Date
    let mediaURL: URL?
    let mediaKind: SceneRecordMediaKind
    let recordID: UUID?
    let initialBills: [PendingBill]
    let initialIgnored: [SceneIgnoredLine]
    let lastAIInstruction: String
    let lastAIBills: [PendingBill]
}


struct SceneRecognitionListView: View {
    @Environment(ToastCenter.self) private var toast
    @State private var store = SceneProfileStore.shared
    @State private var recordStore = SceneRecognitionRecordStore.shared
    @State private var showPicker = false
    @State private var selectedSamples: [PhotosPickerItem] = []
    @State private var processing = false
    @State private var processingText = ""
    @State private var editorContext: SceneEditorContext?
    @State private var syncingRemote = false
    @State private var didAutoSync = false
    @AppStorage("scene.profile.autoSync") private var autoSync = true

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                header
                remoteBar
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 8)

            recentList
        }
        .background(Theme.background.ignoresSafeArea())
        .pushedPageChrome(title: L10n.Scene.listTitle)
        .photosPicker(
            isPresented: $showPicker,
            selection: $selectedSamples,
            maxSelectionCount: 1,
            matching: .any(of: [.images, .videos]),
            photoLibrary: .shared()
        )
        .onChange(of: selectedSamples) { _, items in
            guard let item = items.first else { return }
            loadSample(item)
        }
        .task {
            guard autoSync, !didAutoSync else { return }
            didAutoSync = true
            syncRemote(silent: true)
        }
        #if DEBUG
        .task {
            guard CommandLine.arguments.contains("-openFirstRecord") else { return }
            try? await Task.sleep(for: .milliseconds(600))
            if let record = recordStore.records.first {
                openRecord(record)
            }
        }
        #endif
        .sheet(item: $editorContext) { context in
            SceneProfileEditorView(
                profile: context.profile,
                lines: context.lines,
                fallbackDate: context.fallbackDate,
                mediaURL: context.mediaURL,
                mediaKind: context.mediaKind,
                recordID: context.recordID,
                initialBills: context.initialBills,
                initialIgnored: context.initialIgnored,
                lastAIInstruction: context.lastAIInstruction,
                lastAIBills: context.lastAIBills
            ) { saved, bills, ignored in
                store.upsert(saved)
                SceneProfileSampleStore.shared.save(
                    profileID: saved.id,
                    lines: context.lines,
                    fallbackDate: context.fallbackDate
                )
                if let recordID = context.recordID {
                    recordStore.update(
                        recordID: recordID,
                        bills: bills,
                        ignored: ignored,
                        profileName: saved.name,
                        profile: saved
                    )
                    recordStore.markProcessed(recordID: recordID)
                }
                toast.show(L10n.Scene.saved)
                editorContext = nil
            }
        }
        .overlay {
            if processing {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .overlay {
                        VStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.large)
                            Text(processingText)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.text2)
                        }
                        .padding(22)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
            }
        }
    }

    private var recentList: some View {
        List {
            if !recordStore.records.isEmpty {
                Section {
                    ForEach(recordStore.records) { record in
                        SceneRecordRow(
                            record: record,
                            mediaURL: recordStore.mediaURL(for: record)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            openRecord(record)
                        }
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                deleteRecord(record)
                            } label: {
                                Image(systemName: "trash")
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("最近识别")
                            .font(AppFont.smallMedium)
                            .foregroundStyle(Theme.text3)
                        Spacer()
                        Text("\(recordStore.records.count) 条")
                            .font(AppFont.small)
                            .foregroundStyle(Theme.text3)
                    }
                    .textCase(nil)
                }
            }

            Section {
                Color.clear
                    .frame(height: 76)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(.compact)
        .contentMargins(.top, 0, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "viewfinder")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Theme.brand)
                    .frame(width: 42, height: 42)
                    .background(Theme.brandSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.Scene.subtitle)
                        .font(AppFont.important)
                    Text(L10n.Scene.entryHint)
                        .font(AppFont.small)
                        .foregroundStyle(Theme.text3)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                Button {
                    showPicker = true
                } label: {
                    Label(L10n.Scene.pickSample, systemImage: "photo.on.rectangle")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(Theme.brandGradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(processing)
            }
        }
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        }
    }

    private var remoteBar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.Scene.remoteTitle)
                    .font(AppFont.smallMedium)
                    .foregroundStyle(Theme.text3)
                Spacer()
                if syncingRemote {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                Text(ScenePublicConfigCatalog.sources.map(\.title).joined(separator: " · "))
                    .font(AppFont.small)
                    .foregroundStyle(Theme.text3)
                    .lineLimit(1)

                Spacer(minLength: 6)

                Button {
                    syncRemote()
                } label: {
                    Text(syncingRemote ? L10n.Scene.remoteSyncing : L10n.Scene.remoteSync)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 64, height: 30)
                        .background(Theme.brandGradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(syncingRemote)
            }

            Toggle(L10n.Scene.remoteAutoSync, isOn: $autoSync)
                .font(AppFont.small)
                .tint(Theme.brand)
                .padding(.top, 2)
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        }
    }

    private func syncRemote(silent: Bool = false) {
        syncingRemote = true
        Task { @MainActor in
            defer { syncingRemote = false }
            if let count = await ScenePublicProfileService.sync(force: !silent) {
                if count > 0 {
                    toast.show(L10n.Scene.remoteSynced(count))
                }
            } else if !silent {
                toast.show(SceneProfileRemoteError.requestFailed.localizedDescription, style: .error)
            }
        }
    }

    private func deleteRecord(_ record: SceneRecognitionRecord) {
        recordStore.delete(record)
        toast.show(L10n.Toast.recordDeleted)
    }

    private func openRecord(_ record: SceneRecognitionRecord) {
        editorContext = SceneEditorContext(
            profile: record.profile ?? .manual(),
            lines: (record.storedLines ?? []).map(\.ocrLine),
            fallbackDate: record.createdAt,
            mediaURL: recordStore.mediaURL(for: record),
            mediaKind: record.mediaKind,
            recordID: record.id,
            initialBills: record.bills,
            initialIgnored: record.ignored ?? [],
            lastAIInstruction: record.lastAIInstruction ?? "",
            lastAIBills: record.lastAIBills ?? []
        )
    }

    private func loadSample(_ item: PhotosPickerItem) {
        Task { @MainActor in
            processing = true
            processingText = L10n.Scene.ocrProcessing
            defer {
                processing = false
                processingText = ""
                selectedSamples = []
            }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw BillRecognitionError.unsupportedMedia
                }
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "dat"
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("scene-sample-\(UUID().uuidString).\(ext)")
                try data.write(to: url, options: .atomic)
                defer { try? FileManager.default.removeItem(at: url) }

                let isVideoType = item.supportedContentTypes.contains { $0.conforms(to: .movie) }
                let kind: SceneRecordMediaKind = isVideoType || SceneRecordMediaKind.videoExtensions.contains(ext.lowercased()) ? .video : .image
                let sample: (lines: [OCRLine], fallbackDate: Date)
                let videoBills: [PendingBill]
                if kind == .video {
                    let videoSample = try await BillVideoRecognizer.shared.sceneVideoSample(for: url)
                    sample = (videoSample.lines, videoSample.fallbackDate)
                    videoBills = videoSample.bills
                } else {
                    sample = try await BillVideoRecognizer.shared.sceneSample(for: url)
                    videoBills = []
                }
                PendingImportLog.write("scene sample lines=\(sample.lines.count) ext=\(ext) bills=\(videoBills.count)")
                guard !sample.lines.isEmpty else {
                    throw BillRecognitionError.unsupportedMedia
                }
                let selectedProfile: SceneRecognitionProfile
                let aiConfig = AIConfiguration.load()
                if !aiConfig.enabled || aiConfig.apiKey.isEmpty {
                    selectedProfile = .manual()
                    toast.show(L10n.Scene.aiFallback)
                } else {
                    processingText = L10n.Scene.aiGenerating
                    do {
                        selectedProfile = try await SceneProfileAIService.shared.generate(lines: sample.lines)
                        toast.show(L10n.Scene.aiGenerated)
                    } catch {
                        selectedProfile = .manual()
                        toast.show(L10n.Scene.aiFallback)
                    }
                }

                let parsed = SceneRecognitionEngine.parse(
                    lines: sample.lines,
                    fallbackDate: sample.fallbackDate,
                    profile: selectedProfile
                )
                let initialBills = parsed.bills.isEmpty ? videoBills : parsed.bills
                let record = recordStore.record(
                    mediaData: data,
                    fileExtension: ext,
                    mediaKind: kind,
                    source: .sceneLab,
                    bills: initialBills,
                    ignored: parsed.ignored,
                    lineTexts: sample.lines.map(\.text),
                    storedLines: sample.lines.map(SceneStoredLine.init),
                    profileName: selectedProfile.name,
                    profile: selectedProfile
                )
                editorContext = SceneEditorContext(
                    profile: selectedProfile,
                    lines: sample.lines,
                    fallbackDate: sample.fallbackDate,
                    mediaURL: record.flatMap { recordStore.mediaURL(for: $0) },
                    mediaKind: kind,
                    recordID: record?.id,
                    initialBills: initialBills,
                    initialIgnored: parsed.ignored,
                    lastAIInstruction: "",
                    lastAIBills: []
                )
            } catch {
                toast.show(error.localizedDescription, style: .error)
            }
        }
    }
}

struct SceneRecordEditorHost: View {
    let recordID: UUID

    @Environment(\.dismiss) private var dismiss
    @Environment(ToastCenter.self) private var toast
    @State private var recordStore = SceneRecognitionRecordStore.shared
    @State private var profileStore = SceneProfileStore.shared
    @State private var editorContext: SceneEditorContext?
    @State private var missing = false

    var body: some View {
        Group {
            if let context = editorContext {
                SceneProfileEditorView(
                    profile: context.profile,
                    lines: context.lines,
                    fallbackDate: context.fallbackDate,
                    mediaURL: context.mediaURL,
                    mediaKind: context.mediaKind,
                    recordID: context.recordID,
                    initialBills: context.initialBills,
                    initialIgnored: context.initialIgnored,
                    lastAIInstruction: context.lastAIInstruction,
                    lastAIBills: context.lastAIBills
                ) { saved, bills, ignored in
                    profileStore.upsert(saved)
                    SceneProfileSampleStore.shared.save(
                        profileID: saved.id,
                        lines: context.lines,
                        fallbackDate: context.fallbackDate
                    )
                    recordStore.update(
                        recordID: recordID,
                        bills: bills,
                        ignored: ignored,
                        profileName: saved.name,
                        profile: saved
                    )
                    recordStore.markProcessed(recordID: recordID)
                    toast.show(L10n.Scene.saved)
                    dismiss()
                }
            } else if missing {
                VStack(spacing: 14) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(Theme.text3)
                    Text("识别记录不存在或已被清理")
                        .font(AppFont.important)
                        .foregroundStyle(Theme.text)
                    Button(L10n.Common.close) {
                        dismiss()
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.brand)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.background)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
            }
        }
        .task {
            loadRecord()
        }
    }

    private func loadRecord() {
        guard editorContext == nil else { return }
        guard let record = recordStore.records.first(where: { $0.id == recordID }) else {
            missing = true
            return
        }
        editorContext = SceneEditorContext(
            profile: record.profile ?? .manual(),
            lines: (record.storedLines ?? []).map(\.ocrLine),
            fallbackDate: record.createdAt,
            mediaURL: recordStore.mediaURL(for: record),
            mediaKind: record.mediaKind,
            recordID: record.id,
            initialBills: record.bills,
            initialIgnored: record.ignored ?? [],
            lastAIInstruction: record.lastAIInstruction ?? "",
            lastAIBills: record.lastAIBills ?? []
        )
    }
}

struct SceneProfileEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(ToastCenter.self) private var toast
    let lines: [OCRLine]
    let fallbackDate: Date
    let mediaURL: URL?
    let mediaKind: SceneRecordMediaKind
    let recordID: UUID?
    let initialBills: [PendingBill]
    let initialIgnored: [SceneIgnoredLine]
    let onSave: (SceneRecognitionProfile, [PendingBill], [SceneIgnoredLine]) -> Void

    @Environment(\.modelContext) private var context
    @Environment(PendingBillStore.self) private var pendingStore
    @Query(sort: \RecordItem.date, order: .reverse) private var mainRecords: [RecordItem]
    @Query(sort: \CategoryItem.order) private var categories: [CategoryItem]
    @AppStorage(AIConfiguration.enabledKey) private var aiEnabled = false

    @State private var mainDuplicateKeys: Set<String> = []
    @State private var parentCategoryCache: [CategoryItem] = []
    @State private var subcategoryCache: [String: [CategoryItem]] = [:]
    @State private var profile: SceneRecognitionProfile
    @State private var keywordsText: String
    @State private var excludeText: String
    @State private var ignoreText: String
    @State private var regexText: String
    @State private var result: SceneParseResult?
    @State private var isGenerating = false
    @State private var instruction = ""
    @State private var showAdvanced = false
    @State private var aiBills: [PendingBill] = []
    @State private var aiIgnored: [SceneIgnoredLine] = []
    @State private var aiError = ""
    @State private var analysisText = ""
    @State private var lastAnalysisUpdate = Date.distantPast
    @State private var isVisionRecognizing = false
    @State private var isOptimizingProfile = false
    @State private var lastAIUsage: AITokenUsage?
    @State private var lastAIInstruction = ""
    @State private var showAIComparison = false
    @State private var showResultComparison = false
    @State private var showDuplicateSaveAlert = false
    @State private var showAIResults = false
    @State private var showIgnoredLines = false
    @State private var selectedDuplicateBill: PendingBill?
    @State private var billPickerRequest: SceneBillPickerRequest?
    @State private var datePickerBill: PendingBill?
    @State private var pendingPersistTask: Task<Void, Never>?
    @State private var showDeleteConfirmation = false
    @State private var keyboardHeight: CGFloat = 0

    init(
        profile: SceneRecognitionProfile,
        lines: [OCRLine],
        fallbackDate: Date,
        mediaURL: URL?,
        mediaKind: SceneRecordMediaKind,
        recordID: UUID?,
        initialBills: [PendingBill],
        initialIgnored: [SceneIgnoredLine] = [],
        lastAIInstruction: String = "",
        lastAIBills: [PendingBill] = [],
        onSave: @escaping (SceneRecognitionProfile, [PendingBill], [SceneIgnoredLine]) -> Void
    ) {
        self.lines = lines
        self.fallbackDate = fallbackDate
        self.mediaURL = mediaURL
        self.mediaKind = SceneRecordMediaKind.resolved(mediaKind, url: mediaURL)
        self.recordID = recordID
        self.initialBills = initialBills
        self.initialIgnored = initialIgnored
        self.onSave = onSave
        _profile = State(initialValue: profile)
        _keywordsText = State(initialValue: profile.keywords.joined(separator: ", "))
        _excludeText = State(initialValue: profile.excludeKeywords.joined(separator: ", "))
        _ignoreText = State(initialValue: profile.ignoreWords.joined(separator: ", "))
        _regexText = State(initialValue: profile.ignoreRegex.joined(separator: ", "))
        _result = State(initialValue: SceneParseResult(bills: initialBills, ignored: initialIgnored))
        _aiBills = State(initialValue: lastAIBills)
        _lastAIInstruction = State(initialValue: lastAIInstruction)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    SceneMediaPreview(
                        url: mediaURL,
                        kind: mediaKind,
                        height: 230,
                        showsBorder: false
                    )
                    .padding(6)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 17, style: .continuous)
                            .stroke(Theme.text3.opacity(0.16), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
                    .shadow(color: .black.opacity(0.11), radius: 18, y: 10)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowBackground(Color.clear)
                }

                if aiEnabled {
                    Section {
                        TextField("输入需要改进的点", text: $instruction)
                            .submitLabel(.done)

                        Button {
                            recognizeVision()
                        } label: {
                            HStack {
                                Label(
                                    isVisionRecognizing ? L10n.Scene.aiOptimizing : L10n.Scene.aiOptimize,
                                    systemImage: "wand.and.stars"
                                )
                                if isVisionRecognizing {
                                    Spacer()
                                    ProgressView().controlSize(.small)
                                }
                            }
                        }
                        .disabled(isVisionRecognizing || mediaURL == nil)

                        if let lastAIUsage, !isVisionRecognizing, !isOptimizingProfile {
                            Text(lastAIUsage.displayText(model: AIConfiguration.load().model))
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.text3)
                                .monospacedDigit()
                        }

                        if !analysisText.isEmpty {
                            Text(analysisText)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Theme.text3)
                                .lineLimit(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .background(Theme.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }

                        if !aiError.isEmpty {
                            Text(aiError)
                                .font(AppFont.small)
                                .foregroundStyle(Theme.expense)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if !aiBills.isEmpty {
                            DisclosureGroup(isExpanded: $showAIResults) {
                                ForEach(displayAIBills) { bill in
                                    billRow(bill)
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Text("AI 结果 \(aiBills.count) 笔")
                                        .font(AppFont.smallMedium)
                                        .foregroundStyle(Theme.text3)
                                    Spacer(minLength: 0)
                                    Button {
                                        showAIComparison = true
                                    } label: {
                                        compareLabel
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(mediaURL == nil || displayAIBills.isEmpty)
                                }
                            }
                            Button {
                                result = SceneParseResult(
                                    bills: aiBills,
                                    ignored: aiIgnored
                                )
                                if let recordID {
                                    let current = normalizedProfile()
                                    SceneRecognitionRecordStore.shared.update(
                                        recordID: recordID,
                                        bills: aiBills,
                                        ignored: aiIgnored,
                                        profileName: current.name,
                                        profile: current
                                    )
                                }
                                toast.show("已替换并保存 AI 识别结果")
                            } label: {
                                Label("替换当前识别结果", systemImage: "arrow.triangle.2.circlepath")
                            }
                        }
                    } header: {
                        Text("AI 分析")
                            .font(AppFont.smallMedium)
                            .foregroundStyle(Theme.text3)
                            .textCase(nil)
                    }
                }

                Section {
                    resultContent
                } header: {
                    HStack(spacing: 8) {
                        Text(L10n.Scene.result)
                        Spacer()
                        Button {
                            showResultComparison = true
                        } label: {
                            compareLabel
                        }
                        .buttonStyle(.plain)
                        .disabled(mediaURL == nil || displayResultBills.isEmpty)
                    }
                    .font(AppFont.smallMedium)
                    .foregroundStyle(Theme.text3)
                    .textCase(nil)
                }

                Section {
                    Button {
                        save()
                    } label: {
                        Text(L10n.Scene.save)
                            .fontWeight(.semibold)
                    }
                }

                Section {
                    DisclosureGroup("高级设置", isExpanded: $showAdvanced) {
                        TextField(L10n.Scene.name, text: $profile.name)
                        Toggle("启用此策略", isOn: $profile.isEnabled)
                        HStack {
                            Text("优先级")
                            Spacer()
                            TextField("0", value: Binding(
                                get: { profile.priority ?? 0 },
                                set: { profile.priority = $0 }
                            ), format: .number)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                        }

                        TextField(L10n.Scene.keywords, text: $keywordsText)
                        TextField(L10n.Scene.excludeKeywords, text: $excludeText)

                        Picker(L10n.Scene.dateDirection, selection: $profile.dateDirection) {
                            ForEach(SceneDirection.allCases) { direction in
                                Text(direction.title).tag(direction)
                            }
                        }
                        Picker(L10n.Scene.merchantDirection, selection: $profile.merchantDirection) {
                            ForEach(SceneDirection.allCases) { direction in
                                Text(direction.title).tag(direction)
                            }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(L10n.Scene.maxDistance)
                                Spacer()
                                Text(String(format: "%.2f", profile.maxDistance))
                                    .foregroundStyle(Theme.text3)
                                    .monospacedDigit()
                            }
                            Slider(value: $profile.maxDistance, in: 0.05...0.35, step: 0.01)
                                .tint(Theme.brand)
                        }

                        TextField(L10n.Scene.ignoreWords, text: $ignoreText)
                        TextField(L10n.Scene.ignoreRegex, text: $regexText)

                        if aiEnabled {
                            Button {
                                optimizeProfile()
                            } label: {
                                HStack {
                                    Label("用 AI 建议优化本地策略", systemImage: "wand.and.stars")
                                    if isOptimizingProfile {
                                        Spacer()
                                        ProgressView().controlSize(.small)
                                    }
                                }
                            }
                            .disabled(isOptimizingProfile || lines.isEmpty)
                        }

                        Button {
                            replay()
                        } label: {
                            Label(L10n.Scene.replay, systemImage: "arrow.clockwise")
                        }
                    }
                }

                if keyboardHeight > 0 {
                    Section {
                        Color.clear
                            .frame(height: keyboardHeight)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .contentMargins(.top, 0, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .background(KeyboardScrollHelper())
            .onAppear {
                mainDuplicateKeys = Set(mainRecords.map {
                    duplicateKey(date: $0.date, type: $0.type, amount: $0.amount)
                })
                rebuildCategoryCaches()
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(L10n.Scene.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.Common.cancel) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if recordID != nil {
                        Button(role: .destructive) {
                            showDeleteConfirmation = true
                        } label: {
                            Image(systemName: "trash")
                        }
                        .tint(Theme.expense)
                        .accessibilityLabel("删除识别记录")
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                if let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect {
                    let keyboardFrameHeight = max(0, UIScreen.main.bounds.height - frame.minY)
                    keyboardHeight = keyboardFrameHeight + KeyboardDismissal.doneBarHeight
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardHeight = 0
            }
            .alert(L10n.Common.deleteConfirm, isPresented: $showDeleteConfirmation) {
                Button(L10n.Common.delete, role: .destructive) {
                    deleteRecord()
                }
                Button(L10n.Common.cancel, role: .cancel) {}
            } message: {
                Text(L10n.Common.deleteMessage)
            }
            .overlay {
                if isGenerating {
                    ProgressView()
                        .padding(18)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            .overlay {
                ToastHost(topInset: 8)
            }
            .alert(L10n.Scene.duplicateTitle, isPresented: $showDuplicateSaveAlert) {
                Button(L10n.Scene.duplicateContinue, role: .cancel) {}
                Button(L10n.Scene.duplicateDirect, role: .destructive) {
                    commitSave(normalizedProfile())
                }
            } message: {
                Text(L10n.Scene.duplicateMessage(duplicateCount))
            }
            .sheet(isPresented: $showIgnoredLines) {
                SceneIgnoredLinesSheet(lines: result?.ignored ?? []) { item in
                    restoreIgnoredLine(item)
                }
            }
            .sheet(item: $billPickerRequest) { request in
                SceneBillPickerSheet(bill: request.bill, mode: request.mode) { type, category, subcategory in
                    updateResultBill(
                        request.bill,
                        type: type,
                        category: category,
                        subcategory: subcategory
                    )
                }
            }
            .sheet(item: $datePickerBill) { bill in
                SceneDateTimePickerSheet(date: bill.date) { date in
                    updateResultBill(bill, date: date)
                }
            }
            .fullScreenCover(isPresented: $showAIComparison) {
                SceneAIComparisonView(
                    imageURL: mediaURL,
                    mediaKind: mediaKind,
                    bills: $aiBills,
                    ignored: $aiIgnored,
                    mainRecords: mainRecords,
                    title: mediaKind == .video ? "视频与 AI 结果对比" : "图片与 AI 结果对比",
                    countText: "\(displayAIBills.count) 笔 AI 结果",
                    onDraftChanged: {}
                )
            }
            .fullScreenCover(isPresented: $showResultComparison) {
                SceneAIComparisonView(
                    imageURL: mediaURL,
                    mediaKind: mediaKind,
                    bills: Binding(
                        get: { result?.bills ?? [] },
                        set: { newBills in
                            guard let current = result else { return }
                            result = SceneParseResult(bills: newBills, ignored: current.ignored)
                            persistDraft()
                        }
                    ),
                    ignored: Binding(
                        get: { result?.ignored ?? [] },
                        set: { newIgnored in
                            guard let current = result else { return }
                            result = SceneParseResult(bills: current.bills, ignored: newIgnored)
                        }
                    ),
                    mainRecords: mainRecords,
                    title: mediaKind == .video ? "视频与识别结果对比" : "图片与识别结果对比",
                    countText: "\(displayResultBills.count) 笔识别结果",
                    onDraftChanged: { persistDraft() }
                )
            }
            .overlay {
                if let selectedDuplicateBill {
                    MainLedgerDayOverlay(
                        bill: selectedDuplicateBill,
                        day: Calendar.current.startOfDay(for: selectedDuplicateBill.date),
                        records: mainRecords
                            .filter { Calendar.current.isDate($0.date, inSameDayAs: selectedDuplicateBill.date) }
                            .sorted { $0.date < $1.date },
                        onAdd: {
                            addDuplicateBill(selectedDuplicateBill)
                            self.selectedDuplicateBill = nil
                        },
                        onDelete: {
                            deleteBill(selectedDuplicateBill)
                            self.selectedDuplicateBill = nil
                            toast.show(L10n.Scene.duplicateDeleted)
                        },
                        onClose: {
                            self.selectedDuplicateBill = nil
                        }
                    )
                }
            }
        }
        .keyboardDoneAccessory()
    }

    @ViewBuilder
    private var resultContent: some View {
        if let result {
            if result.bills.isEmpty {
                Text(L10n.Scene.noBills)
                    .foregroundStyle(Theme.text3)
            } else {
                ForEach(displayResultBills) { bill in
                    billRow(bill, editable: true)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                deleteBill(bill)
                            } label: {
                                Image(systemName: "trash")
                            }
                        }
                }
            }
            if !result.ignored.isEmpty {
                Button {
                    showIgnoredLines = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                        Text(L10n.Scene.ignored)
                        Text("\(result.ignored.count)")
                            .foregroundStyle(Theme.text3)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.text3)
                    }
                    .font(AppFont.secondary)
                    .foregroundStyle(Theme.text2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func recognizeVision() {
        guard let mediaURL, !isVisionRecognizing else {
            PendingImportLog.write("scene vision skipped media=\(mediaURL != nil)")
            return
        }
        PendingImportLog.write("scene vision tap kind=\(mediaKind.rawValue)")
        let submittedInstruction = instruction
        instruction = ""
        aiError = ""
        analysisText = ""
        lastAIUsage = nil
        isVisionRecognizing = true
        Task { @MainActor in
            defer { isVisionRecognizing = false }

            if mediaKind == .video {
                let localBills = resultBills
                guard !localBills.isEmpty else {
                    aiError = "没有可校正的本地识别结果"
                    PendingImportLog.write("scene video ai skipped localBills=0")
                    return
                }
                PendingImportLog.write("scene video ai local correction count=\(localBills.count)")
                let corrected = await AIClassificationService.shared.correct(
                    localBills,
                    lines: lines.map(\.text),
                    instruction: submittedInstruction
                )
                let localByID = Dictionary(uniqueKeysWithValues: localBills.map { ($0.id, $0) })
                aiBills = corrected.map { bill in
                    guard let local = localByID[bill.id] else { return bill }
                    var merged = bill
                    merged.date = local.date
                    merged.amount = local.amount
                    merged.typeRaw = local.typeRaw
                    return merged
                }
                aiIgnored = result?.ignored ?? []
                lastAIInstruction = submittedInstruction
                lastAIUsage = nil
                analysisText = "视频使用本地 OCR 结果，AI 仅校正商户和分类"
                toast.show("已按本地 OCR 结果完成 AI 校正")
                return
            }

            let data = try? Data(contentsOf: mediaURL)
            guard let data else {
                aiError = "无法读取图片画面"
                PendingImportLog.write("scene vision frame failed")
                return
            }
            do {
                let visionResult = try await SceneVisionRecognitionService.shared.recognize(
                    imageData: data,
                    profile: normalizedProfile(),
                    localLines: lines,
                    categoryOptions: categoryOptionsPrompt,
                    previousBills: aiBills.isEmpty ? resultBills : aiBills,
                    previousInstruction: lastAIInstruction,
                    instruction: submittedInstruction,
                    onDelta: { text in
                        Task { @MainActor in
                            let now = Date()
                            guard now.timeIntervalSince(lastAnalysisUpdate) >= 0.25 else { return }
                            lastAnalysisUpdate = now
                            let tail = text.suffix(800)
                            let lines = tail.split(separator: "\n", omittingEmptySubsequences: false)
                            analysisText = lines.suffix(3).joined(separator: "\n")
                        }
                    }
                )
                aiBills = visionResult.bills
                aiIgnored = mergeIgnored(aiIgnored, visionResult.ignored)
                let currentBills = result?.bills ?? []
                result = SceneParseResult(
                    bills: currentBills,
                    ignored: mergeIgnored(result?.ignored ?? [], aiIgnored)
                )
                lastAIUsage = visionResult.usage
                lastAIInstruction = submittedInstruction
                if let recordID {
                    SceneRecognitionRecordStore.shared.updateAIMemory(
                        recordID: recordID,
                        instruction: submittedInstruction,
                        bills: visionResult.bills
                    )
                }
                PendingImportLog.write("scene vision ui bills=\(visionResult.bills.count) tokens=\(visionResult.usage.totalTokens)")
                toast.show("AI 看图识别得到 \(visionResult.bills.count) 笔")
            } catch {
                aiError = error.localizedDescription
                PendingImportLog.write("scene vision ui failed \(error.localizedDescription)")
                toast.show(error.localizedDescription, style: .error)
            }
        }
    }

    private func billRow(_ bill: PendingBill, editable: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if editable {
                    TextField("未备注", text: Binding(
                        get: { bill.remark },
                        set: { updateResultBill(bill, remark: $0) }
                    ))
                    .font(AppFont.important)
                    .textFieldStyle(.plain)
                    .lineLimit(1)
                } else {
                    Text(bill.remark.isEmpty ? "未备注" : bill.remark)
                        .font(AppFont.important)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if editable {
                    TextField("0", value: Binding(
                        get: { bill.amount },
                        set: { updateResultBill(bill, amount: $0) }
                    ), format: .number)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .font(.system(size: 15, weight: .semibold))
                    .monospacedDigit()
                    .frame(width: 90)
                } else {
                    Text(String(format: "%.2f", bill.amount))
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                }
            }

            HStack(spacing: 5) {
                if editable {
                    Button {
                        datePickerBill = bill
                    } label: {
                        Text(SceneDateTimeText.string(bill.date))
                            .font(AppFont.small)
                            .foregroundStyle(Theme.text3)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(SceneDateTimeText.string(bill.date))
                        .font(AppFont.small)
                        .foregroundStyle(Theme.text3)
                }
                if isDuplicate(bill) {
                    Button {
                        selectedDuplicateBill = bill
                    } label: {
                        Text(L10n.Scene.duplicateBadge)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Theme.expense.opacity(0.68))
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.Scene.mainLedgerTitle)
                }
            }

            HStack(spacing: 6) {
                billTypeControl(bill, editable: editable)
                billCategoryControl(bill, editable: editable)
                billSubcategoryControl(bill, editable: editable)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func billTypeControl(_ bill: PendingBill, editable: Bool) -> some View {
        if editable {
            Button {
                billPickerRequest = SceneBillPickerRequest(bill: bill, mode: .type)
            } label: {
                billChip(
                    bill.type.title,
                    icon: bill.type == .income ? "arrow.down.left" : "arrow.up.right",
                    tint: bill.type == .income ? Theme.income : Theme.expense
                )
            }
            .buttonStyle(.plain)
        } else {
            billChip(
                bill.type.title,
                icon: bill.type == .income ? "arrow.down.left" : "arrow.up.right",
                tint: bill.type == .income ? Theme.income : Theme.expense
            )
        }
    }

    @ViewBuilder
    private func billCategoryControl(_ bill: PendingBill, editable: Bool) -> some View {
        if editable, !parentCategories.isEmpty {
            Button {
                billPickerRequest = SceneBillPickerRequest(bill: bill, mode: .category)
            } label: {
                billChip(bill.category, icon: "line.3.horizontal.decrease")
            }
            .buttonStyle(.plain)
        } else {
            billChip(bill.category, icon: "line.3.horizontal.decrease")
        }
    }

    @ViewBuilder
    private func billSubcategoryControl(_ bill: PendingBill, editable: Bool) -> some View {
        if editable {
            Button {
                billPickerRequest = SceneBillPickerRequest(bill: bill, mode: .category)
            } label: {
                billChip(bill.subCategory, icon: "tag")
            }
            .buttonStyle(.plain)
        } else {
            billChip(bill.subCategory, icon: "tag")
        }
    }

    private func billChip(_ text: String, icon: String? = nil, tint: Color = Theme.text2) -> some View {
        HStack(spacing: 3) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .semibold))
            }
            Text(text)
                .lineLimit(1)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .frame(height: 24)
        .background(Theme.subtle, in: Capsule())
    }

    private var parentCategories: [CategoryItem] {
        parentCategoryCache
    }

    private var categoryOptionsPrompt: String {
        parentCategories.map { parent in
            let subs = subcategories(for: parent.name).map(\.name)
            return subs.isEmpty ? parent.name : "\(parent.name)：\(subs.joined(separator: "、"))"
        }
        .joined(separator: "；")
    }

    private func subcategories(for category: String) -> [CategoryItem] {
        subcategoryCache[category] ?? []
    }

    private func rebuildCategoryCaches() {
        parentCategoryCache = categories.filter { $0.parentName == nil && !$0.isArchived }
        var grouped: [String: [CategoryItem]] = [:]
        for category in categories where !category.isArchived {
            guard let parent = category.parentName else { continue }
            grouped[parent, default: []].append(category)
        }
        subcategoryCache = grouped
    }

    private func updateResultBill(
        _ bill: PendingBill,
        date: Date? = nil,
        amount: Double? = nil,
        remark: String? = nil,
        type: RecordType? = nil,
        category: String? = nil,
        subcategory: String? = nil
    ) {
        guard let current = result else { return }
        var updated = bill
        if let date { updated.date = date }
        if let amount { updated.amount = amount }
        if let remark { updated.remark = remark }
        if let type { updated.typeRaw = type.rawValue }
        if let category {
            updated.category = category
            updated.subCategory = subcategories(for: category).first?.name ?? category
        }
        if let subcategory { updated.subCategory = subcategory }
        result = SceneParseResult(
            bills: current.bills.map { $0.id == bill.id ? updated : $0 },
            ignored: current.ignored
        )
        persistDraft()
    }

    private func optimizeProfile() {
        guard !lines.isEmpty, !isOptimizingProfile else { return }
        isOptimizingProfile = true
        aiError = ""
        lastAIUsage = nil
        let submittedInstruction = instruction
        instruction = ""
        let current = normalizedProfile()
        let localBills = result?.bills ?? []
        Task { @MainActor in
            defer { isOptimizingProfile = false }
            do {
                let optimized = try await SceneProfileAIService.shared.optimize(
                    lines: lines,
                    current: current,
                    localBills: localBills,
                    visionBills: aiBills,
                    categoryOptions: categoryOptionsPrompt,
                    previousInstruction: lastAIInstruction,
                    instruction: submittedInstruction
                )
                profile = optimized.profile
                lastAIUsage = optimized.usage
                lastAIInstruction = submittedInstruction
                if let recordID {
                    let memoryBills = aiBills.isEmpty ? resultBills : aiBills
                    SceneRecognitionRecordStore.shared.updateAIMemory(
                        recordID: recordID,
                        instruction: instruction,
                        bills: memoryBills
                    )
                }
                keywordsText = optimized.profile.keywords.joined(separator: ", ")
                excludeText = optimized.profile.excludeKeywords.joined(separator: ", ")
                ignoreText = optimized.profile.ignoreWords.joined(separator: ", ")
                regexText = optimized.profile.ignoreRegex.joined(separator: ", ")
                replay()
                toast.show("AI 已优化本地策略")
            } catch {
                aiError = error.localizedDescription
                toast.show(error.localizedDescription, style: .error)
            }
        }
    }

    private func replay() {
        let updated = normalizedProfile()
        profile = updated
        let parsed = SceneRecognitionEngine.parse(
            lines: lines,
            fallbackDate: fallbackDate,
            profile: updated
        )
        result = SceneParseResult(
            bills: parsed.bills,
            ignored: mergeIgnored(parsed.ignored, aiIgnored)
        )
    }

    private func regenerate() {
        guard !lines.isEmpty else { return }
        isGenerating = true
        Task { @MainActor in
            defer { isGenerating = false }
            do {
                let generated = try await SceneProfileAIService.shared.generate(
                    lines: lines,
                    instruction: instruction
                )
                profile = generated
                keywordsText = generated.keywords.joined(separator: ", ")
                excludeText = generated.excludeKeywords.joined(separator: ", ")
                ignoreText = generated.ignoreWords.joined(separator: ", ")
                regexText = generated.ignoreRegex.joined(separator: ", ")
                replay()
                aiError = ""
                toast.show(L10n.Scene.aiGenerated)
            } catch {
                aiError = error.localizedDescription
                toast.show(error.localizedDescription, style: .error)
            }
        }
    }

    private static let billDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    private var resultBills: [PendingBill] {
        result?.bills ?? []
    }

    private var compareLabel: some View {
        HStack(spacing: 4) {
            Image(systemName: "rectangle.split.2x1")
            Text("对比")
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Theme.brand)
    }

    private var displayResultBills: [PendingBill] {
        resultBills.sorted { $0.date > $1.date }
    }

    private var displayAIBills: [PendingBill] {
        aiBills.sorted { $0.date > $1.date }
    }

    private var duplicateCount: Int {
        resultBills.filter(isDuplicate).count
    }

    private func isDuplicate(_ bill: PendingBill) -> Bool {
        mainDuplicateKeys.contains(duplicateKey(date: bill.date, type: bill.type, amount: bill.amount))
    }

    private func duplicateKey(date: Date, type: RecordType, amount: Double) -> String {
        let day = Calendar.current.startOfDay(for: date).timeIntervalSince1970
        return "\(Int(day))|\(type.rawValue)|\(Int((amount * 100).rounded()))"
    }

    private func save() {
        let updated = normalizedProfile()
        guard !updated.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            toast.show(L10n.Scene.nameRequired, style: .error)
            return
        }
        profile = updated
        if duplicateCount > 0 {
            showDuplicateSaveAlert = true
            return
        }
        commitSave(updated)
    }

    private func deleteRecord() {
        guard let recordID,
              let record = SceneRecognitionRecordStore.shared.records.first(where: { $0.id == recordID }) else {
            dismiss()
            return
        }
        SceneRecognitionRecordStore.shared.delete(record)
        toast.show("已删除识别记录")
        dismiss()
    }

    private func commitSave(_ updated: SceneRecognitionProfile) {
        let bills = resultBills
        for bill in bills {
            context.insert(RecordItem(
                date: bill.date,
                amount: bill.amount,
                type: bill.type,
                category: bill.category.isEmpty ? "其他" : bill.category,
                subCategory: bill.subCategory.isEmpty ? "其他" : bill.subCategory,
                remark: bill.remark,
                countInBudget: bill.type == .expense
            ))
        }

        do {
            try context.save()
            let billFingerprints = Set(bills.map(\.fingerprint))
            let billKeys = Set(bills.map {
                duplicateKey(date: $0.date, type: $0.type, amount: $0.amount)
            })
            let pendingIDs = pendingStore.items
                .filter {
                    billFingerprints.contains($0.fingerprint) ||
                        billKeys.contains(duplicateKey(date: $0.date, type: $0.type, amount: $0.amount))
                }
                .map(\.id)
            if !pendingIDs.isEmpty {
                pendingStore.remove(ids: pendingIDs)
            }
            profile = updated
            onSave(updated, bills, result?.ignored ?? [])
        } catch {
            toast.show(L10n.Scene.saveFailed, style: .error)
        }
    }

    private func mergeIgnored(
        _ existing: [SceneIgnoredLine],
        _ incoming: [SceneIgnoredLine]
    ) -> [SceneIgnoredLine] {
        var merged = existing
        for item in incoming where !merged.contains(where: { $0.text == item.text && $0.reason == item.reason }) {
            merged.append(item)
        }
        return merged
    }

    private func deleteBill(_ bill: PendingBill) {
        guard let current = result else { return }
        let text = "\(bill.remark)  \(String(format: "%.2f", bill.amount))"
        let ignored = SceneIgnoredLine(
            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            reason: L10n.Scene.manualDelete,
            bill: bill
        )
        result = SceneParseResult(
            bills: current.bills.filter { $0.id != bill.id },
            ignored: current.ignored + [ignored]
        )
        persistDraft()
    }

    private func addDuplicateBill(_ bill: PendingBill) {
        context.insert(RecordItem(
            date: bill.date,
            amount: bill.amount,
            type: bill.type,
            category: bill.category.isEmpty ? "其他" : bill.category,
            subCategory: bill.subCategory.isEmpty ? "其他" : bill.subCategory,
            remark: bill.remark,
            countInBudget: bill.type == .expense
        ))
        do {
            try context.save()
        } catch {
            context.rollback()
            toast.show(L10n.Scene.saveFailed, style: .error)
            return
        }

        if let current = result {
            result = SceneParseResult(
                bills: current.bills.filter { $0.id != bill.id },
                ignored: current.ignored
            )
        }

        let pendingIDs = pendingStore.items
            .filter {
                $0.fingerprint == bill.fingerprint ||
                    duplicateKey(date: $0.date, type: $0.type, amount: $0.amount) ==
                    duplicateKey(date: bill.date, type: bill.type, amount: bill.amount)
            }
            .map(\.id)
        if !pendingIDs.isEmpty {
            pendingStore.remove(ids: pendingIDs)
        }

        persistDraft()
        toast.show(L10n.Scene.duplicateAddedDirect)
    }

    private func restoreIgnoredLine(_ item: SceneIgnoredLine) {
        guard let bill = item.bill, let current = result else { return }
        guard !current.bills.contains(where: { $0.id == bill.id }) else { return }
        result = SceneParseResult(
            bills: current.bills + [bill],
            ignored: current.ignored.filter { $0.id != item.id }
        )
        persistDraft()
    }

    private func persistDraft() {
        guard let recordID, let result else { return }
        let bills = result.bills
        let ignored = result.ignored
        let profileName = profile.name
        let profile = profile
        pendingPersistTask?.cancel()
        pendingPersistTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            SceneRecognitionRecordStore.shared.update(
                recordID: recordID,
                bills: bills,
                ignored: ignored,
                profileName: profileName,
                profile: profile
            )
        }
    }

    private func normalizedProfile() -> SceneRecognitionProfile {
        var updated = profile
        updated.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.keywords = splitList(keywordsText)
        updated.excludeKeywords = splitList(excludeText)
        updated.ignoreWords = splitList(ignoreText)
        updated.ignoreRegex = splitList(regexText)
        updated.maxDistance = min(max(profile.maxDistance, 0.05), 0.35)
        return updated
    }

    private func splitList(_ text: String) -> [String] {
        text
            .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}


private struct SceneIgnoredLinesSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let onRestore: (SceneIgnoredLine) -> Void
    @State private var lines: [SceneIgnoredLine]

    init(lines: [SceneIgnoredLine], onRestore: @escaping (SceneIgnoredLine) -> Void) {
        _lines = State(initialValue: lines)
        self.onRestore = onRestore
    }

    var body: some View {
        NavigationStack {
            List {
                if lines.isEmpty {
                    Text(L10n.Scene.ignoredEmpty)
                        .foregroundStyle(Theme.text3)
                } else {
                    ForEach(lines) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.text)
                                .font(AppFont.secondary)
                                .foregroundStyle(Theme.text)
                                .lineLimit(3)
                            Text(item.reason)
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.text3)
                        }
                        .padding(.vertical, 2)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            if item.bill != nil {
                                Button {
                                    onRestore(item)
                                    withAnimation {
                                        lines.removeAll { $0.id == item.id }
                                    }
                                } label: {
                                    Image(systemName: "arrow.uturn.backward")
                                        .font(.system(size: 18, weight: .semibold))
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                }
                                .tint(Theme.brand)
                            }
                        }
                    }
                }
            }
            .navigationTitle(L10n.Scene.ignored)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.Common.close) { dismiss() }
                }
            }
        }
    }
}

private struct SceneAIComparisonView: View {
    @Environment(\.dismiss) private var dismiss
    let imageURL: URL?
    let mediaKind: SceneRecordMediaKind
    @Binding var bills: [PendingBill]
    @Binding var ignored: [SceneIgnoredLine]
    let mainRecords: [RecordItem]
    let title: String
    let countText: String
    let onDraftChanged: () -> Void

    @State private var image: UIImage?
    @State private var imageError = false
    @State private var selectedDuplicateBill: PendingBill?
    @State private var billPickerRequest: SceneBillPickerRequest?
    @State private var datePickerBill: PendingBill?
    @State private var showIgnoredLines = false

    private var isVideo: Bool {
        SceneRecordMediaKind.resolved(mediaKind, url: imageURL) == .video
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                VStack(spacing: 0) {
                    mediaPane(width: geo.size.width)
                        .frame(height: geo.size.height * 0.5)
                    Divider()
                    resultPane
                }
            }
        .background(Theme.background.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(countText)
                        .font(AppFont.small)
                        .foregroundStyle(Theme.text3)
                }
                Spacer()
                Button(L10n.Common.close) {
                    dismiss()
                }
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Theme.brand)
                .buttonStyle(.plain)
            }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Theme.background)
            }
            .toolbar(.hidden, for: .navigationBar)
        .keyboardDoneAccessory()
        }
        .task {
            guard !isVideo, let imageURL else { return }
            let loaded = UIImage(contentsOfFile: imageURL.path)
            image = loaded
            imageError = loaded == nil
        }
        .overlay {
            if let selectedDuplicateBill {
                MainLedgerDayOverlay(
                    bill: selectedDuplicateBill,
                    day: Calendar.current.startOfDay(for: selectedDuplicateBill.date),
                    records: mainRecords
                        .filter { Calendar.current.isDate($0.date, inSameDayAs: selectedDuplicateBill.date) }
                        .sorted { $0.date < $1.date },
                    onAdd: nil,
                    onDelete: nil,
                    onClose: { self.selectedDuplicateBill = nil }
                )
            }
        }
        .sheet(item: $billPickerRequest) { request in
            SceneBillPickerSheet(bill: request.bill, mode: request.mode) { type, category, subcategory in
                updateBill(request.bill) { bill in
                    if let type { bill.typeRaw = type.rawValue }
                    if let category { bill.category = category }
                    if let subcategory { bill.subCategory = subcategory }
                }
            }
        }
        .sheet(item: $datePickerBill) { bill in
            SceneDateTimePickerSheet(date: bill.date) { date in
                updateBill(bill) { $0.date = date }
            }
        }
        .sheet(isPresented: $showIgnoredLines) {
            SceneIgnoredLinesSheet(lines: ignored) { item in
                restoreComparisonIgnored(item)
            }
        }
    }

    @ViewBuilder
    private func mediaPane(width: CGFloat) -> some View {
        Group {
            if isVideo, let imageURL {
                SceneVideoPlayer(url: imageURL)
            } else {
                imagePane(width: width)
            }
        }
        .background(Color.black)
        .onTapGesture {
            KeyboardDismissal.dismiss()
        }
    }

    @ViewBuilder
    private func imagePane(width: CGFloat) -> some View {
        ScrollView(.vertical) {
            if let image {
                let ratio = image.size.height / max(image.size.width, 1)
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: width, height: width * ratio)
                    .frame(maxWidth: .infinity)
            } else if imageError {
                VStack(spacing: 8) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 28))
                    Text("图片加载失败")
                        .font(AppFont.small)
                }
                .foregroundStyle(.white.opacity(0.7))
                .frame(maxWidth: .infinity)
                .frame(height: 240)
            } else {
                ProgressView()
                    .tint(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 240)
            }
        }
        .scrollIndicators(.visible)
    }

    private var resultPane: some View {
        let sortedBills = bills.sorted { $0.date > $1.date }
        let duplicateKeys = mainDuplicateKeys
        return List {
            Section {
                ForEach(sortedBills) { bill in
                    comparisonRow(bill, duplicateKeys: duplicateKeys)
                        .listRowInsets(EdgeInsets(top: 9, leading: 16, bottom: 9, trailing: 16))
                        .listRowBackground(Theme.background)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                deleteComparisonBill(bill)
                            } label: {
                                Image(systemName: "trash")
                            }
                        }
                }
            }

            if !ignored.isEmpty {
                Section {
                    Button {
                        showIgnoredLines = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                            Text(L10n.Scene.ignored)
                            Text("\(ignored.count)")
                                .foregroundStyle(Theme.text3)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.text3)
                        }
                        .font(AppFont.secondary)
                        .foregroundStyle(Theme.text2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 9, leading: 16, bottom: 9, trailing: 16))
                    .listRowBackground(Theme.background)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .scrollDismissesKeyboard(.interactively)
    }

    private func comparisonRow(_ bill: PendingBill, duplicateKeys: Set<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                TextField("未备注", text: Binding(
                    get: { bill.remark },
                    set: { newRemark in updateBill(bill) { $0.remark = newRemark } }
                ))
                .font(AppFont.important)
                .foregroundStyle(Theme.text)
                .textFieldStyle(.plain)
                .lineLimit(1)

                Spacer(minLength: 6)

                TextField("0", value: Binding(
                    get: { bill.amount },
                    set: { newAmount in updateBill(bill) { $0.amount = newAmount } }
                ), format: .number)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(bill.type == .income ? Theme.income : Theme.text)
                .monospacedDigit()
                .frame(width: 90)
            }

            HStack(spacing: 5) {
                Button {
                    datePickerBill = bill
                } label: {
                    Text(SceneDateTimeText.string(bill.date))
                        .font(AppFont.small)
                        .foregroundStyle(Theme.text3)
                }
                .buttonStyle(.plain)

                if duplicateKeys.contains(duplicateKey(date: bill.date, type: bill.type, amount: bill.amount)) {
                    Button {
                        selectedDuplicateBill = bill
                    } label: {
                        Text(L10n.Scene.duplicateBadge)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Theme.expense.opacity(0.68))
                            .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.Scene.mainLedgerTitle)
                }
            }

            HStack(spacing: 6) {
                Button {
                    billPickerRequest = SceneBillPickerRequest(bill: bill, mode: .type)
                } label: {
                    comparisonChip(
                        bill.type.title,
                        icon: bill.type == .income ? "arrow.down.left" : "arrow.up.right",
                        tint: bill.type == .income ? Theme.income : Theme.expense
                    )
                }
                .buttonStyle(.plain)

                Button {
                    billPickerRequest = SceneBillPickerRequest(bill: bill, mode: .category)
                } label: {
                    comparisonChip(bill.category, icon: "line.3.horizontal.decrease")
                }
                .buttonStyle(.plain)

                Button {
                    billPickerRequest = SceneBillPickerRequest(bill: bill, mode: .category)
                } label: {
                    comparisonChip(bill.subCategory, icon: "tag")
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func deleteComparisonBill(_ bill: PendingBill) {
        guard let index = bills.firstIndex(where: { $0.id == bill.id }) else { return }
        let removed = bills.remove(at: index)
        let text = "\(removed.remark)  \(String(format: "%.2f", removed.amount))"
        ignored.append(SceneIgnoredLine(
            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            reason: L10n.Scene.manualDelete,
            bill: removed
        ))
        onDraftChanged()
    }

    private func restoreComparisonIgnored(_ item: SceneIgnoredLine) {
        guard let bill = item.bill else { return }
        if !bills.contains(where: { $0.id == bill.id }) {
            bills.append(bill)
        }
        ignored.removeAll { $0.id == item.id }
        onDraftChanged()
    }

    private func comparisonChip(_ text: String, icon: String? = nil, tint: Color = Theme.text3) -> some View {
        HStack(spacing: 3) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .semibold))
            }
            Text(text)
                .lineLimit(1)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .frame(height: 24)
        .background(Theme.subtle, in: Capsule())
    }

    private var mainDuplicateKeys: Set<String> {
        Set(mainRecords.map {
            duplicateKey(date: $0.date, type: $0.type, amount: $0.amount)
        })
    }

    private func duplicateKey(date: Date, type: RecordType, amount: Double) -> String {
        let day = Calendar.current.startOfDay(for: date).timeIntervalSince1970
        return "\(Int(day))|\(type.rawValue)|\(Int((amount * 100).rounded()))"
    }

    private func updateBill(_ bill: PendingBill, _ update: (inout PendingBill) -> Void) {
        guard let index = bills.firstIndex(where: { $0.id == bill.id }) else { return }
        update(&bills[index])
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()
}

private enum SceneBillPickerMode {
    case type
    case category
}

private struct SceneBillPickerRequest: Identifiable {
    let id = UUID()
    let bill: PendingBill
    let mode: SceneBillPickerMode
}

private enum SceneDateTimeText {
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    static func string(_ date: Date) -> String {
        "\(DateText.shortFormatter.string(from: date)) \(timeFormatter.string(from: date))"
    }
}

private struct SceneBillPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \CategoryItem.order) private var categories: [CategoryItem]

    let bill: PendingBill
    let mode: SceneBillPickerMode
    let onSelect: (RecordType?, String?, String?) -> Void

    @State private var selectedType: RecordType
    @State private var selectedTop: String
    @State private var selectedSub: String

    init(
        bill: PendingBill,
        mode: SceneBillPickerMode,
        onSelect: @escaping (RecordType?, String?, String?) -> Void
    ) {
        self.bill = bill
        self.mode = mode
        self.onSelect = onSelect
        _selectedType = State(initialValue: bill.type)
        _selectedTop = State(initialValue: bill.category)
        _selectedSub = State(initialValue: bill.subCategory)
    }

    private var topLevel: [CategoryItem] {
        categories.filter { $0.parentName == nil && !$0.isArchived }
    }

    private var children: [CategoryItem] {
        categories.filter { $0.parentName == selectedTop && !$0.isArchived }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if mode == .type {
                    Picker("", selection: $selectedType) {
                        ForEach(RecordType.allCases) { type in
                            Text(type.title).tag(type)
                        }
                    }
                    .pickerStyle(.wheel)
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                    .frame(height: 220)
                } else {
                    HStack(spacing: 0) {
                        Picker("", selection: $selectedTop) {
                            ForEach(topLevel) { item in
                                Text(item.name).tag(item.name)
                            }
                        }
                        .pickerStyle(.wheel)
                        .labelsHidden()
                        .frame(maxWidth: .infinity)

                        Picker("", selection: $selectedSub) {
                            ForEach(children) { item in
                                Text(item.name).tag(item.name)
                            }
                        }
                        .pickerStyle(.wheel)
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                    }
                    .frame(height: 260)
                }
                Spacer(minLength: 0)
            }
            .background(Theme.background)
            .navigationTitle(mode == .type ? "选择类型" : "选择分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.Common.close) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.Common.done) {
                        switch mode {
                        case .type:
                            onSelect(selectedType, nil, nil)
                        case .category:
                            onSelect(nil, selectedTop, selectedSub)
                        }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                if mode == .category {
                    if !topLevel.contains(where: { $0.name == selectedTop }),
                       let first = topLevel.first {
                        selectedTop = first.name
                    }
                    if !children.contains(where: { $0.name == selectedSub }),
                       let first = children.first {
                        selectedSub = first.name
                    }
                }
            }
            .onChange(of: selectedTop) { _, _ in
                if !children.contains(where: { $0.name == selectedSub }),
                   let first = children.first {
                    selectedSub = first.name
                }
            }
        }
        .tint(Theme.brand)
        .presentationDetents([.height(mode == .type ? 310 : 360)])
        .presentationBackground(Theme.background)
    }
}

private struct SceneDateTimePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Date
    let onSave: (Date) -> Void

    init(date: Date, onSave: @escaping (Date) -> Void) {
        _draft = State(initialValue: date)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            DatePicker(
                "",
                selection: $draft,
                displayedComponents: [.date, .hourAndMinute]
            )
            .datePickerStyle(.wheel)
            .labelsHidden()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .background(Theme.background)
            .navigationTitle("选择时间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.Common.close) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.Common.done) {
                        onSave(draft)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .tint(Theme.brand)
        .presentationDetents([.height(360)])
        .presentationBackground(Theme.background)
    }
}

private struct MainLedgerDayOverlay: View {
    let bill: PendingBill
    let day: Date
    let records: [RecordItem]
    let onAdd: (() -> Void)?
    let onDelete: (() -> Void)?
    let onClose: () -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onClose()
                    }

                VStack(spacing: 0) {
                    header
                    Divider()

                    recognizedBillCard
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)

                    Divider()

                    ScrollView {
                        mainLedgerSection
                            .padding(.horizontal, 16)
                            .padding(.top, 12)
                            .padding(.bottom, 16)
                    }
                    .scrollIndicators(.hidden)

                    if onAdd != nil || onDelete != nil {
                        Divider()
                        actions
                    }
                }
                .frame(width: min(geo.size.width - 32, 460), height: min(geo.size.height * 0.74, 640))
                .background(Theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .shadow(color: .black.opacity(0.24), radius: 28, y: 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.Scene.duplicateCompareTitle)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(day.formatted(date: .long, time: .omitted))
                    .font(AppFont.small)
                    .foregroundStyle(Theme.text3)
            }
            Spacer(minLength: 8)
            Button(L10n.Common.close) {
                onClose()
            }
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(Theme.brand)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    private var recognizedBillCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                Text(L10n.Scene.recognizedResult)
                    .font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 8)
                Text(L10n.Scene.duplicatePendingAdd)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.brand)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Theme.brandSoft, in: Capsule())
            }
            .foregroundStyle(Theme.brand)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(bill.remark.isEmpty ? "未备注" : bill.remark)
                    .font(AppFont.important)
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                Spacer(minLength: 6)
                Text(String(format: "%.2f", bill.amount))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(bill.type == .income ? Theme.income : Theme.text)
                    .monospacedDigit()
            }

            HStack(spacing: 6) {
                Text(bill.date.formatted(date: .omitted, time: .shortened))
                Text(bill.type.title)
                    .foregroundStyle(bill.type == .income ? Theme.income : Theme.expense)
                Text("\(bill.category) / \(bill.subCategory)")
            }
            .font(AppFont.small)
            .foregroundStyle(Theme.text3)
        }
        .padding(12)
        .background(Theme.brandSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.brand.opacity(0.16), lineWidth: 1)
        }
    }

    private var mainLedgerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(L10n.Scene.mainLedgerTitle)
                    .font(AppFont.smallMedium)
                    .foregroundStyle(Theme.text3)
                Text("· \(records.count) 笔")
                    .font(AppFont.small)
                    .foregroundStyle(Theme.text3)
                Spacer()
            }
            .textCase(nil)

            if records.isEmpty {
                Text(L10n.Scene.mainLedgerEmpty)
                    .font(AppFont.secondary)
                    .foregroundStyle(Theme.text3)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else {
                VStack(spacing: 0) {
                    ForEach(records, id: \.persistentModelID) { record in
                        mainRecordRow(record)
                        if record.persistentModelID != records.last?.persistentModelID {
                            Divider()
                                .padding(.leading, 2)
                        }
                    }
                }
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Theme.border, lineWidth: 1)
                }
            }
        }
    }

    private func mainRecordRow(_ record: RecordItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(record.remark.isEmpty ? "未备注" : record.remark)
                    .font(AppFont.important)
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                Spacer(minLength: 6)
                Text(String(format: "%.2f", record.amount))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(record.type == .income ? Theme.income : Theme.text)
                    .monospacedDigit()
            }
            HStack(spacing: 6) {
                Text(record.date.formatted(date: .omitted, time: .shortened))
                Text(record.type.title)
                    .foregroundStyle(record.type == .income ? Theme.income : Theme.expense)
                Text("\(record.category) / \(record.subCategory)")
                if isSameAmountAndType(record) {
                    Text(L10n.Scene.duplicateSameAmount)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.brand)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.brandSoft, in: Capsule())
                }
            }
            .font(AppFont.small)
            .foregroundStyle(Theme.text3)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func isSameAmountAndType(_ record: RecordItem) -> Bool {
        record.type == bill.type && abs(record.amount - bill.amount) < 0.005
    }

    @ViewBuilder
    private var actions: some View {
        if onAdd != nil || onDelete != nil {
            HStack(spacing: 10) {
                if let onDelete {
                    Button(role: .destructive, action: onDelete) {
                    Text(L10n.Scene.duplicateDeleteResult)
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .foregroundStyle(Theme.expense)
                        .background(Theme.expense.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                }

                if let onAdd {
                    Button(action: onAdd) {
                        Text(L10n.Scene.duplicateAddAnyway)
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                            .foregroundStyle(.white)
                            .background(Theme.brand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
    }
}
