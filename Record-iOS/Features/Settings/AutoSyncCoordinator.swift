import Foundation
import Observation
import SwiftData
#if canImport(UIKit)
import UIKit
#endif

@MainActor
@Observable
final class AutoSyncCoordinator {
    static let shared = AutoSyncCoordinator()

    var pendingConflict: SyncMergeReport?

    @ObservationIgnored private let autoMergeKey = "record.sync.autoMerge"
    @ObservationIgnored private let lastStateKeysKey = "record.sync.lastAutoMergeStates"
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var pendingStateKey: String?

    private init() {}

    func syncIfNeeded(context: ModelContext) async {
        guard !isRunning else { return }
        guard pendingConflict == nil else { return }
        guard !SyncV2Merge.hasStagedMerge else { return }
        guard UserDefaults.standard.bool(forKey: autoMergeKey) else { return }
        guard let url = SyncFolderService.latestPeerState() else { return }
        var processed = Set(UserDefaults.standard.stringArray(forKey: lastStateKeysKey) ?? [])
        let key = stateKey(for: url)
        guard !processed.contains(key) else { return }
        do {
            try SyncFolderService.backupBeforeSync(context: context)
        } catch {
            PendingImportLog.write("auto sync backup failed: \(error.localizedDescription)")
            AppEnvironment.toast.show(L10n.Sync.backupFailed, style: .error)
            return
        }

        isRunning = true
        defer { isRunning = false }
        var mergedAny = false

        do {
            let report = try SyncFolderService.merge(from: url, context: context, backupBefore: false)
            if report.conflicts.isEmpty {
                processed.insert(key)
                mergedAny = true
            } else {
                pendingConflict = report
                pendingStateKey = key
            }
            PendingImportLog.write("auto sync merged \(url.lastPathComponent) inserted=\(report.insertedRecords) updated=\(report.updatedRecords) conflicts=\(report.conflicts.count)")
        } catch {
            PendingImportLog.write("auto sync merge failed \(url.lastPathComponent): \(error.localizedDescription)")
        }

        UserDefaults.standard.set(Array(processed.suffix(30)), forKey: lastStateKeysKey)
        if mergedAny && pendingConflict == nil {
            AppEnvironment.toast.show(L10n.Sync.mergeSuccess)
        }
    }

    private func stateKey(for url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let stamp = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        return "\(url.lastPathComponent)|\(stamp)|\(values?.fileSize ?? 0)"
    }

    func cancel(context: ModelContext, report: SyncMergeReport) {
        SyncV2Merge.discardPlan(report)
        pendingStateKey = nil
        pendingConflict = nil
    }

    func resolve(
        _ choices: [UUID: Bool],
        report: SyncMergeReport,
        context: ModelContext
    ) {
        do {
            _ = try SyncV2Merge.applyPlan(choices, report: report, context: context)
            if let key = pendingStateKey {
                var processed = Set(UserDefaults.standard.stringArray(forKey: lastStateKeysKey) ?? [])
                processed.insert(key)
                UserDefaults.standard.set(Array(processed.suffix(30)), forKey: lastStateKeysKey)
            }
            pendingStateKey = nil
            pendingConflict = nil
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                SalaryDuplicateReviewCenter.shared.scan(context: context)
            }
            AppEnvironment.toast.show(L10n.Sync.conflictResolved)
        } catch {
            SyncV2Merge.discardPlan(report)
            pendingStateKey = nil
            pendingConflict = nil
            AppEnvironment.toast.show(L10n.Sync.failed, style: .error)
        }
    }
}
