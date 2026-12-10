import Foundation

/// 从 NodeSeek 交易帖标题和正文中本地智能提取 VPS 续费金额、币种、周期、到期日和明盘价。
nonisolated struct ParsedVPSPostInfo: Equatable, Sendable {
    var renewAmount: Double?
    var currency: VPSCurrency?
    var cycle: VPSBillingCycle?
    var expiryDate: Date?
    var askingPriceCNY: Double?
    var premiumCNY: Double?

    var hasAnyField: Bool {
        renewAmount != nil || expiryDate != nil || askingPriceCNY != nil || premiumCNY != nil
    }
}

nonisolated enum VPSPostTextParser {
    static func parse(text: String, referenceDate: Date = Date(), calendar: Calendar = .current) -> ParsedVPSPostInfo {
        var info = ParsedVPSPostInfo()
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")

        // 1. 提取周期
        info.cycle = detectCycle(in: normalized)

        // 2. 提取到期日期（优先匹配紧邻到期/续费/expire/due 关键词的日期）
        info.expiryDate = detectExpiryDate(in: normalized, referenceDate: referenceDate, calendar: calendar)

        // 3. 提取续费金额 + 币种
        if let (amount, currency, cycleHint) = detectRenewPrice(in: normalized) {
            info.renewAmount = amount
            info.currency = currency
            if info.cycle == nil {
                info.cycle = cycleHint
            }
        }

        // 4. 提取明盘售价 / 溢价（CNY）
        if let premium = detectExplicitPremium(in: normalized) {
            info.premiumCNY = premium
        }
        info.askingPriceCNY = detectAskingPriceCNY(in: normalized, renewAmount: info.renewAmount, renewCurrency: info.currency)

        return info
    }

    private static func detectCycle(in text: String) -> VPSBillingCycle? {
        let patterns: [(String, VPSBillingCycle)] = [
            (#"(?i)五年付|5年付|5\s*years?|/\s*5y\b"#, .quinquennial),
            (#"(?i)三年付|3年付|triennial|3\s*years?|/\s*3y\b"#, .triennial),
            (#"(?i)两年付|二年付|2年付|biennial|2\s*years?|/\s*2y\b"#, .biennial),
            (#"(?i)半年付|semi-?annual|/\s*6m\b"#, .semiannual),
            (#"(?i)季付|季度付|quarterly|/\s*(?:(?:q|quarter|3m)\b|季)"#, .quarterly),
            (#"(?i)年付|每年|annually|yearly|/\s*(?:(?:yr|year|y)\b|年)"#, .annual),
            (#"(?i)月付|每月|monthly|/\s*(?:(?:mo|month|m)\b|月)"#, .monthly),
        ]
        for (pattern, cycle) in patterns {
            if firstMatch(pattern, in: text) != nil {
                return cycle
            }
        }
        return nil
    }

    private static func detectExpiryDate(in text: String, referenceDate: Date, calendar: Calendar) -> Date? {
        let keywordDatePatterns = [
            #"(?i)(?:到期(?:时间|日期)?|续费(?:时间|日期)?|有效期(?:至|到)?|expire(?:s|d)?|due\s*date)[^\n\d]{0,12}(20\d{2})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})"#,
            #"(20\d{2})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})\s*日?\s*(?:到期|续费)"#
        ]
        for pattern in keywordDatePatterns {
            if let match = firstMatch(pattern, in: text),
               let date = makeDate(match: match, in: text, yGroup: 1, mGroup: 2, dGroup: 3, calendar: calendar) {
                return date
            }
        }

        // 兜底：扫描所有 YYYY-MM-DD / YYYY/MM/DD / YYYY年MM月DD日，优先选择晚于参考日期的第一个日期。
        let genericPattern = #"(20\d{2})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})"#
        let matches = allMatches(genericPattern, in: text)
        let startOfRef = calendar.startOfDay(for: referenceDate)
        var fallbackDate: Date?
        for match in matches {
            guard let date = makeDate(match: match, in: text, yGroup: 1, mGroup: 2, dGroup: 3, calendar: calendar) else { continue }
            if date >= startOfRef {
                return date
            }
            if fallbackDate == nil {
                fallbackDate = date
            }
        }
        return fallbackDate
    }

    private static func detectRenewPrice(in text: String) -> (Double, VPSCurrency, VPSBillingCycle?)? {
        // 模式 1：带「续费」关键字的行优先
        let renewPatterns: [(String, VPSCurrency?)] = [
            (#"(?i)续费(?:价格|金额|价)?\s*[:：]?\s*(?:US\$|\$|USD\s*)(\d+(?:\.\d{1,2})?)"#, .usd),
            (#"(?i)续费(?:价格|金额|价)?\s*[:：]?\s*(\d+(?:\.\d{1,2})?)\s*(?:USD|刀|美元|美刀|\$)"#, .usd),
            (#"(?i)续费(?:价格|金额|价)?\s*[:：]?\s*(?:€|EUR\s*)(\d+(?:\.\d{1,2})?)"#, .eur),
            (#"(?i)续费(?:价格|金额|价)?\s*[:：]?\s*(\d+(?:\.\d{1,2})?)\s*(?:EUR|欧元|欧|€)"#, .eur),
            (#"(?i)续费(?:价格|金额|价)?\s*[:：]?\s*(?:£|GBP\s*)(\d+(?:\.\d{1,2})?)"#, .gbp),
            (#"(?i)续费(?:价格|金额|价)?\s*[:：]?\s*(\d+(?:\.\d{1,2})?)\s*(?:GBP|英镑|镑|£)"#, .gbp),
            (#"(?i)续费(?:价格|金额|价)?\s*[:：]?\s*(?:HK\$|HKD\s*)(\d+(?:\.\d{1,2})?)"#, .hkd),
            (#"(?i)续费(?:价格|金额|价)?\s*[:：]?\s*(\d+(?:\.\d{1,2})?)\s*(?:HKD|港币|港元)"#, .hkd),
            (#"(?i)续费(?:价格|金额|价)?\s*[:：]?\s*(?:¥|￥|CNY\s*|RMB\s*)(\d+(?:\.\d{1,2})?)"#, .cny),
            (#"(?i)续费(?:价格|金额|价)?\s*[:：]?\s*(\d+(?:\.\d{1,2})?)\s*(?:CNY|RMB|元|人民币|r\b)"#, .cny),
        ]
        for (pattern, currency) in renewPatterns {
            if let match = firstMatch(pattern, in: text),
               let value = doubleGroup(1, in: match, text: text),
               value > 0, let currency {
                return (value, currency, nil)
            }
        }

        // 模式 2：金额 + 币种 + 周期（如 `$49.9/年`、`36.9刀/年`、`12欧/季`、`5.5 USD/mo`、`年付 49.9 刀`）
        let cyclePricePatterns: [(String, VPSCurrency)] = [
            (#"(?i)(?:US\$|\$)(\d+(?:\.\d{1,2})?)\s*/\s*(?:年|月|季|半年|(?:yr|year|mo|month|quarter|y|m)\b)"#, .usd),
            (#"(?i)(\d+(?:\.\d{1,2})?)\s*(?:USD|刀|美元|美刀)\s*/?\s*(?:年付?|月付?|季付?|半年付?|(?:yr|year|mo|month)\b)"#, .usd),
            (#"(?i)(?:年付|月付|季付|半年付|两年付|三年付)\s*(?:US\$|\$)?\s*(\d+(?:\.\d{1,2})?)\s*(?:USD|刀|美元|美刀|\$)"#, .usd),
            (#"(?i)(?:€)(\d+(?:\.\d{1,2})?)\s*/\s*(?:年|月|季|半年|(?:yr|year|mo|month|y|m)\b)"#, .eur),
            (#"(?i)(\d+(?:\.\d{1,2})?)\s*(?:EUR|欧元|欧)\s*/?\s*(?:年付?|月付?|季付?|半年付?|(?:yr|year|mo|month)\b)"#, .eur),
            (#"(?i)(?:年付|月付|季付|半年付|两年付|三年付)\s*(?:€)?\s*(\d+(?:\.\d{1,2})?)\s*(?:EUR|欧元|欧|€)"#, .eur),
            (#"(?i)(?:¥|￥)(\d+(?:\.\d{1,2})?)\s*/\s*(?:年|月|季|半年)"#, .cny),
            (#"(?i)(?:年付|月付|季付|半年付)\s*(?:¥|￥)?\s*(\d+(?:\.\d{1,2})?)\s*(?:CNY|RMB|元|r\b)"#, .cny),
        ]
        for (pattern, currency) in cyclePricePatterns {
            if let match = firstMatch(pattern, in: text),
               let value = doubleGroup(1, in: match, text: text),
               value > 0 {
                let matchedText = substring(match.range, in: text) ?? ""
                return (value, currency, detectCycle(in: matchedText))
            }
        }

        // 模式 3：任意美元/欧元数字（例如「$39.9」「49.9 USD」）
        let fallbackPatterns: [(String, VPSCurrency)] = [
            (#"(?i)(?:US\$|\$)(\d+(?:\.\d{1,2})?)"#, .usd),
            (#"(?i)(\d+(?:\.\d{1,2})?)\s*(?:USD|刀|美元|美刀)"#, .usd),
            (#"(?i)(?:€)(\d+(?:\.\d{1,2})?)"#, .eur),
            (#"(?i)(\d+(?:\.\d{1,2})?)\s*(?:EUR|欧元)"#, .eur),
        ]
        for (pattern, currency) in fallbackPatterns {
            if let match = firstMatch(pattern, in: text),
               let value = doubleGroup(1, in: match, text: text),
               value > 0 {
                return (value, currency, nil)
            }
        }

        return nil
    }

    private static func detectExplicitPremium(in text: String) -> Double? {
        if firstMatch(#"剩余价值出|原价出|平价出|不溢价"#, in: text) != nil {
            return 0
        }
        let positivePatterns = [
            #"(?i)(?:溢价|加价|剩余价值\s*\+)\s*[:：]?\s*(?:¥|￥)?\s*(\d+(?:\.\d{1,2})?)"#,
            #"(?i)\+\s*(\d+(?:\.\d{1,2})?)\s*(?:r\b|RMB\b|CNY\b|元|出)"#
        ]
        for pattern in positivePatterns {
            if let match = firstMatch(pattern, in: text),
               let value = doubleGroup(1, in: match, text: text) {
                return value
            }
        }
        let negativePatterns = [
            #"(?i)(?:折价|亏本|降价|剩余价值\s*-)\s*[:：]?\s*(?:¥|￥)?\s*(\d+(?:\.\d{1,2})?)"#
        ]
        for pattern in negativePatterns {
            if let match = firstMatch(pattern, in: text),
               let value = doubleGroup(1, in: match, text: text) {
                return -value
            }
        }
        return nil
    }

    private static func detectAskingPriceCNY(in text: String, renewAmount: Double?, renewCurrency: VPSCurrency?) -> Double? {
        let patterns = [
            #"(?i)(?:明盘|售价|实付(?:卖家)?|打包价?|出价|价格)\s*[:：]?\s*(?:¥|￥|RMB\s*|CNY\s*)?(\d+(?:\.\d{1,2})?)\s*(?:r|元|块|RMB|CNY)?"#,
            #"(?i)(?<![+\-\d.])(?:¥|￥)?\s*(\d+(?:\.\d{1,2})?)\s*(?:r|元|块|RMB|CNY)\s*(?:出|包push|带原邮|改邮|秒出|不刀|明盘)"#,
            #"(?i)(?<![+\-\d.])(\d+(?:\.\d{1,2})?)\s*出"#
        ]
        for pattern in patterns {
            if let match = firstMatch(pattern, in: text),
               let value = doubleGroup(1, in: match, text: text),
               value > 0 {
                // 如果恰好和 CNY 续费金额完全相同且紧邻续费关键字则继续找，但一般明盘价可直接采纳。
                if renewCurrency == .cny, let renewAmount, abs(renewAmount - value) < 0.001,
                   let matched = substring(match.range, in: text), matched.contains("续费") {
                    continue
                }
                return value
            }
        }
        return nil
    }

    private static func makeDate(
        match: NSTextCheckingResult,
        in text: String,
        yGroup: Int,
        mGroup: Int,
        dGroup: Int,
        calendar: Calendar
    ) -> Date? {
        guard let y = intGroup(yGroup, in: match, text: text),
              let m = intGroup(mGroup, in: match, text: text),
              let d = intGroup(dGroup, in: match, text: text),
              (2020...2099).contains(y), (1...12).contains(m), (1...31).contains(d) else {
            return nil
        }
        var comps = DateComponents()
        comps.year = y
        comps.month = m
        comps.day = d
        return calendar.date(from: comps)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> NSTextCheckingResult? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private static func allMatches(_ pattern: String, in text: String) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private static func substring(_ range: NSRange, in text: String) -> String? {
        guard range.location != NSNotFound, let swiftRange = Range(range, in: text) else { return nil }
        return String(text[swiftRange])
    }

    private static func doubleGroup(_ index: Int, in match: NSTextCheckingResult, text: String) -> Double? {
        guard index < match.numberOfRanges, let str = substring(match.range(at: index), in: text) else { return nil }
        return Double(str)
    }

    private static func intGroup(_ index: Int, in match: NSTextCheckingResult, text: String) -> Int? {
        guard index < match.numberOfRanges, let str = substring(match.range(at: index), in: text) else { return nil }
        return Int(str)
    }
}
