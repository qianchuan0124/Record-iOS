import SwiftUI

struct AppLockView: View {
    @Environment(AppLockManager.self) private var appLock
    @AppStorage("record.appearance") private var appearance = "system"

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()

            VStack(spacing: 16) {
                Image(systemName: "faceid")
                    .font(.system(size: 52, weight: .semibold))
                    .foregroundStyle(Theme.brand)
                    .frame(width: 96, height: 96)
                    .background(Theme.brandSoft, in: RoundedRectangle(cornerRadius: 26, style: .continuous))

                Text(L10n.Security.faceIdLockedTitle)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Theme.text)

                Text(L10n.Security.faceIdLockedHint)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.text3)
                    .multilineTextAlignment(.center)

                Button {
                    Task { await appLock.unlock() }
                } label: {
                    HStack(spacing: 8) {
                        if appLock.isAuthenticating {
                            ProgressView()
                                .tint(.white)
                        }
                        Text(appLock.isAuthenticating ? L10n.Security.faceIdAuthenticating : L10n.Security.faceIdVerify)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(Theme.brandGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(appLock.isAuthenticating)
                .padding(.top, 4)

                if let message = appLock.errorMessage {
                    Text(message)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.expense)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 32)
        }
        .accessibilityIdentifier("app.lock.screen")
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .preferredColorScheme(preferredScheme)
    }

    private var preferredScheme: ColorScheme? {
        switch appearance {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }
}
