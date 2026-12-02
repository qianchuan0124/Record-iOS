import Foundation

nonisolated enum SceneProfileRemoteError: LocalizedError {
    case invalidURL
    case insecureScheme
    case requestFailed
    case tooLarge
    case invalidPayload

    var errorDescription: String? {
        switch self {
        case .invalidURL: "远端配置地址无效"
        case .insecureScheme: "远端配置必须使用 HTTPS"
        case .requestFailed: "远端配置请求失败"
        case .tooLarge: "远端配置内容过大"
        case .invalidPayload: "远端配置格式不正确"
        }
    }
}

nonisolated enum SceneProfileRemoteService {
    private struct RemoteFile: Decodable {
        let profiles: [RemoteProfile]
    }

    private struct RemoteProfile: Decodable {
        let id: UUID
        let name: String
        let keywords: [String]?
        let excludeKeywords: [String]?
        let dateDirection: String?
        let merchantDirection: String?
        let maxDistance: Double?
        let ignoreWords: [String]?
        let ignoreRegex: [String]?
        let isEnabled: Bool?
        let priority: Int?
        let version: Int?
    }

    static func fetch(from url: URL) async throws -> [SceneRecognitionProfile] {
        guard url.scheme == "https" else {
            throw SceneProfileRemoteError.insecureScheme
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            throw SceneProfileRemoteError.requestFailed
        }
        guard data.count <= 2 * 1024 * 1024 else {
            throw SceneProfileRemoteError.tooLarge
        }
        guard let file = try? JSONDecoder().decode(RemoteFile.self, from: data),
              file.profiles.count <= 200,
              file.profiles.allSatisfy({
                  !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                  $0.name.count <= 100 &&
                  ($0.keywords?.count ?? 0) <= 100 &&
                  ($0.ignoreWords?.count ?? 0) <= 500 &&
                  ($0.ignoreRegex ?? []).allSatisfy { $0.count <= 200 }
              }) else {
            throw SceneProfileRemoteError.invalidPayload
        }

        let now = Date()
        return file.profiles.map { item in
            SceneRecognitionProfile(
                id: item.id,
                name: item.name,
                keywords: item.keywords ?? [],
                excludeKeywords: item.excludeKeywords ?? [],
                dateDirection: SceneDirection(rawValue: item.dateDirection ?? "") ?? .nearest,
                merchantDirection: SceneDirection(rawValue: item.merchantDirection ?? "") ?? .nearest,
                maxDistance: min(max(item.maxDistance ?? 0.18, 0.05), 0.35),
                ignoreWords: item.ignoreWords ?? [],
                ignoreRegex: item.ignoreRegex ?? [],
                isEnabled: item.isEnabled ?? true,
                priority: item.priority,
                source: "remote",
                version: item.version ?? 1,
                createdAt: now,
                updatedAt: now
            )
        }
    }
}
