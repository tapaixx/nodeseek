import Foundation

/// 从 NodeSeek 交易帖标题和正文中提取的 VPS 交易参数（支持本地规则解析与 AI 结构化提取融合）。
nonisolated struct ParsedVPSPostInfo: Equatable, Sendable {
    var renewAmount: Double?
    var currency: VPSCurrency?
    var cycle: VPSBillingCycle?
    var expiryDate: Date?
    var askingPriceCNY: Double?
    var premiumCNY: Double?
    var pushFeeCNY: Double?
    var note: String?

    var hasAnyField: Bool {
        renewAmount != nil
            || expiryDate != nil
            || askingPriceCNY != nil
            || premiumCNY != nil
            || pushFeeCNY != nil
    }
}

nonisolated enum VPSPostTextParser {
    static func parse(text: String, referenceDate: Date = Date(), calendar: Calendar = .current) -> ParsedVPSPostInfo {
        var info = ParsedVPSPostInfo()
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "＋", with: "+")
            .replacingOccurrences(of: "－", with: "-")

        // 1. 提取周期
        info.cycle = detectCycle(in: normalized)

        // 2. 提取到期日期（优先到期关键词，支持相对年份、无年份月日与剩余天数/月数）
        info.expiryDate = detectExpiryDate(in: normalized, referenceDate: referenceDate, calendar: calendar)

        // 3. 提取 Push / 过户费（同时避免被后续误当作明盘价）
        info.pushFeeCNY = detectPushFeeCNY(in: normalized)

        // 4. 提取续费金额 + 币种（过滤余额、Push费等干扰段）
        if let (amount, currency, cycleHint) = detectRenewPrice(in: normalized) {
            info.renewAmount = amount
            info.currency = currency
            if info.cycle == nil {
                info.cycle = cycleHint
            }
        }

        // 5. 提取显式溢价/折价与明盘售价（排除剩余价值/残值/余额/Push费干扰）
        info.premiumCNY = detectExplicitPremium(in: normalized)
        info.askingPriceCNY = detectAskingPriceCNY(
            in: normalized,
            renewAmount: info.renewAmount,
            renewCurrency: info.currency
        )

        // 6. 从首行提取简洁机器备注
        info.note = extractConciseNote(from: normalized)

        return info
    }

    // MARK: - 周期识别

    private static func detectCycle(in text: String) -> VPSBillingCycle? {
        let patterns: [(String, VPSBillingCycle)] = [
            (#"(?i)五年付|5年付|5\s*years?|/\s*5y\b"#, .quinquennial),
            (#"(?i)三年付|3年付|triennial|3\s*years?|/\s*3y\b"#, .triennial),
            (#"(?i)两年付|二年付|2年付|biennial|2\s*years?|/\s*2y\b"#, .biennial),
            (#"(?i)半年付|semi-?annual|/\s*(?:6m\b|半年)"#, .semiannual),
            (#"(?i)季付|季度付|每季|quarterly|/\s*(?:(?:q|quarter|3m)\b|季)"#, .quarterly),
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

    // MARK: - 到期日期识别

    private static func detectExpiryDate(in text: String, referenceDate: Date, calendar: Calendar) -> Date? {
        let refStart = calendar.startOfDay(for: referenceDate)
        let refYear = calendar.component(.year, from: refStart)

        // 1. 明确带「到期/续费/有效期/expire/due」关键词的完整年月日（支持 4 位或 2 位年份）
        let keywordFullDatePatterns = [
            #"(?i)(?:到期(?:时间|日期)?|下次续费(?:时间|日期)?|续费(?:时间|日期)|有效期(?:至|到)?|expire(?:s|d)?|due\s*date)[^\n\d]{0,14}(20\d{2})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})"#,
            #"(20\d{2})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})\s*日?\s*(?:到期|续费)"#,
            #"(?i)(?:到期(?:时间|日期)?|下次续费(?:时间|日期)?|有效期(?:至|到)?)[^\n\d]{0,10}(\d{2})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})"#,
            #"(?<!\d)(\d{2})\s*年\s*(\d{1,2})\s*月\s*(\d{1,2})\s*日?\s*(?:到期|续费)"#
        ]
        for pattern in keywordFullDatePatterns {
            if let match = firstMatch(pattern, in: text),
               let date = makeDate(match: match, in: text, yGroup: 1, mGroup: 2, dGroup: 3, calendar: calendar) {
                return date
            }
        }

        // 2. 相对年份 + 月日（例如「明年3月15日到期」「后年1月8日到期」「今年12月20日到期」）
        let relativeYearPatterns: [(String, Int)] = [
            (#"(?:今年)\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})\s*日?\s*(?:到期|续费)"#, 0),
            (#"(?:明年)\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})\s*日?\s*(?:到期|续费)"#, 1),
            (#"(?:后年)\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})\s*日?\s*(?:到期|续费)"#, 2),
            (#"(?:到期(?:时间|日期)?|有效期(?:至|到)?)[^\n\d今年明年后年]{0,8}今年\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})"#, 0),
            (#"(?:到期(?:时间|日期)?|有效期(?:至|到)?)[^\n\d今年明年后年]{0,8}明年\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})"#, 1),
            (#"(?:到期(?:时间|日期)?|有效期(?:至|到)?)[^\n\d今年明年后年]{0,8}后年\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})"#, 2),
        ]
        for (pattern, yearOffset) in relativeYearPatterns {
            if let match = firstMatch(pattern, in: text),
               let m = intGroup(1, in: match, text: text),
               let d = intGroup(2, in: match, text: text),
               let date = makeDate(year: refYear + yearOffset, month: m, day: d, calendar: calendar) {
                return date
            }
        }

        // 3. 无年份的月日 + 到期关键词（例如「12月22日到期」「到期 3.15」「到期时间 08-19」）
        let monthDayPatterns = [
            #"(?<!\d)(\d{1,2})\s*月\s*(\d{1,2})\s*[日号]?\s*(?:到期|续费)"#,
            #"(?:到期(?:时间|日期)?|下次续费(?:时间|日期)?|有效期(?:至|到)?)[^\n\d]{0,10}(\d{1,2})\s*[-/.月]\s*(\d{1,2})(?!\s*[-/.]\s*\d)"#
        ]
        for pattern in monthDayPatterns {
            if let match = firstMatch(pattern, in: text),
               let m = intGroup(1, in: match, text: text),
               let d = intGroup(2, in: match, text: text),
               let inferred = inferFutureDate(month: m, day: d, referenceDate: refStart, calendar: calendar) {
                return inferred
            }
        }

        // 4. 仅含年月 + 到期关键词（例如「2027年3月到期」「明年6月到期」）
        if let match = firstMatch(#"(20\d{2})\s*[-/.年]\s*(\d{1,2})\s*月?\s*(?:到期|续费)"#, in: text),
           let y = intGroup(1, in: match, text: text),
           let m = intGroup(2, in: match, text: text),
           let date = makeDate(year: y, month: m, day: 1, calendar: calendar) {
            return date
        }
        if let match = firstMatch(#"(明年|后年)\s*(\d{1,2})\s*月\s*(?:到期|续费)"#, in: text),
           let yearWord = substring(match.range(at: 1), in: text),
           let m = intGroup(2, in: match, text: text) {
            let offset = yearWord == "后年" ? 2 : 1
            if let date = makeDate(year: refYear + offset, month: m, day: 1, calendar: calendar) {
                return date
            }
        }

        // 5. 相对剩余时长（例如「剩余 120 天」「还剩 85 天」「剩 6 个月」）
        if let match = firstMatch(#"(?:剩余|还剩|还有)\s*(\d{1,4})\s*天"#, in: text),
           let days = intGroup(1, in: match, text: text),
           days > 0, days <= 2000,
           let date = calendar.date(byAdding: .day, value: days, to: refStart) {
            return date
        }
        if let match = firstMatch(#"(?:剩余|还剩|还有)\s*(\d{1,2})\s*个?月"#, in: text),
           let months = intGroup(1, in: match, text: text),
           months > 0, months <= 60,
           let date = calendar.date(byAdding: .month, value: months, to: refStart) {
            return date
        }

        // 6. 兜底扫描所有 YYYY-MM-DD / YYYY/MM/DD / YYYY年MM月DD日：跳过明显标为「购买/注册/创建/入手」的日期，优先最后一个未来日期。
        let genericPattern = #"(20\d{2})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})"#
        let matches = allMatches(genericPattern, in: text)
        var futureCandidates: [Date] = []
        var fallbackDate: Date?
        for match in matches {
            guard let date = makeDate(match: match, in: text, yGroup: 1, mGroup: 2, dGroup: 3, calendar: calendar) else { continue }
            if isMarkedAsPurchaseDate(around: match.range, in: text) {
                continue
            }
            if date >= refStart {
                futureCandidates.append(date)
            } else if fallbackDate == nil {
                fallbackDate = date
            }
        }
        return futureCandidates.last ?? fallbackDate
    }

    private static func isMarkedAsPurchaseDate(around range: NSRange, in text: String) -> Bool {
        let nsText = text as NSString
        let prefixStart = max(0, range.location - 10)
        let prefixRange = NSRange(location: prefixStart, length: range.location - prefixStart)
        let suffixEnd = min(nsText.length, NSMaxRange(range) + 8)
        let suffixRange = NSRange(location: NSMaxRange(range), length: suffixEnd - NSMaxRange(range))
        let nearby = nsText.substring(with: prefixRange) + nsText.substring(with: suffixRange)
        return firstMatch(#"购[买于入]|买入|下单|注册|开鸡|入手|创建|开通"#, in: nearby) != nil
    }

    // MARK: - Push 费识别

    private static func detectPushFeeCNY(in text: String) -> Double? {
        if firstMatch(#"(?i)包\s*push|含\s*push|免\s*push|免费\s*push"#, in: text) != nil {
            return 0
        }
        let patterns = [
            #"(?i)(?:push\s*费?|过户费)\s*[:：]?\s*(?:¥|￥|RMB\s*|CNY\s*)?(\d+(?:\.\d{1,2})?)\s*(?:r\b|RMB\b|CNY\b|元|块)?"#,
            #"(?i)(?:买家自理|自理|需自理)\s*(?:¥|￥)?(\d+(?:\.\d{1,2})?)\s*(?:r\b|元|块)?\s*push"#
        ]
        for pattern in patterns {
            if let match = firstMatch(pattern, in: text),
               let value = doubleGroup(1, in: match, text: text),
               value >= 0, value <= 500 {
                return value
            }
        }
        return nil
    }

    // MARK: - 续费金额与币种识别

    private static func detectRenewPrice(in text: String) -> (Double, VPSCurrency, VPSBillingCycle?)? {
        // 先剔除「余额 xxx」「push费 xxx」「剩余价值 xxx」片段，避免把余额/残值误当作续费价。
        let sanitized = strippingNonRenewMoneyPhrases(from: text)

        // 模式 1：明确带「续费/循环」关键字的价格
        let renewPatterns: [(String, VPSCurrency)] = [
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(?:US\$|\$|USD\s*)(\d+(?:\.\d{1,2})?)"#, .usd),
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(\d+(?:\.\d{1,2})?)\s*(?:USD\b|刀|美刀|美元|美金|\$|u\b)"#, .usd),
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(?:€|EUR\s*)(\d+(?:\.\d{1,2})?)"#, .eur),
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(\d+(?:\.\d{1,2})?)\s*(?:EUR\b|欧元|欧刀|欧|€)"#, .eur),
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(?:£|GBP\s*)(\d+(?:\.\d{1,2})?)"#, .gbp),
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(\d+(?:\.\d{1,2})?)\s*(?:GBP\b|英镑|镑|£)"#, .gbp),
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(?:HK\$|HKD\s*)(\d+(?:\.\d{1,2})?)"#, .hkd),
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(\d+(?:\.\d{1,2})?)\s*(?:HKD\b|港币|港元|港刀)"#, .hkd),
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(?:JP¥|JPY\s*)(\d+(?:\.\d{1,2})?)"#, .jpy),
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(\d+(?:\.\d{1,2})?)\s*(?:JPY\b|日元)"#, .jpy),
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(?:S\$|SGD\s*)(\d+(?:\.\d{1,2})?)"#, .sgd),
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(\d+(?:\.\d{1,2})?)\s*(?:SGD\b|新币|新元)"#, .sgd),
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(?:CA\$|CAD\s*)(\d+(?:\.\d{1,2})?)"#, .cad),
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(\d+(?:\.\d{1,2})?)\s*(?:CAD\b|加元)"#, .cad),
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(?:A\$|AUD\s*)(\d+(?:\.\d{1,2})?)"#, .aud),
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(\d+(?:\.\d{1,2})?)\s*(?:AUD\b|澳元)"#, .aud),
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(?:NT\$|TWD\s*)(\d+(?:\.\d{1,2})?)"#, .twd),
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(\d+(?:\.\d{1,2})?)\s*(?:TWD\b|新台币|台币)"#, .twd),
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(?:¥|￥|CNY\s*|RMB\s*)(\d+(?:\.\d{1,2})?)"#, .cny),
            (#"(?i)(?:续费(?:价格|金额|价)?|循环(?:折扣)?(?:价)?)\s*[:：]?\s*(\d+(?:\.\d{1,2})?)\s*(?:CNY\b|RMB\b|人民币|元|块|r\b)"#, .cny),
        ]
        for (pattern, currency) in renewPatterns {
            if let match = firstMatch(pattern, in: sanitized),
               let value = doubleGroup(1, in: match, text: sanitized),
               value > 0 {
                return (value, currency, nil)
            }
        }

        // 模式 2：金额 + 币种 + 周期（如 `$49.9/年`、`49.9$/年`、`36.9刀/年`、`36.9u/年`、`12欧/季`、`5.5 USD/mo`、`年付 49.9 刀`）
        let cyclePricePatterns: [(String, VPSCurrency)] = [
            (#"(?i)(?:US\$|\$)(\d+(?:\.\d{1,2})?)\s*/\s*(?:年|月|季|半年|(?:yr|year|mo|month|quarter|y|m)\b)"#, .usd),
            (#"(?i)(\d+(?:\.\d{1,2})?)\s*(?:USD\b|刀|美刀|美元|美金|\$|u\b)\s*/?\s*(?:年付?|月付?|季付?|半年付?|(?:yr|year|mo|month|y|m)\b)"#, .usd),
            (#"(?i)(?:年付|月付|季付|半年付|两年付|三年付|五年付)\s*(?:US\$|\$)?\s*(\d+(?:\.\d{1,2})?)\s*(?:USD\b|刀|美刀|美元|美金|\$|u\b)"#, .usd),
            (#"(?i)(?:年付|月付|季付|半年付|两年付|三年付|五年付)\s*(?:US\$|\$)\s*(\d+(?:\.\d{1,2})?)"#, .usd),
            (#"(?i)(?:€)(\d+(?:\.\d{1,2})?)\s*/\s*(?:年|月|季|半年|(?:yr|year|mo|month|y|m)\b)"#, .eur),
            (#"(?i)(\d+(?:\.\d{1,2})?)\s*(?:EUR\b|欧元|欧刀|欧|€)\s*/?\s*(?:年付?|月付?|季付?|半年付?|(?:yr|year|mo|month|y|m)\b)"#, .eur),
            (#"(?i)(?:年付|月付|季付|半年付|两年付|三年付|五年付)\s*(?:€)?\s*(\d+(?:\.\d{1,2})?)\s*(?:EUR\b|欧元|欧刀|欧|€)"#, .eur),
            (#"(?i)(?:£)(\d+(?:\.\d{1,2})?)\s*/\s*(?:年|月|季|半年|(?:yr|year|mo|month|y|m)\b)"#, .gbp),
            (#"(?i)(\d+(?:\.\d{1,2})?)\s*(?:GBP\b|英镑|镑|£)\s*/?\s*(?:年付?|月付?|季付?|半年付?)"#, .gbp),
            (#"(?i)(?:HK\$)(\d+(?:\.\d{1,2})?)\s*/\s*(?:年|月|季|半年|(?:yr|year|mo|month|y|m)\b)"#, .hkd),
            (#"(?i)(\d+(?:\.\d{1,2})?)\s*(?:HKD\b|港币|港元)\s*/?\s*(?:年付?|月付?|季付?|半年付?)"#, .hkd),
            (#"(?i)(?:¥|￥)(\d+(?:\.\d{1,2})?)\s*/\s*(?:年|月|季|半年)"#, .cny),
            (#"(?i)(\d+(?:\.\d{1,2})?)\s*(?:CNY\b|RMB\b|元|块|r\b)\s*/\s*(?:年|月|季|半年)"#, .cny),
            (#"(?i)(?:年付|月付|季付|半年付|两年付|三年付)\s*(?:¥|￥|CNY\s*|RMB\s*)?(\d+(?:\.\d{1,2})?)\s*(?:CNY\b|RMB\b|人民币|元|块|r\b)"#, .cny),
            (#"(?i)(?:年付|月付|季付|半年付|两年付|三年付)\s*(?:¥|￥)\s*(\d+(?:\.\d{1,2})?)"#, .cny),
        ]
        for (pattern, currency) in cyclePricePatterns {
            if let match = firstMatch(pattern, in: sanitized),
               let value = doubleGroup(1, in: match, text: sanitized),
               value > 0 {
                let matchedText = substring(match.range, in: sanitized) ?? ""
                return (value, currency, detectCycle(in: matchedText))
            }
        }

        // 模式 3：兜底匹配明确外币价格（如 `$39.9`、`49.9 刀`、`12 EUR`）
        let fallbackPatterns: [(String, VPSCurrency)] = [
            (#"(?i)(?:US\$|\$)(\d+(?:\.\d{1,2})?)"#, .usd),
            (#"(?i)(\d+(?:\.\d{1,2})?)\s*(?:USD\b|美刀|美元|美金|刀)"#, .usd),
            (#"(?i)(?:€)(\d+(?:\.\d{1,2})?)"#, .eur),
            (#"(?i)(\d+(?:\.\d{1,2})?)\s*(?:EUR\b|欧元|欧刀)"#, .eur),
            (#"(?i)(?:£)(\d+(?:\.\d{1,2})?)"#, .gbp),
            (#"(?i)(?:HK\$)(\d+(?:\.\d{1,2})?)"#, .hkd),
        ]
        for (pattern, currency) in fallbackPatterns {
            if let match = firstMatch(pattern, in: sanitized),
               let value = doubleGroup(1, in: match, text: sanitized),
               value > 0 {
                return (value, currency, nil)
            }
        }

        return nil
    }

    private static func strippingNonRenewMoneyPhrases(from text: String) -> String {
        let noisePatterns = [
            #"(?i)(?:账户?余额|带余额|余额)\s*[:：]?\s*(?:US\$|\$|€|£|HK\$|¥|￥)?\s*\d+(?:\.\d{1,2})?\s*(?:USD|EUR|GBP|HKD|CNY|RMB|刀|美刀|美元|欧|元|r|u)?"#,
            #"(?i)(?:push\s*费?|过户费)\s*[:：]?\s*(?:US\$|\$|€|£|HK\$|¥|￥)?\s*\d+(?:\.\d{1,2})?\s*(?:USD|EUR|GBP|HKD|CNY|RMB|刀|元|r|u)?"#,
            #"(?i)(?:剩余价值|残值|净值)\s*[:：≈约]?\s*(?:¥|￥|RMB\s*|CNY\s*)?\d+(?:\.\d{1,2})?\s*(?:元|块|r|RMB|CNY)?"#,
        ]
        var cleaned = text
        for pattern in noisePatterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                cleaned = regex.stringByReplacingMatches(
                    in: cleaned,
                    range: NSRange(cleaned.startIndex..., in: cleaned),
                    withTemplate: " "
                )
            }
        }
        return cleaned
    }

    // MARK: - 溢价与明盘价识别

    private static func detectExplicitPremium(in text: String) -> Double? {
        if firstMatch(#"剩余(?:价值)?出|净值出|残值出|原价出|平价出|不溢价|按剩余价值"#, in: text) != nil {
            return 0
        }
        let positivePatterns = [
            #"(?i)(?:溢价|加价|(?:剩余价值|剩余|残值|净值)\s*\+)\s*[:：]?\s*(?:¥|￥)?\s*(\d+(?:\.\d{1,2})?)"#,
            #"(?i)\+\s*(\d+(?:\.\d{1,2})?)\s*(?:r\b|RMB\b|CNY\b|元|块|出)"#,
            #"(?i)(?:剩余价值|剩余|残值|净值)\s*加\s*(\d+(?:\.\d{1,2})?)"#
        ]
        for pattern in positivePatterns {
            if let match = firstMatch(pattern, in: text),
               let value = doubleGroup(1, in: match, text: text) {
                return value
            }
        }
        let negativePatterns = [
            #"(?i)(?:折价|亏本|降价|让利|(?:剩余价值|剩余|残值|净值)\s*-)\s*[:：]?\s*(?:¥|￥)?\s*(\d+(?:\.\d{1,2})?)"#,
            #"(?i)(?:剩余价值|剩余|残值|净值)\s*减\s*(\d+(?:\.\d{1,2})?)"#,
            #"(?i)-\s*(\d+(?:\.\d{1,2})?)\s*(?:r\b|RMB\b|CNY\b|元|块|出)"#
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
        // 先剔除明确属于「剩余价值/残值/push费/余额/溢价/折价」的数字片段，避免误抓为明盘总价。
        let sanitized = strippingNonAskingMoneyPhrases(from: text)

        let patterns = [
            #"(?i)(?:明盘|售价|卖价|实付(?:卖家)?|打包价?|出价|现价)\s*[:：]?\s*(?:¥|￥|RMB\s*|CNY\s*)?(\d+(?:\.\d{1,2})?)\s*(?:r\b|元|块|RMB\b|CNY\b)?"#,
            #"(?i)(?<![+\-\d.])(?:¥|￥)\s*(\d+(?:\.\d{1,2})?)\s*(?:出|明盘|包\s*push|带原邮|改邮|秒出|不刀|自刀)"#,
            #"(?i)(?<![+\-\d.])(\d+(?:\.\d{1,2})?)\s*(?:r\b|元|块|RMB\b|CNY\b)\s*(?:出|明盘|包\s*push|带原邮|改邮|秒出|不刀|自刀)"#,
            #"(?i)(?<![+\-\d.])(\d+(?:\.\d{1,2})?)\s*(?:明盘|包\s*push|带原邮|改邮|秒出|不刀|出)"#
        ]
        for pattern in patterns {
            let matches = allMatches(pattern, in: sanitized)
            for match in matches {
                guard let value = doubleGroup(1, in: match, text: sanitized), value > 0 else { continue }
                // 过滤掉明显像年份的 4 位整数（例如「2026出」误截日期）
                if value >= 2020 && value <= 2039 && floor(value) == value,
                   let matched = substring(match.range, in: sanitized),
                   !matched.contains("明盘") && !matched.contains("售价") && !matched.contains("¥") && !matched.contains("￥") {
                    continue
                }
                if renewCurrency == .cny, let renewAmount, abs(renewAmount - value) < 0.001,
                   let matched = substring(match.range, in: sanitized), matched.contains("续费") {
                    continue
                }
                return value
            }
        }
        return nil
    }

    private static func strippingNonAskingMoneyPhrases(from text: String) -> String {
        let noisePatterns = [
            #"(?i)(?:剩余价值|残值|净值|折合|汇率|余额|push\s*费?|过户费|溢价|加价|折价|降价|续费(?:价|金额|价格)?|原价)\s*[:：≈约+\-]?\s*(?:¥|￥|RMB\s*|CNY\s*|US\$|\$|€)?\s*\d+(?:\.\d{1,2})?\s*(?:r\b|元|块|RMB\b|CNY\b|USD\b|刀|欧)?"#,
            #"(?i)(?:剩余价值|剩余|残值|净值)\s*[+\-]\s*\d+(?:\.\d{1,2})?\s*(?:r\b|元|块|RMB\b|CNY\b|出)?"#,
            #"(?i)[+\-]\s*\d+(?:\.\d{1,2})?\s*(?:r\b|元|块|RMB\b|CNY\b|出)"#,
            #"20\d{2}\s*[-/.年]\s*\d{1,2}\s*[-/.月]\s*\d{1,2}\s*日?"#,
            #"(?i)\d+(?:\.\d+)?\s*(?:GB|MB|TB|Gbps|Mbps|G\b|M\b|T\b|C\b)"#,
        ]
        var cleaned = text
        for pattern in noisePatterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                cleaned = regex.stringByReplacingMatches(
                    in: cleaned,
                    range: NSRange(cleaned.startIndex..., in: cleaned),
                    withTemplate: " "
                )
            }
        }
        return cleaned
    }

    // MARK: - 备注提取

    private static func extractConciseNote(from text: String) -> String? {
        guard let firstLine = text.components(separatedBy: .newlines)
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty }) else {
            return nil
        }
        var cleaned = firstLine
        let stripPrefixes = [
            #"^[\[【(（]\s*(?:出|出售|转让|收|急出|秒出|明盘|交易)\s*[\]】)）]\s*"#,
            #"^(?:明盘|急出|秒出|低价出|折价出|平价出|原价出|剩余价值出|出)\s*[:：]?\s*"#
        ]
        for pattern in stripPrefixes {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                cleaned = regex.stringByReplacingMatches(
                    in: cleaned,
                    range: NSRange(cleaned.startIndex..., in: cleaned),
                    withTemplate: ""
                )
            }
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if cleaned.count > 24 {
            cleaned = String(cleaned.prefix(24)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned
    }

    // MARK: - 日期与正则工具

    private static func makeDate(
        match: NSTextCheckingResult,
        in text: String,
        yGroup: Int,
        mGroup: Int,
        dGroup: Int,
        calendar: Calendar
    ) -> Date? {
        guard var y = intGroup(yGroup, in: match, text: text),
              let m = intGroup(mGroup, in: match, text: text),
              let d = intGroup(dGroup, in: match, text: text) else {
            return nil
        }
        if y < 100 {
            y += 2000
        }
        return makeDate(year: y, month: m, day: d, calendar: calendar)
    }

    static func makeDate(year: Int, month: Int, day: Int, calendar: Calendar) -> Date? {
        guard (2020...2099).contains(year), (1...12).contains(month), (1...31).contains(day) else {
            return nil
        }
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        guard let date = calendar.date(from: comps) else { return nil }
        // 校验不存在的日期（例如 2 月 30 日会被 Calendar 滚到 3 月）
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else { return nil }
        return date
    }

    private static func inferFutureDate(month: Int, day: Int, referenceDate: Date, calendar: Calendar) -> Date? {
        let refYear = calendar.component(.year, from: referenceDate)
        if let thisYear = makeDate(year: refYear, month: month, day: day, calendar: calendar),
           thisYear >= referenceDate {
            return thisYear
        }
        return makeDate(year: refYear + 1, month: month, day: day, calendar: calendar)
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
