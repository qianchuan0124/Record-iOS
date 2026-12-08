import Foundation
import Observation
import SwiftData

enum DuplicateAction: String, CaseIterable, Identifiable {
    case keep
    case merge

    var id: String { rawValue }

    var title: String {
        switch self {
        case .keep: return "保留"
        case .merge: return "合并"
        }
    }
}

enum DuplicateEntity: String {
    case record
    case bank
    case deposit
    case salary
    case bonus
    case budget

    var label: String {
        switch self {
        case .record: return "账单"
        case .bank: return "银行"
        case .deposit: return "存款"
        case .salary: return "工资"
        case .bonus: return "年终奖"
        case .budget: return "预算"
        }
    }
}

struct SalaryDuplicateGroup: Identifiable {
    let id: String
    let entity: DuplicateEntity
    let syncIDs: [UUID]
    let title: String
    let subtitle: String

    var count: Int { syncIDs.count }
}

struct SalaryDuplicateReview: Identifiable {
    let id = UUID()
    let groups: [SalaryDuplicateGroup]

    var duplicateCount: Int {
        groups.reduce(0) { $0 + max(0, $1.count - 1) }
    }
}

@MainActor
@Observable
final class SalaryDuplicateReviewCenter {
    static let shared = SalaryDuplicateReviewCenter()

    private static let reviewedIDsKey = "record.salary.reviewedIDs"
    private var reviewedIDs: Set<UUID>

    var pending: SalaryDuplicateReview?

    private init() {
        reviewedIDs = Set(
            (UserDefaults.standard.stringArray(forKey: Self.reviewedIDsKey) ?? [])
                .compactMap(UUID.init(uuidString:))
        )
    }

    func scan(context: ModelContext) {
        var groups: [SalaryDuplicateGroup] = []
        groups += scanRecords(context: context)
        groups += scanBanks(context: context)
        groups += scanDeposits(context: context)
        groups += scanSalaries(context: context)
        groups += scanBonuses(context: context)
        groups += scanBudgets(context: context)

        pending = groups.isEmpty ? nil : SalaryDuplicateReview(groups: groups)
    }

    func keepAll(context: ModelContext) {
        guard let review = pending else { return }
        reviewedIDs.formUnion(review.groups.flatMap(\.syncIDs))
        saveReviewedIDs()
        pending = nil
    }

    func apply(_ review: SalaryDuplicateReview, choices: [String: DuplicateAction], context: ModelContext) throws {
        guard let current = pending else {
            throw SalaryDuplicateReviewError.reviewChanged
        }
        guard current.id == review.id else {
            throw SalaryDuplicateReviewError.reviewChanged
        }

        var nextReviewedIDs = reviewedIDs
        var pendingTombstones: [(type: String, syncID: UUID)] = []

        for group in review.groups {
            switch choices[group.id] ?? .keep {
            case .keep:
                nextReviewedIDs.formUnion(group.syncIDs)
            case .merge:
                applyResolution(
                    group: group,
                    context: context,
                    reviewedIDs: &nextReviewedIDs,
                    tombstones: &pendingTombstones
                )
            }
        }

        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }

