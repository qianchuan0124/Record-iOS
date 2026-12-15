import Foundation
import LocalAuthentication
import Observation

extension Notification.Name {
    static let appLockStateChanged = Notification.Name("com.chuanqianpersonalteam.RecordiOS.appLockStateChanged")
}

protocol BiometricAuthenticating {
    func canAuthenticate() -> Bool
    func authenticate(reason: String) async -> Result<Void, Error>
}

struct SystemBiometricAuthenticator: BiometricAuthenticating {
    func canAuthenticate() -> Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    func authenticate(reason: String) async -> Result<Void, Error> {
        let context = LAContext()
        context.localizedCancelTitle = L10n.Common.cancel
        do {
            try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: reason
            )
            return .success(())
        } catch {
            return .failure(error)
        }
    }
}

@MainActor
@Observable
final class AppLockManager {
    static let shared = AppLockManager()
    static let enabledKey = "record.security.faceIDEnabled"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let authenticator: BiometricAuthenticating

    private(set) var isEnabled: Bool
    private(set) var isLocked: Bool
    private(set) var isAuthenticating = false
    private(set) var errorMessage: String?
    private var shouldAutoUnlock = false

    init(
        defaults: UserDefaults = .standard,
        authenticator: (any BiometricAuthenticating)? = nil
    ) {
        self.defaults = defaults
        self.authenticator = authenticator ?? SystemBiometricAuthenticator()
        #if DEBUG
        let enabled = !AppEnvironment.isUITesting && defaults.bool(forKey: Self.enabledKey)
        #else
        let enabled = defaults.bool(forKey: Self.enabledKey)
        #endif
        isEnabled = enabled
        isLocked = enabled
        shouldAutoUnlock = enabled
    }

    func enableFaceID() async -> Bool {
        guard !isAuthenticating else { return false }
        errorMessage = nil
        guard authenticator.canAuthenticate() else {
            errorMessage = L10n.Security.faceIdUnavailable
            return false
        }
        isAuthenticating = true
        defer { isAuthenticating = false }
        switch await authenticator.authenticate(reason: L10n.Security.faceIdEnableReason) {
        case .success:
            isEnabled = true
            defaults.set(true, forKey: Self.enabledKey)
            setLocked(false)
            shouldAutoUnlock = false
            return true
        case .failure(let error):
            errorMessage = message(for: error)
            return false
        }
    }

    func disableFaceID() {
        isEnabled = false
        shouldAutoUnlock = false
        defaults.set(false, forKey: Self.enabledKey)
        setLocked(false)
        errorMessage = nil
    }

    func lockIfNeeded() {
        guard isEnabled else { return }
        setLocked(true)
        shouldAutoUnlock = true
    }

    func unlockIfNeeded() async {
        guard isEnabled, isLocked, shouldAutoUnlock else { return }
        await authenticateToUnlock()
    }

    func unlock() async {
        guard isEnabled, isLocked else { return }
        await authenticateToUnlock()
    }

    private func authenticateToUnlock() async {
        guard !isAuthenticating else { return }
        errorMessage = nil
        isAuthenticating = true
        defer { isAuthenticating = false }
        shouldAutoUnlock = false
        switch await authenticator.authenticate(reason: L10n.Security.faceIdUnlockReason) {
        case .success:
            shouldAutoUnlock = false
            setLocked(false)
        case .failure(let error):
            shouldAutoUnlock = false
            errorMessage = message(for: error)
        }
    }

    private func setLocked(_ locked: Bool) {
        guard isLocked != locked else { return }
        isLocked = locked
        NotificationCenter.default.post(name: .appLockStateChanged, object: nil)
    }

    private func message(for error: Error) -> String {
        switch (error as NSError).code {
        case LAError.Code.biometryNotAvailable.rawValue,
             LAError.Code.biometryNotEnrolled.rawValue,
             LAError.Code.biometryLockout.rawValue,
             LAError.Code.passcodeNotSet.rawValue:
            return L10n.Security.faceIdUnavailable
        default:
            return L10n.Security.faceIdFailed
        }
    }
}
