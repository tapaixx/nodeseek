import Foundation

/// 支持的 VPS 计费币种及离线兜底参考汇率（1 单位外币 ≈ X CNY）。
nonisolated enum VPSCurrency: String, CaseIterable, Codable, Sendable, Identifiable {
    case usd = "USD"
    case cny = "CNY"
    case eur = "EUR"
    case gbp = "GBP"
    case hkd = "HKD"
    case jpy = "JPY"
    case cad = "CAD"
    case aud = "AUD"
    case sgd = "SGD"
    case twd = "TWD"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .usd: return "$"
        case .cny: return "¥"
        case .eur: return "€"
        case .gbp: return "£"
        case .hkd: return "HK$"
        case .jpy: return "JP¥"
        case .cad: return "CA$"
        case .aud: return "A$"
        case .sgd: return "S$"
        case .twd: return "NT$"
        }
    }

    var displayName: String {
        switch self {
        case .usd: return "美元 (USD)"
        case .cny: return "人民币 (CNY)"
        case .eur: return "欧元 (EUR)"
        case .gbp: return "英镑 (GBP)"
        case .hkd: return "港币 (HKD)"
        case .jpy: return "日元 (JPY)"
        case .cad: return "加元 (CAD)"
        case .aud: return "澳元 (AUD)"
        case .sgd: return "新元 (SGD)"
        case .twd: return "新台币 (TWD)"
        }
    }

    /// 离线或汇率接口尚未返回时的兜底参考汇率（对 CNY）。
    var fallbackRateToCNY: Double {
        switch self {
        case .cny: return 1.0
        case .usd: return 7.25
        case .eur: return 7.85
        case .gbp: return 9.20
        case .hkd: return 0.93
        case .jpy: return 0.048
        case .cad: return 5.20
        case .aud: return 4.75
        case .sgd: return 5.40
        case .twd: return 0.225
        }
    }
}

/// 计费周期及对应标准天数（对齐 vps.ss 计算口径）。
nonisolated enum VPSBillingCycle: String, CaseIterable, Codable, Sendable, Identifiable {
    case monthly
    case quarterly
    case semiannual
    case annual
    case biennial
    case triennial
    case quinquennial

    var id: String { rawValue }

    var days: Int {
        switch self {
        case .monthly: return 30
        case .quarterly: return 90
        case .semiannual: return 180
        case .annual: return 365
        case .biennial: return 730
        case .triennial: return 1095
        case .quinquennial: return 1825
        }
    }

    var title: String {
        switch self {
        case .monthly: return "月付"
        case .quarterly: return "季付"
        case .semiannual: return "半年付"
        case .annual: return "年付"
        case .biennial: return "两年付"
        case .triennial: return "三年付"
        case .quinquennial: return "五年付"
        }
    }

    /// 快捷预设到期日时向后推的月数。
    var months: Int {
        switch self {
        case .monthly: return 1
        case .quarterly: return 3
        case .semiannual: return 6
        case .annual: return 12
        case .biennial: return 24
        case .triennial: return 36
        case .quinquennial: return 60
        }
    }
}

/// 双向计算模式：看帖算溢价（已知明盘价）或发帖定售价（已知期望溢价）。
nonisolated enum VPSCalculationMode: String, CaseIterable, Codable, Sendable {
    case byAskingPrice
    case byPremium
}

nonisolated struct VPSValueInput: Equatable, Sendable {
    var renewAmount: Double
    var currency: VPSCurrency
    var exchangeRate: Double
    var cycle: VPSBillingCycle
    var tradeDate: Date
    var expiryDate: Date
    var mode: VPSCalculationMode
    var askingPriceCNY: Double?
    var premiumCNY: Double?
    var pushFeeCNY: Double
    var extraFeeCNY: Double
    var note: String

    init(
        renewAmount: Double,
        currency: VPSCurrency = .usd,
        exchangeRate: Double? = nil,
        cycle: VPSBillingCycle = .annual,
        tradeDate: Date = Date(),
        expiryDate: Date,
        mode: VPSCalculationMode = .byAskingPrice,
        askingPriceCNY: Double? = nil,
        premiumCNY: Double? = nil,
        pushFeeCNY: Double = 0,
        extraFeeCNY: Double = 0,
        note: String = ""
    ) {
        self.renewAmount = renewAmount
        self.currency = currency
        self.exchangeRate = currency == .cny ? 1.0 : (exchangeRate ?? currency.fallbackRateToCNY)
        self.cycle = cycle
        self.tradeDate = tradeDate
        self.expiryDate = expiryDate
        self.mode = mode
        self.askingPriceCNY = askingPriceCNY
        self.premiumCNY = premiumCNY
        self.pushFeeCNY = max(0, pushFeeCNY)
        self.extraFeeCNY = max(0, extraFeeCNY)
        self.note = note
    }
}

