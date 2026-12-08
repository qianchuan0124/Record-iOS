import Foundation
import SwiftData

@MainActor
enum CategoryRepair {
    static let replacement = "\u{FFFD}"
    private static let startupVersionKey = "record.category.repairVersion"
    private static let startupVersion = 2

    @discardableResult
    static func runIfNeeded(context: ModelContext) -> Report {
        guard UserDefaults.standard.integer(forKey: startupVersionKey) < startupVersion else {
            return Report()
        }
        let report = run(context: context)
        UserDefaults.standard.set(startupVersion, forKey: startupVersionKey)
        return report
    }

    struct Report {
        var renamedCategories = 0
        var mergedCategories = 0
        var updatedRecords = 0
        var updatedBudgets = 0

        var isEmpty: Bool {
            renamedCategories == 0 && mergedCategories == 0 && updatedRecords == 0 && updatedBudgets == 0
        }

        var summary: String {
            "renamed=\(renamedCategories) merged=\(mergedCategories) records=\(updatedRecords) budgets=\(updatedBudgets)"
        }
    }

    static func isCorrupted(_ value: String) -> Bool {
        value.unicodeScalars.contains { $0.value == 0xFFFD }
    }

    static func importedName(_ raw: String, parent: String?, extra: [String] = []) -> String {
        guard isCorrupted(raw) else { return raw }
        return bestMatch(raw, parent: parent, extra: extra) ?? "其他"
    }

    static func repairCorruptedRemarks(context: ModelContext) -> Int {
        guard let records = try? context.fetch(FetchDescriptor<RecordItem>()) else { return 0 }
        let corrupted = records.filter { isCorrupted($0.remark) }
        guard !corrupted.isEmpty else { return 0 }

        let repairedCandidates = records
            .filter { !isCorrupted($0.remark) && !$0.remark.isEmpty }
        let candidatesByContext = Dictionary(grouping: repairedCandidates) { record in
            "\(record.category)\u{1F}\(record.subCategory)"
        }.mapValues { $0.map(\.remark) }

        var repaired = 0
        for record in corrupted {
            let contextKey = "\(record.category)\u{1F}\(record.subCategory)"
            let candidates = candidatesByContext[contextKey] ?? []
            guard let fixed = bestMatch(record.remark, parent: nil, extra: candidates, includeSeed: false) else { continue }
            record.remark = fixed
            repaired += 1
        }
        if repaired > 0 {
            PendingImportLog.write("remark repair repaired=\(repaired)")
        }
        return repaired
    }

    static func run(context: ModelContext) -> Report {
        guard let categories = try? context.fetch(FetchDescriptor<CategoryItem>()) else {
            return Report()
        }
        let budgets = (try? context.fetch(FetchDescriptor<BudgetItem>())) ?? []
        guard categories.contains(where: { isCorrupted($0.name) || isCorrupted($0.parentName ?? "") }) ||
              budgets.contains(where: { isCorrupted($0.name) }) else {
            return Report()
        }
        let records = (try? context.fetch(FetchDescriptor<RecordItem>())) ?? []
        var report = Report()

        var topLevelRepairs: [String: String] = [:]
        for item in categories where item.parentName == nil && isCorrupted(item.name) {
            let extra = categories
                .filter { $0.parentName == nil && $0.name != item.name }
                .map(\.name)
            topLevelRepairs[item.name] = bestMatch(item.name, parent: nil, extra: extra) ?? "其他"
        }

        var childRepairs: [String: [String: String]] = [:]
        for item in categories {
            guard let rawParent = item.parentName, isCorrupted(item.name) else { continue }
            let repairedParent = topLevelRepairs[rawParent] ?? rawParent
            let extra = categories
                .filter { $0.parentName == repairedParent && $0.name != item.name }
                .map(\.name)
            let repairedName = bestMatch(item.name, parent: repairedParent, extra: extra) ?? "其他"
            childRepairs[rawParent, default: [:]][item.name] = repairedName
            if repairedParent != rawParent {
                childRepairs[repairedParent, default: [:]][item.name] = repairedName
            }
        }

        var deleted = Set<ObjectIdentifier>()
        for item in categories {
            let repairedParent = item.parentName.flatMap { topLevelRepairs[$0] ?? $0 }
            let repairedName: String?
            if item.parentName == nil {
                repairedName = topLevelRepairs[item.name]
            } else if let rawParent = item.parentName {
                repairedName = childRepairs[rawParent]?[item.name]
            } else {
                repairedName = nil
            }
            guard let repairedName else { continue }

            let target = categories.first {
                $0 !== item &&
                !deleted.contains(ObjectIdentifier($0)) &&
                $0.name == repairedName &&
                $0.parentName == repairedParent
            }

            if let target {
                if item.parentName == nil {
                    for child in categories where child.parentName == item.name && child !== item {
                        child.parentName = target.name
                    }
                }
                deleted.insert(ObjectIdentifier(item))
                context.delete(item)
                report.mergedCategories += 1
            } else {
                if item.name != repairedName {
                    if item.parentName == nil {
                        for child in categories where child.parentName == item.name && child !== item {
                            child.parentName = repairedName
                        }
                    }
                    item.name = repairedName
                    report.renamedCategories += 1
                }
                item.icon = CategoryPalette.icon(repairedName)
                item.colorHex = CategoryPalette.hex(repairedName)
                if let repairedParent, item.parentName != repairedParent {
                    item.parentName = repairedParent
                }
            }
        }

        for record in records {
            let repairedCategory = topLevelRepairs[record.category]
                ?? (isCorrupted(record.category) ? "其他" : record.category)
            let childMap = childRepairs[record.category] ?? childRepairs[repairedCategory]
            let repairedSubCategory = childMap?[record.subCategory]
                ?? (isCorrupted(record.subCategory) ? "其他" : record.subCategory)

            if record.category != repairedCategory || record.subCategory != repairedSubCategory {
                record.category = repairedCategory
                record.subCategory = repairedSubCategory
                report.updatedRecords += 1
            }
        }

        for budget in budgets {
            let repairedName = topLevelRepairs[budget.name]
                ?? (isCorrupted(budget.name) ? "其他" : budget.name)
            if budget.name != repairedName {
                budget.name = repairedName
                report.updatedBudgets += 1
            }
        }

        if !report.isEmpty {
            PendingImportLog.write("category repair \(report.summary)")
        }
        return report
    }

