import Foundation

nonisolated enum AIConfiguration {
    static let enabledKey = "ai.classification.enabled"
    static let endpointKey = "ai.classification.endpoint"
    static let modelKey = "ai.classification.model"
    static let keychainService = "com.chuanqianpersonalteam.RecordiOS.ai"
    static let keychainAccount = "apiKey"
    static let defaultEndpoint = "https://api.deepseek.com/chat/completions"
    static let defaultModel = "deepseek-chat"

    struct Values {
        let enabled: Bool
        let endpoint: String
        let model: String
        let apiKey: String
    }

    static func chatURL(for endpoint: String) -> URL? {
        guard var components = URLComponents(string: endpoint),
              components.scheme == "https" else {
            return nil
        }
        var path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.isEmpty {
            path = "chat/completions"
        } else if !path.hasSuffix("chat/completions") && !path.hasSuffix("completions") {
            path += "/chat/completions"
        }
        components.path = "/" + path
        return components.url
    }

    static func load() -> Values {
        let defaults = UserDefaults.standard
        let providerState = AIProviderPersistence.load()
        let provider = providerState.providers.first { $0.id == providerState.activeID }
            ?? providerState.providers.first
        return Values(
            enabled: defaults.bool(forKey: enabledKey),
            endpoint: provider?.endpoint ?? defaultEndpoint,
            model: provider?.model ?? defaultModel,
            apiKey: provider.flatMap {
                KeychainStore.get(service: keychainService, account: $0.id.uuidString)
            } ?? ""
        )
    }
}

nonisolated struct AITokenUsage: Sendable, Equatable {
    let promptTokens: Int
    let completionTokens: Int
    let totalTokens: Int
    let isEstimated: Bool

    init(promptTokens: Int, completionTokens: Int, totalTokens: Int? = nil, isEstimated: Bool = false) {
        self.promptTokens = max(0, promptTokens)
        self.completionTokens = max(0, completionTokens)
        self.totalTokens = max(0, totalTokens ?? (self.promptTokens + self.completionTokens))
        self.isEstimated = isEstimated
    }

    static func estimated(prompt: String, completion: String) -> AITokenUsage {
        let promptTokens = max(1, prompt.count / 2)
        let completionTokens = max(1, completion.count / 2)
        return AITokenUsage(
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            isEstimated: true
        )
    }

    func displayText(model: String) -> String {
        let tokenText = isEstimated ? "约 \(totalTokens)" : "\(totalTokens)"
        return "本次 \(tokenText) tokens · 费用约 ¥\(costText(for: model))"
    }

    private func costText(for model: String) -> String {
        let rates = Self.rates(for: model)
        let cost = Double(promptTokens) / 1_000_000 * rates.input
            + Double(completionTokens) / 1_000_000 * rates.output
        if cost < 0.01 {
            return String(format: "%.4f", cost)
        }
        if cost < 1 {
            return String(format: "%.3f", cost)
        }
        return String(format: "%.2f", cost)
    }

    private static func rates(for model: String) -> (input: Double, output: Double) {
        let value = model.lowercased()
        if value.contains("flash") {
            return (input: 0.50, output: 2.00)
        }
        if value.contains("pro") {
            return (input: 4.00, output: 16.00)
        }
        return (input: 2.00, output: 8.00)
    }
}

