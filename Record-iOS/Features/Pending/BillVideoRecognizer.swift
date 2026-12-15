import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Vision
import os

nonisolated struct RecognizedImport: Sendable {
    let bills: [PendingBill]
    let lines: [String]
    let ocrLines: [OCRLine]
}

struct OCRLine: Sendable {
    let text: String
    let midY: CGFloat
    let minX: CGFloat
    let maxX: CGFloat
}

private enum BillTemplate: String {
    case alipayDetail
    case wechatPay
    case wechatBill
    case icbcCreditCard
    case abcCreditCard
    case creditCard
    case generic
}

enum BillRecognitionError: LocalizedError {
    case unsupportedMedia

    var errorDescription: String? {
        switch self {
        case .unsupportedMedia: "不支持的录屏/图片格式"
        }
    }
}

actor BillVideoRecognizer {
    static let shared = BillVideoRecognizer()

    private let maxFrames = 240
    private let minimumInterval = 0.6

    func recognize(videoURL: URL) async throws -> [PendingBill] {
        try await recognizeDetailed(videoURL: videoURL).bills
    }

    func recognizeDetailed(videoURL: URL) async throws -> RecognizedImport {
        let logger = Logger(subsystem: "com.chuanqianpersonalteam.RecordiOS", category: "BillVideoRecognizer")
        let fallbackDate = (try? videoURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            ?? Date()

        let asset = AVURLAsset(url: videoURL)
        if let duration = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(duration)
            if seconds.isFinite, seconds > 0 {
                return await recognizeVideo(
                    asset: asset,
                    seconds: seconds,
                    fallbackDate: fallbackDate,
                    logger: logger
                )
            }
        }

        if let image = Self.image(at: videoURL) {
            logger.notice("image start")
            PendingImportLog.write("image start")
            let ocrLines = recognizeImageLines(in: image)
            let textLines = ocrLines.map(\.text)
            if let custom = await matchingSceneProfile(in: ocrLines) {
                let result = SceneRecognitionEngine.parse(
                    lines: ocrLines,
                    fallbackDate: fallbackDate,
                    profile: custom
                )
                if !result.bills.isEmpty {
                    PendingImportLog.write("image scene=\(custom.name) lines=\(ocrLines.count) bills=\(result.bills.count)")
                    logger.notice("image scene=\(custom.name, privacy: .public) bills=\(result.bills.count)")
                    Self.logBills(result.bills)
                    return RecognizedImport(bills: result.bills, lines: textLines, ocrLines: ocrLines)
                }
            }
            let template = detectTemplate(in: ocrLines)
            let finished = parseImageLayout(
                lines: ocrLines,
                fallbackDate: fallbackDate,
                template: template
            )
            PendingImportLog.write("image template=\(template.rawValue) lines=\(ocrLines.count) bills=\(finished.count)")
            logger.notice("image template=\(template.rawValue) bills=\(finished.count)")
            Self.logBills(finished)
            return RecognizedImport(bills: finished, lines: textLines, ocrLines: ocrLines)
        }

        throw BillRecognitionError.unsupportedMedia
    }

    func sceneSample(for url: URL) async throws -> (lines: [OCRLine], fallbackDate: Date) {
        let fallbackDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            ?? Date()
        let asset = AVURLAsset(url: url)
        if let duration = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(duration)
            if seconds.isFinite, seconds > 0 {
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 1600, height: 1600)
                generator.requestedTimeToleranceBefore = .zero
                generator.requestedTimeToleranceAfter = .zero
                let time = CMTime(seconds: min(0.2, seconds / 2), preferredTimescale: 600)
                if let (image, _) = try? await generator.image(at: time) {
                    return (recognizeImageLines(in: image), fallbackDate)
                }
            }
        }
        if let image = Self.image(at: url) {
            return (recognizeImageLines(in: image), fallbackDate)
        }
        throw BillRecognitionError.unsupportedMedia
    }

    func sceneVideoSample(for url: URL) async throws -> (lines: [OCRLine], bills: [PendingBill], fallbackDate: Date) {
        let fallbackDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            ?? Date()
        let recognized = try await recognizeDetailed(videoURL: url)
        return (recognized.ocrLines, recognized.bills, fallbackDate)
    }

    private func matchingSceneProfile(in lines: [OCRLine]) async -> SceneRecognitionProfile? {
        let text = lines.map(\.text).joined(separator: " ")
        return await MainActor.run {
            SceneProfileStore.shared.profiles
                .filter(\.isEnabled)
                .compactMap { profile -> (SceneRecognitionProfile, Int, Double)? in
                    let keywords = profile.keywords
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    guard !keywords.isEmpty else { return nil }
                    guard !profile.excludeKeywords.contains(where: { text.localizedCaseInsensitiveContains($0) }) else {
                        return nil
                    }
                    let score = keywords.filter { text.localizedCaseInsensitiveContains($0) }.count
                    guard score > 0 else { return nil }
                    let ratio = Double(score) / Double(keywords.count)
                    guard score == keywords.count || ratio >= 0.6 else { return nil }
                    return (profile, score, ratio)
                }
                .sorted {
                    if ($0.0.priority ?? 0) != ($1.0.priority ?? 0) {
                        return ($0.0.priority ?? 0) > ($1.0.priority ?? 0)
                    }
                    if $0.1 != $1.1 { return $0.1 > $1.1 }
                    if $0.2 != $1.2 { return $0.2 > $1.2 }
                    return $0.0.updatedAt > $1.0.updatedAt
                }
                .first?
                .0
        }
    }

    private func recognizeImageLines(in image: CGImage) -> [OCRLine] {
        let original = recognizeLines(in: image, excludeTop: false)
        guard let enhanced = Self.enhancedImage(image) else {
            return original
        }
        let enhancedLines = recognizeLines(in: enhanced, excludeTop: false)
        var seen = Set<String>()
        var merged: [OCRLine] = []
        for line in original + enhancedLines {
            let key = "\(line.text)|\(Int((line.midY * 1000).rounded()))"
            guard seen.insert(key).inserted else { continue }
            merged.append(line)
        }
        return merged.sorted { $0.midY > $1.midY }
    }

    private func recognizeLines(in image: CGImage, excludeTop: Bool = true) -> [OCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        if excludeTop {
            request.regionOfInterest = CGRect(x: 0, y: 0, width: 1, height: 0.90)
        }

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil else { return [] }

        let lines: [(text: String, midY: CGFloat, minX: CGFloat, maxX: CGFloat)] = (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return (
                text,
                observation.boundingBox.midY,
                observation.boundingBox.minX,
                observation.boundingBox.maxX
            )
        }

        var groups: [[(text: String, midY: CGFloat, minX: CGFloat, maxX: CGFloat)]] = []
        for line in lines.sorted(by: { $0.midY > $1.midY }) {
            if var last = groups.last,
               let average = last.isEmpty ? nil : last.map(\.midY).reduce(0, +) / CGFloat(last.count),
               abs(average - line.midY) < 0.018 {
                last.append(line)
                groups[groups.count - 1] = last
            } else {
                groups.append([line])
            }
        }

        return groups.map { group in
            let sorted = group.sorted { $0.minX < $1.minX }
            return OCRLine(
                text: sorted.map(\.text).joined(separator: " "),
                midY: group.map(\.midY).reduce(0, +) / CGFloat(group.count),
                minX: sorted.first?.minX ?? 0,
                maxX: sorted.last?.maxX ?? 1
            )
        }
    }

    private static func enhancedImage(_ image: CGImage) -> CGImage? {
        let context = CIContext(options: [.useSoftwareRenderer: false])
        let source = CIImage(cgImage: image)
        let scaled = source.transformed(by: CGAffineTransform(scaleX: 1.8, y: 1.8))
        let controls = CIFilter(name: "CIColorControls")
        controls?.setValue(scaled, forKey: kCIInputImageKey)
        controls?.setValue(0, forKey: kCIInputSaturationKey)
        controls?.setValue(1.12, forKey: kCIInputContrastKey)
        controls?.setValue(0.02, forKey: kCIInputBrightnessKey)
        guard let adjusted = controls?.outputImage else { return image }
        let sharpen = CIFilter(name: "CISharpenLuminance")
        sharpen?.setValue(adjusted, forKey: kCIInputImageKey)
        sharpen?.setValue(0.35, forKey: kCIInputSharpnessKey)
        guard let output = sharpen?.outputImage,
              let result = context.createCGImage(output, from: output.extent) else {
            return image
        }
        return result
    }

    private func detectTemplate(in lines: [OCRLine]) -> BillTemplate {
        let text = lines.map(\.text).joined(separator: " ")
        if text.contains("账单查询") ||
            text.contains("贷记卡") ||
            (text.contains("可用额度") && text.contains("信用额度")) ||
            (text.contains("本期应还") && text.contains("最低还款")) {
            return .icbcCreditCard
        }
        if text.contains("中国农业银行") ||
            text.contains("农业银行") ||
            (text.contains("天天返现") && text.contains("网上消费")) {
            return .abcCreditCard
        }
        if (text.contains("选交易") && text.contains("查找交易")) ||
            text.contains("收支统计") ||
            (text.contains("支出") && text.contains("收入") && text.contains("2026年")) {
            return .wechatBill
        }
        if text.contains("微信支付") ||
            (text.contains("零钱") && text.contains("账单")) ||
            text.contains("商户单号") ||
            text.contains("微信支付账单") {
            return .wechatBill
        }
        if text.contains("未出账单") ||
            text.contains("天天返现") ||
            text.contains("刷卡金") {
            return .creditCard
        }
        if text.contains("支付宝") ||
            text.contains("自动扣款成功") ||
            text.contains("查看详情") ||
            text.contains("付款方式") ||
            text.contains("交易对象") {
            return .alipayDetail
        }
        return .generic
    }

    private func parseImageLayout(
        lines: [OCRLine],
        fallbackDate: Date,
        template: BillTemplate
    ) -> [PendingBill] {
        let dateLines = lines.filter { Self.parseDate(in: $0.text, fallback: fallbackDate) != nil }
        var bills: [PendingBill] = []

        for line in lines {
            guard let amount = Self.parseAmount(in: line.text),
                  amount > 0,
                  !Self.isAggregate(line.text),
                  !Self.isNoise(line.text) else { continue }

            let inlineDate = Self.parseDate(in: line.text, fallback: fallbackDate)
            let inlineRemark = Self.cleanRemark(line.text)
            let nearbyDates = dateLines.filter {
                $0.text != line.text && abs($0.midY - line.midY) <= 0.18
            }
            let preferredDates: [OCRLine]
            switch template {
            case .icbcCreditCard, .creditCard:
                let below = nearbyDates.filter { $0.midY <= line.midY }
                preferredDates = below.isEmpty ? nearbyDates : below
            case .abcCreditCard, .wechatBill:
                let below = nearbyDates.filter { $0.midY <= line.midY }
                preferredDates = below.isEmpty ? nearbyDates : below
            case .alipayDetail, .wechatPay:
                let above = nearbyDates.filter { $0.midY >= line.midY }
                preferredDates = above.isEmpty ? nearbyDates : above
            case .generic:
                preferredDates = nearbyDates
            }
            let nearestDate = preferredDates
                .min { abs($0.midY - line.midY) < abs($1.midY - line.midY) }
            let parsedNearestDate = nearestDate.flatMap {
                abs($0.midY - line.midY) <= 0.18
                    ? Self.parseDate(in: $0.text, fallback: fallbackDate)
                    : nil
            }
            let billDate = inlineDate ?? parsedNearestDate ?? fallbackDate

            var remark = inlineRemark
            if !Self.isMeaningful(remark) || Self.isStatus(remark) || Self.isNoise(remark) {
                remark = nearestMerchantText(
                    for: line,
                    in: lines,
                    fallbackDate: fallbackDate,
                    template: template
                )
            }
            if inlineDate != nil,
               !Self.isMeaningful(inlineRemark),
               template != .icbcCreditCard,
               template != .abcCreditCard,
               template != .creditCard {
                continue
            }
            guard Self.isMeaningful(remark), !Self.isStatus(remark), !Self.isNoise(remark) else {
                continue
            }

            let (category, subCategory) = Self.category(for: "\(line.text) \(remark)")
            bills.append(PendingBill(
                date: billDate,
                amount: (amount * 100).rounded() / 100,
                type: .expense,
                category: category,
                subCategory: subCategory,
                remark: remark
            ))
        }

        return finish(bills)
    }

    private func nearestMerchantText(
        for amountLine: OCRLine,
        in lines: [OCRLine],
        fallbackDate: Date,
        template: BillTemplate
    ) -> String {
        let candidates = lines
            .filter { line in
                abs(line.midY - amountLine.midY) <= 0.18 &&
                Self.parseDate(in: line.text, fallback: fallbackDate) == nil &&
                !Self.isStatus(line.text) &&
                !Self.isNoise(line.text)
            }

        let ordered: [OCRLine]
        switch template {
        case .icbcCreditCard, .creditCard:
            let below = candidates.filter { $0.midY < amountLine.midY }
            let above = candidates.filter { $0.midY >= amountLine.midY }
            ordered = below.sorted { $0.midY > $1.midY } + above.sorted { $0.midY > $1.midY }
        case .abcCreditCard, .wechatBill:
            let above = candidates.filter { $0.midY >= amountLine.midY }
            let below = candidates.filter { $0.midY < amountLine.midY }
            ordered = above.sorted { $0.midY < $1.midY } + below.sorted { $0.midY < $1.midY }
        case .alipayDetail, .wechatPay:
            let above = candidates.filter { $0.midY > amountLine.midY }
            let below = candidates.filter { $0.midY <= amountLine.midY }
            ordered = above.sorted { $0.midY < $1.midY } + below.sorted { $0.midY < $1.midY }
        case .generic:
            ordered = candidates.sorted { abs($0.midY - amountLine.midY) < abs($1.midY - amountLine.midY) }
        }

        for line in ordered {
            let cleaned = Self.cleanRemark(line.text)
            if Self.isMeaningful(cleaned) {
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

    private func recognizeVideo(
        asset: AVURLAsset,
        seconds: Double,
        fallbackDate: Date,
        logger: Logger
    ) async -> RecognizedImport {
        let interval = max(minimumInterval, seconds / Double(maxFrames))
        logger.notice("start duration=\(seconds) interval=\(interval)")
        PendingImportLog.write("ocr start duration=\(Int(seconds)) interval=\(String(format: "%.2f", interval))")

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1600, height: 1600)

        var seen = Set<String>()
        var bills: [PendingBill] = []
        var lines: [String] = []
        var ocrLines: [OCRLine] = []
        var activeDate: Date?
        var detectedTemplate: BillTemplate?
        var customProfile: SceneRecognitionProfile?
        var time = 0.0

        while time < seconds {
            let frameTime = CMTime(seconds: time, preferredTimescale: 600)
            if let (image, _) = try? await generator.image(at: frameTime) {
                let frameLines = recognizeLines(in: image)
                appendUnique(frameLines, to: &ocrLines)
                appendUnique(frameLines.map(\.text), to: &lines)
                if customProfile == nil {
                    if let matched = await matchingSceneProfile(in: frameLines) {
                        if !bills.isEmpty {
                            bills.removeAll()
                            seen.removeAll()
                            activeDate = nil
                        }
                        customProfile = matched
                    }
                }

                if let customProfile {
                    let frameBills = SceneRecognitionEngine.parse(
                        lines: frameLines,
                        fallbackDate: fallbackDate,
                        profile: customProfile
                    ).bills
                    for bill in frameBills {
                        if seen.insert(bill.fingerprint).inserted {
                            bills.append(bill)
                        }
                    }
                } else {
                    let frameTemplate = detectTemplate(in: frameLines)
                    if detectedTemplate == nil || detectedTemplate == .generic {
                        if frameTemplate != .generic {
                            detectedTemplate = frameTemplate
                        }
                    }

                    switch detectedTemplate ?? .generic {
                    case .generic, .wechatBill:
                        consume(
                            rows: frameLines.map(\.text),
                            fallbackDate: fallbackDate,
                            activeDate: &activeDate,
                            seen: &seen,
                            bills: &bills
                        )
                    case let template:
                        let frameBills = parseImageLayout(
                            lines: frameLines,
                            fallbackDate: fallbackDate,
                            template: template
                        )
                        for bill in frameBills {
                            if seen.insert(bill.fingerprint).inserted {
                                bills.append(bill)
                            }
                        }
                    }
                }
            }
            time += interval
        }

        if let detectedTemplate {
            PendingImportLog.write("video template=\(detectedTemplate.rawValue)")
        }
        let finished = finish(bills)
        logger.notice("finish frames=\(Int(ceil(seconds / interval))) bills=\(finished.count)")
        PendingImportLog.write("ocr finish bills=\(finished.count)")
        Self.logBills(finished)
        return RecognizedImport(bills: finished, lines: lines, ocrLines: ocrLines)
    }

    private func appendUnique(_ incoming: [OCRLine], to lines: inout [OCRLine]) {
        for line in incoming where !lines.contains(where: { $0.text == line.text }) {
            lines.append(line)
        }
    }

    private func appendUnique(_ rows: [String], to lines: inout [String]) {
        for row in rows {
            let text = row.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 2, !lines.contains(text), lines.count < 300 else { continue }
            lines.append(text)
        }
    }

    private func consume(
        rows: [String],
        fallbackDate: Date,
        activeDate: inout Date?,
        seen: inout Set<String>,
        bills: inout [PendingBill]
    ) {
        var recentText: [String] = []
        var lastAmountBillIndex: Int?
        var lastRowWasAmount = false

        for row in rows {
            let text = row.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }

            let amount = Self.parseAmount(in: text)
            let date = Self.parseDate(in: text, fallback: fallbackDate)

            if let date {
                let merchant = Self.cleanRemark(text)
                let rowHasMerchant = amount != nil
                    && Self.isMeaningful(merchant)
                    && !Self.isStatus(merchant)
                    && !Self.isNoise(merchant)

                var rowDate = date
                if !rowHasMerchant,
                   lastRowWasAmount,
                   let index = lastAmountBillIndex,
                   bills.indices.contains(index) {
                    if Self.timeComponents(in: text) == nil {
                        rowDate = Self.date(
                            replacingDateOf: date,
                            withTimeOf: bills[index].date
                        )
                    }
                    let oldKey = bills[index].fingerprint
                    bills[index].date = rowDate
                    let newKey = bills[index].fingerprint
                    if oldKey != newKey {
                        seen.remove(oldKey)
                        seen.insert(newKey)
                    }
                }
                activeDate = rowDate
                lastAmountBillIndex = nil
                lastRowWasAmount = false

                if amount == nil {
                    if Self.isMeaningful(merchant), !Self.isStatus(merchant), !Self.isNoise(merchant) {
                        recentText.append(merchant)
                        if recentText.count > 3 {
                            recentText.removeFirst()
                        }
                    }
                    continue
                }
            }

            if amount != nil {
                let billDate = date ?? activeDate ?? fallbackDate
                guard let bill = Self.makeBill(
                    from: text,
                    date: billDate,
                    amount: amount,
                    fallbackRemark: recentText.last
                ) else { continue }

                let key = bill.fingerprint
                if let existing = bills.firstIndex(where: { $0.fingerprint == key }) {
                    lastAmountBillIndex = existing
                } else {
                    bills.append(bill)
                    seen.insert(key)
                    lastAmountBillIndex = bills.count - 1
                }
                lastRowWasAmount = true
                recentText = []
            } else if !Self.isNoise(text), !Self.isStatus(text), Self.isMeaningful(Self.cleanRemark(text)) {
                recentText.append(text)
                if recentText.count > 3 {
                    recentText.removeFirst()
                }
                lastRowWasAmount = false
            } else {
                lastRowWasAmount = false
            }
        }
    }

    private static func logBills(_ bills: [PendingBill]) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        for bill in bills {
            PendingImportLog.write("bill \(formatter.string(from: bill.date)) \(bill.amount) \(bill.remark)")
        }
    }

    private func finish(_ bills: [PendingBill]) -> [PendingBill] {
        var byFingerprint: [String: PendingBill] = [:]
        for bill in bills {
            if byFingerprint[bill.fingerprint] == nil {
                byFingerprint[bill.fingerprint] = bill
            }
        }
        return byFingerprint.values
            .sorted {
                if $0.date == $1.date { return $0.amount > $1.amount }
                return $0.date > $1.date
            }
            .prefix(200)
            .map { $0 }
    }

    private static func image(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private func recognizeRows(in image: CGImage, excludeTop: Bool = true) -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        if excludeTop {
            request.regionOfInterest = CGRect(x: 0, y: 0, width: 1, height: 0.90)
        }

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil else { return [] }

        let lines: [(text: String, midY: CGFloat, minX: CGFloat)] = (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return (
                text,
                observation.boundingBox.midY,
                observation.boundingBox.minX
            )
        }

        var groups: [[(text: String, midY: CGFloat, minX: CGFloat)]] = []
        for line in lines.sorted(by: { $0.midY > $1.midY }) {
            if var last = groups.last,
               let average = last.isEmpty ? nil : last.map(\.midY).reduce(0, +) / CGFloat(last.count),
               abs(average - line.midY) < 0.018 {
                last.append(line)
                groups[groups.count - 1] = last
            } else {
                groups.append([line])
            }
        }

        return groups.map { group in
            group
                .sorted { $0.minX < $1.minX }
                .map(\.text)
                .joined(separator: " ")
        }
    }

    private static func makeBill(
        from text: String,
        date: Date,
        amount: Double?,
        fallbackRemark: String?
    ) -> PendingBill? {
        guard let amount, amount > 0, amount < 10_000_000 else { return nil }
        guard !isNoise(text) else { return nil }

        var cleaned = cleanRemark(text)
        if isStatus(cleaned) {
            cleaned = ""
        }
        if !isMeaningful(cleaned), let fallbackRemark {
            cleaned = cleanRemark(fallbackRemark)
        }
        guard isMeaningful(cleaned), !isStatus(cleaned) else { return nil }
        let (category, subCategory) = category(for: "\(text) \(cleaned)")

        return PendingBill(
            date: date,
            amount: (amount * 100).rounded() / 100,
            category: category,
            subCategory: subCategory,
            remark: cleaned
        )
    }

    private static func isNoise(_ text: String) -> Bool {
        if text.range(of: #"^\d{1,3}\s*[分%％]$"#, options: .regularExpression) != nil {
            return true
        }
        if text.contains("支出"), text.contains("收入") {
            return true
        }
        if text == "5G" || text == "4G" { return true }
        let noise = [
            "全部账单", "账单详情", "本月支出", "本月收入", "总支出", "总收入",
            "回顾", "月度账单", "账单统计", "总计", "合计", "余额",
            "支付方式", "交易时间", "订单号", "加载中", "暂无", "查看更多",
            "没有更多", "全部", "筛选", "搜索", "支付奖励", "无门槛",
            "未出账单", "已出账单", "账单周期", "人民币",
            "天天返现", "返现", "刷卡金", "消费时间", "尾号",
            "信用卡支付红包", "优惠", "立减", "满减", "积分", "能量",
            "付款方式", "扣款服务", "交易对象", "温馨提示", "本次奖励",
            "查看详情", "管理当前", "去领取", "签到", "打开", "关闭",
            "勿扰模式", "专注模式"
        ]
        return noise.contains { text.contains($0) }
    }

    private static func isStatus(_ text: String) -> Bool {
        let status = ["自动扣款成功", "付款成功", "交易成功", "支付成功", "收款成功"]
        return status.contains { text.contains($0) }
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
            .replacingOccurrences(of: "支付成功", with: " ")
            .replacingOccurrences(of: "交易成功", with: " ")
            .replacingOccurrences(of: "实付", with: " ")
            .replacingOccurrences(of: "¥", with: " ")
            .replacingOccurrences(of: "￥", with: " ")
            .replacingOccurrences(of: #"(?:今天|昨天|前天|星期[一二三四五六日天]|周[一二三四五六日天])"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols))

        var normalized = String(result.prefix(80))
        let tokens = normalized.split(separator: " ").map(String.init)
        if tokens.count > 1, normalized.range(of: #"\p{Han}"#, options: .regularExpression) != nil {
            let meaningful = tokens.filter {
                !Self.isAuxiliary($0) &&
                !Self.isNoise($0) &&
                !Self.isStatus($0)
            }
            normalized = meaningful.last ?? normalized
        }
        normalized = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        let aliases = [
            "上海交通大学医学院附属第": "上海交通大学医学院附属第九人民医院",
            "滴涵": "滴滴出行"
        ]
        for (prefix, fullName) in aliases where normalized.hasPrefix(prefix) {
            normalized = fullName
            break
        }
        return normalized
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
        let matches = regex.matches(in: text, range: range)
        guard let last = matches.last else { return nil }

        guard let matchRange = Range(last.range, in: text) else { return nil }
        let value = text[matchRange]
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Double(value).map(abs)
    }

    private static func parseDate(in text: String, fallback: Date) -> Date? {
        let calendar = Calendar.current
        let normalizedText = text.replacingOccurrences(
            of: #"(?<!\d)(\d{1,2})日(\d{1,2})日"#,
            with: "$1月$2日",
            options: .regularExpression
        )
        var fallbackComponents = calendar.dateComponents([.year, .month, .day], from: fallback)

        if let components = components(
            in: normalizedText,
            pattern: #"(?<!\d)(20\d{2})[-/.年](\d{1,2})[-/.月](\d{1,2})日?(?:\s*(\d{1,2}):(\d{2}))?"#,
            groups: [1, 2, 3, 4, 5]
        ) {
            fallbackComponents.year = components[0]
            fallbackComponents.month = components[1]
            fallbackComponents.day = components[2]
            guard (1...12).contains(components[1]), (1...31).contains(components[2]) else { return nil }
            let hour = components.count > 3 ? components[3] : 12
            let minute = components.count > 4 ? components[4] : 0
            guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
            fallbackComponents.hour = hour
            fallbackComponents.minute = minute
            return calendar.date(from: fallbackComponents)
        }

        if let components = components(
            in: normalizedText,
            pattern: #"(?<!\d)(\d{1,2})[-/.月](\d{1,2})日?(?:\s*(\d{1,2}):(\d{2}))?"#,
            groups: [1, 2, 3, 4]
        ) {
            guard (1...12).contains(components[0]), (1...31).contains(components[1]) else { return nil }
            let hour = components.count > 2 ? components[2] : 12
            let minute = components.count > 3 ? components[3] : 0
            guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
            fallbackComponents.month = components[0]
            fallbackComponents.day = components[1]
            fallbackComponents.hour = hour
            fallbackComponents.minute = minute
            return calendar.date(from: fallbackComponents)
        }

        return relativeDate(in: normalizedText, fallback: fallback)
    }

    private static func relativeDate(in text: String, fallback: Date) -> Date? {
        let calendar = Calendar.current
        let time = timeComponents(in: text) ?? (12, 0)

        let dayOffsets: [(String, Int)] = [
            ("今天", 0), ("昨天", -1), ("前天", -2)
        ]
        for (word, offset) in dayOffsets where text.contains(word) {
            guard let day = calendar.date(byAdding: .day, value: offset, to: fallback) else { continue }
            return date(day: day, hour: time.0, minute: time.1, calendar: calendar)
        }

        let weekdays: [(String, Int)] = [
            ("星期日", 1), ("星期天", 1),
            ("星期一", 2), ("星期二", 3), ("星期三", 4),
            ("星期四", 5), ("星期五", 6), ("星期六", 7),
            ("周日", 1), ("周天", 1),
            ("周一", 2), ("周二", 3), ("周三", 4),
            ("周四", 5), ("周五", 6), ("周六", 7)
        ]
        for (word, targetWeekday) in weekdays where text.contains(word) {
            let currentWeekday = calendar.component(.weekday, from: fallback)
            let delta = (currentWeekday - targetWeekday + 7) % 7
            guard let day = calendar.date(byAdding: .day, value: -delta, to: fallback) else { continue }
            return date(day: day, hour: time.0, minute: time.1, calendar: calendar)
        }

        return nil
    }

    private static func timeComponents(in text: String) -> (Int, Int)? {
        guard let components = components(
            in: text,
            pattern: #"(?<!\d)(\d{1,2}):(\d{2})(?!\d)"#,
            groups: [1, 2]
        ), (0...23).contains(components[0]), (0...59).contains(components[1]) else {
            return nil
        }
        return (components[0], components[1])
    }

    private static func date(replacingDateOf date: Date, withTimeOf time: Date) -> Date {
        let calendar = Calendar.current
        var components = calendar.dateComponents([.year, .month, .day], from: date)
        let timeComponents = calendar.dateComponents([.hour, .minute], from: time)
        components.hour = timeComponents.hour
        components.minute = timeComponents.minute
        return calendar.date(from: components) ?? date
    }

    private static func date(day: Date, hour: Int, minute: Int, calendar: Calendar) -> Date? {
        var components = calendar.dateComponents([.year, .month, .day], from: day)
        components.hour = hour
        components.minute = minute
        return calendar.date(from: components)
    }

    private static func components(
        in text: String,
        pattern: String,
        groups: [Int]
    ) -> [Int]? {
        let regex = try! NSRegularExpression(pattern: pattern)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }

        var values: [Int] = []
        for group in groups {
            let groupRange = match.range(at: group)
            guard groupRange.location != NSNotFound,
                  let range = Range(groupRange, in: text),
                  let value = Int(text[range]) else { break }
            values.append(value)
        }
        return values.isEmpty ? nil : values
    }

    private static func category(for text: String) -> (String, String) {
        let rules: [(String, String, [String])] = [
            ("餐饮", "三餐", ["美团", "饿了么", "外卖", "餐厅", "饭店", "早餐", "午餐", "晚餐", "咖啡", "奶茶", "肯德基", "麦当劳", "星巴克"]),
            ("餐饮", "买菜", ["买菜", "超市", "生鲜", "水果"]),
            ("交通", "打车", ["滴滴", "打车", "出租车", "网约车"]),
            ("交通", "公交地铁", ["公交", "地铁", "公共交通", "交通卡", "乘车码"]),
            ("交通", "火车飞机", ["火车", "高铁", "机票", "航空"]),
            ("交通", "共享单车", ["单车", "哈啰", "青桔"]),
            ("购物", "日用品", ["淘宝", "天猫", "京东", "拼多多", "商城", "超市", "便利店", "盒马", "山姆", "永辉"]),
            ("购物", "衣帽鞋包", ["服饰", "衣", "鞋", "包"]),
            ("购物", "数码", ["数码", "电脑", "手机", "耳机"]),
            ("居家", "电费", ["电费", "电力"]),
            ("居家", "水费", ["水费", "水务"]),
            ("居家", "话费", ["话费", "流量", "通信"]),
            ("居家", "房租", ["房租", "租金"]),
            ("居家", "物业", ["物业", "管理费"]),
            ("居家", "燃气费", ["燃气", "天然气"]),
            ("医疗", "治疗", ["医院", "医学院", "附属", "门诊", "诊所", "药房", "药店", "药品", "挂号"]),
            ("娱乐", "电影", ["电影", "影城", "影院"]),
            ("娱乐", "游戏", ["游戏", "充值"]),
            ("娱乐", "电子消费", ["会员", "订阅"]),
            ("学习", "书籍", ["书店", "图书", "书籍"]),
            ("人情", "发红包", ["红包", "转账"]),
            ("快递", "邮寄快递", ["快递", "寄件", "顺丰", "菜鸟"]),
            ("其他", "其他", ["其他"])
        ]

        for (category, subCategory, keywords) in rules {
            if keywords.contains(where: { text.localizedCaseInsensitiveContains($0) }) {
                return (category, subCategory)
            }
        }
        return ("其他", "其他")
    }
}
