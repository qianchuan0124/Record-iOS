import Foundation
import Observation

nonisolated struct AIProvider: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var name: String
    var endpoint: String
    var model: String

    init(
        id: UUID = UUID(),
        name: String,
        endpoint: String,
        model: String
    ) {
        self.id = id
        self.name = name
        self.endpoint = endpoint
        self.model = model
    }
}

nonisolated enum AIProviderPersistence {
    static let providersKey = "ai.providers"
    static let activeKey = "ai.providers.active"

    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    static func load() -> (providers: [AIProvider], activeID: UUID?) {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: providersKey),
           let providers = try? decoder.decode([AIProvider].self, from: data),
           !providers.isEmpty {
            let active = defaults.string(forKey: activeKey).flatMap(UUID.init(uuidString:))
            return (providers, active ?? providers.first?.id)
        }

        let legacyEndpoint = defaults.string(forKey: AIConfiguration.endpointKey) ?? AIConfiguration.defaultEndpoint
        let legacyModel = defaults.string(forKey: AIConfiguration.modelKey) ?? AIConfiguration.defaultModel
        let provider = AIProvider(
            name: "DeepSeek",
            endpoint: legacyEndpoint,
            model: legacyModel
        )
        if let legacyKey = KeychainStore.get(
            service: AIConfiguration.keychainService,
            account: AIConfiguration.keychainAccount
        ) {
            KeychainStore.set(
                legacyKey,
                service: AIConfiguration.keychainService,
                account: provider.id.uuidString
            )
        }
        save([provider], activeID: provider.id)
        return ([provider], provider.id)
    }

    static func save(_ providers: [AIProvider], activeID: UUID?) {
        let defaults = UserDefaults.standard
        if let data = try? encoder.encode(providers) {
            defaults.set(data, forKey: providersKey)
        }
        if let activeID {
            defaults.set(activeID.uuidString, forKey: activeKey)
        } else {
            defaults.removeObject(forKey: activeKey)
        }
    }
}

@MainActor
@Observable
final class AIProviderStore {
    static let shared = AIProviderStore()

    private(set) var providers: [AIProvider]
    private(set) var activeID: UUID?

    init() {
        let loaded = AIProviderPersistence.load()
        providers = loaded.providers
        activeID = loaded.activeID ?? loaded.providers.first?.id
        if activeID == nil, let first = providers.first {
            activeID = first.id
        }
        persist()
    }

    var activeProvider: AIProvider? {
        providers.first { $0.id == activeID } ?? providers.first
    }

    func setActive(_ id: UUID) {
        guard providers.contains(where: { $0.id == id }) else { return }
        activeID = id
        persist()
    }

    func setModel(_ model: String, for id: UUID) {
        guard let index = providers.firstIndex(where: { $0.id == id }) else { return }
        providers[index].model = model
        persist()
    }

    func upsert(_ provider: AIProvider) {
        if let index = providers.firstIndex(where: { $0.id == provider.id }) {
            providers[index] = provider
        } else {
            providers.append(provider)
            if activeID == nil {
                activeID = provider.id
            }
        }
        persist()
    }

    func delete(_ id: UUID) {
        providers.removeAll { $0.id == id }
        KeychainStore.delete(service: AIConfiguration.keychainService, account: id.uuidString)
        if activeID == id {
            activeID = providers.first?.id
        }
        persist()
    }

    func apiKey(for id: UUID) -> String {
        KeychainStore.get(service: AIConfiguration.keychainService, account: id.uuidString) ?? ""
    }

    func setAPIKey(_ key: String, for id: UUID) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            KeychainStore.delete(service: AIConfiguration.keychainService, account: id.uuidString)
        } else {
            KeychainStore.set(trimmed, service: AIConfiguration.keychainService, account: id.uuidString)
        }
    }

    private func persist() {
        AIProviderPersistence.save(providers, activeID: activeID)
    }
}
