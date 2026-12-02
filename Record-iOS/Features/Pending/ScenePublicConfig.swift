import Foundation

nonisolated struct ScenePublicConfigSource: Identifiable, Sendable {
    let id: String
    let title: String
    let url: URL
}

nonisolated enum ScenePublicConfigCatalog {
    static let sources: [ScenePublicConfigSource] = [
        ScenePublicConfigSource(
            id: "official",
            title: "Record 公共策略",
            url: URL(string: "https://raw.githubusercontent.com/qianchuan0124/Record-iOS/main/public-profiles.json")!
        )
    ]
}
