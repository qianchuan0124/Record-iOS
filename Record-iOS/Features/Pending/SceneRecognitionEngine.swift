import Foundation

nonisolated enum SceneProfileAIError: LocalizedError {
    case notConfigured
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured: "请先开启 AI 服务并配置可用的 API Key"
        case .invalidResponse: "AI 返回的策略格式不正确"
        }
    }
}

nonisolated enum SceneRecognitionEngine {
    static func parse(
        lines: [OCRLine],
        fallbackDate: Date,
        profile: SceneRecognitionProfile
    ) -> SceneParseResult {
        let dateLines = lines.filter { parseDate(in: $0.text, fallback: fallbackDate) != nil }
        let regexes = profile.ignoreRegex
            .prefix(50)
            .filter { $0.count <= 200 }
            .compactMap { try? NSRegularExpression(pattern: $0) }
        var bills: [PendingBill] = []
        var ignored: [SceneIgnoredLine] = []

        for line in lines {
            guard let amount = parseAmount(in: line.text), amount > 0 else { continue }

            if isAggregate(line.text) {
                ignored.append(SceneIgnoredLine(text: line.text, reason: "汇总或额度行"))
                continue
            }
            if lines.contains(where: {
                abs($0.midY - line.midY) <= 0.04 &&
                ($0.text.contains("天天返现") || $0.text.contains("刷卡金") || $0.text.contains("返现"))
            }) {
                ignored.append(SceneIgnoredLine(text: line.text, reason: "返现/刷卡金行"))
                continue
            }
            if isIgnored(line.text, profile: profile, regexes: regexes) {
                ignored.append(SceneIgnoredLine(text: line.text, reason: "命中忽略规则"))
                continue
            }

            let inlineDate = parseDate(in: line.text, fallback: fallbackDate)
            let nearbyDates = dateLines.filter {
                $0.text != line.text && abs($0.midY - line.midY) <= profile.maxDistance
            }
            let preferredDates: [OCRLine]
            switch profile.dateDirection {
            case .above:
                let above = nearbyDates.filter { $0.midY >= line.midY }
                preferredDates = above.isEmpty ? nearbyDates : above
            case .below:
                let below = nearbyDates.filter { $0.midY <= line.midY }
                preferredDates = below.isEmpty ? nearbyDates : below
            case .nearest:
                preferredDates = nearbyDates
            }
            let nearestDate = preferredDates
                .min { abs($0.midY - line.midY) < abs($1.midY - line.midY) }
            let billDate = inlineDate
                ?? nearestDate.flatMap { parseDate(in: $0.text, fallback: fallbackDate) }
                ?? fallbackDate

            var remark = cleanRemark(line.text)
            if !isMeaningful(remark) || isNoise(remark, profile: profile, regexes: regexes) {
                remark = nearestMerchant(
                    for: line,
                    lines: lines,
                    fallbackDate: fallbackDate,
                    profile: profile,
                    regexes: regexes
                )
            }
            guard isMeaningful(remark), !isNoise(remark, profile: profile, regexes: regexes) else {
                ignored.append(SceneIgnoredLine(text: line.text, reason: "未找到商户"))
                continue
            }

            bills.append(PendingBill(
                date: billDate,
                amount: (amount * 100).rounded() / 100,
                type: .expense,
                category: "其他",
                subCategory: "其他",
                remark: remark
            ))
        }

        var seen = Set<String>()
        let unique = bills.filter { seen.insert($0.fingerprint).inserted }
        return SceneParseResult(
            bills: unique.sorted { $0.date > $1.date },
            ignored: ignored
        )
    }

    private static func nearestMerchant(
        for amountLine: OCRLine,
        lines: [OCRLine],
        fallbackDate: Date,
        profile: SceneRecognitionProfile,
        regexes: [NSRegularExpression]
    ) -> String {
        let candidates = lines.filter { line in
            abs(line.midY - amountLine.midY) <= profile.maxDistance &&
            parseDate(in: line.text, fallback: fallbackDate) == nil &&
            parseAmount(in: line.text) == nil &&
            !isNoise(line.text, profile: profile, regexes: regexes)
        }

        let ordered: [OCRLine]
        switch profile.merchantDirection {
        case .above:
            ordered = candidates
                .filter { $0.midY >= amountLine.midY }
                .sorted { $0.midY < $1.midY }
        case .below:
            ordered = candidates
                .filter { $0.midY < amountLine.midY }
                .sorted { $0.midY > $1.midY }
        case .nearest:
            ordered = candidates.sorted { abs($0.midY - amountLine.midY) < abs($1.midY - amountLine.midY) }
        }

        for line in ordered {
            let cleaned = cleanRemark(line.text)
            if isMeaningful(cleaned) {
                return cleaned
            }
        }
        return ""
    }

    private static func isAggregate(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (value.contains("支出") && value.contains("收入")) ||
            value.contains("未出账单") ||
            value.contains("已出账单") ||
            value.contains("账单金额") ||
            value.contains("本期应还") ||
            value.contains("本期账单") ||
            value.contains("最低还款") ||
            value.contains("应还款额") ||
            value.contains("可用额度") ||
            value.contains("信用额度") ||
            value.contains("还款日") ||
            value.range(of: #"\d{1,2}月账单"#, options: .regularExpression) != nil ||
            value.contains("人民币") ||
            value.contains("没有更多")
    }

    private static func isIgnored(
        _ text: String,
        profile: SceneRecognitionProfile,
        regexes: [NSRegularExpression]
    ) -> Bool {
        if profile.ignoreWords.contains(where: { text.contains($0) }) {
            return true
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regexes.contains { $0.firstMatch(in: text, range: range) != nil }
    }

    private static func isNoise(
        _ text: String,
        profile: SceneRecognitionProfile,
        regexes: [NSRegularExpression]
    ) -> Bool {
        if isIgnored(text, profile: profile, regexes: regexes) || isAggregate(text) {
            return true
        }
        let words = [
            "全部账单", "账单详情", "本月支出", "本月收入", "总支出", "总收入",
            "账单统计", "总计", "合计", "余额", "支付方式", "交易时间", "订单号",
            "加载中", "暂无", "查看更多", "没有更多", "全部", "筛选", "搜索",
            "支付奖励", "无门槛", "账单周期", "天天返现", "返现", "刷卡金",
            "消费时间", "尾号", "优惠", "立减", "满减", "积分", "能量",
            "付款方式", "扣款服务", "交易对象", "温馨提示", "本次奖励",
            "查看详情", "管理当前", "去领取", "签到", "打开", "关闭"
        ]
        return words.contains { text.contains($0) }
    }

    private static func cleanRemark(_ text: String) -> String {
        var result = text
        for pattern in [
            #"(?<!\d)20\d{2}[-/.年]\d{1,2}[-/.月]\d{1,2}日?\s*(?:\d{1,2}:\d{2})?"#,
            #"(?<!\d)\d{1,2}[-/.月]\d{1,2}日?\s*(?:\d{1,2}:\d{2})?"#,
            #"(?<!\d)\d{1,2}:\d{2}(?!\d)"#,
            #"(?:¥|￥)\s*[-+]?\d[\d,]*(?:\.\d{1,2})?"#,
            #"[-+]?\d[\d,]*\.\d{2}"#
        ] {
            result = result.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        result = result
            .replacingOccurrences(of: "¥", with: " ")
            .replacingOccurrences(of: "￥", with: " ")
            .replacingOccurrences(of: #"(?:今天|昨天|前天|星期[一二三四五六日天]|周[一二三四五六日天])"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols))

        var normalized = String(result.prefix(80))
        let tokens = normalized.split(separator: " ").map(String.init)
        if tokens.count > 1, normalized.range(of: #"\p{Han}"#, options: .regularExpression) != nil {
            let meaningful = tokens.filter {
                !isAuxiliary($0) && !isNoise($0, profile: SceneRecognitionProfile.manual(), regexes: [])
            }
            normalized = meaningful.last ?? normalized
        }
        return normalized.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isAuxiliary(_ text: String) -> Bool {
        let words = ["消费", "人民币", "尾号", "还款", "应还", "账单", "最低还款", "可用额度", "信用额度", "本期"]
        return words.contains { text.contains($0) }
    }

    private static func isMeaningful(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return false }
        return trimmed.rangeOfCharacter(from: .letters) != nil
    }

    private static func parseAmount(in text: String) -> Double? {
        let pattern = #"(?:¥|￥)\s*[-+]?\d[\d,]*(?:\.\d{1,2})?|[-+]?\d[\d,]*\.\d{2}"#
        let regex = try! NSRegularExpression(pattern: pattern)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let last = regex.matches(in: text, range: range).last,
              let matchRange = Range(last.range, in: text) else { return nil }
        let value = text[matchRange]
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Double(value).map(abs)
    }

    private static func parseDate(in text: String, fallback: Date) -> Date? {
        let calendar = Calendar.current
        var dateComponents = calendar.dateComponents([.year, .month, .day], from: fallback)

        if let found = components(in: text, pattern: #"(?<!\d)(20\d{2})[-/.年](\d{1,2})[-/.月](\d{1,2})日?(?:\s*(\d{1,2}):(\d{2}))?"#) {
            dateComponents.year = found.value(0)
            dateComponents.month = found.value(1)
            dateComponents.day = found.value(2)
            dateComponents.hour = found.count > 3 ? found.value(3) : 12
            dateComponents.minute = found.count > 4 ? found.value(4) : 0
            return validDate(dateComponents, calendar: calendar)
        }
        if let found = components(in: text, pattern: #"(?<!\d)(\d{1,2})[-/.月](\d{1,2})日?(?:\s*(\d{1,2}):(\d{2}))?"#) {
            dateComponents.month = found.value(0)
            dateComponents.day = found.value(1)
            dateComponents.hour = found.count > 2 ? found.value(2) : 12
            dateComponents.minute = found.count > 3 ? found.value(3) : 0
            return validDate(dateComponents, calendar: calendar)
        }

        let time = components(in: text, pattern: #"(?<!\d)(\d{1,2}):(\d{2})(?!\d)"#)
        let hour = time?.value(0) ?? 12
        let minute = time?.count ?? 0 > 1 ? time!.value(1) : 0
        for (word, offset) in [("今天", 0), ("昨天", -1), ("前天", -2)] where text.contains(word) {
            guard let day = calendar.date(byAdding: .day, value: offset, to: fallback) else { continue }
            var components = calendar.dateComponents([.year, .month, .day], from: day)
            components.hour = hour
            components.minute = minute
            return validDate(components, calendar: calendar)
        }
        return nil
    }

    private static func validDate(_ components: DateComponents, calendar: Calendar) -> Date? {
        guard let month = components.month, (1...12).contains(month),
              let day = components.day, (1...31).contains(day),
              let hour = components.hour, (0...23).contains(hour),
              let minute = components.minute, (0...59).contains(minute) else { return nil }
        return calendar.date(from: components)
    }

    private static func components(in text: String, pattern: String) -> [Int]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        var values: [Int] = []
        for index in 1..<match.numberOfRanges {
            let nsRange = match.range(at: index)
            if nsRange.location == NSNotFound {
                continue
            }
            if let range = Range(nsRange, in: text), let value = Int(text[range]) {
                values.append(value)
            }
        }
        return values
    }
}

private extension Array where Element == Int {
    nonisolated func value(_ index: Int) -> Int { self[index] }
}

actor SceneProfileAIService {
    static let shared = SceneProfileAIService()

    private struct ChatRequest: Encodable {
        struct Message: Encodable {
            let role: String
            let content: String
        }
        let model: String
        let messages: [Message]
        let temperature: Double
    }

    private struct Usage: Decodable {
        let promptTokens: Int?
        let completionTokens: Int?
        let totalTokens: Int?

        enum CodingKeys: String, CodingKey {
            case promptTokens = "prompt_tokens"
            case completionTokens = "completion_tokens"
            case totalTokens = "total_tokens"
        }

        var tokenUsage: AITokenUsage {
            AITokenUsage(
                promptTokens: promptTokens ?? 0,
                completionTokens: completionTokens ?? 0,
                totalTokens: totalTokens
            )
        }
    }

    private struct ChatResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String }
            let message: Message
        }
        let choices: [Choice]
        let usage: Usage?
    }

    private struct ProfilePayload: Decodable {
        var name: String?
        var keywords: [String]?
        var excludeKeywords: [String]?
        var dateDirection: String?
        var merchantDirection: String?
        var maxDistance: Double?
        var ignoreWords: [String]?
        var ignoreRegex: [String]?
        var priority: Int?
    }

    func generate(lines: [OCRLine], instruction: String = "") async throws -> SceneRecognitionProfile {
        let prompt = Self.generatePrompt(lines: lines, instruction: instruction)
        let response = try await requestProfile(prompt: prompt)
        return Self.profile(from: response.payload, base: nil)
    }

    func optimize(
        lines: [OCRLine],
        current: SceneRecognitionProfile,
        localBills: [PendingBill],
        visionBills: [PendingBill],
        categoryOptions: String = "",
        previousInstruction: String = "",
        instruction: String
    ) async throws -> (profile: SceneRecognitionProfile, usage: AITokenUsage?) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let profileJSON = (try? encoder.encode(current)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let localJSON = (try? encoder.encode(localBills)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let visionJSON = (try? encoder.encode(visionBills)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let lineText = lines.enumerated().map { index, line in
            "\(index + 1). y=\(String(format: "%.3f", line.midY)) x=\(String(format: "%.3f", line.minX)) \(redacted(line.text))"
        }.joined(separator: "\n")
        let extra = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let priorInstruction = previousInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = """
        你是 OCR 版式策略优化器。根据当前策略、OCR 行坐标、本地解析结果、AI 看图结果和用户反馈，优化本地策略。
        只输出完整的策略 JSON，不要输出解释或代码。
        尽量做最小修改；不要丢失已有正确规则。

        当前策略：
        \(profileJSON)

        OCR 行：
        \(lineText)

        本地解析结果：
        \(localJSON)

        AI 看图结果：
        \(visionJSON)

        本地分类（大分类：子分类）：
        \(categoryOptions.isEmpty ? "无" : categoryOptions)

        上一轮优化要求：
        \(priorInstruction.isEmpty ? "无" : priorInstruction)

        本轮用户反馈：
        \(extra.isEmpty ? "无" : extra)

        输出格式：
        {"name":"场景名称","keywords":["来源关键词"],"excludeKeywords":["排除词"],"dateDirection":"above|below|nearest","merchantDirection":"above|below|nearest","maxDistance":0.18,"ignoreWords":["忽略词"],"ignoreRegex":["忽略正则"],"priority":0}
        """
        let response = try await requestProfile(prompt: prompt)
        return (Self.profile(from: response.payload, base: current), response.usage)
    }

    private static func generatePrompt(lines: [OCRLine], instruction: String) -> String {
        let lineText = lines.enumerated().map { index, line in
            "\(index + 1). y=\(String(format: "%.3f", line.midY)) x=\(String(format: "%.3f", line.minX)) \(redactText(line.text))"
        }.joined(separator: "\n")
        let extra = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        return """
        根据下面的 OCR 行和坐标，为一个账单截图/视频生成可复用的识别策略。
        坐标原点在左下角，y 越大越靠上。
        只能输出 JSON，不要输出解释。
        \(extra.isEmpty ? "" : "用户改进要求：\(extra)")

        OCR 行：
        \(lineText)

        输出格式：
        {"name":"场景名称","keywords":["来源关键词"],"excludeKeywords":["排除词"],"dateDirection":"above|below|nearest","merchantDirection":"above|below|nearest","maxDistance":0.18,"ignoreWords":["忽略词"],"ignoreRegex":["忽略正则"],"priority":0}
        """
    }

    private func requestProfile(prompt: String) async throws -> (payload: ProfilePayload, usage: AITokenUsage?) {
        let config = AIConfiguration.load()
        guard config.enabled,
              !config.apiKey.isEmpty,
              let url = AIConfiguration.chatURL(for: config.endpoint) else {
            throw SceneProfileAIError.notConfigured
        }

        let body = ChatRequest(
            model: config.model,
            messages: [
                .init(role: "system", content: "你是 OCR 版式策略生成器。只输出 JSON 配置，不输出代码。"),
                .init(role: "user", content: prompt)
            ],
            temperature: 0
        )
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try? JSONEncoder().encode(body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let chat = try? JSONDecoder().decode(ChatResponse.self, from: data),
              let content = chat.choices.first?.message.content else {
            throw SceneProfileAIError.invalidResponse
        }
        var json = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if json.hasPrefix("```") {
            json = json.split(separator: "\n", omittingEmptySubsequences: false)
                .dropFirst()
                .joined(separator: "\n")
            if let end = json.range(of: "```") { json = String(json[..<end.lowerBound]) }
        }
        if let start = json.firstIndex(of: "{"),
           let end = json.lastIndex(of: "}") {
            json = String(json[start...end])
        }
        guard let payloadData = json.data(using: .utf8),
              let payload = try? JSONDecoder().decode(ProfilePayload.self, from: payloadData) else {
            throw SceneProfileAIError.invalidResponse
        }
        let usage = chat.usage?.tokenUsage ?? .estimated(prompt: prompt, completion: content)
        return (payload, usage)
    }

    private static func profile(from payload: ProfilePayload, base: SceneRecognitionProfile?) -> SceneRecognitionProfile {
        let resolvedName = payload.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return SceneRecognitionProfile(
            id: base?.id ?? UUID(),
            name: resolvedName.isEmpty ? (base?.name ?? "AI 生成场景") : resolvedName,
            keywords: payload.keywords ?? base?.keywords ?? [],
            excludeKeywords: payload.excludeKeywords ?? base?.excludeKeywords ?? [],
            dateDirection: SceneDirection(rawValue: payload.dateDirection ?? "") ?? base?.dateDirection ?? .nearest,
            merchantDirection: SceneDirection(rawValue: payload.merchantDirection ?? "") ?? base?.merchantDirection ?? .nearest,
            maxDistance: min(max(payload.maxDistance ?? base?.maxDistance ?? 0.18, 0.05), 0.35),
            ignoreWords: payload.ignoreWords ?? base?.ignoreWords ?? [],
            ignoreRegex: payload.ignoreRegex ?? base?.ignoreRegex ?? [],
            isEnabled: base?.isEnabled ?? true,
            priority: payload.priority ?? base?.priority,
            source: base?.source,
            version: base?.version,
            createdAt: base?.createdAt ?? Date(),
            updatedAt: Date()
        )
    }

    private static func redactText(_ text: String) -> String {
        text.replacingOccurrences(of: #"\d{6,}"#, with: "******", options: .regularExpression)
    }

    private func redacted(_ text: String) -> String {
        Self.redactText(text)
    }
}
