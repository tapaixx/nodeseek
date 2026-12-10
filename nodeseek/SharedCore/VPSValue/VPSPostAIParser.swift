import Foundation

/// 借助 AI 对 NodeSeek 交易帖进行结构化 VPS 交易参数提取（Prompt 构建、JSON 容错解析及与本地规则融合）。
nonisolated enum VPSPostAIParser {
    struct PromptPayload: Equatable, Sendable {
        let system: String
        let user: String
    }

    /// 构造精简且高约束的结构化提取提示词，要求模型仅输出单个 JSON 对象。
    static func buildPrompt(
        postText: String,
        referenceDate: Date = Date(),
        timeZone: TimeZone = .current
    ) -> PromptPayload {
        let today = VPSValueFormatter.formatDate(referenceDate, timeZone: timeZone)
        let clipped = postText.count <= 2_400 ? postText : String(postText.prefix(2_400))

        let system = """
        你是 NodeSeek 论坛 VPS 二手交易信息提取助手。今天日期是 \(today)。
        请严格阅读用户给出的交易帖内容，只返回一个合法 JSON 对象，不要输出任何解释、寒暄或多余文字。

        JSON 字段定义（无法确定时必须填 null，不要臆造）：
        - "renewAmount": number | null — 续费金额数字（必须是续费价格；若有循环折扣填折后实际续费价；不要填历史购买价、账户余额、明盘售价或剩余价值）
        - "currency": "USD" | "CNY" | "EUR" | "GBP" | "HKD" | "JPY" | "CAD" | "AUD" | "SGD" | "TWD" | null — 续费币种（刀/美刀/u 对应 USD，欧对应 EUR，元/r/RMB 对应 CNY）
        - "cycle": "monthly" | "quarterly" | "semiannual" | "annual" | "biennial" | "triennial" | "quinquennial" | null — 续费周期
        - "expiryDate": "YYYY-MM-DD" | null — 到期或下次续费日期（若原文写「明年3月15日到期」「12月22日到期」「剩余120天」等，请结合今天 \(today) 推算精确日期；不要把购买/注册日期当成到期日）
        - "askingPriceCNY": number | null — 卖家明盘总售价（人民币 CNY；若原文仅写「剩余价值出」「原价出」「剩余价值+50」未给明盘总价，必须填 null；不要把剩余价值数字、内存/流量/带宽数字当成明盘价）
        - "premiumCNY": number | null — 相对剩余价值的溢价或折价（人民币 CNY，折价填负数，原价/平价/剩余价值出填 0；若原文只给了明盘总价则填 null）
        - "pushFeeCNY": number | null — 需买家承担的 Push/过户费（人民币 CNY；若包push或未提及填 null 或 0）
        - "note": string | null — 简短机器名称/商家型号（最多 24 字，如 "搬瓦工 The Plan v2"）
        """

        let user = """
        请提取以下 NodeSeek 帖子中的 VPS 交易参数并返回 JSON：

        \(clipped)
        """

        return PromptPayload(system: system, user: user)
    }

    /// 容错解析模型返回的 JSON（自动剥离 `<think>` 推理块、Markdown 代码块与前后多余说明）。
    static func parseAIResponse(
        _ raw: String,
        calendar: Calendar = .current
    ) -> ParsedVPSPostInfo? {
        let stripped = stripThinkingBlocks(raw)
        guard let jsonString = extractFirstJSONObject(from: stripped),
              let data = jsonString.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        var info = ParsedVPSPostInfo()

        if let renew = parseNumber(object["renewAmount"]), renew > 0, renew < 1_000_000 {
            info.renewAmount = renew
        }

        if let rawCurrency = object["currency"] as? String {
            info.currency = parseCurrency(rawCurrency)
        }

        if let rawCycle = object["cycle"] as? String {
            info.cycle = parseCycle(rawCycle)
        }

        if let rawDate = object["expiryDate"] as? String {
            info.expiryDate = parseISODate(rawDate, calendar: calendar)
        }

        if let asking = parseNumber(object["askingPriceCNY"]), asking > 0, asking < 1_000_000 {
            info.askingPriceCNY = asking
        }

        if let premium = parseNumber(object["premiumCNY"]), abs(premium) < 1_000_000 {
            info.premiumCNY = premium
        }

        if let pushFee = parseNumber(object["pushFeeCNY"]), pushFee >= 0, pushFee <= 5_000 {
            info.pushFeeCNY = pushFee
        }

        if let rawNote = object["note"] as? String {
            let trimmed = rawNote.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, trimmed.lowercased() != "null" {
                info.note = trimmed.count <= 28 ? trimmed : String(trimmed.prefix(28))
            }
        }

        return info.hasAnyField || info.note != nil ? info : nil
    }

    /// 融合 AI 提取结果与本地正则结果：AI 命中的字段优先，未命中的由本地补齐，并保持明盘/溢价模式不冲突。
    static func merge(ai: ParsedVPSPostInfo?, local: ParsedVPSPostInfo) -> ParsedVPSPostInfo {
        guard let ai else { return local }

        var merged = ParsedVPSPostInfo()
        merged.renewAmount = ai.renewAmount ?? local.renewAmount
        merged.currency = ai.currency ?? local.currency
        merged.cycle = ai.cycle ?? local.cycle
        merged.expiryDate = ai.expiryDate ?? local.expiryDate
        merged.pushFeeCNY = ai.pushFeeCNY ?? local.pushFeeCNY
        merged.note = ai.note ?? local.note

        // 价格模式一致性：若 AI 明确识别了明盘价或溢价，则不让本地另一项反向覆盖。
        if let aiAsking = ai.askingPriceCNY {
            merged.askingPriceCNY = aiAsking
            merged.premiumCNY = ai.premiumCNY
        } else if let aiPremium = ai.premiumCNY {
            merged.askingPriceCNY = nil
            merged.premiumCNY = aiPremium
        } else {
            merged.askingPriceCNY = local.askingPriceCNY
            merged.premiumCNY = local.premiumCNY
        }

        return merged
    }

    // MARK: - Helpers

    private static func stripThinkingBlocks(_ text: String) -> String {
        var result = text
        if let regex = try? NSRegularExpression(pattern: #"(?is)<think>[\s\S]*?</think>"#) {
            result = regex.stringByReplacingMatches(
                in: result,
                range: NSRange(result.startIndex..., in: result),
                withTemplate: ""
            )
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractFirstJSONObject(from text: String) -> String? {
        var depth = 0
        var inString = false
        var escaped = false
        var startIndex: String.Index?

        for index in text.indices {
            let ch = text[index]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
                continue
            }
            if ch == "\"" {
                inString = true
            } else if ch == "{" {
                if depth == 0 {
                    startIndex = index
                }
                depth += 1
            } else if ch == "}" {
                guard depth > 0 else { continue }
                depth -= 1
                if depth == 0, let start = startIndex {
                    return String(text[start...index])
                }
            }
        }
        return nil
    }

    private static func parseNumber(_ value: Any?) -> Double? {
        guard let value, !(value is NSNull) else { return nil }
        if let num = value as? NSNumber {
            // 排除 JSON 布尔值被 NSNumber 误转为 0/1
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
            let doubleValue = num.doubleValue
            return doubleValue.isFinite ? doubleValue : nil
        }
        if let str = value as? String {
            let cleaned = str
                .replacingOccurrences(of: ",", with: "")
                .replacingOccurrences(of: "¥", with: "")
                .replacingOccurrences(of: "￥", with: "")
                .replacingOccurrences(of: "$", with: "")
                .replacingOccurrences(of: "€", with: "")
                .replacingOccurrences(of: "£", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, let parsed = Double(cleaned), parsed.isFinite else { return nil }
            return parsed
        }
        return nil
    }

    private static func parseCurrency(_ raw: String) -> VPSCurrency? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if let exact = VPSCurrency(rawValue: normalized) {
            return exact
        }
        switch normalized {
        case "$", "US$", "刀", "美刀", "美元", "美金", "U", "USDT": return .usd
        case "¥", "￥", "RMB", "元", "人民币", "R": return .cny
        case "€", "欧", "欧元": return .eur
        case "£", "镑", "英镑": return .gbp
        case "HK$", "港币", "港元": return .hkd
        case "JP¥", "日元": return .jpy
        case "CA$", "加元": return .cad
        case "A$", "澳元": return .aud
        case "S$", "新币", "新元": return .sgd
        case "NT$", "台币", "新台币": return .twd
        default: return nil
        }
    }

    private static func parseCycle(_ raw: String) -> VPSBillingCycle? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let exact = VPSBillingCycle(rawValue: normalized) {
            return exact
        }
        switch normalized {
        case "month", "mo", "月", "月付": return .monthly
        case "quarter", "quarterly", "季", "季付": return .quarterly
        case "semi-annual", "semiannually", "6m", "半年", "半年付": return .semiannual
        case "year", "yearly", "annually", "yr", "年", "年付": return .annual
        case "2y", "2years", "两年", "两年付", "二年付": return .biennial
        case "3y", "3years", "三年", "三年付": return .triennial
        case "5y", "5years", "五年", "五年付": return .quinquennial
        default: return nil
        }
    }

    private static func parseISODate(_ raw: String, calendar: Calendar) -> Date? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = try? NSRegularExpression(pattern: #"(20\d{2})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})"#),
              let match = regex.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)),
              let yRange = Range(match.range(at: 1), in: cleaned),
              let mRange = Range(match.range(at: 2), in: cleaned),
              let dRange = Range(match.range(at: 3), in: cleaned),
              let y = Int(cleaned[yRange]),
              let m = Int(cleaned[mRange]),
              let d = Int(cleaned[dRange]) else {
            return nil
        }
        return VPSPostTextParser.makeDate(year: y, month: m, day: d, calendar: calendar)
    }
}
