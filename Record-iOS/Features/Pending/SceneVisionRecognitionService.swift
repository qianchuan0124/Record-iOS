import Foundation
import UIKit
import Vision

nonisolated enum SceneVisionError: LocalizedError {
    case notConfigured
    case invalidImage
    case requestFailed(status: Int, detail: String?)
    case imageTooLarge(bytes: Int)
    case networkLost
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "请先开启 AI 服务并配置支持图片输入的模型"
        case .invalidImage:
            return "无法读取图片"
        case .requestFailed(let status, let detail):
            if status == 413 || (detail?.localizedCaseInsensitiveContains("too large") == true)
                || (detail?.localizedCaseInsensitiveContains("size") == true) {
                return "AI 图片请求失败（HTTP \(status)）：图片或请求体过大，请裁剪无关区域后重试"
            }
            return "AI 请求失败（HTTP \(status)）\(detail.map { "：\($0)" } ?? "")，请检查图片格式/尺寸或模型配置"
        case .imageTooLarge(let bytes):
            return "图片压缩后仍为 \(String(format: "%.1f", Double(bytes) / 1_048_576))MB，超过本次请求上限，请裁剪或拆分图片"
        case .networkLost:
            return "AI 服务连接中断或超时，可能是图片过大或网络不稳定"
        case .invalidResponse:
            return "AI 看图识别结果格式不正确"
        }
    }
}

nonisolated struct SceneVisionResult: Sendable {
    let bills: [PendingBill]
    let ignored: [SceneIgnoredLine]
    let usage: AITokenUsage
}

