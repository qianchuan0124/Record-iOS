import Foundation
import Observation

nonisolated struct LearnedCategoryRule: Codable, Equatable, Sendable {
    var merchantKey: String
    var category: String
    var subCategory: String
    var hits: Int
    var updatedAt: Date
}

nonisolated struct LearnedCategoryFile: Codable, Equatable, Sendable {
    var version: Int
    var rules: [LearnedCategoryRule]

    init(version: Int = 1, rules: [LearnedCategoryRule] = []) {
        self.version = version
        self.rules = rules
    }
}

@MainActor
@Observable
final class CategoryLearningStore {
    static let shared = CategoryLearningStore()

    private static let localFilename = "merchant-categories.json"
    private static let cloudFilename = "record-merchant-categories.json"
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private var rules: [String: LearnedCategoryRule] = [:]

    init() {
        loadLocal()
    }

    func apply(to bills: [PendingBill]) -> [PendingBill] {
        guard !bills.isEmpty, !rules.isEmpty else { return bills }
        return bills.map { bill in
            guard let key = Self.normalizedKey(bill.remark),
                  let rule = rules[key] else { return bill }
            var updated = bill
            updated.category = rule.category
            updated.subCategory = rule.subCategory
            return updated
        }
    }

    func learn(remark: String, category: String, subCategory: String) {
        guard let key = Self.normalizedKey(remark),
              !category.isEmpty,
              !subCategory.isEmpty else { return }
        if key == "其他" || key == "打开" || key == "关闭" { return }

        let now = Date()
        let existing = rules[key]
        rules[key] = LearnedCategoryRule(
            merchantKey: key,
            category: category,
            subCategory: subCategory,
            hits: (existing?.hits ?? 0) + 1,
            updatedAt: now
        )
        PendingImportLog.write("category learned key=\(key) -> \(category)/\(subCategory)")
        persist()
    }

    func syncWithCloud() {
        guard let remote = readCloud() else {
            writeCloud()
            return
        }

        let local = currentFile
        let merged = merge(local: local, remote: remote)
        applyFile(merged)
        persistLocal()
        writeCloud()
    }

    private var currentFile: LearnedCategoryFile {
        LearnedCategoryFile(rules: rules.values.sorted { $0.merchantKey < $1.merchantKey })
    }

    private func applyFile(_ file: LearnedCategoryFile) {
        rules = Dictionary(uniqueKeysWithValues: file.rules.map { ($0.merchantKey, $0) })
    }

    private func merge(local: LearnedCategoryFile, remote: LearnedCategoryFile) -> LearnedCategoryFile {
        var merged: [String: LearnedCategoryRule] = [:]
        for rule in local.rules + remote.rules {
            guard let existing = merged[rule.merchantKey] else {
                merged[rule.merchantKey] = rule
                continue
            }
            if rule.updatedAt > existing.updatedAt ||
                (rule.updatedAt == existing.updatedAt && rule.hits > existing.hits) {
                merged[rule.merchantKey] = rule
            }
        }
        return LearnedCategoryFile(rules: merged.values.sorted { $0.merchantKey < $1.merchantKey })
    }

    private var localURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent(Self.localFilename)
    }

    private var cloudURL: URL? {
        SyncFolderService.resolveFolder()?.appendingPathComponent(Self.cloudFilename)
    }

    private func loadLocal() {
        guard let data = try? Data(contentsOf: localURL),
              let file = try? Self.decoder.decode(LearnedCategoryFile.self, from: data) else {
            return
        }
        applyFile(file)
    }

    private func persist() {
        persistLocal()
        writeCloud()
    }

    private func persistLocal() {
        guard let data = try? Self.encoder.encode(currentFile) else { return }
        try? data.write(to: localURL, options: .atomic)
    }

    private func readCloud() -> LearnedCategoryFile? {
        guard let url = cloudURL else { return nil }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let file = try? Self.decoder.decode(LearnedCategoryFile.self, from: data) else {
            return nil
        }
        return file
    }

    private func writeCloud() {
        guard let data = try? Self.encoder.encode(currentFile),
              let url = cloudURL else { return }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        try? data.write(to: url, options: .atomic)
    }

    private static func normalizedKey(_ remark: String) -> String? {
        let trimmed = remark.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let filtered = trimmed.unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
            .lowercased()
        guard filtered.count >= 2 else { return nil }
        return filtered
    }
}
