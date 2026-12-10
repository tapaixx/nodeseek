import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

struct VPSValueCalculatorTests {
    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private static let utcTimeZone = TimeZone(secondsFromGMT: 0)!

    private static func makeDate(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = 12
        return utcCalendar.date(from: components)!
    }

    @Test func matchesVPSSSReferenceCase() {
        let input = VPSValueInput(
            renewAmount: 49.90,
            currency: .usd,
            exchangeRate: 6.661,
            cycle: .annual,
            tradeDate: Self.makeDate(2026, 12, 3),
            expiryDate: Self.makeDate(2027, 12, 22),
            mode: .byAskingPrice,
            askingPriceCNY: 1849.69,
            note: "DMIT Pro"
        )

        let result = VPSValueCalculator.calculate(input, calendar: Self.utcCalendar)

        #expect(result.remainingDays == 384)
        #expect(result.cycleDays == 365)
        #expect(result.remainingPercent == 100.0)
        #expect(!result.isExpired)
        #expect(abs(result.remainingValueCNY - 349.69) < 0.01)
        #expect(abs(result.remainingValueOriginal - 52.50) < 0.01)
        #expect(abs(result.sellerPayableCNY - 1849.69) < 0.001)
        #expect(abs(result.premiumCNY - 1500.00) < 0.01)
        #expect(abs(result.buyerTotalCNY - 1849.69) < 0.001)
        #expect(result.dailyCostCNY != nil)
        #expect(abs((result.dailyCostCNY ?? 0) - 4.817) < 0.001)

        let card = VPSValueFormatter.format(result, style: .vpsSSCard, timeZone: Self.utcTimeZone)
        #expect(card.hasPrefix("```text\n"))
        #expect(card.hasSuffix("\n```"))
        #expect(card.contains("【VPS 剩余价值详情 · DMIT Pro】"))
        #expect(card.contains("续费金额: 49.90 USD (≈ ¥ 332.38) · 年付"))
        #expect(card.contains("汇率: 1 USD = 6.661 CNY"))
        #expect(card.contains("交易日期: 2026-12-03"))
        #expect(card.contains("到期日期: 2027-12-22"))
        #expect(card.contains("剩余天数: 384 天 / 365 天 (100.0%)"))
        #expect(card.contains("剩余价值: ¥ 349.69 ≈ 52.50 USD"))
        #expect(card.contains("实付卖家: ¥ 1,849.69"))
        #expect(card.contains("卖家溢价: +¥ 1,500.00"))
        #expect(card.contains("综合日均: ¥4.817 / 天"))
        #expect(!card.contains("NS Connect"))
    }

    @Test func supportsByPremiumModeAndExtraFees() {
        let input = VPSValueInput(
            renewAmount: 100,
            currency: .cny,
            cycle: .annual,
            tradeDate: Self.makeDate(2026, 1, 1),
            expiryDate: Self.makeDate(2026, 7, 2), // 182 天
            mode: .byPremium,
            premiumCNY: 50,
            pushFeeCNY: 15,
            extraFeeCNY: 5
        )

        let result = VPSValueCalculator.calculate(input, calendar: Self.utcCalendar)

        #expect(result.remainingDays == 182)
        let expectedRemaining = 100.0 * (182.0 / 365.0)
        #expect(abs(result.remainingValueCNY - expectedRemaining) < 0.001)
        #expect(abs(result.sellerPayableCNY - (expectedRemaining + 50.0)) < 0.001)
        #expect(abs(result.premiumCNY - 50.0) < 0.001)
        #expect(abs(result.buyerTotalCNY - (expectedRemaining + 70.0)) < 0.001)

        let card = VPSValueFormatter.format(result, style: .vpsSSCard, timeZone: Self.utcTimeZone)
        #expect(card.contains("续费金额: 100.00 CNY · 年付"))
        #expect(!card.contains("汇率:"))
        #expect(!card.contains("≈"))
        #expect(card.contains("附加费用: Push ¥15.00 + 手续费 ¥5.00"))
    }

