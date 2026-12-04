import Foundation

enum SyncDeviceIdentity {
    private static let key = "record.sync.deviceID"

    static var current: String {
        if let value = UserDefaults.standard.string(forKey: key), !value.isEmpty {
            return value
        }
        let value = UUID().uuidString
        UserDefaults.standard.set(value, forKey: key)
        return value
    }
}