        reviewedIDs = nextReviewedIDs
        saveReviewedIDs()
        for tombstone in pendingTombstones {
            SyncTombstoneStore.record(type: tombstone.type, syncID: tombstone.syncID)
        }
        pending = nil
    }

    func resetReviewedIDs() {
        reviewedIDs = []
        pending = nil
        UserDefaults.standard.removeObject(forKey: Self.reviewedIDsKey)
    }

    private func applyResolution(
        group: SalaryDuplicateGroup,
        context: ModelContext,
        reviewedIDs: inout Set<UUID>,
        tombstones: inout [(type: String, syncID: UUID)]
    ) {
        let objects = resolveObjects(group: group, context: context)
            .sorted { left, right in
                let leftDate = updatedAt(of: left) ?? .distantPast
                let rightDate = updatedAt(of: right) ?? .distantPast
                if leftDate != rightDate { return leftDate > rightDate }
                return idString(of: left) > idString(of: right)
            }
        guard let keep = objects.first else { return }
        let keepID = syncID(of: keep)

        for duplicate in objects.dropFirst() {
            if let duplicateID = syncID(of: duplicate), duplicateID != keepID {
                tombstones.append((type: group.entity.rawValue, syncID: duplicateID))
            }
            if group.entity == .bank {
                remapDeposits(from: duplicate as? Bank, to: keep as? Bank, context: context)
            }
            context.delete(duplicate)
        }

        if let keepID {
            reviewedIDs.insert(keepID)
        }
    }

    private func resolveObjects(group: SalaryDuplicateGroup, context: ModelContext) -> [any PersistentModel] {
        let ids = Set(group.syncIDs)
        switch group.entity {
        case .record:
            return ((try? context.fetch(FetchDescriptor<RecordItem>())) ?? [])
                .filter { $0.deletedAt == nil && $0.syncID.map(ids.contains) == true }
        case .bank:
            return ((try? context.fetch(FetchDescriptor<Bank>())) ?? [])
                .filter { $0.deletedAt == nil && !$0.isSystem && $0.syncID.map(ids.contains) == true }
        case .deposit:
            return ((try? context.fetch(FetchDescriptor<DepositRecord>())) ?? [])
                .filter { $0.deletedAt == nil && $0.syncID.map(ids.contains) == true }
        case .salary:
            return ((try? context.fetch(FetchDescriptor<SalaryRecord>())) ?? [])
                .filter { $0.deletedAt == nil && $0.syncID.map(ids.contains) == true }
        case .bonus:
            return ((try? context.fetch(FetchDescriptor<AnnualBonus>())) ?? [])
                .filter { $0.deletedAt == nil && $0.syncID.map(ids.contains) == true }
        case .budget:
            return ((try? context.fetch(FetchDescriptor<BudgetItem>())) ?? [])
                .filter { $0.deletedAt == nil && $0.syncID.map(ids.contains) == true }
        }
    }

    private func syncID(of object: any PersistentModel) -> UUID? {
        switch object {
        case let value as RecordItem: return value.syncID
        case let value as Bank: return value.syncID
        case let value as DepositRecord: return value.syncID
        case let value as SalaryRecord: return value.syncID
        case let value as AnnualBonus: return value.syncID
        case let value as BudgetItem: return value.syncID
        default: return nil
        }
    }

    private func updatedAt(of object: any PersistentModel) -> Date? {
        switch object {
        case let value as RecordItem: return value.updatedAt
        case let value as Bank: return value.updatedAt
        case let value as DepositRecord: return value.updatedAt
        case let value as SalaryRecord: return value.updatedAt
        case let value as AnnualBonus: return value.updatedAt
        case let value as BudgetItem: return value.updatedAt
        default: return nil
        }
    }

    private func idString(of object: any PersistentModel) -> String {
        syncID(of: object)?.uuidString ?? ""
    }

    private func remapDeposits(from duplicate: Bank?, to keep: Bank?, context: ModelContext) {
        guard let duplicate, let keep, let keepID = keep.syncID else { return }
        let deposits = (try? context.fetch(FetchDescriptor<DepositRecord>())) ?? []
        for deposit in deposits where deposit.bankName == duplicate.name || deposit.bankSyncID == duplicate.syncID {
            deposit.bankName = keep.name
            deposit.bankSyncID = keepID
            deposit.updatedAt = .now
        }
    }

    private func scanRecords(context: ModelContext) -> [SalaryDuplicateGroup] {
        let items = (try? context.fetch(FetchDescriptor<RecordItem>())) ?? []
        return grouped(
            items.filter { $0.deletedAt == nil && $0.syncID != nil },
            entity: .record,
            key: { item in
                let day = Calendar.current.startOfDay(for: item.date).timeIntervalSince1970
                let cents = { (value: Double) in Int((value * 100).rounded()) }
                return [
                    String(Int(day)),
                    String(cents(item.amount)),
                    item.typeRaw,
                    item.category,
                    item.subCategory,
                    item.remark,
                    item.countInBudget ? "1" : "0"
                ].joined(separator: "|")
            },
            title: { item in
                "\(item.type == .income ? "收入" : "支出") \(item.amount.formatted(.number.precision(.fractionLength(2))))"
            },
            subtitle: { item in
                [item.date.formatted(date: .numeric, time: .omitted), item.category, item.subCategory, item.remark]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
            },
            id: { $0.syncID }
        )
    }

    private func scanBanks(context: ModelContext) -> [SalaryDuplicateGroup] {
        let items = (try? context.fetch(FetchDescriptor<Bank>())) ?? []
        return grouped(
            items.filter { $0.deletedAt == nil && !$0.isSystem && $0.syncID != nil },
            entity: .bank,
            key: { $0.name },
            title: { $0.name },
            subtitle: { _ in "银行" },
            id: { $0.syncID }
        )
    }

    private func scanDeposits(context: ModelContext) -> [SalaryDuplicateGroup] {
        let items = (try? context.fetch(FetchDescriptor<DepositRecord>())) ?? []
        let banks = (try? context.fetch(FetchDescriptor<Bank>())) ?? []
        let bankNameByID = Dictionary(
            banks.compactMap { bank in bank.syncID.map { ($0, bank.name) } },
            uniquingKeysWith: { first, _ in first }
        )
        let bankIDByName = Dictionary(
            banks.compactMap { bank in bank.syncID.map { (bank.name, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        func bankIdentity(for item: DepositRecord) -> String {
            if let id = item.bankSyncID {
                return "id:\(id.uuidString)"
            }
            if let id = bankIDByName[item.bankName] {
                return "id:\(id.uuidString)"
            }
            return "name:\(item.bankName)"
        }
        func bankDisplayName(for item: DepositRecord) -> String {
            item.bankSyncID.flatMap { bankNameByID[$0] } ?? item.bankName
        }
        return grouped(
            items.filter { $0.deletedAt == nil && $0.syncID != nil },
            entity: .deposit,
            key: { item in
                let day = Calendar.current.startOfDay(for: item.startDate).timeIntervalSince1970
                let cents = { (value: Double) in Int((value * 100).rounded()) }
                return [
                    bankIdentity(for: item),
                    String(cents(item.amount)),
                    String(Int(day)),
                    String(cents(item.years)),
                    String(cents(item.rate)),
                    String(cents(item.interest))
                ].joined(separator: "|")
            },
            title: { "\(bankDisplayName(for: $0)) \($0.amount.formatted(.number.precision(.fractionLength(2))))" },
            subtitle: { $0.startDate.formatted(date: .numeric, time: .omitted) },
            id: { $0.syncID }
        )
    }

    private func scanSalaries(context: ModelContext) -> [SalaryDuplicateGroup] {
        let items = (try? context.fetch(FetchDescriptor<SalaryRecord>())) ?? []
        return grouped(
            items.filter { $0.deletedAt == nil && $0.syncID != nil },
            entity: .salary,
            key: { item in
                let day = Calendar.current.startOfDay(for: item.date).timeIntervalSince1970
                let cents = { (value: Double) in Int((value * 100).rounded()) }
                return [
                    String(Int(day)),
                    String(cents(item.baseSalary)),
                    String(cents(item.overtimePay)),
                    String(cents(item.oneTimeBonus)),
                    String(cents(item.socialInsurance)),
                    item.taxManual ? "1" : "0"
                ].joined(separator: "|")
            },
            title: { $0.date.formatted(date: .numeric, time: .omitted) },
            subtitle: { item in
                "基本 \(item.baseSalary.formatted(.number.precision(.fractionLength(2)))) · 实发 \(item.netPay.formatted(.number.precision(.fractionLength(2))))"
            },
            id: { $0.syncID }
        )
    }

    private func scanBonuses(context: ModelContext) -> [SalaryDuplicateGroup] {
        let items = (try? context.fetch(FetchDescriptor<AnnualBonus>())) ?? []
        return grouped(
            items.filter { $0.deletedAt == nil && $0.syncID != nil },
            entity: .bonus,
            key: { item in
                let day = Calendar.current.startOfDay(for: item.date).timeIntervalSince1970
                let cents = { (value: Double) in Int((value * 100).rounded()) }
                return [String(Int(day)), String(cents(item.bonus)), String(cents(item.taxRate))].joined(separator: "|")
            },
            title: { $0.date.formatted(date: .numeric, time: .omitted) },
            subtitle: { "奖金 \($0.bonus.formatted(.number.precision(.fractionLength(2))))" },
            id: { $0.syncID }
        )
    }

    private func scanBudgets(context: ModelContext) -> [SalaryDuplicateGroup] {
        let items = (try? context.fetch(FetchDescriptor<BudgetItem>())) ?? []
        return grouped(
            items.filter { $0.deletedAt == nil && $0.syncID != nil },
            entity: .budget,
            key: { "\($0.name)|\(Int(($0.amount * 100).rounded()))" },
            title: { $0.name },
            subtitle: { $0.amount.formatted(.number.precision(.fractionLength(2))) },
            id: { $0.syncID }
        )
    }

    private func grouped<T>(
        _ items: [T],
        entity: DuplicateEntity,
        key: (T) -> String,
        title: (T) -> String,
        subtitle: (T) -> String,
        id: (T) -> UUID?
    ) -> [SalaryDuplicateGroup] {
        var buckets: [String: [T]] = [:]
        for item in items {
            buckets[key(item), default: []].append(item)
        }
        return buckets.compactMap { rawKey, records -> SalaryDuplicateGroup? in
            guard records.count > 1 else { return nil }
            let ids = records.compactMap(id)
            guard ids.count == records.count else { return nil }
            guard !ids.allSatisfy(reviewedIDs.contains) else { return nil }
            return SalaryDuplicateGroup(
                id: "\(entity.rawValue)|\(rawKey)",
                entity: entity,
                syncIDs: ids,
                title: title(records[0]),
                subtitle: subtitle(records[0])
            )
        }
    }

    private func saveReviewedIDs() {
        UserDefaults.standard.set(reviewedIDs.map(\.uuidString), forKey: Self.reviewedIDsKey)
    }
}


enum SalaryDuplicateReviewError: LocalizedError {
    case reviewChanged

    var errorDescription: String? {
        switch self {
        case .reviewChanged:
            return "重复数据已更新，请重新确认"
        }
    }
}
