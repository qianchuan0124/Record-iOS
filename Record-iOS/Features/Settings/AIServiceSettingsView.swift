import SwiftUI

struct AIServiceSettingsView: View {
    @Environment(ToastCenter.self) private var toast
    @AppStorage(AIConfiguration.enabledKey) private var enabled = false
    @State private var store = AIProviderStore.shared
    @State private var showEditor = false
    @State private var editingProvider: AIProvider?
    @State private var balances: [UUID: String] = [:]
    @State private var refreshingBalances = false
    @State private var modelOptions: [String] = []
    @State private var loadingModels = false
    @State private var modelError = ""

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .background(Theme.background)

            ScrollView {
                LazyVStack(spacing: 10) {
                    providerListHeader
                        .padding(.bottom, 2)

                    if store.providers.isEmpty {
                        emptyState
                    } else {
                        ForEach(store.providers) { provider in
                            providerRow(provider)
                        }
                    }

                    privacy
                        .padding(.top, 4)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background)
        }
        .background(Theme.background.ignoresSafeArea())
        .pushedPageChrome(title: L10n.Settings.aiTitle)
        .sheet(isPresented: $showEditor) {
            AIProviderEditorView(provider: editingProvider) { provider, apiKey, isNew in
                store.upsert(provider)
                store.setAPIKey(apiKey, for: provider.id)
                if isNew || store.activeID == nil {
                    store.setActive(provider.id)
                }
                Task { await refreshBalances() }
            }
        }
        .task {
            await refreshBalances()
            await loadActiveModels()
        }
        .onChange(of: store.providers) { _, _ in
            Task { await refreshBalances() }
            Task { await loadActiveModels() }
        }
        .onChange(of: store.activeID) { _, _ in
            Task { await loadActiveModels() }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(Theme.brandGradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(store.activeProvider?.name ?? L10n.Settings.aiNoService)
                        .font(.system(size: 20, weight: .bold))
                    Text(L10n.Settings.aiServiceDesc)
                        .font(AppFont.small)
                        .foregroundStyle(Theme.text3)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Text(enabled ? L10n.Settings.aiEnabled : L10n.Settings.aiNotConfigured)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(enabled ? Theme.brand : Theme.text3)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background((enabled ? Theme.brandSoft : Theme.subtle), in: Capsule())
            }

            Toggle(L10n.Settings.aiEnable, isOn: $enabled)
                .tint(Theme.brand)
                .font(AppFont.important)

            HStack(spacing: 5) {
                Text(L10n.Settings.aiBalance)
                    .font(AppFont.small)
                    .foregroundStyle(Theme.text3)
                Text(store.activeID.flatMap { balances[$0] } ?? "—")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(store.activeID.flatMap { balances[$0] } == nil ? Theme.text3 : Theme.brand)
                    .monospacedDigit()
            }

            if let active = store.activeProvider {
                HStack(spacing: 8) {
                    Text(L10n.Settings.aiModel)
                        .font(AppFont.small)
                        .foregroundStyle(Theme.text3)
                    Spacer(minLength: 8)
                    Menu {
                        if loadingModels {
                            Text(L10n.Settings.aiFetchModels)
                        } else if modelOptions.isEmpty {
                            Text("暂无模型")
                        } else {
                            ForEach(modelOptions, id: \.self) { model in
                                Button {
                                    store.setModel(model, for: active.id)
                                } label: {
                                    if model == active.model {
                                        Label(model, systemImage: "checkmark")
                                    } else {
                                        Text(model)
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(loadingModels ? "加载中…" : active.model)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.brand)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Theme.brand)
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 28)
                        .background(Theme.brandSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(loadingModels)
                }

                if !modelError.isEmpty {
                    Text(modelError)
                        .font(AppFont.small)
                        .foregroundStyle(Theme.expense)
                }
            }
        }
    }

    private func loadActiveModels() async {
        guard let active = store.activeProvider else {
            modelOptions = []
            modelError = ""
            return
        }
        let key = store.apiKey(for: active.id)
        guard !key.isEmpty else {
            modelOptions = []
            modelError = ""
            return
        }
        loadingModels = true
        modelError = ""
        defer { loadingModels = false }
        do {
            let fetched = try await AIModelService.shared.fetchModels(apiKey: key, endpoint: active.endpoint)
            modelOptions = fetched.contains(active.model) ? fetched : [active.model] + fetched
        } catch {
            modelError = error.localizedDescription
        }
    }

    private var providerListHeader: some View {
        HStack {
            Text(L10n.Settings.aiProviderList)
                .font(AppFont.smallMedium)
                .foregroundStyle(Theme.text3)
            Spacer()
            Button {
                Task { await refreshBalances() }
            } label: {
                Image(systemName: refreshingBalances ? "arrow.triangle.2.circlepath" : "arrow.clockwise")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.text3)
                    .frame(width: 28, height: 28)
                    .background(Theme.subtle, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(refreshingBalances)

            Button {
                editingProvider = nil
                showEditor = true
            } label: {
                Label(L10n.Settings.aiAddService, systemImage: "plus")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.brand)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(Theme.brandSoft, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 2)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 26))
                .foregroundStyle(Theme.text3)
            Text(L10n.Settings.aiNoService)
                .font(AppFont.small)
                .foregroundStyle(Theme.text3)
            Button(L10n.Settings.aiAddService) {
                editingProvider = nil
                showEditor = true
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.brand)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
    }

    private func providerRow(_ provider: AIProvider) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(provider.id == store.activeID ? Theme.brandGradient : LinearGradient(colors: [Theme.subtle, Theme.subtle], startPoint: .top, endPoint: .bottom))
                Image(systemName: "sparkles")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(provider.id == store.activeID ? .white : Theme.text3)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(provider.name)
                        .font(AppFont.important)
                        .foregroundStyle(Theme.text)
                    if provider.id == store.activeID {
                        Text(L10n.Settings.aiCurrent)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.brand)
                            .padding(.horizontal, 6)
                            .frame(height: 18)
                            .background(Theme.brandSoft, in: Capsule())
                    }
                }
                Text(provider.model)
                    .font(AppFont.small)
                    .foregroundStyle(Theme.text2)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                Text(balances[provider.id] ?? "—")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(balances[provider.id] == nil ? Theme.text3 : Theme.brand)
                    .monospacedDigit()
                Text(L10n.Settings.aiBalance)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.text3)
            }

            Menu {
                Button {
                    store.setActive(provider.id)
                } label: {
                    Label(L10n.Settings.aiSetCurrent, systemImage: "checkmark.circle")
                }
                Button {
                    editingProvider = provider
                    showEditor = true
                } label: {
                    Label(L10n.Settings.aiEdit, systemImage: "pencil")
                }
                Button(role: .destructive) {
                    store.delete(provider.id)
                } label: {
                    Label(L10n.Settings.aiDelete, systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.text3)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(13)
        .background(
            provider.id == store.activeID ? Theme.brandSoft.opacity(0.55) : Theme.surface,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(provider.id == store.activeID ? Theme.brand.opacity(0.28) : Theme.border, lineWidth: 1)
        }
        .onTapGesture {
            store.setActive(provider.id)
        }
    }

    private func refreshBalances() async {
        guard !store.providers.isEmpty else {
            balances = [:]
            return
        }
        refreshingBalances = true
        var updated: [UUID: String] = [:]
        for provider in store.providers {
            let key = store.apiKey(for: provider.id)
            guard !key.isEmpty else { continue }
            if let balance = try? await AIModelService.shared.fetchBalance(apiKey: key, endpoint: provider.endpoint) {
                updated[provider.id] = balance.display
            }
        }
        balances = updated
        refreshingBalances = false
    }

    private var privacy: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock.shield")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.text3)
            Text(L10n.Settings.aiPrivacyShort)
                .font(AppFont.small)
                .foregroundStyle(Theme.text3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 2)
        .padding(.top, 8)
    }
}