    private static func bestMatch(
        _ raw: String,
        parent: String?,
        extra: [String],
        includeSeed: Bool = true
    ) -> String? {
        let visible = raw.replacingOccurrences(of: replacement, with: "")
        guard !visible.isEmpty else { return nil }

        let replacementCount = raw.unicodeScalars.filter { $0.value == 0xFFFD }.count
        let maxDistance = max(1, replacementCount)
        var seen = Set<String>()
        let seedNames = includeSeed ? CategorySeed.entries.filter { $0.parent == parent }.map(\.name) : []
        let candidates = (seedNames + extra)
            .filter { !isCorrupted($0) && !$0.isEmpty }
            .filter { seen.insert($0).inserted }

        return candidates
            .compactMap { candidate -> (name: String, distance: Int)? in
                let distance = editDistance(visible, candidate)
                guard distance <= maxDistance else { return nil }
                guard isSubsequence(visible, of: candidate) || isSubsequence(candidate, of: visible) else {
                    return nil
                }
                guard commonPrefix(visible, candidate) > 0 || commonSuffix(visible, candidate) > 0 else {
                    return nil
                }
                return (candidate, distance)
            }
            .min { $0.distance < $1.distance }?
            .name
    }

    private static func isSubsequence(_ needle: String, of value: String) -> Bool {
        let needle = Array(needle)
        guard !needle.isEmpty else { return false }
        var index = 0
        for character in value where index < needle.count && character == needle[index] {
            index += 1
        }
        return index == needle.count
    }

    private static func commonPrefix(_ lhs: String, _ rhs: String) -> Int {
        let left = Array(lhs)
        let right = Array(rhs)
        var count = 0
        while count < left.count && count < right.count && left[count] == right[count] {
            count += 1
        }
        return count
    }

    private static func commonSuffix(_ lhs: String, _ rhs: String) -> Int {
        let left = Array(lhs)
        let right = Array(rhs)
        var count = 0
        while count < left.count && count < right.count && left[left.count - 1 - count] == right[right.count - 1 - count] {
            count += 1
        }
        return count
    }

    private static func editDistance(_ lhs: String, _ rhs: String) -> Int {
        let left = Array(lhs)
        let right = Array(rhs)
        if left.isEmpty { return right.count }
        if right.isEmpty { return left.count }

        var previous = Array(0...right.count)
        for i in 1...left.count {
            var current = [i] + Array(repeating: 0, count: right.count)
            for j in 1...right.count {
                current[j] = min(
                    previous[j] + 1,
                    current[j - 1] + 1,
                    previous[j - 1] + (left[i - 1] == right[j - 1] ? 0 : 1)
                )
            }
            previous = current
        }
        return previous[right.count]
    }
}
