import Foundation

nonisolated enum VPSExportFormat: String, CaseIterable, Sendable {
    /// 仿 vps.ss 经典详情格式（适合回复评论或粘贴到交易帖）。
    case vpsSSCard
    /// NodeSeek Markdown 表格格式（适合直接插入交易帖正文）。
    case markdownTable
    /// 极简一行摘要（适合快速回帖讨论价格）。
    case compactLine

    var title: String {
        switch self {
        case .vpsSSCard: return "NS 标准格式"
        case .markdownTable: return "Markdown 表格"
        case .compactLine: return "极简一行"
        }
    }
}

nonisolated enum VPSValueFormatter {
    static func format(
        _ result: VPSValueResult,
        style: VPSExportFormat = .vpsSSCard,
        timeZone: TimeZone = .current
    ) -> String {
        switch style {
        case .vpsSSCard:
            return formatVPSSSCard(result, timeZone: timeZone)
        case .markdownTable:
            return formatMarkdownTable(result, timeZone: timeZone)
        case .compactLine:
            return formatCompactLine(result, timeZone: timeZone)
        }
    }

    static func formatDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func formatAmount(_ value: Double, decimals: Int = 2) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = decimals
        formatter.maximumFractionDigits = decimals
        formatter.usesGroupingSeparator = true
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.\(decimals)f", value)
    }

    static func formatPlainNumber(_ value: Double, decimals: Int = 2) -> String {
        String(format: "%.\(decimals)f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    static func formatSignedCNY(_ value: Double) -> String {
        if abs(value) < 0.005 {
            return "¥ 0.00"
        }
        let sign = value > 0 ? "+" : "-"
        return "\(sign)¥ \(formatAmount(abs(value)))"
    }

    private static func formatVPSSSCard(_ result: VPSValueResult, timeZone: TimeZone) -> String {
        let input = result.input
        var lines: [String] = []
        let note = input.note.trimmingCharacters(in: .whitespacesAndNewlines)
        lines.append(note.isEmpty ? "【VPS 剩余价值详情】" : "【VPS 剩余价值详情 · \(note)】")

        let renewAmountPart: String
        if input.currency != .cny {
            renewAmountPart = "\(formatPlainNumber(input.renewAmount)) \(input.currency.rawValue) (≈ ¥ \(formatAmount(result.renewPriceCNY)))"
        } else {
            renewAmountPart = "\(formatPlainNumber(input.renewAmount)) \(input.currency.rawValue)"
        }
        lines.append("续费金额: \(renewAmountPart) · \(input.cycle.title)")

        if input.currency != .cny {
            let rateDecimals = input.exchangeRate < 0.5 ? 4 : 3
            lines.append("汇率: 1 \(input.currency.rawValue) = \(formatPlainNumber(input.exchangeRate, decimals: rateDecimals)) CNY")
        }

        lines.append("交易日期: \(formatDate(input.tradeDate, timeZone: timeZone))")
        lines.append("到期日期: \(formatDate(input.expiryDate, timeZone: timeZone))")
        lines.append("剩余天数: \(result.remainingDays) 天 / \(result.cycleDays) 天 (\(formatPlainNumber(result.remainingPercent, decimals: 1))%)")

        if input.currency != .cny {
            lines.append("剩余价值: ¥ \(formatAmount(result.remainingValueCNY)) ≈ \(formatAmount(result.remainingValueOriginal)) \(input.currency.rawValue)")
        } else {
            lines.append("剩余价值: ¥ \(formatAmount(result.remainingValueCNY))")
        }

        lines.append("实付卖家: ¥ \(formatAmount(result.sellerPayableCNY))")

        let premiumLabel = result.premiumCNY < -0.005 ? "卖家折价" : "卖家溢价"
        var premiumText = formatSignedCNY(result.premiumCNY)
        if let rate = result.premiumRatePercent, abs(result.premiumCNY) >= 0.005 {
            let sign = rate > 0 ? "+" : ""
            premiumText += " (\(sign)\(formatPlainNumber(rate, decimals: 1))%)"
        }
        lines.append("\(premiumLabel): \(premiumText)")

        let hasExtraFees = input.pushFeeCNY > 0.005 || input.extraFeeCNY > 0.005
        if hasExtraFees {
            var feeParts: [String] = []
            if input.pushFeeCNY > 0.005 {
                feeParts.append("Push ¥\(formatAmount(input.pushFeeCNY))")
            }
            if input.extraFeeCNY > 0.005 {
                feeParts.append("手续费 ¥\(formatAmount(input.extraFeeCNY))")
            }
            lines.append("附加费用: \(feeParts.joined(separator: " + "))")
        }

        lines.append("买家总支出: ¥ \(formatAmount(result.buyerTotalCNY))")
        if let daily = result.dailyCostCNY {
            lines.append("综合日均: ¥\(formatPlainNumber(daily, decimals: 3)) / 天")
        } else {
            lines.append("综合日均: 已到期")
        }
        return "```text\n" + lines.joined(separator: "\n") + "\n```"
    }

    private static func formatMarkdownTable(_ result: VPSValueResult, timeZone: TimeZone) -> String {
        let input = result.input
        var rows: [(String, String)] = []
        let note = input.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty {
            rows.append(("机器备注", note))
        }
        if input.currency != .cny {
            let rateDecimals = input.exchangeRate < 0.5 ? 4 : 3
            rows.append(("续费金额", "\(formatPlainNumber(input.renewAmount)) \(input.currency.rawValue)（≈ ¥ \(formatAmount(result.renewPriceCNY))）· \(input.cycle.title)（1 \(input.currency.rawValue) = \(formatPlainNumber(input.exchangeRate, decimals: rateDecimals)) CNY）"))
        } else {
            rows.append(("续费金额", "¥ \(formatAmount(input.renewAmount)) · \(input.cycle.title)"))
        }
        rows.append(("有效期", "\(formatDate(input.tradeDate, timeZone: timeZone)) 至 \(formatDate(input.expiryDate, timeZone: timeZone))（剩余 \(result.remainingDays) 天 / \(formatPlainNumber(result.remainingPercent, decimals: 1))%）"))
        if input.currency != .cny {
            rows.append(("剩余价值", "**¥ \(formatAmount(result.remainingValueCNY))**（≈ \(formatAmount(result.remainingValueOriginal)) \(input.currency.rawValue)）"))
        } else {
            rows.append(("剩余价值", "**¥ \(formatAmount(result.remainingValueCNY))**"))
        }

        let premiumWord = result.premiumCNY < -0.005 ? "折价" : "溢价"
        let premiumSuffix: String
        if abs(result.premiumCNY) < 0.005 {
            premiumSuffix = "（原剩余价值）"
        } else {
            premiumSuffix = "（\(premiumWord) \(formatSignedCNY(result.premiumCNY))）"
        }
        rows.append(("实付卖家", "**¥ \(formatAmount(result.sellerPayableCNY))**\(premiumSuffix)"))

        if input.pushFeeCNY > 0.005 || input.extraFeeCNY > 0.005 {
            rows.append(("买家总支出", "**¥ \(formatAmount(result.buyerTotalCNY))**"))
        }
        if let daily = result.dailyCostCNY {
            rows.append(("综合日均", "¥\(formatPlainNumber(daily, decimals: 3)) / 天"))
        }

        var lines = ["| 项目 | 详情 |", "| --- | --- |"]
        for (key, value) in rows {
            let safeValue = value.replacingOccurrences(of: "|", with: "\\|")
            lines.append("| \(key) | \(safeValue) |")
        }
        return lines.joined(separator: "\n")
    }

    private static func formatCompactLine(_ result: VPSValueResult, timeZone: TimeZone) -> String {
        let input = result.input
        let premiumWord = result.premiumCNY < -0.005 ? "折价" : "溢价"
        let dailyText = result.dailyCostCNY.map { "，日均 ¥\(formatPlainNumber($0, decimals: 3))" } ?? ""
        let renewText: String
        if input.currency != .cny {
            renewText = "\(formatPlainNumber(input.renewAmount)) \(input.currency.rawValue)(≈¥\(formatAmount(result.renewPriceCNY)))/\(input.cycle.title)"
        } else {
            renewText = "\(formatPlainNumber(input.renewAmount)) \(input.currency.rawValue)/\(input.cycle.title)"
        }
        return "续费 \(renewText)，到期 \(formatDate(input.expiryDate, timeZone: timeZone))（剩 \(result.remainingDays) 天），剩余价值 ¥\(formatAmount(result.remainingValueCNY))，实付 ¥\(formatAmount(result.sellerPayableCNY))（\(premiumWord) \(formatSignedCNY(result.premiumCNY))）\(dailyText)"
    }
}