    @Test func handlesDiscountAndExpiredDates() {
        let discountInput = VPSValueInput(
            renewAmount: 365,
            currency: .cny,
            cycle: .annual,
            tradeDate: Self.makeDate(2026, 1, 1),
            expiryDate: Self.makeDate(2026, 4, 11), // 100 天
            mode: .byAskingPrice,
            askingPriceCNY: 80
        )
        let discountResult = VPSValueCalculator.calculate(discountInput, calendar: Self.utcCalendar)
        #expect(discountResult.remainingDays == 100)
        #expect(abs(discountResult.remainingValueCNY - 100.0) < 0.001)
        #expect(abs(discountResult.premiumCNY - (-20.0)) < 0.001)
        let discountCard = VPSValueFormatter.format(discountResult, style: .vpsSSCard, timeZone: Self.utcTimeZone)
        #expect(discountCard.contains("卖家折价: -¥ 20.00 (-20.0%)"))

        let expiredInput = VPSValueInput(
            renewAmount: 50,
            currency: .usd,
            exchangeRate: 7.2,
            cycle: .annual,
            tradeDate: Self.makeDate(2026, 5, 10),
            expiryDate: Self.makeDate(2026, 5, 1),
            mode: .byAskingPrice,
            askingPriceCNY: 100
        )
        let expiredResult = VPSValueCalculator.calculate(expiredInput, calendar: Self.utcCalendar)
        #expect(expiredResult.isExpired)
        #expect(expiredResult.remainingDays == 0)
        #expect(expiredResult.remainingValueCNY == 0)
        #expect(expiredResult.dailyCostCNY == nil)
        #expect(expiredResult.premiumRatePercent == nil)
    }

    @Test func formatsMarkdownTableAndCompactLine() {
        let input = VPSValueInput(
            renewAmount: 36.9,
            currency: .usd,
            exchangeRate: 7.2,
            cycle: .annual,
            tradeDate: Self.makeDate(2026, 1, 1),
            expiryDate: Self.makeDate(2026, 7, 2),
            mode: .byAskingPrice,
            askingPriceCNY: 200,
            note: "瓦工 | DC6"
        )
        let result = VPSValueCalculator.calculate(input, calendar: Self.utcCalendar)

        let table = VPSValueFormatter.format(result, style: .markdownTable, timeZone: Self.utcTimeZone)
        #expect(table.contains("| 项目 | 详情 |"))
        #expect(table.contains("36.90 USD（≈ ¥ 265.68）· 年付"))
        #expect(table.contains("瓦工 \\| DC6"))
        #expect(table.contains("| 剩余价值 |"))

        let compact = VPSValueFormatter.format(result, style: .compactLine, timeZone: Self.utcTimeZone)
        #expect(compact.contains("36.90 USD(≈¥265.68)/年付"))
        #expect(compact.contains("到期 2026-07-02"))
        #expect(compact.contains("实付 ¥200.00"))
    }