actor AIClassificationService {
    static let shared = AIClassificationService()

    private struct ChatRequest: Encodable {
        struct Message: Encodable {
            let role: String
            let content: String
        }
        let model: String
        let messages: [Message]
        let temperature: Double
    }

    private struct ChatResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String
            }
            let message: Message
        }
        let choices: [Choice]
    }

    private struct CorrectionResponse: Decodable {
        struct Item: Decodable {
            let id: String
            let date: String?
            let merchant: String?
            let category: String
            let subCategory: String
        }
        let items: [Item]
    }

    func correct(_ bills: [PendingBill], lines: [String] = [], instruction: String = "") async -> [PendingBill] {
        let config = AIConfiguration.load()
        guard config.enabled, !bills.isEmpty, !config.apiKey.isEmpty else { return bills }
        guard let url = AIConfiguration.chatURL(for: config.endpoint) else {
            PendingImportLog.write("ai skipped invalid endpoint")
            return bills
        }

        let allowed = Self.allowedCategories()
        guard !allowed.isEmpty else { return bills }
        let prompt = Self.prompt(for: bills, lines: lines, allowed: allowed, instruction: instruction)
        let body = ChatRequest(
            model: config.model,
            messages: [
                .init(
                    role: "system",
                    content: "你是账单结构化解析与分类器。只能从给定分类列表中选择，不能创造分类或账单。日期和商户必须来自 OCR 行。只输出 JSON，不要输出解释。"
                ),
                .init(role: "user", content: prompt)
            ],
            temperature: 0
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try? JSONEncoder().encode(body)

        PendingImportLog.write("ai start count=\(bills.count)")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                PendingImportLog.write("ai failed status=\((response as? HTTPURLResponse)?.statusCode ?? -1)")
                return bills
            }
            guard let chat = try? JSONDecoder().decode(ChatResponse.self, from: data),
                  let content = chat.choices.first?.message.content,
                  let correction = Self.decodeCorrection(from: content) else {
                PendingImportLog.write("ai failed unreadable response")
                return bills
            }
            PendingImportLog.write("ai finish count=\(correction.items.count)")
            return Self.apply(correction, to: bills, lines: lines, allowed: allowed)
        } catch {
            PendingImportLog.write("ai failed \(error.localizedDescription)")
            return bills
        }
    }

    private static func allowedCategories() -> Set<String> {
        Set(
            CategorySeed.entries.compactMap { entry in
                guard let parent = entry.parent else { return nil }
                return "\(parent)|\(entry.name)"
            }
        )
    }

    private static func prompt(for bills: [PendingBill], lines: [String], allowed: Set<String>, instruction: String) -> String {
        let categories = allowed.sorted().joined(separator: "、")
        let rows: [[String: Any]] = bills.map { bill in
            [
                "id": bill.id.uuidString,
                "date": Self.dateString(bill.date),
                "merchant": bill.remark,
                "amount": bill.amount,
                "currentCategory": bill.category,
                "currentSubCategory": bill.subCategory
            ]
        }
        let data = (try? JSONSerialization.data(withJSONObject: rows, options: [.withoutEscapingSlashes])) ?? Data()
        let json = String(data: data, encoding: .utf8) ?? "[]"
        let ocrText = lines.enumerated()
            .map { "\($0.offset + 1). \($0.element)" }
            .joined(separator: "\n")
        let extra = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        return """
        分类列表：\(categories)

        OCR 原始行（按识别顺序）：
        \(ocrText)

        当前本地解析账单（金额不要修改，不要新增或删除账单）：
        \(json)

        请校正每笔账单的 date、merchant、category、subCategory：
        - date 使用 yyyy-MM-dd HH:mm
        - merchant 必须来自 OCR 行，不能编造
        - category/subCategory 必须来自分类列表
        - 无法确定时保留原值
        \(extra.isEmpty ? "" : "- 本轮额外要求：\(extra)")

        输出：
        {"items":[{"id":"账单id","date":"2026-11-25 14:52","merchant":"商户","category":"分类","subCategory":"子分类"}]}
        """
    }

    private static func dateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private static func decodeCorrection(from content: String) -> CorrectionResponse? {
        var text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            text = text
                .split(separator: "\n", omittingEmptySubsequences: false)
                .dropFirst()
                .dropLast()
                .joined(separator: "\n")
        }
        guard let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}") else { return nil }
        let json = String(text[start...end])
        return try? JSONDecoder().decode(CorrectionResponse.self, from: json.data(using: .utf8) ?? Data())
    }

    private static func apply(
        _ correction: CorrectionResponse,
        to bills: [PendingBill],
        lines: [String],
        allowed: Set<String>
    ) -> [PendingBill] {
        let lineText = normalize(lines.joined(separator: " "))
        var byID = Dictionary(uniqueKeysWithValues: bills.map { ($0.id.uuidString, $0) })
        for item in correction.items {
            let pair = "\(item.category)|\(item.subCategory)"
            guard allowed.contains(pair), var bill = byID[item.id] else { continue }
            if let merchant = item.merchant?.trimmingCharacters(in: .whitespacesAndNewlines),
               !merchant.isEmpty,
               !isAuxiliaryMerchant(merchant),
               lineText.contains(normalize(merchant)) {
                bill.remark = merchant
            }
            if let dateText = item.date, let date = parseDate(dateText) {
                bill.date = date
            }
            bill.category = item.category
            bill.subCategory = item.subCategory
            byID[item.id] = bill
        }
        return bills.compactMap { byID[$0.id.uuidString] }
    }

    private static func isAuxiliaryMerchant(_ text: String) -> Bool {
        let words = ["消费", "人民币", "尾号", "还款", "应还", "账单", "最低还款", "可用额度", "信用额度", "本期"]
        return words.contains { text.contains($0) }
    }

    private static func normalize(_ text: String) -> String {
        text.unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
            .lowercased()
    }

    private static func parseDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        for format in ["yyyy-MM-dd HH:mm", "yyyy/MM/dd HH:mm", "yyyy-MM-dd HH:mm:ss"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return ISO8601DateFormatter().date(from: text)
    }
}


