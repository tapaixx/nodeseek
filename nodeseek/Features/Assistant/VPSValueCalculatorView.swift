import SwiftUI
import UIKit

/// 悬浮 VPS 剩余价值计算器面板（对齐 vps.ss 算法与 NS 复制格式，支持看帖自动识别与发帖一键插入）。
struct VPSValueCalculatorView: View {
    @ObservedObject var sessionStore: AssistantSessionStore
    @ObservedObject var rateStore: VPSExchangeRateStore
    let pointOffset: CGFloat
    let onInsertToComposer: ((String) -> Bool)?
    let onRequestExpand: (() -> Void)?
    let onDismiss: () -> Void

    @State private var renewAmountText = "49.90"
    @State private var currency: VPSCurrency = .usd
    @State private var exchangeRateText = ""
    @State private var didManuallyEditRate = false
    @State private var cycle: VPSBillingCycle = .annual
    @State private var tradeDate = Date()
    @State private var expiryDate = Calendar.current.date(byAdding: .year, value: 1, to: Date()) ?? Date()
    @State private var mode: VPSCalculationMode = .byAskingPrice
    @State private var askingPriceText = ""
    @State private var premiumText = ""
    @State private var pushFeeText = ""
    @State private var extraFeeText = ""
    @State private var noteText = ""
    @State private var showAdvancedOptions = false
    @State private var exportFormat: VPSExportFormat = .vpsSSCard
    @State private var showExportPreview = false
    @State private var toastMessage: String?
    @State private var isExtractingWithAI = false
    @State private var aiExtractTask: Task<Void, Never>?
    @State private var pendingAIConsentContext: AssistantContextSnapshot?
    @State private var lastAutoFilledNote: String?
    @FocusState private var focusedField: InputField?

    private enum InputField: Hashable {
        case renew, rate, asking, premium, pushFee, extraFee, note
    }

    private var parsedRenewAmount: Double {
        parseDecimal(renewAmountText) ?? 0
    }

    private var parsedExchangeRate: Double {
        if currency == .cny { return 1.0 }
        return parseDecimal(exchangeRateText) ?? rateStore.rateToCNY(for: currency)
    }

    private var currentInput: VPSValueInput {
        VPSValueInput(
            renewAmount: parsedRenewAmount,
            currency: currency,
            exchangeRate: parsedExchangeRate,
            cycle: cycle,
            tradeDate: tradeDate,
            expiryDate: expiryDate,
            mode: mode,
            askingPriceCNY: parseDecimal(askingPriceText),
            premiumCNY: parseSignedDecimal(premiumText),
            pushFeeCNY: parseDecimal(pushFeeText) ?? 0,
            extraFeeCNY: parseDecimal(extraFeeText) ?? 0,
            note: noteText
        )
    }

    private var result: VPSValueResult {
        VPSValueCalculator.calculate(currentInput)
    }

    private var formattedExportText: String {
        VPSValueFormatter.format(result, style: exportFormat)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let postContext = sessionStore.currentPageContext, postContext.kind == .post {
                        postExtractBanner(postContext)
                    }

                    summaryHeroCard
                    basicParametersCard
                    datesCard
                    pricingCard
                    advancedFeesDisclosure
                    exportOptionsCard
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }

