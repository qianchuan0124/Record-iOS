import Observation
import SwiftData
import SwiftUI
import UIKit

extension Notification.Name {
    static let importBillRequested = Notification.Name("com.chuanqianpersonalteam.RecordiOS.importBillRequested")
    static let pendingReviewRequested = Notification.Name("com.chuanqianpersonalteam.RecordiOS.pendingReviewRequested")
}

@MainActor
@Observable
final class AppRouter {
    static let shared = AppRouter()

    var importRequest: UUID?
    var pendingReviewRequest: UUID?

    func requestBillImport() {
        importRequest = UUID()
        NotificationCenter.default.post(name: .importBillRequested, object: nil)
    }

    func consumeImportRequest() {
        importRequest = nil
    }

    func requestPendingReview() {
        pendingReviewRequest = UUID()
        NotificationCenter.default.post(name: .pendingReviewRequested, object: nil)
    }

    func consumePendingReviewRequest() {
        pendingReviewRequest = nil
    }
}

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    static let importShortcutType = "com.chuanqianpersonalteam.RecordiOS.importBill"

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        PendingImportLog.write("app didFinishLaunching")
        application.shortcutItems = [
            UIApplicationShortcutItem(
                type: Self.importShortcutType,
                localizedTitle: "导入账单图或录屏",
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

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        PendingImportLog.write("scene willConnect shortcut=\(connectionOptions.shortcutItem?.type ?? "nil")")
        if let shortcut = connectionOptions.shortcutItem {
            AppDelegate.handleShortcut(shortcut)
        }

        guard let windowScene = scene as? UIWindowScene else {
            PendingImportLog.write("scene not window")
            return
        }
        let window = UIWindow(windowScene: windowScene)
        let root = ContentView()
            .environment(AppEnvironment.toast)
            .environment(PendingBillStore.shared)
            .environment(AppRouter.shared)
            .modelContainer(AppEnvironment.container)
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        self.window = window

        #if DEBUG
        if CommandLine.arguments.contains("-simulateShortcut") {
            AppDelegate.handleShortcut(
                UIApplicationShortcutItem(
                    type: AppDelegate.importShortcutType,
                    localizedTitle: "导入账单图或录屏"
                )
            )
        }
        #endif
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(AppDelegate.handleShortcut(shortcutItem))
    }
}
