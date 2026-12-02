import Foundation

nonisolated struct PendingBill: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var date: Date
    var amount: Double
    var typeRaw: String
    var category: String
    var subCategory: String
    var remark: String
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        date: Date,
        amount: Double,
        type: RecordType = .expense,
        category: String,
        subCategory: String,
        remark: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.date = date
        self.amount = amount
        self.typeRaw = type.rawValue
        self.category = category
        self.subCategory = subCategory
        self.remark = remark
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    var type: RecordType {
        RecordType(rawValue: typeRaw) ?? .expense
    }

    var fingerprint: String {
        let minute = Int(date.timeIntervalSince1970 / 60)
        let normalizedRemark = remark
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return "\(minute)|\(String(format: "%.2f", amount))|\(typeRaw)|\(normalizedRemark)"
    }
}

nonisolated struct PendingBillTombstone: Codable, Equatable, Sendable {
    var id: UUID
    var deletedAt: Date
}

nonisolated struct PendingBillFile: Codable, Equatable, Sendable {
    var version: Int
    var items: [PendingBill]
    var tombstones: [PendingBillTombstone]

    init(
        version: Int = 1,
        items: [PendingBill] = [],
        tombstones: [PendingBillTombstone] = []
    ) {
        self.version = version
        self.items = items
        self.tombstones = tombstones
    }
}
