import AppIntents
import Foundation
import UniformTypeIdentifiers
import os

enum BillImportError: LocalizedError {
    case missingVideo

    var errorDescription: String? {
        switch self {
        case .missingVideo: "没有拿到录屏文件"
        }
    }
}

nonisolated struct BillImportOutput: Codable, Sendable {
    var count: Int
    var items: [PendingBill]
}

struct ImportBillVideoIntent: AppIntent {
    static var title: LocalizedStringResource = "导入账单录屏"
    static var description = IntentDescription("识别录屏中的支付账单，暂存为待确认记录。")
    static var openAppWhenRun: Bool { true }

    @Parameter(title: "录屏")
    var video: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("导入账单录屏 \(\.$video)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let logger = Logger(subsystem: "com.chuanqianpersonalteam.RecordiOS", category: "PendingBillIntent")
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

        logger.notice("intent started file=\(fileURL.path, privacy: .public)")
        PendingImportLog.write("intent start file=\(fileURL.lastPathComponent)")
        let access = fileURL.startAccessingSecurityScopedResource()
        defer {
            if access { fileURL.stopAccessingSecurityScopedResource() }
            if let temporaryURL { try? FileManager.default.removeItem(at: temporaryURL) }
        }

        let recognized: RecognizedImport
        do {
            recognized = try await BillVideoRecognizer.shared.recognizeDetailed(videoURL: fileURL)
        } catch {
            logger.error("recognize failed \(error.localizedDescription, privacy: .public)")
            PendingImportLog.write("recognize failed \(error.localizedDescription)")
            throw error
        }
        logger.notice("recognized count=\(recognized.bills.count)")
        PendingImportLog.write("recognized count=\(recognized.bills.count)")
        let correctedItems = await AIClassificationService.shared.correct(recognized.bills, lines: recognized.lines)
        guard !correctedItems.isEmpty else {
            return .result(
                value: Self.outputJSON(count: 0, items: []),
                dialog: "没有识别到可入账的账单"
            )
        }

        await MainActor.run {
            PendingBillStore.shared.add(correctedItems)
            AppRouter.shared.requestPendingReview()
        }
        logger.notice("staged count=\(correctedItems.count)")
        PendingImportLog.write("staged count=\(correctedItems.count)")
        return .result(
            value: Self.outputJSON(count: correctedItems.count, items: correctedItems),
            dialog: "已识别 \(correctedItems.count) 笔待确认账单"
        )
    }

    private static func outputJSON(count: Int, items: [PendingBill]) -> String {
        let output = BillImportOutput(count: count, items: items)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(output))
            .flatMap { String(data: $0, encoding: .utf8) }
            ?? "{\"count\":0,\"items\":[]}"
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
    }
}
