import Foundation
import Observation

struct RecordTemplate: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var title: String
    var typeRaw: String
    var category: String
    var subCategory: String
    var amount: Double
    var remark: String
    var countInBudget: Bool
    var createdAt: Date = .now

    var type: RecordType {
        RecordType(rawValue: typeRaw) ?? .expense
    }
}

@MainActor
@Observable
final class RecordTemplateStore {
    static let shared = RecordTemplateStore()

    private(set) var templates: [RecordTemplate] = []
    @ObservationIgnored private let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            self.fileURL = base.appendingPathComponent("record-templates.json")
        }
        self.templates = load()
    }

    func add(_ template: RecordTemplate) {
        var next = templates
        next.removeAll {
            $0.typeRaw == template.typeRaw &&
            $0.category == template.category &&
            $0.subCategory == template.subCategory &&
            $0.remark == template.remark &&
            abs($0.amount - template.amount) < 0.01
        }
        next.insert(template, at: 0)
        if next.count > 20 {
            next = Array(next.prefix(20))
        }
        templates = next
        save(next)
    }

    func delete(id: UUID) {
        let next = templates.filter { $0.id != id }
        guard next.count != templates.count else { return }
        templates = next
        save(next)
    }

    private func load() -> [RecordTemplate] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([RecordTemplate].self, from: data)) ?? []
    }

    private func save(_ items: [RecordTemplate]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(items) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
