import Foundation
import Combine

/// 实时汇率管理：拉取公开汇率接口并本地缓存 6 小时，断网时自动降级到缓存或内置参考汇率。
@MainActor
final class VPSExchangeRateStore: ObservableObject {
    static let shared = VPSExchangeRateStore()

    private struct CachedSnapshot: Codable {
        let ratesToCNY: [String: Double]
        let updatedAt: Date
    }

    private struct OpenERResponse: Decodable {
        let result: String?
        let rates: [String: Double]?
    }

    private struct FrankfurterResponse: Decodable {
        let rates: [String: Double]?
    }

    @Published private(set) var ratesToCNY: [VPSCurrency: Double] = [:]
    @Published private(set) var lastUpdatedAt: Date?
    @Published private(set) var isRefreshing = false
    @Published private(set) var isLiveRate = false

    private let defaults: UserDefaults
    private let cacheKey = "vps.value.exchangeRates.v1"
    private let ttl: TimeInterval = 6 * 3600

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        loadCache()
    }

    func rateToCNY(for currency: VPSCurrency) -> Double {
        if currency == .cny { return 1.0 }
        if let live = ratesToCNY[currency], live > 0 {
            return live
        }
        return currency.fallbackRateToCNY
    }

    func refreshIfNeeded(force: Bool = false) {
        guard !isRefreshing else { return }
        if !force, let lastUpdatedAt, Date().timeIntervalSince(lastUpdatedAt) < ttl, !ratesToCNY.isEmpty {
            return
        }
        isRefreshing = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isRefreshing = false }
            if let fetched = await Self.fetchRatesToCNY() {
                self.ratesToCNY = fetched
                self.lastUpdatedAt = Date()
                self.isLiveRate = true
                self.saveCache(rates: fetched, updatedAt: Date())
            }
        }
    }

    private func loadCache() {
        guard let data = defaults.data(forKey: cacheKey),
              let snapshot = try? JSONDecoder().decode(CachedSnapshot.self, from: data) else {
            return
        }
        var mapped: [VPSCurrency: Double] = [:]
        for (code, value) in snapshot.ratesToCNY where value > 0 {
            if let currency = VPSCurrency(rawValue: code) {
                mapped[currency] = value
            }
        }
        if !mapped.isEmpty {
            ratesToCNY = mapped
            lastUpdatedAt = snapshot.updatedAt
            isLiveRate = true
        }
    }

    private func saveCache(rates: [VPSCurrency: Double], updatedAt: Date) {
        var raw: [String: Double] = [:]
        for (currency, value) in rates {
            raw[currency.rawValue] = value
        }
        let snapshot = CachedSnapshot(ratesToCNY: raw, updatedAt: updatedAt)
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: cacheKey)
        }
    }

    private nonisolated static func fetchRatesToCNY() async -> [VPSCurrency: Double]? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        // 主源：open.er-api.com（含 TWD/HKD/SGD/CAD/AUD/JPY/EUR/GBP/USD）
        if let url = URL(string: "https://open.er-api.com/v6/latest/CNY"),
           let (data, response) = try? await session.data(from: url),
           let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
           let decoded = try? JSONDecoder().decode(OpenERResponse.self, from: data),
           let rates = decoded.rates {
            let parsed = invertCNYRates(rates)
            if !parsed.isEmpty { return parsed }
        }

        // 备源：Frankfurter（欧洲央行数据源）
        if let url = URL(string: "https://api.frankfurter.app/latest?from=CNY"),
           let (data, response) = try? await session.data(from: url),
           let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
           let decoded = try? JSONDecoder().decode(FrankfurterResponse.self, from: data),
           let rates = decoded.rates {
            let parsed = invertCNYRates(rates)
            if !parsed.isEmpty { return parsed }
        }

        return nil
    }

    private nonisolated static func invertCNYRates(_ cnyToOther: [String: Double]) -> [VPSCurrency: Double] {
        var result: [VPSCurrency: Double] = [.cny: 1.0]
        for currency in VPSCurrency.allCases where currency != .cny {
            if let perCNY = cnyToOther[currency.rawValue], perCNY > 0 {
                result[currency] = 1.0 / perCNY
            }
        }
        return result.count > 1 ? result : [:]
    }
}