actor AIModelService {
    static let shared = AIModelService()

    private struct ModelList: Decodable {
        struct Model: Decodable {
            let id: String
        }
        let data: [Model]
    }

    struct Balance: Sendable {
        let amount: String
        let currency: String

        var display: String {
            let symbol: String
            switch currency.uppercased() {
            case "CNY", "RMB": symbol = "¥"
            case "USD": symbol = "$"
            default: symbol = currency + " "
            }
            return symbol + amount
        }
    }

    enum ModelError: LocalizedError {
        case invalidKey
        case requestFailed
        case empty

        var errorDescription: String? {
            switch self {
            case .invalidKey: "API Key 无效或已过期"
            case .requestFailed: "获取模型列表失败"
            case .empty: "接口没有返回可用模型"
            }
        }
    }

    private struct BalanceResponse: Decodable {
        struct Info: Decodable {
            let currency: String
            let total_balance: String
        }
        let balance_infos: [Info]
    }

    func fetchBalance(apiKey: String, endpoint: String) async throws -> Balance {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ModelError.invalidKey
        }
        guard let url = Self.balanceURL(for: endpoint) else {
            throw ModelError.requestFailed
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ModelError.requestFailed
        }
        guard let payload = try? JSONDecoder().decode(BalanceResponse.self, from: data),
              let info = payload.balance_infos.first else {
            throw ModelError.requestFailed
        }
        return Balance(amount: info.total_balance, currency: info.currency)
    }

    func fetchModels(apiKey: String, endpoint: String) async throws -> [String] {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ModelError.invalidKey
        }
        guard let url = Self.modelsURL(for: endpoint) else {
            throw ModelError.requestFailed
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ModelError.requestFailed
        }
        guard let list = try? JSONDecoder().decode(ModelList.self, from: data) else {
            throw ModelError.requestFailed
        }
        let models = list.data.map(\.id).sorted()
        guard !models.isEmpty else { throw ModelError.empty }
        return models
    }

    private static func balanceURL(for endpoint: String) -> URL? {
        guard var components = URLComponents(string: endpoint) else { return nil }
        var path = components.path
        if path.hasSuffix("/chat/completions") {
            path = path.replacingOccurrences(of: "/chat/completions", with: "/user/balance")
        } else if path.hasSuffix("/completions") {
            path = path.replacingOccurrences(of: "/completions", with: "/user/balance")
        } else {
            path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            path = "/" + path + "/user/balance"
        }
        components.path = path
        return components.url
    }

    private static func modelsURL(for endpoint: String) -> URL? {
        guard var components = URLComponents(string: endpoint) else { return nil }
        var path = components.path
        if path.hasSuffix("/chat/completions") {
            path = path.replacingOccurrences(of: "/chat/completions", with: "/models")
        } else if path.hasSuffix("/completions") {
            path = path.replacingOccurrences(of: "/completions", with: "/models")
        } else if !path.hasSuffix("/models") {
            path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) 
            path = "/" + path + "/models"
        }
        components.path = path
        return components.url
    }
}