nonisolated struct VPSValueResult: Equatable, Sendable {
    let input: VPSValueInput
    let remainingDays: Int
    let cycleDays: Int
    /// 展示用剩余比例（0...100，超过一整周期时封顶 100.0%，与 vps.ss 一致）。
    let remainingPercent: Double
    let renewPriceCNY: Double
    let remainingValueCNY: Double
    let remainingValueOriginal: Double
    let sellerPayableCNY: Double
    let premiumCNY: Double
    /// 溢价率（%），剩余价值为 0 时为 nil。
    let premiumRatePercent: Double?
    let buyerTotalCNY: Double
    /// 综合日均支出（CNY / 天），已过期时为 nil。
    let dailyCostCNY: Double?
    let isExpired: Bool
}

nonisolated enum VPSValueCalculator {
    /// 按自然日差精确计算剩余天数、剩余价值、溢价与综合日均。
    static func calculate(
        _ input: VPSValueInput,
        calendar: Calendar = .current
    ) -> VPSValueResult {
        let rate = input.currency == .cny ? 1.0 : max(0, input.exchangeRate)
        let renewAmount = max(0, input.renewAmount)
        let cycleDays = max(1, input.cycle.days)

        let startDay = calendar.startOfDay(for: input.tradeDate)
        let endDay = calendar.startOfDay(for: input.expiryDate)
        let rawDays = calendar.dateComponents([.day], from: startDay, to: endDay).day ?? 0
        let remainingDays = max(0, rawDays)
        let isExpired = rawDays <= 0

        let ratio = Double(remainingDays) / Double(cycleDays)
        let remainingPercent = min(100.0, max(0.0, ratio * 100.0))

        let renewPriceCNY = renewAmount * rate
        let remainingValueOriginal = renewAmount * ratio
        let remainingValueCNY = renewPriceCNY * ratio

        let sellerPayableCNY: Double
        let premiumCNY: Double
        switch input.mode {
        case .byAskingPrice:
            if let asking = input.askingPriceCNY {
                sellerPayableCNY = max(0, asking)
                premiumCNY = sellerPayableCNY - remainingValueCNY
            } else {
                // 未填写明盘价时，默认按原剩余价值（零溢价）展示。
                sellerPayableCNY = remainingValueCNY
                premiumCNY = 0
            }
        case .byPremium:
            let premium = input.premiumCNY ?? 0
            premiumCNY = premium
            sellerPayableCNY = max(0, remainingValueCNY + premium)
        }

        let premiumRatePercent: Double? = remainingValueCNY > 0.005
            ? (premiumCNY / remainingValueCNY) * 100.0
            : nil

        let buyerTotalCNY = sellerPayableCNY + max(0, input.pushFeeCNY) + max(0, input.extraFeeCNY)
        let dailyCostCNY: Double? = remainingDays > 0
            ? buyerTotalCNY / Double(remainingDays)
            : nil

        return VPSValueResult(
            input: input,
            remainingDays: remainingDays,
            cycleDays: cycleDays,
            remainingPercent: remainingPercent,
            renewPriceCNY: renewPriceCNY,
            remainingValueCNY: remainingValueCNY,
            remainingValueOriginal: remainingValueOriginal,
            sellerPayableCNY: sellerPayableCNY,
            premiumCNY: premiumCNY,
            premiumRatePercent: premiumRatePercent,
            buyerTotalCNY: buyerTotalCNY,
            dailyCostCNY: dailyCostCNY,
            isExpired: isExpired
        )
    }
}