            Divider().opacity(0.6)
            bottomActionBar
        }
        .background(Color(UIColor.systemBackground))
        .overlay(alignment: .top) {
            if let toastMessage {
                Text(toastMessage)
                    .font(.app(basePointSize: 13, weight: .medium, pointOffset: pointOffset))
                    .foregroundColor(Color(UIColor.systemBackground))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.primary.opacity(0.88)))
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .onAppear {
            syncRateTextFromStore(force: exchangeRateText.isEmpty)
            rateStore.refreshIfNeeded()
        }
        .onDisappear {
            aiExtractTask?.cancel()
            aiExtractTask = nil
            isExtractingWithAI = false
        }
        .onChange(of: currency) { _ in
            didManuallyEditRate = false
            syncRateTextFromStore(force: true)
        }
        .onChange(of: rateStore.lastUpdatedAt) { _ in
            if !didManuallyEditRate {
                syncRateTextFromStore(force: true)
            }
        }
        .onChange(of: focusedField) { field in
            if field != nil {
                onRequestExpand?()
            }
        }
        .alert(
            ChatAssistantText.text("externalConfirm"),
            isPresented: Binding(
                get: { pendingAIConsentContext != nil },
                set: { if !$0 { pendingAIConsentContext = nil } }
            )
        ) {
            Button("仅本地识别", role: .cancel) {
                if let context = pendingAIConsentContext {
                    pendingAIConsentContext = nil
                    extractLocallyFromCurrentPost(context)
                }
            }
            Button(ChatAssistantText.text("confirmAndSend")) {
                if let context = pendingAIConsentContext {
                    pendingAIConsentContext = nil
                    sessionStore.confirmExternalEndpointConsent()
                    startAIExtraction(for: context)
                }
            }
        } message: {
            if let endpoint = sessionStore.apiConfiguration?.endpoint.absoluteString {
                Text(String(format: ChatAssistantText.text("externalChatConfirmBody"), locale: .current, endpoint))
            }
        }
    }

    // MARK: - 看帖自动识别条

    private func postExtractBanner(_ context: AssistantContextSnapshot) -> some View {
        let canUseAI = sessionStore.isReadyToSend
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: canUseAI ? "sparkles" : "wand.and.stars")
                    .font(.fixed(size: 13, weight: .semibold))
                    .foregroundColor(canUseAI ? .blue : .primary)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color(UIColor.tertiarySystemBackground)))

                VStack(alignment: .leading, spacing: 1) {
                    Text(context.shortTitle)
                        .font(.app(basePointSize: 13, weight: .semibold, pointOffset: pointOffset))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    if isExtractingWithAI {
                        Text("AI 正在解析续费、到期日与溢价…")
                            .font(.app(basePointSize: 11, pointOffset: pointOffset))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    focusedField = nil
                    aiExtractTask?.cancel()
                    aiExtractTask = nil
                    isExtractingWithAI = false
                    extractLocallyFromCurrentPost(context)
                } label: {
                    Text("本地识别")
                        .font(.app(basePointSize: 12, weight: .semibold, pointOffset: pointOffset))
                        .foregroundColor(canUseAI ? .primary : .white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(canUseAI ? Color(UIColor.tertiarySystemBackground) : Color.blue)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("vps-calc-extract-local-button")

                if canUseAI {
                    Button {
                        focusedField = nil
                        if isExtractingWithAI {
                            aiExtractTask?.cancel()
                            aiExtractTask = nil
                            isExtractingWithAI = false
                        } else {
                            extractWithAIFromCurrentPost(context)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if isExtractingWithAI {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                                Text("识别中")
                            } else {
                                Image(systemName: "sparkles")
                                    .font(.fixed(size: 11, weight: .semibold))
                                Text("AI 识别")
                            }
                        }
                        .font(.app(basePointSize: 12, weight: .semibold, pointOffset: pointOffset))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.blue)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("vps-calc-extract-post-button")
                }
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(UIColor.secondarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(UIColor.separator).opacity(0.35), lineWidth: 0.5)
        )
    }

    // MARK: - 顶部结果总览卡

    private var summaryHeroCard: some View {
        HStack(spacing: 0) {
            Capsule()
                .fill(heroAccentColor)
                .frame(width: 3.5)
                .padding(.vertical, 12)
                .padding(.leading, 4)

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("剩余价值")
                            .font(.app(basePointSize: 12, weight: .medium, pointOffset: pointOffset))
                            .foregroundColor(.secondary)
                        Text("¥ \(VPSValueFormatter.formatAmount(result.remainingValueCNY))")
                            .font(.app(basePointSize: 26, weight: .bold, pointOffset: pointOffset))
                            .monospacedDigit()
                            .foregroundColor(.primary)
                            .accessibilityIdentifier("vps-calc-remaining-value")
                        if currency != .cny {
                            Text("≈ \(VPSValueFormatter.formatAmount(result.remainingValueOriginal)) \(currency.rawValue)")
                                .font(.app(basePointSize: 12, pointOffset: pointOffset))
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                        }
                    }

                    Spacer(minLength: 8)

                    VStack(alignment: .trailing, spacing: 4) {
                        Text(result.premiumCNY < -0.005 ? "卖家折价" : "卖家溢价")
                            .font(.app(basePointSize: 12, weight: .medium, pointOffset: pointOffset))
                            .foregroundColor(.secondary)
                        Text(VPSValueFormatter.formatSignedCNY(result.premiumCNY))
                            .font(.app(basePointSize: 18, weight: .bold, pointOffset: pointOffset))
                            .monospacedDigit()
                            .foregroundColor(premiumColor)
                            .accessibilityIdentifier("vps-calc-premium-value")
                        if let rate = result.premiumRatePercent, abs(result.premiumCNY) >= 0.005 {
                            let sign = rate > 0 ? "+" : ""
                            Text("\(sign)\(VPSValueFormatter.formatPlainNumber(rate, decimals: 1))%")
                                .font(.app(basePointSize: 11, weight: .semibold, pointOffset: pointOffset))
                                .monospacedDigit()
                                .foregroundColor(premiumColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(Capsule().fill(premiumColor.opacity(0.15)))
                        } else {
                            Text("原剩余价值")
                                .font(.app(basePointSize: 11, weight: .medium, pointOffset: pointOffset))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(Capsule().fill(Color(UIColor.tertiarySystemBackground)))
                        }
                    }
                }

                // 剩余天数进度条
                VStack(alignment: .leading, spacing: 5) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color(UIColor.tertiarySystemFill))
                            Capsule()
                                .fill(progressGradient)
                                .frame(width: max(0, geo.size.width * CGFloat(result.remainingPercent / 100.0)))
                        }
                    }
                    .frame(height: 5.5)

                    HStack {
                        Text(result.isExpired
                             ? "已到期"
                             : "剩余 \(result.remainingDays) 天 / \(result.cycleDays) 天 · \(VPSValueFormatter.formatPlainNumber(result.remainingPercent, decimals: 1))%")
                            .font(.app(basePointSize: 11, weight: .medium, pointOffset: pointOffset))
                            .monospacedDigit()
                            .foregroundColor(result.isExpired ? .red : .secondary)
                        Spacer()
                    }
                }

                Divider().opacity(0.45)

                if currency != .cny && parsedRenewAmount > 0 {
                    VStack(spacing: 10) {
                        HStack(spacing: 12) {
                            metricBadge(
                                title: "实付卖家",
                                value: "¥ \(VPSValueFormatter.formatAmount(result.sellerPayableCNY))"
                            )
                            metricBadge(
                                title: "买家总支出",
                                value: "¥ \(VPSValueFormatter.formatAmount(result.buyerTotalCNY))"
                            )
                        }
                        HStack(spacing: 12) {
                            metricBadge(
                                title: "综合日均",
                                value: result.dailyCostCNY.map { "¥\(VPSValueFormatter.formatPlainNumber($0, decimals: 3))/天" } ?? "--"
                            )
                            metricBadge(
                                title: "续费折合",
                                value: "¥ \(VPSValueFormatter.formatAmount(result.renewPriceCNY))/\(cycle.title)"
                            )
                            .accessibilityIdentifier("vps-calc-hero-renew-cny")
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        metricBadge(
                            title: "实付卖家",
                            value: "¥ \(VPSValueFormatter.formatAmount(result.sellerPayableCNY))"
                        )
                        metricBadge(
                            title: "买家总支出",
                            value: "¥ \(VPSValueFormatter.formatAmount(result.buyerTotalCNY))"
                        )
                        metricBadge(
                            title: "综合日均",
                            value: result.dailyCostCNY.map { "¥\(VPSValueFormatter.formatPlainNumber($0, decimals: 3))/天" } ?? "--"
                        )
                    }
                }
            }
            .padding(.leading, 11)
            .padding(.trailing, 14)
            .padding(.vertical, 14)
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(UIColor.secondarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color(UIColor.separator).opacity(0.35), lineWidth: 0.5)
        )
    }

    private var heroAccentColor: Color {
        if result.isExpired { return .red }
        if result.premiumCNY > 0.005 { return .orange }
        if result.premiumCNY < -0.005 { return .green }
        return .blue
    }

    private var progressGradient: LinearGradient {
        if result.isExpired {
            return LinearGradient(colors: [.red, .red.opacity(0.7)], startPoint: .leading, endPoint: .trailing)
        }
        if result.premiumCNY > 0.005 {
            return LinearGradient(colors: [.orange, .blue], startPoint: .leading, endPoint: .trailing)
        }
        if result.premiumCNY < -0.005 {
            return LinearGradient(colors: [.green, .teal], startPoint: .leading, endPoint: .trailing)
        }
        return LinearGradient(colors: [.blue, .teal], startPoint: .leading, endPoint: .trailing)
    }

    private var premiumColor: Color {
        if result.premiumCNY > 0.005 { return .orange }
        if result.premiumCNY < -0.005 { return .green }
        return .primary
    }

    private func metricBadge(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.app(basePointSize: 11, pointOffset: pointOffset))
                .foregroundColor(.secondary)
            Text(value)
                .font(.app(basePointSize: 14, weight: .semibold, pointOffset: pointOffset))
                .monospacedDigit()
                .foregroundColor(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 续费金额、币种、周期与汇率

    private var basicParametersCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("续费金额")
                            .font(.app(basePointSize: 12, weight: .medium, pointOffset: pointOffset))
                            .foregroundColor(.secondary)
                        if currency != .cny && parsedRenewAmount > 0 {
                            Text("≈ ¥ \(VPSValueFormatter.formatAmount(result.renewPriceCNY))")
                                .font(.app(basePointSize: 11, weight: .medium, pointOffset: pointOffset))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .accessibilityIdentifier("vps-calc-renew-cny")
                        }
                    }
                    HStack(spacing: 6) {
                        Text(currency.symbol)
                            .font(.app(basePointSize: 15, weight: .semibold, pointOffset: pointOffset))
                            .foregroundColor(.secondary)
                        TextField("49.90", text: $renewAmountText)
                            .font(.app(basePointSize: 16, weight: .semibold, pointOffset: pointOffset))
                            .keyboardType(.decimalPad)
                            .focused($focusedField, equals: .renew)
                            .accessibilityIdentifier("vps-calc-renew-input")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(UIColor.tertiarySystemBackground))
                    )
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("币种")
                        .font(.app(basePointSize: 12, weight: .medium, pointOffset: pointOffset))
                        .foregroundColor(.secondary)
                    Menu {
                        ForEach(VPSCurrency.allCases) { item in
                            Button {
                                currency = item
                            } label: {
                                if item == currency {
                                    Label(item.displayName, systemImage: "checkmark")
                                } else {
                                    Text(item.displayName)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(currency.rawValue)
                                .font(.app(basePointSize: 15, weight: .semibold, pointOffset: pointOffset))
                                .foregroundColor(.primary)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.fixed(size: 11, weight: .medium))
                                .foregroundColor(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(UIColor.tertiarySystemBackground))
                        )
                    }
                }
            }

            // 周期横向快选
            VStack(alignment: .leading, spacing: 6) {
                Text("付款周期")
                    .font(.app(basePointSize: 12, weight: .medium, pointOffset: pointOffset))
                    .foregroundColor(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(VPSBillingCycle.allCases) { option in
                            let selected = option == cycle
                            Button {
                                cycle = option
                            } label: {
                                Text(option.title)
                                    .font(.app(basePointSize: 12, weight: selected ? .semibold : .regular, pointOffset: pointOffset))
                                    .foregroundColor(selected ? Color(UIColor.systemBackground) : .primary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        Capsule().fill(selected ? Color.primary : Color(UIColor.tertiarySystemBackground))
                                    )
                            }
                        }
                    }
                }
            }

            if currency != .cny {
                HStack(spacing: 8) {
                    Text("汇率 1 \(currency.rawValue) =")
                        .font(.app(basePointSize: 13, pointOffset: pointOffset))
                        .foregroundColor(.secondary)
                    TextField("7.25", text: $exchangeRateText)
                        .font(.app(basePointSize: 14, weight: .semibold, pointOffset: pointOffset))
                        .keyboardType(.decimalPad)
                        .focused($focusedField, equals: .rate)
                        .onChange(of: exchangeRateText) { _ in
                            if focusedField == .rate {
                                didManuallyEditRate = true
                            }
                        }
                        .frame(width: 76)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(UIColor.tertiarySystemBackground))
                        )
                    Text("CNY")
                        .font(.app(basePointSize: 12, pointOffset: pointOffset))
                        .foregroundColor(.secondary)
                    Spacer()
                    Button {
                        didManuallyEditRate = false
                        rateStore.refreshIfNeeded(force: true)
                    } label: {
                        HStack(spacing: 4) {
                            if rateStore.isRefreshing {
                                ProgressView().scaleEffect(0.7)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.fixed(size: 11, weight: .medium))
                            }
                            Text(rateStore.isLiveRate ? "实时" : "参考")
                                .font(.app(basePointSize: 11, pointOffset: pointOffset))
                        }
                        .foregroundColor(.secondary)
                    }
                    .disabled(rateStore.isRefreshing)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(UIColor.secondarySystemBackground))
        )
    }

    // MARK: - 交易日期与到期日期

    private var datesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("交易日期")
                    .font(.app(basePointSize: 13, weight: .medium, pointOffset: pointOffset))
                    .foregroundColor(.primary)
                Spacer()
                DatePicker("", selection: $tradeDate, displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.compact)
            }

            Divider().opacity(0.5)

            HStack {
                Text("到期日期")
                    .font(.app(basePointSize: 13, weight: .medium, pointOffset: pointOffset))
                    .foregroundColor(.primary)
                Spacer()
                DatePicker("", selection: $expiryDate, displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.compact)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach([(1, "+1月"), (3, "+3月"), (6, "+半年"), (12, "+1年"), (24, "+2年")], id: \.0) { months, label in
                        Button(label) {
                            if let next = Calendar.current.date(byAdding: .month, value: months, to: tradeDate) {
                                expiryDate = next
                            }
                        }
                        .font(.app(basePointSize: 11, weight: .medium, pointOffset: pointOffset))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color(UIColor.tertiarySystemBackground)))
                    }
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(UIColor.secondarySystemBackground))
        )
    }

    // MARK: - 双向定价（明盘售价 <-> 溢价/折价）

    private var pricingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("计算模式", selection: $mode) {
                Text("算溢价（填明盘价）").tag(VPSCalculationMode.byAskingPrice)
                Text("算售价（填溢价）").tag(VPSCalculationMode.byPremium)
            }
            .pickerStyle(.segmented)

            if mode == .byAskingPrice {
                HStack(spacing: 8) {
                    Text("明盘售价")
                        .font(.app(basePointSize: 13, weight: .medium, pointOffset: pointOffset))
                        .foregroundColor(.primary)
                    Spacer()
                    HStack(spacing: 4) {
                        Text("¥")
                            .font(.app(basePointSize: 14, weight: .semibold, pointOffset: pointOffset))
                            .foregroundColor(.secondary)
                        TextField("留空按原剩余价值", text: $askingPriceText)
                            .font(.app(basePointSize: 15, weight: .semibold, pointOffset: pointOffset))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .asking)
                            .frame(width: 140)
                            .accessibilityIdentifier("vps-calc-asking-input")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color(UIColor.tertiarySystemBackground))
                    )
                }
            } else {
                HStack(spacing: 8) {
                    Text("期望溢价")
                        .font(.app(basePointSize: 13, weight: .medium, pointOffset: pointOffset))
                        .foregroundColor(.primary)
                    Spacer()
                    HStack(spacing: 4) {
                        Text("¥")
                            .font(.app(basePointSize: 14, weight: .semibold, pointOffset: pointOffset))
                            .foregroundColor(.secondary)
                        TextField("正数溢价 / 负数折价", text: $premiumText)
                            .font(.app(basePointSize: 15, weight: .semibold, pointOffset: pointOffset))
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .premium)
                            .frame(width: 140)
                            .accessibilityIdentifier("vps-calc-premium-input")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color(UIColor.tertiarySystemBackground))
                    )
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach([-50, -20, 0, 50, 100, 200, 500], id: \.self) { delta in
                            let label = delta == 0 ? "平价" : (delta > 0 ? "+\(delta)" : "\(delta)")
                            Button(label) {
                                premiumText = delta == 0 ? "0" : "\(delta)"
                            }
                            .font(.app(basePointSize: 11, weight: .medium, pointOffset: pointOffset))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color(UIColor.tertiarySystemBackground)))
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(UIColor.secondarySystemBackground))
        )
    }

    // MARK: - 可选附加费用与备注

    private var advancedFeesDisclosure: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showAdvancedOptions.toggle()
                }
            } label: {
                HStack {
                    Text("附加费用与备注（Push 费 / 手续费 / 配置）")
                        .font(.app(basePointSize: 12, weight: .medium, pointOffset: pointOffset))
                        .foregroundColor(.secondary)
                    Spacer()
                    Image(systemName: showAdvancedOptions ? "chevron.up" : "chevron.down")
                        .font(.fixed(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                }
            }

            if showAdvancedOptions {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Push / 过户费 (¥)")
                            .font(.app(basePointSize: 11, pointOffset: pointOffset))
                            .foregroundColor(.secondary)
                        TextField("0", text: $pushFeeText)
                            .font(.app(basePointSize: 14, pointOffset: pointOffset))
                            .keyboardType(.decimalPad)
                            .focused($focusedField, equals: .pushFee)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(UIColor.tertiarySystemBackground)))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("中介 / 手续费 (¥)")
                            .font(.app(basePointSize: 11, pointOffset: pointOffset))
                            .foregroundColor(.secondary)
                        TextField("0", text: $extraFeeText)
                            .font(.app(basePointSize: 14, pointOffset: pointOffset))
                            .keyboardType(.decimalPad)
                            .focused($focusedField, equals: .extraFee)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(UIColor.tertiarySystemBackground)))
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("机器备注（可选，会显示在复制标题中）")
                        .font(.app(basePointSize: 11, pointOffset: pointOffset))
                        .foregroundColor(.secondary)
                    TextField("如 DMIT LAX.EB · 带原邮", text: $noteText)
                        .font(.app(basePointSize: 14, pointOffset: pointOffset))
                        .focused($focusedField, equals: .note)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(UIColor.tertiarySystemBackground)))
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(UIColor.secondarySystemBackground))
        )
    }

    // MARK: - NS 格式选择与预览

    private var exportOptionsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("复制 / 插入格式")
                    .font(.app(basePointSize: 12, weight: .medium, pointOffset: pointOffset))
                    .foregroundColor(.secondary)
                Spacer()
                Button(showExportPreview ? "收起预览" : "预览文案") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showExportPreview.toggle()
                    }
                }
                .font(.app(basePointSize: 12, weight: .medium, pointOffset: pointOffset))
                .foregroundColor(.primary)
            }

            Picker("输出格式", selection: $exportFormat) {
                ForEach(VPSExportFormat.allCases, id: \.self) { style in
                    Text(style.title).tag(style)
                }
            }
            .pickerStyle(.segmented)

            if showExportPreview {
                Text(formattedExportText)
                    .font(.fixed(size: 12))
                    .foregroundColor(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(UIColor.tertiarySystemBackground))
                    )
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(UIColor.secondarySystemBackground))
        )
    }

    // MARK: - 底部操作条

    private var bottomActionBar: some View {
        HStack(spacing: 10) {
            Button {
                focusedField = nil
                UIPasteboard.general.string = formattedExportText
                showToast("已复制 \(exportFormat.title)")
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "doc.on.doc")
                        .font(.fixed(size: 13, weight: .semibold))
                    Text("复制 NS 格式")
                        .font(.app(basePointSize: 14, weight: .semibold, pointOffset: pointOffset))
                }
                .foregroundColor(hasInsertTarget ? .primary : .white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(hasInsertTarget ? Color(UIColor.secondarySystemBackground) : Color.blue)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(hasInsertTarget ? Color(UIColor.separator).opacity(0.35) : .clear, lineWidth: 0.5)
                )
            }
            .accessibilityIdentifier("vps-calc-copy-button")

            if let onInsertToComposer {
                Button {
                    focusedField = nil
                    if onInsertToComposer(formattedExportText) {
                        onDismiss()
                    } else {
                        UIPasteboard.general.string = formattedExportText
                        showToast("已复制到剪贴板")
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "text.insert")
                            .font(.fixed(size: 13, weight: .semibold))
                        Text("插入发帖正文")
                            .font(.app(basePointSize: 14, weight: .semibold, pointOffset: pointOffset))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.blue)
                    )
                }
                .accessibilityIdentifier("vps-calc-insert-composer-button")
            } else if sessionStore.canApplyDraftToCurrentPage {
                Button {
                    focusedField = nil
                    if sessionStore.applyDraftToCurrentPage(formattedExportText) {
                        showToast("已加入当前帖子回复草稿")
                    } else {
                        showToast("当前无法写入回复草稿")
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.and.pencil")
                            .font(.fixed(size: 13, weight: .semibold))
                        Text("填入回复草稿")
                            .font(.app(basePointSize: 14, weight: .semibold, pointOffset: pointOffset))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.blue)
                    )
                }
                .accessibilityIdentifier("vps-calc-insert-reply-button")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var hasInsertTarget: Bool {
        onInsertToComposer != nil || sessionStore.canApplyDraftToCurrentPage
    }

    // MARK: - Helpers

    private func syncRateTextFromStore(force: Bool) {
        guard currency != .cny else {
            exchangeRateText = "1"
            return
        }
        guard force || !didManuallyEditRate else { return }
        let rate = rateStore.rateToCNY(for: currency)
        let decimals = rate < 0.5 ? 4 : 3
        exchangeRateText = VPSValueFormatter.formatPlainNumber(rate, decimals: decimals)
    }

    private func buildPostExtractSourceText(_ context: AssistantContextSnapshot) -> String {
        ([context.title] + context.messages.prefix(4).map(\.text)).joined(separator: "\n")
    }

    private func extractWithAIFromCurrentPost(_ context: AssistantContextSnapshot) {
        guard sessionStore.isReadyToSend else {
            extractLocallyFromCurrentPost(context)
            return
        }
        if sessionStore.needsExternalConsent {
            pendingAIConsentContext = context
            return
        }
        startAIExtraction(for: context)
    }

    private func extractLocallyFromCurrentPost(_ context: AssistantContextSnapshot) {
        let combined = buildPostExtractSourceText(context)
        let local = VPSPostTextParser.parse(text: combined, referenceDate: tradeDate)
        applyParsedPostInfo(local, sourcePrefix: "本地已识别")
    }

    private func startAIExtraction(for context: AssistantContextSnapshot) {
        aiExtractTask?.cancel()
        let combined = buildPostExtractSourceText(context)
        let referenceDate = tradeDate
        let localFallback = VPSPostTextParser.parse(text: combined, referenceDate: referenceDate)
        let prompt = VPSPostAIParser.buildPrompt(postText: combined, referenceDate: referenceDate)

        isExtractingWithAI = true
        aiExtractTask = Task { @MainActor in
            defer {
                isExtractingWithAI = false
                aiExtractTask = nil
            }
            do {
                let rawReply = try await sessionStore.runOneShotCompletion(
                    systemPrompt: prompt.system,
                    userPrompt: prompt.user,
                    maxTokens: 360
                )
                try Task.checkCancellation()
                let aiParsed = VPSPostAIParser.parseAIResponse(rawReply)
                if let aiParsed, aiParsed.hasAnyField {
                    let merged = VPSPostAIParser.merge(ai: aiParsed, local: localFallback)
                    applyParsedPostInfo(merged, sourcePrefix: "AI 已识别")
                } else if localFallback.hasAnyField {
                    applyParsedPostInfo(localFallback, sourcePrefix: "AI 未命中，本地已识别")
                } else {
                    showToast("未在当前帖子中识别到明确价格或到期日")
                }
            } catch is CancellationError {
                return
            } catch {
                if localFallback.hasAnyField {
                    applyParsedPostInfo(localFallback, sourcePrefix: "AI 暂不可用，本地已识别")
                } else {
                    showToast("识别失败，未找到明确价格或到期日")
                }
            }
        }
    }

    private func applyParsedPostInfo(_ parsed: ParsedVPSPostInfo, sourcePrefix: String) {
        guard parsed.hasAnyField else {
            showToast("未在当前帖子中识别到明确价格或到期日")
            return
        }

        var matched: [String] = []
        if let detectedCurrency = parsed.currency {
            currency = detectedCurrency
            didManuallyEditRate = false
            syncRateTextFromStore(force: true)
        }
        if let amount = parsed.renewAmount {
            renewAmountText = VPSValueFormatter.formatPlainNumber(amount, decimals: 2)
            matched.append("续费价")
        }
        if let detectedCycle = parsed.cycle {
            cycle = detectedCycle
            matched.append(detectedCycle.title)
        }
        if let expiry = parsed.expiryDate {
            expiryDate = expiry
            matched.append("到期日")
        }
        if let asking = parsed.askingPriceCNY {
            mode = .byAskingPrice
            askingPriceText = VPSValueFormatter.formatPlainNumber(asking, decimals: 2)
            premiumText = ""
            matched.append("明盘价")
        } else if let premium = parsed.premiumCNY {
            mode = .byPremium
            premiumText = VPSValueFormatter.formatPlainNumber(premium, decimals: 0)
            askingPriceText = ""
            matched.append(premium < 0 ? "折价" : "溢价")
        }
        if let pushFee = parsed.pushFeeCNY {
            if pushFee > 0 {
                pushFeeText = VPSValueFormatter.formatPlainNumber(pushFee, decimals: 2)
                showAdvancedOptions = true
                matched.append("Push费")
            } else {
                pushFeeText = ""
            }
        }
        if let extractedNote = parsed.note,
           noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || noteText == lastAutoFilledNote {
            noteText = extractedNote
            lastAutoFilledNote = extractedNote
        }

        showToast("\(sourcePrefix)：\(matched.joined(separator: "、"))")
    }

    private func parseDecimal(_ raw: String) -> Double? {
        let cleaned = raw
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let value = Double(cleaned), value.isFinite else { return nil }
        return value
    }

    private func parseSignedDecimal(_ raw: String) -> Double? {
        let cleaned = raw
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "＋", with: "+")
            .replacingOccurrences(of: "－", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let value = Double(cleaned), value.isFinite else { return nil }
        return value
    }

    private func showToast(_ message: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            toastMessage = message
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if toastMessage == message {
                withAnimation(.easeInOut(duration: 0.2)) {
                    toastMessage = nil
                }
            }
        }
    }
}