    @Test func parsesNodeSeekTradePosts() {
        let refDate = Self.makeDate(2026, 12, 3)

        let post1 = """
        [出] 搬瓦工 The Plan v2 4C+8G 1 IPv4 + 1 IPv6
        续费 $49.90/年，2027-12-22到期，明盘 1850r 包push
        """
        let parsed1 = VPSPostTextParser.parse(text: post1, referenceDate: refDate, calendar: Self.utcCalendar)
        #expect(parsed1.currency == .usd)
        #expect(parsed1.renewAmount == 49.9)
        #expect(parsed1.cycle == .annual)
        #expect(parsed1.askingPriceCNY == 1850)
        #expect(parsed1.premiumCNY == nil)
        #expect(parsed1.expiryDate.map { VPSValueFormatter.formatDate($0, timeZone: Self.utcTimeZone) } == "2027-12-22")

        let post2 = """
        出欧洲鸡 12欧/季付 有效期至2027/03/15 剩余价值+50出
        """
        let parsed2 = VPSPostTextParser.parse(text: post2, referenceDate: refDate, calendar: Self.utcCalendar)
        #expect(parsed2.currency == .eur)
        #expect(parsed2.renewAmount == 12)
        #expect(parsed2.cycle == .quarterly)
        #expect(parsed2.premiumCNY == 50)
        #expect(parsed2.askingPriceCNY == nil)
        #expect(parsed2.expiryDate.map { VPSValueFormatter.formatDate($0, timeZone: Self.utcTimeZone) } == "2027-03-15")

        let post3 = """
        年付 199 元，2027年06月01日到期，原价出
        """
        let parsed3 = VPSPostTextParser.parse(text: post3, referenceDate: refDate, calendar: Self.utcCalendar)
        #expect(parsed3.currency == .cny)
        #expect(parsed3.renewAmount == 199)
        #expect(parsed3.cycle == .annual)
        #expect(parsed3.premiumCNY == 0)
        #expect(parsed3.expiryDate.map { VPSValueFormatter.formatDate($0, timeZone: Self.utcTimeZone) } == "2027-06-01")

        // 复杂干扰项：余额、剩余价值、Push 费、购买日期与相对日期
        let post4 = """
        [出] ClawCloud HK 2C4G 500G
        2025-12-01 购入，账户余额 $10，续费 36.9u/年，明年3月15日到期，剩余价值 220r，push费 15r，明盘 280r
        """
        let parsed4 = VPSPostTextParser.parse(text: post4, referenceDate: refDate, calendar: Self.utcCalendar)
        #expect(parsed4.currency == .usd)
        #expect(parsed4.renewAmount == 36.9)
        #expect(parsed4.cycle == .annual)
        #expect(parsed4.askingPriceCNY == 280)
        #expect(parsed4.pushFeeCNY == 15)
        #expect(parsed4.expiryDate.map { VPSValueFormatter.formatDate($0, timeZone: Self.utcTimeZone) } == "2027-03-15")
        #expect(parsed4.note == "ClawCloud HK 2C4G 500G")

        // 无年份月日与剩余天数识别
        let post5 = "续费 $29.9/年，12月22日到期，包push，剩余价值-20出"
        let parsed5 = VPSPostTextParser.parse(text: post5, referenceDate: refDate, calendar: Self.utcCalendar)
        #expect(parsed5.expiryDate.map { VPSValueFormatter.formatDate($0, timeZone: Self.utcTimeZone) } == "2026-12-22")
        #expect(parsed5.pushFeeCNY == 0)
        #expect(parsed5.premiumCNY == -20)
        #expect(parsed5.askingPriceCNY == nil)

        let post6 = "季付 9.9 刀，还剩 60 天，明盘 120"
        let parsed6 = VPSPostTextParser.parse(text: post6, referenceDate: refDate, calendar: Self.utcCalendar)
        #expect(parsed6.expiryDate.map { VPSValueFormatter.formatDate($0, timeZone: Self.utcTimeZone) } == "2027-02-01")
    }

    @Test func parsesAIJSONResponseAndMergesWithLocalFallback() {
        let refDate = Self.makeDate(2026, 12, 3)
        let prompt = VPSPostAIParser.buildPrompt(
            postText: "出瓦工鸡，明年3月到期",
            referenceDate: refDate,
            timeZone: Self.utcTimeZone
        )
        #expect(prompt.system.contains("2026-12-03"))
        #expect(prompt.user.contains("出瓦工鸡"))

        let rawAI = """
        <think>
        分析：续费是 36.9 美元年付，溢价 80 元，没有明盘总价。
        </think>
        ```json
        {
          "renewAmount": "36.90",
          "currency": "刀",
          "cycle": "年付",
          "expiryDate": null,
          "askingPriceCNY": null,
          "premiumCNY": 80,
          "pushFeeCNY": 10,
          "note": "搬瓦工 DC6"
        }
        ```
        """
        let aiParsed = VPSPostAIParser.parseAIResponse(rawAI, calendar: Self.utcCalendar)
        #expect(aiParsed != nil)
        #expect(aiParsed?.renewAmount == 36.9)
        #expect(aiParsed?.currency == .usd)
        #expect(aiParsed?.cycle == .annual)
        #expect(aiParsed?.premiumCNY == 80)
        #expect(aiParsed?.askingPriceCNY == nil)
        #expect(aiParsed?.pushFeeCNY == 10)
        #expect(aiParsed?.note == "搬瓦工 DC6")

        // 本地补齐 AI 未返回的 expiryDate，且本地误判的 askingPriceCNY 不覆盖 AI 的 premiumCNY
        let local = ParsedVPSPostInfo(
            renewAmount: 49.9,
            currency: .usd,
            cycle: .annual,
            expiryDate: Self.makeDate(2027, 8, 18),
            askingPriceCNY: 300,
            premiumCNY: nil,
            pushFeeCNY: nil,
            note: "旧备注"
        )
        let merged = VPSPostAIParser.merge(ai: aiParsed, local: local)
        #expect(merged.renewAmount == 36.9)
        #expect(merged.expiryDate == Self.makeDate(2027, 8, 18))
        #expect(merged.askingPriceCNY == nil)
        #expect(merged.premiumCNY == 80)
        #expect(merged.pushFeeCNY == 10)
        #expect(merged.note == "搬瓦工 DC6")
    }
}