actor SceneVisionRecognitionService {
    static let shared = SceneVisionRecognitionService()

    private struct ChatRequest: Encodable {
        struct Message: Encodable {
            let role: String
            let content: [Content]
        }
        struct Content: Encodable {
            let type: String
            let text: String?
            let imageUrl: ImageURL?

            enum CodingKeys: String, CodingKey {
                case type
                case text
                case imageUrl = "image_url"
            }
        }
        struct ImageURL: Encodable {
            let url: String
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

    private struct StreamChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
                let reasoningContent: String?

                enum CodingKeys: String, CodingKey {
                    case content
                    case reasoningContent = "reasoning_content"
                }
            }
            let delta: Delta
        }
        let choices: [Choice]
        let usage: Usage?
    }

    private struct ResultPayload: Decodable {
        struct Item: Decodable {
            let date: String?
            let merchant: String?
            let amount: Double?
            let type: String?
            let category: String?
            let subCategory: String?
        }
        struct IgnoredItem: Decodable {
            let text: String?
            let reason: String?
        }
        let bills: [Item]
        let ignored: [IgnoredItem]?
    }

    func recognize(
        imageData: Data,
        profile: SceneRecognitionProfile,
        localLines: [OCRLine],
        categoryOptions: String = "",
        previousBills: [PendingBill] = [],
        previousInstruction: String = "",
        instruction: String = "",
        onDelta: ((String) -> Void)? = nil,
        skipImagePreparation: Bool = false,
        skipSplit: Bool = false
    ) async throws -> SceneVisionResult {
        let config = AIConfiguration.load()
        guard config.enabled,
              !config.apiKey.isEmpty,
              let url = AIConfiguration.chatURL(for: config.endpoint) else {
            PendingImportLog.write("scene vision not configured enabled=\(config.enabled) key=\(!config.apiKey.isEmpty)")
            throw SceneVisionError.notConfigured
        }
        PendingImportLog.write("scene vision model=\(config.model)")
        if !skipSplit,
           let baseRange = Self.transactionCropRange(from: localLines) {
            let ranges = Self.split(range: baseRange)
            if ranges.count > 1 {
                var allBills: [PendingBill] = []
                var allIgnored: [SceneIgnoredLine] = []
                var promptTokens = 0
                var completionTokens = 0
                var totalTokens = 0
                var estimated = false
                for (index, range) in ranges.enumerated() {
                    guard let partData = SceneVisionImageRedactor.redact(imageData, cropRange: range) else {
                        throw SceneVisionError.invalidImage
                    }
                    let partInstruction = [
                        instruction,
                        "当前图片是交易表第 \(index + 1)/\(ranges.count) 段，只识别本段交易；不要重复上一段已经输出的行。"
                    ]
                    .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    .joined(separator: "\n")
                    let partResult = try await recognize(
                        imageData: partData,
                        profile: profile,
                        localLines: localLines,
                        categoryOptions: categoryOptions,
                        previousBills: index == 0 ? previousBills : [],
                        previousInstruction: index == 0 ? previousInstruction : "",
                        instruction: partInstruction,
                        onDelta: onDelta,
                        skipImagePreparation: true,
                        skipSplit: true
                    )
                    allBills += partResult.bills
                    allIgnored = Self.mergeIgnored(allIgnored, partResult.ignored)
                    promptTokens += partResult.usage.promptTokens
                    completionTokens += partResult.usage.completionTokens
                    totalTokens += partResult.usage.totalTokens
                    estimated = estimated || partResult.usage.isEstimated
                }
                var seen = Set<String>()
                let unique = allBills.filter { seen.insert($0.fingerprint).inserted }
                let (filteredBills, filteredIgnored) = Self.removeIgnoredBills(from: unique, ignored: allIgnored)
                let usage = AITokenUsage(
                    promptTokens: promptTokens,
                    completionTokens: completionTokens,
                    totalTokens: totalTokens,
                    isEstimated: estimated
                )
                PendingImportLog.write("scene vision split parts=\(ranges.count) bills=\(filteredBills.count) ignored=\(filteredIgnored.count)")
                return SceneVisionResult(bills: filteredBills, ignored: filteredIgnored, usage: usage)
            }
        }

        let redacted: Data
        if skipImagePreparation {
            redacted = imageData
        } else {
            guard let prepared = SceneVisionImageRedactor.redact(
                imageData,
                cropRange: Self.transactionCropRange(from: localLines)
            ) else {
                throw SceneVisionError.invalidImage
            }
            redacted = prepared
        }
        if redacted.count > SceneVisionImageRedactor.maxOutputBytes {
            throw SceneVisionError.imageTooLarge(bytes: redacted.count)
        }

        let prompt = Self.prompt(
            profile: profile,
            localLines: localLines,
            categoryOptions: categoryOptions,
            previousBills: previousBills,
            previousInstruction: previousInstruction,
            instruction: instruction
        )
        var body: [String: Any] = [
            "model": config.model,
            "messages": [
                [
                    "role": "system",
                    "content": "你是账单图片识别器。只输出 JSON，不要输出解释。"
                ],
                [
                    "role": "user",
                    "content": [
                        ["type": "text", "text": prompt],
                        [
                            "type": "image_url",
                            "image_url": ["url": "data:image/jpeg;base64,\(redacted.base64EncodedString())"]
                        ]
                    ]
                ]
            ],
            "temperature": 0,
            "stream": onDelta != nil
        ]
        if onDelta != nil {
            body["stream_options"] = ["include_usage": true]
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        PendingImportLog.write("scene vision url=\(request.url?.absoluteString ?? "") lines=\(localLines.count) image=\(redacted.count) body=\(request.httpBody?.count ?? 0)")
        let content: String
        var usage: AITokenUsage?
        if let onDelta {
            let data: Data
            let response: URLResponse
            do {
                let (bytes, streamResponse) = try await URLSession.shared.bytes(for: request)
                guard let http = streamResponse as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode) else {
                    PendingImportLog.write("scene vision failed status=\((streamResponse as? HTTPURLResponse)?.statusCode ?? -1)")
                    throw SceneVisionError.requestFailed(
                        status: (streamResponse as? HTTPURLResponse)?.statusCode ?? -1,
                        detail: nil
                    )
                }
                var finalContent = ""
                var displayText = ""
                for try await line in bytes.lines {
                    guard line.hasPrefix("data:") else { continue }
                    let payload = line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
                    if payload == "[DONE]" { break }
                    guard let chunkData = payload.data(using: .utf8),
                          let chunk = try? JSONDecoder().decode(StreamChunk.self, from: chunkData) else { continue }
                    if let chunkUsage = chunk.usage {
                        usage = chunkUsage.tokenUsage
                    }
                    guard let delta = chunk.choices.first?.delta else { continue }
                    if let reasoning = delta.reasoningContent, !reasoning.isEmpty {
                        displayText += reasoning
                        onDelta(displayText)
                    }
                    if let text = delta.content, !text.isEmpty {
                        finalContent += text
                        displayText += text
                        onDelta(displayText)
                    }
                }
                content = finalContent.isEmpty ? displayText : finalContent
                data = Data()
                response = streamResponse
                _ = data
                _ = response
            } catch let error as SceneVisionError {
                throw error
            } catch {
                if let urlError = error as? URLError {
                    PendingImportLog.write("scene vision network error code=\(urlError.code.rawValue) image=\(redacted.count) bytes")
                    throw SceneVisionError.networkLost
                }
                PendingImportLog.write("scene vision network error \(error.localizedDescription)")
                throw error
            }
        } else {
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await URLSession.shared.data(for: request)
            } catch {
                if let urlError = error as? URLError {
                    PendingImportLog.write("scene vision network error code=\(urlError.code.rawValue) image=\(redacted.count) bytes")
                    throw SceneVisionError.networkLost
                }
                PendingImportLog.write("scene vision network error \(error.localizedDescription)")
                throw error
            }
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                let detail = SceneVisionImageRedactor.responseDetail(data)
                PendingImportLog.write(
                    "scene vision failed status=\(status) detail=\(detail ?? "")"
                )
                throw SceneVisionError.requestFailed(
                    status: status,
                    detail: detail
                )
            }
            guard let chat = try? JSONDecoder().decode(ChatResponse.self, from: data),
                  let responseContent = chat.choices.first?.message.content else {
                throw SceneVisionError.invalidResponse
            }
            content = responseContent
            usage = chat.usage?.tokenUsage
        }

        guard let payload = Self.decodePayload(content) else {
            throw SceneVisionError.invalidResponse
        }

        let fallbackDate = Date()
        var bills: [PendingBill] = []
        for item in payload.bills.prefix(200) {
            guard let amount = item.amount, amount > 0, amount < 100_000_000 else { continue }
            let merchant = (item.merchant ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !merchant.isEmpty else { continue }
            let date = Self.parseDate(item.date, fallback: fallbackDate)
            bills.append(PendingBill(
                date: date,
                amount: (amount * 100).rounded() / 100,
                type: Self.recordType(item.type),
                category: Self.cleanCategory(item.category),
                subCategory: Self.cleanCategory(item.subCategory),
                remark: merchant
            ))
        }
        var seen = Set<String>()
        let unique = bills.filter { seen.insert($0.fingerprint).inserted }
        let ignored = (payload.ignored ?? []).prefix(200).compactMap { item -> SceneIgnoredLine? in
            let text = (item.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let reason = (item.reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return SceneIgnoredLine(text: text, reason: reason.isEmpty ? "AI 过滤" : reason)
        }
        let (filteredBills, filteredIgnored) = Self.removeIgnoredBills(from: unique, ignored: ignored)
        let finalUsage = usage ?? .estimated(prompt: prompt, completion: content)
        PendingImportLog.write("scene vision finish bills=\(filteredBills.count) filtered=\(unique.count - filteredBills.count) ignored=\(filteredIgnored.count) tokens=\(finalUsage.totalTokens) estimated=\(finalUsage.isEstimated)")
        return SceneVisionResult(bills: filteredBills, ignored: filteredIgnored, usage: finalUsage)
    }

    private static func split(range: ClosedRange<CGFloat>) -> [ClosedRange<CGFloat>] {
        let length = range.upperBound - range.lowerBound
        guard length > 0 else { return [range] }
        let count = min(4, max(1, Int(ceil(length / 0.16))))
        guard count > 1 else { return [range] }
        let step = length / CGFloat(count)
        let overlap = min(0.015, step * 0.15)
        return (0..<count).map { index in
            let lower = range.lowerBound + step * CGFloat(index)
            let upper = min(range.upperBound, lower + step + overlap)
            return lower...upper
        }
    }

    private static func mergeIgnored(
        _ existing: [SceneIgnoredLine],
        _ incoming: [SceneIgnoredLine]
    ) -> [SceneIgnoredLine] {
        var merged = existing
        for item in incoming where !merged.contains(where: { $0.text == item.text && $0.reason == item.reason }) {
            merged.append(item)
        }
        return merged
    }

    private static func transactionCropRange(from lines: [OCRLine]) -> ClosedRange<CGFloat>? {
        let candidates = lines.filter { line in
            let text = line.text
            let hasDate = text.range(of: #"(?<!\d)(?:20\d{2}[-/.年]\d{1,2}[-/.月]\d{1,2}|\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01]))(?!\d)"#, options: .regularExpression) != nil
            let hasAmount = text.range(of: #"(?:¥|￥)?\s*[-+]?\d[\d,]*\.\d{1,2}"#, options: .regularExpression) != nil
            return (hasDate && hasAmount) || text.contains("交易明细")
        }
        guard !candidates.isEmpty else { return nil }
        let top = candidates.map(\.midY).max() ?? 0
        let bottom = candidates.map(\.midY).min() ?? 1
        let minY = max(0, 1 - top - 0.03)
        let maxY = min(1, 1 - bottom + 0.03)
        guard maxY - minY > 0.15, maxY - minY < 0.98 else { return nil }
        return minY...maxY
    }

    private static func prompt(
        profile: SceneRecognitionProfile,
        localLines: [OCRLine],
        categoryOptions: String,
        previousBills: [PendingBill],
        previousInstruction: String,
        instruction: String
    ) -> String {
        let keywords = profile.keywords.isEmpty ? "未指定" : profile.keywords.joined(separator: "、")
        let lines = localLines.prefix(80).map { SceneVisionImageRedactor.redactText($0.text) }.joined(separator: "\n")
        let extra = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let priorInstruction = previousInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let memory = previousBills.prefix(80).map { bill in
            "\(bill.remark) | \(Self.dateText(bill.date)) | \(bill.amount) | \(bill.type == .expense ? "支出" : "收入") | \(bill.category)/\(bill.subCategory)"
        }.joined(separator: "\n")
        return """
        当前场景：\(profile.name)
        来源关键词：\(keywords)
        本地 OCR 参考（可能识别错误）：
        \(lines)

        请直接查看图片，识别其中所有真实消费/收入交易。
        这是一张银行交易表：必须按“行”读取，交易日期、交易描述、交易金额必须来自同一行；禁止把上一行/下一行的日期、商户或金额交叉组合。
        不要按列拼接数据，不要输出表头、额度、汇总、积分、广告。
        不要把这些条目放进 bills：未出账单、本期应还、最低还款、可用额度、信用额度、还款日、返现、刷卡金、月度汇总。
        但请把上述被过滤的条目放进 ignored，保留原文并给出简短原因，供界面展示。
        日期使用 yyyy-MM-dd HH:mm；没有时间时用 12:00。
        金额使用正数。
        判断每笔是收入还是支出；大分类和小分类优先使用下面的本地分类，无法匹配才填“其他”。
        本地分类（大分类：子分类）：
        \(categoryOptions.isEmpty ? "无" : categoryOptions)
        \(previousBills.isEmpty ? "" : "上一次 AI 识别结果（仅作核对参考，不要直接复制；以本轮图片和 OCR 为准，不确定的条目宁可省略）：\n\(memory)\n")
        \(priorInstruction.isEmpty ? "" : "上一次用户要求：\(priorInstruction)\n")
        \(extra.isEmpty ? "" : "本轮用户改进要求：\(extra)")

        只输出：
        {"bills":[{"date":"2026-12-01 13:05","merchant":"商户","amount":48.60,"type":"支出","category":"餐饮","subCategory":"三餐"}],"ignored":[{"text":"本期应还 1000.00","reason":"汇总/额度行"}]}
        """
    }

    private static func removeIgnoredBills(
        from bills: [PendingBill],
        ignored: [SceneIgnoredLine]
    ) -> ([PendingBill], [SceneIgnoredLine]) {
        guard !bills.isEmpty, !ignored.isEmpty else { return (bills, ignored) }
        var kept: [PendingBill] = []
        var mergedIgnored = ignored
        for bill in bills {
            let remark = normalizeForFilter(bill.remark)
            let amount = String(format: "%.2f", bill.amount)
            let matched = ignored.first { item in
                let text = normalizeForFilter(item.text)
                guard !remark.isEmpty, text.contains(remark) else { return false }
                return text.contains(amount)
            }
            if matched == nil {
                kept.append(bill)
            } else if !mergedIgnored.contains(where: {
                normalizeForFilter($0.text) == normalizeForFilter("\(bill.remark) \(amount)")
            }) {
                mergedIgnored.append(SceneIgnoredLine(
                    text: "\(bill.remark) \(amount)",
                    reason: "AI 标记为过滤项",
                    bill: bill
                ))
            }
        }
        return (kept, mergedIgnored)
    }

    private static func normalizeForFilter(_ text: String) -> String {
        text
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: "，", with: "")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private static func recordType(_ value: String?) -> RecordType {
        let text = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text.contains("收入") || text == "income" || text == "credit"
            ? .income
            : .expense
    }

    private static func cleanCategory(_ value: String?) -> String {
        let text = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "其他" : text
    }

    private static func decodePayload(_ content: String) -> ResultPayload? {
        var text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            text = text.split(separator: "\n", omittingEmptySubsequences: false)
                .dropFirst()
                .joined(separator: "\n")
            if let end = text.range(of: "```") { text = String(text[..<end.lowerBound]) }
        }
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") {
            text = String(text[start...end])
        }
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ResultPayload.self, from: data)
    }

    private static func parseDate(_ text: String?, fallback: Date) -> Date {
        guard let text else { return fallback }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        for format in ["yyyy-MM-dd HH:mm", "yyyy-MM-dd", "yyyy/MM/dd HH:mm", "yyyy/MM/dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return fallback
    }
}

nonisolated enum SceneVisionImageRedactor {
    static func redact(_ data: Data, cropRange: ClosedRange<CGFloat>? = nil) -> Data? {
        guard let image = UIImage(data: data),
              let cgImage = image.cgImage else { return nil }

        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        guard (try? handler.perform([request])) != nil else {
            return image.jpegData(compressionQuality: 0.72)
        }

        let masks: [CGRect] = (request.results ?? []).compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string,
                  isSensitive(text) else { return nil }
            let box = observation.boundingBox
            return CGRect(
                x: box.minX * CGFloat(width),
                y: (1 - box.maxY) * CGFloat(height),
                width: box.width * CGFloat(width),
                height: box.height * CGFloat(height)
            )
        }

        let detectedRect = contentRect(
            from: request.results ?? [],
            width: CGFloat(width),
            height: CGFloat(height)
        )
        let cropRect: CGRect
        if let cropRange {
            cropRect = CGRect(
                x: 0,
                y: floor(cropRange.lowerBound * CGFloat(height)),
                width: CGFloat(width),
                height: floor((cropRange.upperBound - cropRange.lowerBound) * CGFloat(height))
            )
        } else {
            cropRect = detectedRect
        }
        let croppedImage = cgImage.cropping(to: cropRect) ?? cgImage
        let contentSize = CGSize(width: cropRect.width, height: cropRect.height)
        let maxDimension: CGFloat = 4096
        let scale = min(1, maxDimension / max(contentSize.width, contentSize.height))
        let targetSize = CGSize(
            width: max(1, floor(contentSize.width * scale)),
            height: max(1, floor(contentSize.height * scale))
        )
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let output = renderer.image { context in
            context.cgContext.draw(croppedImage, in: CGRect(origin: .zero, size: targetSize))
            context.cgContext.setFillColor(UIColor.black.cgColor)
            for mask in masks {
                let localY = mask.minY - cropRect.minY
                guard localY + mask.height > 0, localY < cropRect.height else { continue }
                context.cgContext.fill(
                    CGRect(
                        x: mask.minX * scale,
                        y: localY * scale,
                        width: mask.width * scale,
                        height: mask.height * scale
                    ).insetBy(dx: -6, dy: -4)
                )
            }
        }
        var quality: CGFloat = 0.58
        var data = output.jpegData(compressionQuality: quality)
        while let current = data, current.count > maxOutputBytes, quality > 0.18 {
            quality -= 0.04
            data = output.jpegData(compressionQuality: quality)
        }
        PendingImportLog.write(
            "scene vision redacted crop=\(Int(cropRect.minY))..\(Int(cropRect.maxY)) size=\(Int(targetSize.width))x\(Int(targetSize.height)) bytes=\(data?.count ?? 0)"
        )
        return data
    }

    static let maxOutputBytes = 2_400_000

    private static func contentRect(
        from observations: [VNRecognizedTextObservation],
        width: CGFloat,
        height: CGFloat
    ) -> CGRect {
        guard width > 0, height > 0, !observations.isEmpty else {
            return CGRect(x: 0, y: 0, width: width, height: height)
        }

        var minY = height
        var maxY: CGFloat = 0
        var found = false
        for observation in observations {
            guard let text = observation.topCandidates(1).first?.string else { continue }
            let isHeader = text.contains("交易明细") || text.contains("交易日期")
                || text.contains("入账日期") || text.contains("交易描述")
            let hasDate = text.range(of: #"(?<!\d)(?:20\d{2}[-/.年]\d{1,2}[-/.月]\d{1,2}|\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01]))(?!\d)"#, options: .regularExpression) != nil
            let hasAmount = text.range(of: #"(?:¥|￥)?\s*[-+]?\d[\d,]*\.\d{1,2}"#, options: .regularExpression) != nil
            guard isHeader || (hasDate && hasAmount) else { continue }

            let box = observation.boundingBox
            let rect = CGRect(
                x: box.minX * width,
                y: (1 - box.maxY) * height,
                width: box.width * width,
                height: box.height * height
            )
            minY = min(minY, rect.minY)
            maxY = max(maxY, rect.maxY)
            found = true
        }

        guard found, maxY > minY else {
            return CGRect(x: 0, y: 0, width: width, height: height)
        }
        let padding = min(120, max(24, height * 0.025))
        let top = max(0, minY - padding)
        let bottom = min(height, maxY + padding)
        let croppedHeight = bottom - top
        guard croppedHeight > height * 0.15, croppedHeight < height * 0.98 else {
            return CGRect(x: 0, y: 0, width: width, height: height)
        }
        return CGRect(x: 0, y: floor(top), width: width, height: floor(croppedHeight))
    }

    static func responseDetail(_ data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return String(text.prefix(180))
    }

    private static func isSensitive(_ text: String) -> Bool {
        if text.range(of: #"(?i)(尾号|卡号|账号|户名|姓名|手机号|身份证|证件)"#, options: .regularExpression) != nil {
            return true
        }
        // 账单交易日期常见 6 位（如 261028），不能按长数字直接打码；只遮盖 10 位以上账号类数字。
        return text.range(of: #"(?<!\d)\d{10,}(?!\d)"#, options: .regularExpression) != nil
    }

    static func redactText(_ text: String) -> String {
        var result = text.replacingOccurrences(
            of: #"(?<!\d)\d{10,}(?!\d)"#,
            with: "******",
            options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: #"(?i)(尾号|卡号|账号|户名|姓名|手机号|身份证|证件)(\s*[:：]?\s*)[^\s，,、]+"#,
            with: "$1$2******",
            options: .regularExpression
        )
        return result
    }
}
