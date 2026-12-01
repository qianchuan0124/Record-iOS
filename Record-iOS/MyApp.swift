import SwiftUI
import SwiftData

@MainActor
enum AppEnvironment {
    static let toast = ToastCenter()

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
        let containerID = Bundle.main.object(forInfoDictionaryKey: "CloudKitContainerIdentifier") as? String
        let cloudKit: ModelConfiguration.CloudKitDatabase = (containerID?.isEmpty == false) ? .automatic : .none
        let configuration = ModelConfiguration("Record", schema: schema, cloudKitDatabase: cloudKit)
        do {
            return try ModelContainer(for: schema, configurations: [configuration])
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
        }
    }()
}
