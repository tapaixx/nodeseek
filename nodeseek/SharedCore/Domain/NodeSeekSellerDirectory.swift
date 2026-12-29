import Foundation

/// NodeSeek 卖家/倒爷公开名录（对应 https://nodeseek-seller.pages.dev/nodeseek-sellers.user.js）。
/// 不在客户端写死任何标签名、配色或 UID；全部由远端 `/meta.json` 与 `/badges.json` 动态驱动。
nonisolated enum NodeSeekSellerDirectory {
    static let defaultSiteURL = URL(string: "https://nodeseek-seller.pages.dev")!
    static let defaultFallbackColorHex = "#8b949e"
    static let refreshTTL: TimeInterval = 3600

    struct LabelDefinition: Codable, Equatable, Sendable {
        let name: String
        let color: String

        init(name: String, color: String = NodeSeekSellerDirectory.defaultFallbackColorHex) {
            self.name = name
            self.color = color
        }
    }

    struct MetaPayload: Codable, Equatable, Sendable {
        let site: String?
        let updated: String?
        let labels: [String: LabelDefinition]

        init(site: String? = nil, updated: String? = nil, labels: [String: LabelDefinition] = [:]) {
            self.site = site
            self.updated = updated
            self.labels = labels
        }

        enum CodingKeys: String, CodingKey {
            case site
            case updated
            case labels
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            site = try container.decodeIfPresent(String.self, forKey: .site)
            updated = try container.decodeIfPresent(String.self, forKey: .updated)
            labels = (try? container.decodeIfPresent([String: LabelDefinition].self, forKey: .labels)) ?? [:]
        }
    }

    struct RawUserTag: Codable, Equatable, Sendable {
        let code: String
        let name: String?
        let level: String?

        var isWeak: Bool {
            level?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "weak"
        }

        init(code: String, name: String? = nil, level: String? = nil) {
            self.code = code
            self.name = name
            self.level = level
        }
    }

    struct RawUserRecord: Codable, Equatable, Sendable {
        let name: String?
        let tags: [RawUserTag]
        let primary: String?
        let sells: Int?
        let buys: Int?
        let done: Int?
        let deleted: Int?
        let space: String?

        init(
            name: String? = nil,
            tags: [RawUserTag] = [],
            primary: String? = nil,
            sells: Int? = nil,
            buys: Int? = nil,
            done: Int? = nil,
            deleted: Int? = nil,
            space: String? = nil
        ) {
            self.name = name
            self.tags = tags
            self.primary = primary
            self.sells = sells
            self.buys = buys
            self.done = done
            self.deleted = deleted
            self.space = space
        }

        enum CodingKeys: String, CodingKey {
            case name, tags, primary, sells, buys, done, deleted, space
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try? container.decodeIfPresent(String.self, forKey: .name)
            tags = (try? container.decodeIfPresent([RawUserTag].self, forKey: .tags)) ?? []
            primary = try? container.decodeIfPresent(String.self, forKey: .primary)
            sells = Self.decodeIntIfPresent(container, forKey: .sells)
            buys = Self.decodeIntIfPresent(container, forKey: .buys)
            done = Self.decodeIntIfPresent(container, forKey: .done)
            deleted = Self.decodeIntIfPresent(container, forKey: .deleted)
            space = try? container.decodeIfPresent(String.self, forKey: .space)
        }

        private static func decodeIntIfPresent(
            _ container: KeyedDecodingContainer<CodingKeys>,
            forKey key: CodingKeys
        ) -> Int? {
            if let value = try? container.decodeIfPresent(Int.self, forKey: key) {
                return value
            }
            if let text = try? container.decodeIfPresent(String.self, forKey: key),
               let parsed = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return parsed
            }
            return nil
        }
    }

    struct ResolvedTag: Codable, Equatable, Sendable {
        let code: String
        let name: String
        let colorHex: String
        let isWeak: Bool
    }

    struct ResolvedBadge: Codable, Equatable, Sendable {
        let uid: Int
        let username: String
        let primaryTag: ResolvedTag
        let allTags: [ResolvedTag]
        let sells: Int?
        let buys: Int?
        let done: Int?
        let deletedCount: Int
        let archiveURL: URL

        var additionalTagCount: Int {
            max(0, allTags.count - 1)
        }

        /// 胶囊主文案，多标签时显示「主标签 +N」。
        var badgeTitleText: String {
            additionalTagCount > 0 ? "\(primaryTag.name) +\(additionalTagCount)" : primaryTag.name
        }

        /// 存在删帖记录时的附加提示。
        var deletedSuffixText: String? {
            deletedCount > 0 ? "已删 \(deletedCount)" : nil
        }

        /// 列表行紧凑文案，如「倒买倒卖 +3 · 已删 2」。
        var compactDisplayText: String {
            if let deletedSuffixText {
                return "\(badgeTitleText) · \(deletedSuffixText)"
            }
            return badgeTitleText
        }

        /// 无障碍汇总读屏标签。
        var accessibilitySummary: String {
            let names = allTags.map(\.name).joined(separator: "、")
            if let deletedSuffixText {
                return "交易标签：\(names)，\(deletedSuffixText)"
            }
            return "交易标签：\(names)"
        }
    }

    struct Snapshot: Codable, Equatable, Sendable {
        let siteBaseString: String
        let updatedText: String?
        let fetchedAt: Date
        let badgesByUID: [Int: ResolvedBadge]

        static let empty = Snapshot(
            siteBaseString: NodeSeekSellerDirectory.defaultSiteURL.absoluteString,
            updatedText: nil,
            fetchedAt: .distantPast,
            badgesByUID: [:]
        )

        var isEmpty: Bool { badgesByUID.isEmpty }

        func badge(forUID uid: Int?) -> ResolvedBadge? {
            guard let uid, uid > 0 else { return nil }
            return badgesByUID[uid]
        }

        func isExpired(now: Date = Date(), ttl: TimeInterval = NodeSeekSellerDirectory.refreshTTL) -> Bool {
            now.timeIntervalSince(fetchedAt) >= ttl
        }
    }

    static func parseSnapshot(
        metaData: Data?,
        badgesData: Data,
        fetchedAt: Date = Date(),
        fallbackSiteURL: URL = defaultSiteURL
    ) throws -> Snapshot {
        let decoder = JSONDecoder()
        let meta = metaData.flatMap { try? decoder.decode(MetaPayload.self, from: $0) }
        let rawMap = try decoder.decode([String: RawUserRecord].self, from: badgesData)

        let baseString: String = {
            if let site = meta?.site?.trimmingCharacters(in: .whitespacesAndNewlines),
               !site.isEmpty,
               URL(string: site) != nil {
                return site.hasSuffix("/") ? String(site.dropLast()) : site
            }
            let str = fallbackSiteURL.absoluteString
            return str.hasSuffix("/") ? String(str.dropLast()) : str
        }()

        var resolvedByUID: [Int: ResolvedBadge] = [:]
        resolvedByUID.reserveCapacity(rawMap.count)

        for (rawUID, record) in rawMap {
            guard let uid = Int(rawUID.trimmingCharacters(in: .whitespacesAndNewlines)), uid > 0 else {
                continue
            }
            let resolvedTags: [ResolvedTag] = record.tags.compactMap { tag in
                let trimmedCode = tag.code.trimmingCharacters(in: .whitespacesAndNewlines)
                let label = meta?.labels[trimmedCode]
                let resolvedName = Self.nonEmpty(label?.name)
                    ?? Self.nonEmpty(tag.name)
                    ?? Self.nonEmpty(trimmedCode)
                    ?? "标记"
                let resolvedColor = Self.normalizedColorHex(label?.color) ?? defaultFallbackColorHex
                return ResolvedTag(
                    code: trimmedCode,
                    name: resolvedName,
                    colorHex: resolvedColor,
                    isWeak: tag.isWeak
                )
            }
            guard !resolvedTags.isEmpty else { continue }

            let primaryCode = record.primary?.trimmingCharacters(in: .whitespacesAndNewlines)
            let primaryTag = resolvedTags.first { $0.code == primaryCode } ?? resolvedTags[0]
            let archiveURL = URL(string: "\(baseString)/u/\(uid).html")
                ?? fallbackSiteURL.appendingPathComponent("u/\(uid).html")
            let deletedCount = max(0, record.deleted ?? 0)

            resolvedByUID[uid] = ResolvedBadge(
                uid: uid,
                username: Self.nonEmpty(record.name) ?? "UID \(uid)",
                primaryTag: primaryTag,
                allTags: resolvedTags,
                sells: record.sells,
                buys: record.buys,
                done: record.done,
                deletedCount: deletedCount,
                archiveURL: archiveURL
            )
        }

        return Snapshot(
            siteBaseString: baseString,
            updatedText: Self.nonEmpty(meta?.updated),
            fetchedAt: fetchedAt,
            badgesByUID: resolvedByUID
        )
    }

    /// 从用户主页链接 `/space/<uid>` 或头像地址 `/avatar/<uid>.png` 中提取 NodeSeek 数字 UID。
    static func extractUID(profileURL: URL?, avatarURL: URL? = nil) -> Int? {
        for url in [profileURL, avatarURL].compactMap({ $0 }) {
            let text = url.path
            if let uid = firstCapturedPositiveInt(pattern: #"/(?:space|user)/(\d+)"#, in: text) {
                return uid
            }
            if let uid = firstCapturedPositiveInt(pattern: #"/avatar/(\d+)\."#, in: text) {
                return uid
            }
        }
        return nil
    }

    private static func firstCapturedPositiveInt(pattern: String, in text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text),
              let uid = Int(text[range]),
              uid > 0 else {
            return nil
        }
        return uid
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func normalizedColorHex(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        let hex = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard hex.count == 6, hex.allSatisfy(\.isHexDigit) else { return nil }
        return "#\(hex.lowercased())"
    }
}
