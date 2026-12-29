import Foundation

/// 用户交易标签（nodeseek-seller）显示开关，默认开启。
final class SellerTagDisplaySettings: @unchecked Sendable {
    static let shared = SellerTagDisplaySettings()
    static let didChangeNotification = Notification.Name("SellerTagDisplaySettings.didChange")
    private static let defaultStorageKey = "settings.posts.showsSellerTags"

    private let userDefaults: UserDefaults
    private let storageKey: String

    init(userDefaults: UserDefaults = .standard, storageKey: String = SellerTagDisplaySettings.defaultStorageKey) {
        self.userDefaults = userDefaults
        self.storageKey = storageKey
    }

    var isEnabled: Bool {
        if userDefaults.object(forKey: storageKey) == nil {
            return true
        }
        return userDefaults.bool(forKey: storageKey)
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        userDefaults.set(enabled, forKey: storageKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}

/// 负责拉取、磁盘缓存并提供线程安全读取的 NodeSeek 卖家标签中心（1 小时 TTL 自动刷新）。
final class NodeSeekSellerBadgeStore: @unchecked Sendable {
    static let shared = NodeSeekSellerBadgeStore()
    static let didChangeNotification = Notification.Name("NodeSeekSellerBadgeStore.didChange")

    typealias DataFetcher = @Sendable (URL) async throws -> Data

    private let lock = NSLock()
    private let settings: SellerTagDisplaySettings
    private let siteURL: URL
    private let cacheFileURL: URL?
    private let fetchData: DataFetcher
    private var snapshot: NodeSeekSellerDirectory.Snapshot = .empty
    private var snapshotVersion: UInt64 = 1
    private var refreshTask: Task<Void, Never>?
    private var settingsObserver: NSObjectProtocol?

    init(
        settings: SellerTagDisplaySettings = .shared,
        siteURL: URL = NodeSeekSellerDirectory.defaultSiteURL,
        cacheFileURL: URL? = NodeSeekSellerBadgeStore.defaultCacheFileURL(),
        fetchData: DataFetcher? = nil
    ) {
        self.settings = settings
        self.siteURL = siteURL
        self.cacheFileURL = cacheFileURL
        if let fetchData {
            self.fetchData = fetchData
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.timeoutIntervalForRequest = 12
            configuration.timeoutIntervalForResource = 20
            let session = URLSession(configuration: configuration)
            self.fetchData = { url in
                var request = URLRequest(url: url)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                let (data, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw URLError(.badServerResponse)
                }
                return data
            }
        }

        if let cacheFileURL,
           let cachedData = try? Data(contentsOf: cacheFileURL),
           let decoded = try? JSONDecoder().decode(NodeSeekSellerDirectory.Snapshot.self, from: cachedData) {
            self.snapshot = decoded
            self.snapshotVersion = 2
        }

        settingsObserver = NotificationCenter.default.addObserver(
            forName: SellerTagDisplaySettings.didChangeNotification,
            object: settings,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.bumpVersionAndNotify()
            if self.settings.isEnabled {
                self.refreshIfNeeded()
            }
        }
    }

    deinit {
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
        }
        refreshTask?.cancel()
    }

    /// 供帖子列表行排版缓存判断是否需要重算；开关关闭时固定返回 0。
    var version: UInt64 {
        guard settings.isEnabled else { return 0 }
        lock.lock()
        defer { lock.unlock() }
        return snapshotVersion
    }

    /// 任意线程同步读取某 UID 的卖家标签；开关关闭或未命中时返回 nil。
    func badge(forUID uid: Int?) -> NodeSeekSellerDirectory.ResolvedBadge? {
        guard settings.isEnabled, let uid, uid > 0 else { return nil }
        lock.lock()
        let current = snapshot
        lock.unlock()
        return current.badge(forUID: uid)
    }

    /// 从用户主页或头像 URL 提取 UID 并查询卖家标签。
    func badge(profileURL: URL?, avatarURL: URL? = nil) -> NodeSeekSellerDirectory.ResolvedBadge? {
        guard settings.isEnabled else { return nil }
        guard let uid = NodeSeekSellerDirectory.extractUID(profileURL: profileURL, avatarURL: avatarURL) else {
            return nil
        }
        return badge(forUID: uid)
    }

    /// 测试或预设注入快照。
    func applySnapshotForTesting(_ newSnapshot: NodeSeekSellerDirectory.Snapshot) {
        lock.lock()
        snapshot = newSnapshot
        snapshotVersion &+= 1
        lock.unlock()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    /// 缓存超过 1 小时或为空时在后台静默刷新 `/meta.json` 与 `/badges.json`。
    func refreshIfNeeded(force: Bool = false) {
        guard settings.isEnabled else { return }
        lock.lock()
        let expired = force || snapshot.isEmpty || snapshot.isExpired()
        let alreadyRunning = refreshTask != nil
        lock.unlock()
        guard expired, !alreadyRunning else { return }

        let task = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.performRefresh()
        }
        lock.lock()
        if refreshTask == nil {
            refreshTask = task
        } else {
            task.cancel()
        }
        lock.unlock()
    }

    func refreshNow() async {
        await performRefresh()
    }

    private func performRefresh() async {
        defer {
            lock.lock()
            refreshTask = nil
            lock.unlock()
        }

        let bucket = Int(Date().timeIntervalSince1970 / NodeSeekSellerDirectory.refreshTTL)
        guard let metaURL = URL(string: "\(siteURL.absoluteString)/meta.json?_=\(bucket)"),
              let badgesURL = URL(string: "\(siteURL.absoluteString)/badges.json?_=\(bucket)") else {
            return
        }

        async let metaResult: Data? = try? fetchData(metaURL)
        do {
            let badgesData = try await fetchData(badgesURL)
            let metaData = await metaResult
            let parsed = try NodeSeekSellerDirectory.parseSnapshot(
                metaData: metaData,
                badgesData: badgesData,
                fetchedAt: Date(),
                fallbackSiteURL: siteURL
            )
            storeFetchedSnapshot(parsed)
        } catch {
            // 网络波动时静默保留已有缓存，下次过期或回前台再试。
        }
    }

    private func storeFetchedSnapshot(_ newSnapshot: NodeSeekSellerDirectory.Snapshot) {
        lock.lock()
        let changed = snapshot.badgesByUID != newSnapshot.badgesByUID || snapshot.updatedText != newSnapshot.updatedText
        snapshot = newSnapshot
        if changed {
            snapshotVersion &+= 1
        }
        lock.unlock()

        if let cacheFileURL, let encoded = try? JSONEncoder().encode(newSnapshot) {
            try? FileManager.default.createDirectory(
                at: cacheFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? encoded.write(to: cacheFileURL, options: .atomic)
        }

        if changed {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
            }
        }
    }

    private func bumpVersionAndNotify() {
        lock.lock()
        snapshotVersion &+= 1
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    private static func defaultCacheFileURL() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("nodeseek-seller-directory-v1.json")
    }
}
