import Foundation

/// 帖子楼层展示的作者摘要信息（等级与注册时间）。
nonisolated struct PostAuthorProfileMeta: Codable, Equatable, Sendable {
    let uid: Int
    let rank: Int?
    let createdAt: Date?
    let fetchedAt: Date

    var rankBadgeText: String? {
        rank.map { "Lv\($0)" }
    }

    func joinDateText(timeZone: TimeZone = .current) -> String? {
        createdAt.map { "\(Self.formatJoinDate($0, timeZone: timeZone)) 注册" }
    }

    /// 紧凑小字摘要，例如「Lv4 · 2023-05-12 注册」。
    func displayText(timeZone: TimeZone = .current) -> String? {
        var parts: [String] = []
        if let rankBadgeText {
            parts.append(rankBadgeText)
        }
        if let join = joinDateText(timeZone: timeZone) {
            parts.append(join)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func formatJoinDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// 从作者主页链接（`/space/<uid>`）或头像链接（`/avatar/<uid>.png`）中提取数字 UID。
    static func memberID(from profileURL: URL?, avatarURL: URL? = nil) -> Int? {
        if let profileURL, let uid = extractNumericID(from: profileURL.path, prefix: "/space/") {
            return uid
        }
        if let avatarURL, let uid = extractNumericID(from: avatarURL.path, prefix: "/avatar/") {
            return uid
        }
        return nil
    }

    static func parseCreatedAt(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(trimmed) {
            return date
        }
        if let date = try? Date.ISO8601FormatStyle().parse(trimmed) {
            return date
        }
        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"] {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) {
                return date
            }
        }
        return nil
    }

    private static func extractNumericID(from path: String, prefix: String) -> Int? {
        guard let range = path.range(of: prefix, options: .caseInsensitive) else { return nil }
        let rest = path[range.upperBound...]
        let digits = rest.prefix(while: { $0.isNumber })
        guard !digits.isEmpty, let uid = Int(digits), uid > 0 else { return nil }
        return uid
    }
}

/// 帖子作者等级与注册时间本地缓存与限流拉取器（复用 `/api/account/getInfo/<uid>`）。
@MainActor
final class PostAuthorProfileMetaStore {
    static let shared = PostAuthorProfileMetaStore()
    static let didUpdateNotification = Notification.Name("PostAuthorProfileMetaStore.didUpdate")
    static let updatedUIDUserInfoKey = "uid"

    typealias Loader = @MainActor (Int, URL) async throws -> PostAuthorProfileMeta?

    private static let cacheKey = "nodeseek.post-author-profile-meta.v1"
    private static let cacheTTL: TimeInterval = 24 * 60 * 60
    private static let failureCooldown: TimeInterval = 5 * 60
    private static let rateLimitPause: TimeInterval = 2 * 60
    private static let maxEntries = 300
    private static let maxConcurrentRequests = 3

    private let defaults: UserDefaults
    private let baseURL: URL
    private let session: URLSession
    private let cookieSession: NodeSeekCookieSessionManaging?
    private let customLoader: Loader?
    private let disableAutoNetworkInTests: Bool

    private var entries: [Int: PostAuthorProfileMeta] = [:]
    private var inFlightUIDs: Set<Int> = []
    private var pendingQueue: [(uid: Int, referer: URL)] = []
    private var activeCount = 0
    private var failedAt: [Int: Date] = [:]
    private var rateLimitedUntil: Date?
    private var saveWorkItem: DispatchWorkItem?

    convenience init() {
        self.init(
            defaults: .standard,
            baseURL: NodeSeekSite.baseURL,
            session: .shared,
            cookieSession: NodeSeekCookieSession(),
            loader: nil,
            disableAutoNetworkInTests: true
        )
    }

    init(
        defaults: UserDefaults = .standard,
        baseURL: URL = NodeSeekSite.baseURL,
        session: URLSession = .shared,
        cookieSession: NodeSeekCookieSessionManaging? = nil,
        loader: Loader? = nil,
        disableAutoNetworkInTests: Bool = false
    ) {
        self.defaults = defaults
        self.baseURL = baseURL
        self.session = session
        self.cookieSession = cookieSession
        self.customLoader = loader
        self.disableAutoNetworkInTests = disableAutoNetworkInTests
        loadCache()
    }

    func cachedMeta(for uid: Int, now: Date = Date()) -> PostAuthorProfileMeta? {
        guard let meta = entries[uid] else { return nil }
        guard now.timeIntervalSince(meta.fetchedAt) < Self.cacheTTL else {
            entries.removeValue(forKey: uid)
            return nil
        }
        return meta
    }

