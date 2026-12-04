import Foundation

enum SyncPlatform: String, Codable {
    case ios
    case desktop
    case unknown

    var displayName: String {
        switch self {
        case .ios: return "iOS"
        case .desktop: return "Mac"
        case .unknown: return "未知"
        }
    }
}
