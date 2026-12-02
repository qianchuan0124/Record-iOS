import Foundation

@MainActor
enum ScenePublicProfileService {
    private static let lastAttemptKey = "scene.public.lastAttempt"
    private static let minimumInterval: TimeInterval = 15 * 60

    static func sync(force: Bool = false) async -> Int? {
        if !force,
           let last = UserDefaults.standard.object(forKey: lastAttemptKey) as? Date,
           Date().timeIntervalSince(last) < minimumInterval {
            return nil
        }
        UserDefaults.standard.set(Date(), forKey: lastAttemptKey)

        var fetched: [SceneRecognitionProfile] = []
        for source in ScenePublicConfigCatalog.sources {
            do {
                let profiles = try await SceneProfileRemoteService.fetch(from: source.url)
                fetched.append(contentsOf: profiles)
            } catch {
                return nil
            }
        }
        SceneProfileStore.shared.replaceRemoteProfiles(fetched)
        return fetched.count
    }
}