    func store(_ meta: PostAuthorProfileMeta) {
        let changed = entries[meta.uid]?.rank != meta.rank || entries[meta.uid]?.createdAt != meta.createdAt
        entries[meta.uid] = meta
        failedAt.removeValue(forKey: meta.uid)
        pruneIfNeeded()
        schedulePersist()
        if changed {
            NotificationCenter.default.post(
                name: Self.didUpdateNotification,
                object: self,
                userInfo: [Self.updatedUIDUserInfoKey: meta.uid]
            )
        }
    }

    func prefetchIfNeeded(uid: Int, referer: URL, now: Date = Date()) {
        guard uid > 0 else { return }
        if customLoader == nil && disableAutoNetworkInTests && Self.isRunningUnitTests {
            return
        }
        if cachedMeta(for: uid, now: now) != nil { return }
        if inFlightUIDs.contains(uid) { return }
        if let pausedUntil = rateLimitedUntil, now < pausedUntil { return }
        if let lastFailure = failedAt[uid], now.timeIntervalSince(lastFailure) < Self.failureCooldown {
            return
        }
        if pendingQueue.contains(where: { $0.uid == uid }) { return }
        pendingQueue.append((uid: uid, referer: referer))
        drainQueue()
    }

    func clearCache() {
        entries.removeAll()
        failedAt.removeAll()
        rateLimitedUntil = nil
        pendingQueue.removeAll()
        defaults.removeObject(forKey: Self.cacheKey)
    }

    // MARK: - Private

    private static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private func drainQueue() {
        while activeCount < Self.maxConcurrentRequests, !pendingQueue.isEmpty {
            if let pausedUntil = rateLimitedUntil, Date() < pausedUntil {
                pendingQueue.removeAll()
                return
            }
            let next = pendingQueue.removeFirst()
            guard cachedMeta(for: next.uid) == nil, !inFlightUIDs.contains(next.uid) else { continue }
            inFlightUIDs.insert(next.uid)
            activeCount += 1
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    self.inFlightUIDs.remove(next.uid)
                    self.activeCount = max(0, self.activeCount - 1)
                    self.drainQueue()
                }
                do {
                    let meta: PostAuthorProfileMeta?
                    if let customLoader = self.customLoader {
                        meta = try await customLoader(next.uid, next.referer)
                    } else {
                        meta = try await self.fetchRemote(uid: next.uid, referer: next.referer)
                    }
                    if let meta, meta.displayText() != nil {
                        self.store(meta)
                    } else {
                        self.failedAt[next.uid] = Date()
                    }
                } catch is RateLimitError {
                    self.rateLimitedUntil = Date().addingTimeInterval(Self.rateLimitPause)
                    self.pendingQueue.removeAll()
                } catch {
                    self.failedAt[next.uid] = Date()
                }
            }
        }
    }

    private struct RateLimitError: Error {}

    private func fetchRemote(uid: Int, referer: URL) async throws -> PostAuthorProfileMeta? {
        await cookieSession?.prepareHTTPLoad()
        let url = baseURL.appendingPathComponent("api/account/getInfo/\(uid)")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        WebRequestFingerprint.applyJSONHeaders(to: &request, referer: referer)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        if http.statusCode == 403 || http.statusCode == 429 {
            throw RateLimitError()
        }
        guard (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let decoded = try JSONDecoder().decode(InfoResponse.self, from: data)
        guard decoded.success, let detail = decoded.detail else { return nil }
        return PostAuthorProfileMeta(
            uid: uid,
            rank: detail.rank,
            createdAt: PostAuthorProfileMeta.parseCreatedAt(detail.createdAt),
            fetchedAt: Date()
        )
    }

    private func pruneIfNeeded() {
        guard entries.count > Self.maxEntries else { return }
        let sorted = entries.values.sorted { $0.fetchedAt > $1.fetchedAt }.prefix(Self.maxEntries)
        entries = Dictionary(uniqueKeysWithValues: sorted.map { ($0.uid, $0) })
    }

    private func loadCache() {
        guard let data = defaults.data(forKey: Self.cacheKey),
              let decoded = try? JSONDecoder().decode([PostAuthorProfileMeta].self, from: data) else {
            return
        }
        let now = Date()
        let valid = decoded.filter { now.timeIntervalSince($0.fetchedAt) < Self.cacheTTL }
        entries = Dictionary(uniqueKeysWithValues: valid.map { ($0.uid, $0) })
    }

    private func schedulePersist() {
        saveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let list = Array(self.entries.values)
            if let data = try? JSONEncoder().encode(list) {
                self.defaults.set(data, forKey: Self.cacheKey)
            }
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    private struct InfoResponse: Decodable {
        let success: Bool
        let detail: Detail?

        struct Detail: Decodable {
            let rank: Int?
            let createdAt: String?

            private enum CodingKeys: String, CodingKey {
                case rank
                case createdAt = "created_at"
            }
        }
    }
}
