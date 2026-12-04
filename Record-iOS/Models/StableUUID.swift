import CryptoKit
import Foundation

enum StableUUID {
    static func make(_ value: String) -> UUID {
        let digest = SHA256.hash(data: Data(value.utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let tuple: uuid_t = (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        )
        return UUID(uuid: tuple)
    }
}

enum SyncStableID {
    static func record(
        date: Date,
        amount: Double,
        typeRaw: String,
        category: String,
        subCategory: String,
        remark: String,
        countInBudget: Bool
    ) -> UUID {
        StableUUID.make("record|\(date.timeIntervalSince1970)|\(amount)|\(typeRaw)|\(category)|\(subCategory)|\(remark)|\(countInBudget)")
    }

    static func category(name: String, parent: String?) -> UUID {
        StableUUID.make("category|\(parent ?? "")|\(name)")
    }

    static func bank(name: String) -> UUID {
        StableUUID.make("bank|\(name)")
    }

    static func deposit(
        bankName: String,
        amount: Double,
        startDate: Date,
        years: Double,
        rate: Double,
        interest: Double,
        order: Int
    ) -> UUID {
        StableUUID.make("deposit|\(bankName)|\(amount)|\(startDate.timeIntervalSince1970)|\(years)|\(rate)|\(interest)|\(order)")
    }

    static func salary(
        date: Date,
        baseSalary: Double,
        overtimePay: Double,
        oneTimeBonus: Double,
        socialInsurance: Double,
        tax: Double,
        taxRate: Double
    ) -> UUID {
        StableUUID.make("salary|\(date.timeIntervalSince1970)|\(baseSalary)|\(overtimePay)|\(oneTimeBonus)|\(socialInsurance)|\(tax)|\(taxRate)")
    }

    static func bonus(date: Date, bonus: Double, tax: Double, taxRate: Double) -> UUID {
        StableUUID.make("bonus|\(date.timeIntervalSince1970)|\(bonus)|\(tax)|\(taxRate)")
    }

    static func budget(name: String, amount: Double) -> UUID {
        StableUUID.make("budget|\(name)|\(amount)")
    }
}
