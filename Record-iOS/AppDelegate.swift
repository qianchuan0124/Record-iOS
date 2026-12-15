import Observation
import SwiftData
import SwiftUI
import UIKit

extension Notification.Name {
    static let importBillRequested = Notification.Name("com.chuanqianpersonalteam.RecordiOS.importBillRequested")
    static let sceneReviewRequested = Notification.Name("com.chuanqianpersonalteam.RecordiOS.sceneReviewRequested")
}

@MainActor
@Observable
final class AppRouter {
    static let shared = AppRouter()

    var importRequest: UUID?
    var sceneReviewRequest: UUID?
    var suppressPendingNotice = false

    func requestBillImport() {
        importRequest = UUID()
        NotificationCenter.default.post(name: .importBillRequested, object: nil)
    }

    func consumeImportRequest() {
        importRequest = nil
    }

    func requestSceneReview(recordID: UUID) {
        sceneReviewRequest = recordID
        suppressPendingNotice = true
        NotificationCenter.default.post(name: .sceneReviewRequested, object: nil)
    }

    func consumeSceneReviewRequest() {
        sceneReviewRequest = nil
    }
}

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    static let importShortcutType = "com.chuanqianpersonalteam.RecordiOS.importBill"

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        AppLaunchTiming.begin()
        AppEnvironment.prepareForUITesting()
        PendingImportLog.write("app didFinishLaunching")
        application.shortcutItems = [
            UIApplicationShortcutItem(
                type: Self.importShortcutType,
                localizedTitle: "导入账单照片或录屏",
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "doc.text.viewfinder")
            )
        ]

        if let shortcut = launchOptions?[.shortcutItem] as? UIApplicationShortcutItem {
            Self.handleShortcut(shortcut)
        }
        return true
    }

    func application(
        _ application: UIApplication,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        PendingImportLog.write("shortcut perform type=\(shortcutItem.type) title=\(shortcutItem.localizedTitle)")
        completionHandler(Self.handleShortcut(shortcutItem))
    }

    @discardableResult
    static func handleShortcut(_ shortcutItem: UIApplicationShortcutItem) -> Bool {
        PendingImportLog.write("shortcut import requested type=\(shortcutItem.type) title=\(shortcutItem.localizedTitle)")
        AppRouter.shared.requestBillImport()
        return true
    }
}


final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var lockWindow: UIWindow?
    private var lockObserver: NSObjectProtocol?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        PendingImportLog.write("scene willConnect shortcut=\(connectionOptions.shortcutItem?.type ?? "nil")")
        if let shortcut = connectionOptions.shortcutItem {
            AppDelegate.handleShortcut(shortcut)
        }
        for context in connectionOptions.urlContexts {
            Self.handleSceneURL(context.url)
        }

        guard let windowScene = scene as? UIWindowScene else {
            PendingImportLog.write("scene not window")
            return
        }
        let window = UIWindow(windowScene: windowScene)
        let appLock = AppLockManager.shared
        let root = ContentView()
            .environment(AppEnvironment.toast)
            .environment(PendingBillStore.shared)
            .environment(AppRouter.shared)
            .environment(appLock)
            .modelContainer(AppEnvironment.container)
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        self.window = window

        lockObserver = NotificationCenter.default.addObserver(
            forName: .appLockStateChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.syncLockWindow()
            }
        }
        if appLock.isLocked {
            syncLockWindow()
        }

        #if DEBUG
        if CommandLine.arguments.contains("-simulateShortcut") {
            AppDelegate.handleShortcut(
                UIApplicationShortcutItem(
                    type: AppDelegate.importShortcutType,
                    localizedTitle: "导入账单照片或录屏"
                )
            )
        }
        #endif
    }

    @MainActor
    private func syncLockWindow() {
        let locked = AppLockManager.shared.isLocked
        if locked {
            if lockWindow == nil, let windowScene = window?.windowScene {
                let window = UIWindow(windowScene: windowScene)
                window.rootViewController = UIHostingController(rootView: AppLockView().environment(AppLockManager.shared))
                window.windowLevel = .alert + 1
                window.backgroundColor = .clear
                lockWindow = window
            }
            lockWindow?.isHidden = false
            lockWindow?.makeKeyAndVisible()
        } else {
            lockWindow?.isHidden = true
            window?.makeKeyAndVisible()
        }
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        AppLockManager.shared.lockIfNeeded()
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        AppLockManager.shared.lockIfNeeded()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        Task { @MainActor in
            await AppLockManager.shared.unlockIfNeeded()
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        for context in URLContexts {
            Self.handleSceneURL(context.url)
        }
    }

    private static func handleSceneURL(_ url: URL) {
        guard url.scheme == "recordios", url.host == "scene" else { return }
        let components = url.pathComponents.filter { $0 != "/" }
        guard let value = components.first, let id = UUID(uuidString: value) else { return }
        AppRouter.shared.requestSceneReview(recordID: id)
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(AppDelegate.handleShortcut(shortcutItem))
    }
}
