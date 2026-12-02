import AppIntents
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import os

enum BillImportError: LocalizedError {
    case missingFile

    var errorDescription: String? {
        switch self {
        case .missingFile: "没有拿到账单文件"
        }
    }
}

nonisolated struct BillImportOutput: Codable, Sendable {
    var count: Int
    var items: [PendingBill]
    var recordID: UUID?
}

struct ImportBillResultSnippetView: View {
    @Environment(\.colorScheme) private var colorScheme

    let output: BillImportOutput

    private var expense: Double {
        output.items.filter { $0.type == .expense }.reduce(0) { $0 + $1.amount }
    }

    private var income: Double {
        output.items.filter { $0.type == .income }.reduce(0) { $0 + $1.amount }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if output.count > 0 {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(L10n.Pending.intentSuccessTitle)
                        .font(.headline)
                }
                Text(L10n.Pending.count(output.count))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 20) {
                    if expense > 0 {
                        amountColumn(title: L10n.Common.expense, value: expense)
                    }
                    if income > 0 {
                        amountColumn(title: L10n.Common.income, value: income)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                    Text(L10n.Pending.parseEmpty)
                        .font(.headline)
                }
            }

            Link(destination: sceneURL) {
                HStack {
                    Text(L10n.Pending.intentOpenApp)
                    Spacer()
                    Image(systemName: "arrow.up.forward.app")
                }
                .font(.headline)
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.accentColor.opacity(colorScheme == .dark ? 0.24 : 0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.accentColor.opacity(colorScheme == .dark ? 0.32 : 0.18), lineWidth: 0.5)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
        )
    }

    private var sceneURL: URL {
        if let recordID = output.recordID {
            return URL(string: "recordios://scene/\(recordID.uuidString)")!
        }
        return URL(string: "recordios://")!
    }

    private func amountColumn(title: String, value: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(String(format: "¥%.2f", value))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
        }
    }
}

nonisolated enum PendingBillImportRunner {
    static func run(fileURL: URL) async throws -> BillImportOutput {
        let logger = Logger(subsystem: "com.chuanqianpersonalteam.RecordiOS", category: "PendingBillIntent")
        PendingImportLog.write("intent start file=\(fileURL.lastPathComponent)")
        let access = fileURL.startAccessingSecurityScopedResource()
        defer {
            if access { fileURL.stopAccessingSecurityScopedResource() }
        }

        await MainActor.run {
            PendingBillStore.shared.beginAnalyzing()
        }

        let recognized: RecognizedImport
        do {
            recognized = try await BillVideoRecognizer.shared.recognizeDetailed(videoURL: fileURL)
        } catch {
            await MainActor.run {
                PendingBillStore.shared.endAnalyzing()
            }
            logger.error("recognize failed \(error.localizedDescription, privacy: .public)")
            PendingImportLog.write("recognize failed \(error.localizedDescription)")
            throw error
        }
        logger.notice("recognized count=\(recognized.bills.count)")
        PendingImportLog.write("recognized count=\(recognized.bills.count)")

        let localItems = recognized.bills
        guard !localItems.isEmpty else {
            await MainActor.run {
                PendingBillStore.shared.endAnalyzing()
            }
            return BillImportOutput(count: 0, items: [], recordID: nil)
        }

        let mediaData = try? Data(contentsOf: fileURL)
        let fileExtension = fileURL.pathExtension
        let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "avi"]
        let mediaKind: SceneRecordMediaKind = videoExtensions.contains(fileExtension.lowercased()) ? .video : .image

        let recordID = await MainActor.run {
            let record = SceneRecognitionRecordStore.shared.record(
                mediaData: mediaData,
                fileExtension: fileExtension,
                mediaKind: mediaKind,
                source: .shortcut,
                bills: localItems,
                lineTexts: recognized.lines
            )
            PendingBillStore.shared.endAnalyzing()
            if let record {
                AppRouter.shared.requestSceneReview(recordID: record.id)
            }
            return record?.id
        }
        logger.notice("staged local count=\(localItems.count)")
        PendingImportLog.write("staged local count=\(localItems.count)")
        return BillImportOutput(count: localItems.count, items: localItems, recordID: recordID)
    }

    static func successDialog(for output: BillImportOutput) -> IntentDialog {
        guard output.count > 0 else {
            return IntentDialog(stringLiteral: "没有识别到可入账的账单")
        }
        let expense = output.items
            .filter { $0.type == .expense }
            .reduce(0) { $0 + $1.amount }
        let income = output.items
            .filter { $0.type == .income }
            .reduce(0) { $0 + $1.amount }
        var summary = "识别完成：\(output.count) 笔待确认"
        if expense > 0 { summary += "，支出 ¥\(String(format: "%.2f", expense))" }
        if income > 0 { summary += "，收入 ¥\(String(format: "%.2f", income))" }
        return IntentDialog(stringLiteral: summary)
    }

    static func outputJSON(_ output: BillImportOutput) -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(output))
            .flatMap { String(data: $0, encoding: .utf8) }
            ?? "{\"count\":0,\"items\":[]}"
    }
}

struct ImportBillVideoIntent: AppIntent {
    static var title: LocalizedStringResource = "导入账单录屏"
    static var description = IntentDescription("识别录屏中的支付账单，暂存为待确认记录。")
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "录屏")
    var video: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("导入账单录屏 \(\.$video)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> & ShowsSnippetView {
        let fileURL: URL
        let temporaryURL: URL?
        if let url = video.fileURL {
            fileURL = url
            temporaryURL = nil
        } else {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("pending-bill-\(UUID().uuidString).\(video.fileURL?.pathExtension ?? "mov")")
            try video.data.write(to: url, options: .atomic)
            fileURL = url
            temporaryURL = url
        }
        defer {
            if let temporaryURL { try? FileManager.default.removeItem(at: temporaryURL) }
        }

        let output = try await PendingBillImportRunner.run(fileURL: fileURL)
        return .result(
            value: PendingBillImportRunner.outputJSON(output),
            dialog: PendingBillImportRunner.successDialog(for: output),
            view: ImportBillResultSnippetView(output: output)
        )
    }
}

struct RecognizeBillImageIntent: AppIntent {
    static var title: LocalizedStringResource = "识别账单截图"
    static var description = IntentDescription("直接识别截图并返回结果，不切换到 App 页面。")
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "账单截图")
    var image: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("识别账单截图 \(\.$image)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let fileURL: URL
        let temporaryURL: URL?
        if let url = image.fileURL {
            fileURL = url
            temporaryURL = nil
        } else {
            let ext = image.fileURL?.pathExtension ?? "png"
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("pending-image-\(UUID().uuidString).\(ext)")
            try image.data.write(to: url, options: .atomic)
            fileURL = url
            temporaryURL = url
        }
        defer {
            if let temporaryURL { try? FileManager.default.removeItem(at: temporaryURL) }
        }

        let output = try await PendingBillImportRunner.run(fileURL: fileURL)
        return .result(
            value: PendingBillImportRunner.outputJSON(output),
            dialog: PendingBillImportRunner.successDialog(for: output)
        )
    }
}

struct RecordAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ImportBillVideoIntent(),
            phrases: [
                "用 \(.applicationName) 导入账单录屏"
            ],
            shortTitle: "导入账单录屏",
            systemImageName: "doc.text.viewfinder"
        )
        AppShortcut(
            intent: RecognizeBillImageIntent(),
            phrases: [
                "用 \(.applicationName) 在快捷指令中识别账单截图"
            ],
            shortTitle: "识别账单截图",
            systemImageName: "photo.badge.checkmark"
        )
    }
}