private struct AIProviderEditorView: View {
    @Environment(\.dismiss) private var dismiss
    let original: AIProvider?
    let onSave: (AIProvider, String, Bool) -> Void

    @State private var name: String
    @State private var endpoint: String
    @State private var model: String
    @State private var apiKey: String
    @State private var models: [String] = []
    @State private var loadingModels = false
    @State private var modelError = ""

    init(provider: AIProvider?, onSave: @escaping (AIProvider, String, Bool) -> Void) {
        self.original = provider
        self.onSave = onSave
        _name = State(initialValue: provider?.name ?? "DeepSeek")
        _endpoint = State(initialValue: provider?.endpoint ?? AIConfiguration.defaultEndpoint)
        _model = State(initialValue: provider?.model ?? AIConfiguration.defaultModel)
        _apiKey = State(initialValue: provider.map { AIProviderStore.shared.apiKey(for: $0.id) } ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(L10n.Settings.aiServiceName) {
                    TextField(L10n.Settings.aiServiceName, text: $name)
                }

                Section(L10n.Settings.aiConnection) {
                    TextField(L10n.Settings.aiEndpoint, text: $endpoint)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    TextField(L10n.Settings.aiModel, text: $model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    if !models.isEmpty {
                        Picker(L10n.Settings.aiModel, selection: $model) {
                            ForEach(models, id: \.self) { item in
                                Text(item).tag(item)
                            }
                        }
                    }

                    SecureField(L10n.Settings.aiApiKey, text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Button {
                        loadModels()
                    } label: {
                        HStack {
                            Text(L10n.Settings.aiFetchModels)
                            if loadingModels {
                                Spacer()
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(loadingModels)

                    if !modelError.isEmpty {
                        Text(modelError)
                            .font(AppFont.small)
                            .foregroundStyle(Theme.expense)
                    }
                }

                Section {
                    Button(L10n.Settings.aiSave) {
                        let provider = AIProvider(
                            id: original?.id ?? UUID(),
                            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                            endpoint: endpoint.trimmingCharacters(in: .whitespacesAndNewlines),
                            model: model.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                        onSave(provider, apiKey, original == nil)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(original == nil ? L10n.Settings.aiAddService : L10n.Settings.aiEditService)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.Common.cancel) { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(L10n.Common.done) {
                        KeyboardDismissal.dismiss()
                    }
                }
            }
        }
    }

    private func loadModels() {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            modelError = L10n.Settings.aiNeedKey
            return
        }
        loadingModels = true
        modelError = ""
        Task { @MainActor in
            defer { loadingModels = false }
            do {
                let fetched = try await AIModelService.shared.fetchModels(apiKey: key, endpoint: endpoint)
                models = fetched
                if !fetched.contains(model), let first = fetched.first {
                    model = first
                }
            } catch {
                modelError = error.localizedDescription
            }
        }
    }
}
