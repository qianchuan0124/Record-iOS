import SwiftUI
import SwiftData

@MainActor
enum AppEnvironment {
    static let toast = ToastCenter()

    static var isUITesting: Bool {
        ProcessInfo.processInfo.arguments.contains("-uiTest")
    }

    static func prepareForUITesting() {
        guard isUITesting else { return }
        UserDefaults.standard.removeObject(forKey: "record.salary.reviewedIDs")
        UserDefaults.standard.removeObject(forKey: "record.duplicateReview.seeded.v1")
        UserDefaults.standard.removeObject(forKey: "record.sync.autoMerge")
        UserDefaults.standard.removeObject(forKey: SyncFolderService.autoBackupKey)
    }

    static let container: ModelContainer = {
        let schema = Schema([
            RecordItem.self,
            CategoryItem.self,
            Bank.self,
            DepositRecord.self,
            SalaryRecord.self,
            AnnualBonus.self,
            BudgetItem.self
        ])
        let configuration: ModelConfiguration
        if isUITesting {
            configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        } else {
            let containerID = Bundle.main.object(forInfoDictionaryKey: "CloudKitContainerIdentifier") as? String
            let cloudKit: ModelConfiguration.CloudKitDatabase = (containerID?.isEmpty == false) ? .automatic : .none
            configuration = ModelConfiguration("Record", schema: schema, cloudKitDatabase: cloudKit)
        }
        do {
            return try ModelContainer(for: schema, configurations: [configuration])
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
        }
    }()
}
