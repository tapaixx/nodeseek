import Testing
import UIKit
@testable import nodeseek

@MainActor
struct SellerTagFeatureTests {
    @Test func storeFetchesAndCachesBadgesAndRespectsDisplaySetting() async throws {
        let suiteName = "seller-tag-feature-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SellerTagDisplaySettings(userDefaults: defaults, storageKey: "show-seller-tags")
        #expect(settings.isEnabled == true)

        let cacheURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("seller-cache-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: cacheURL) }

        let metaPayload = """
        {"site":"https://nodeseek-seller.pages.dev","updated":"2026-12-28 12:00","labels":{"flip":{"name":"倒买倒卖","color":"#c0392b"},"long_sell":{"name":"长期挂单","color":"#a96500"}}}
        """
        let badgesPayload = """
        {"73260":{"name":"netmax","tags":[{"code":"flip","level":"strong"},{"code":"long_sell","level":"weak"}],"primary":"flip","sells":10,"buys":2,"done":8,"deleted":2}}
        """

        let store = NodeSeekSellerBadgeStore(
            settings: settings,
            cacheFileURL: cacheURL,
            fetchData: { url in
                if url.path.hasSuffix("/meta.json") {
                    return Data(metaPayload.utf8)
                }
                return Data(badgesPayload.utf8)
            }
        )

        await store.refreshNow()
        let badge = try #require(store.badge(forUID: 73260))
        #expect(badge.badgeTitleText == "倒买倒卖 +1")
        #expect(badge.deletedSuffixText == "已删 2")
        #expect(store.version > 0)

        // 关闭开关后不再返回标签，版本号归零以触发列表行重算
        settings.setEnabled(false)
        #expect(store.badge(forUID: 73260) == nil)
        #expect(store.version == 0)

        settings.setEnabled(true)
        #expect(store.badge(forUID: 73260)?.username == "netmax")
    }

    @Test func postSummaryMetadataRendersSellerAttachmentAndDetailSheetLoadsInLightAndDark() throws {
        let sharedStore = NodeSeekSellerBadgeStore.shared
        let snapshot = try NodeSeekSellerDirectory.parseSnapshot(
            metaData: Data("""
            {"labels":{"flip":{"name":"倒买倒卖","color":"#c0392b"}}}
            """.utf8),
            badgesData: Data("""
            {"73260":{"name":"netmax","tags":[{"code":"flip","level":"strong"}],"primary":"flip","sells":4,"buys":1,"done":3,"deleted":1}}
            """.utf8)
        )
        sharedStore.applySnapshotForTesting(snapshot)
        defer { sharedStore.applySnapshotForTesting(.empty) }

        let post = PostSummary(
            id: "888888",
            title: "出一台传家宝小鸡",
            url: URL(string: "https://www.nodeseek.com/post-888888-1")!,
            authorName: "netmax",
            nodeName: "交易",
            replyCount: 5,
            viewCount: 120,
            lastActivityText: "3min ago",
            avatarURL: URL(string: "https://www.nodeseek.com/avatar/73260.png"),
            authorProfileURL: URL(string: "https://www.nodeseek.com/space/73260")
        )
        let metadata = PostSummaryText.metadataAttributedText(for: post)
        var attachmentCount = 0
        metadata.enumerateAttribute(.attachment, in: NSRange(location: 0, length: metadata.length)) { value, _, _ in
            if value is NSTextAttachment {
                attachmentCount += 1
            }
        }
        // 浏览数图标 + 回复数图标 + 卖家标签胶囊位图 = 3 个附件
        #expect(attachmentCount == 3)

        let badge = try #require(sharedStore.badge(forUID: 73260))
        for style in [UIUserInterfaceStyle.light, .dark] {
            let sheet = SellerTagDetailSheetViewController(badge: badge)
            sheet.overrideUserInterfaceStyle = style
            sheet.loadViewIfNeeded()
            sheet.view.frame = CGRect(x: 0, y: 0, width: 390, height: 320)
            sheet.view.layoutIfNeeded()
            #expect(sheet.view.accessibilityIdentifier == "seller-tag-detail-sheet")
        }
    }

    @Test func settingsPostsMessagesPagePersistsSellerTagsToggle() throws {
        let suiteName = "settings-seller-tags-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let sellerSettings = SellerTagDisplaySettings(userDefaults: defaults, storageKey: "seller-tags")
        let controller = SettingsPostsMessagesViewController(sellerTagSettings: sellerSettings)
        controller.loadViewIfNeeded()

        var foundToggle: UISwitch?
        for row in 0..<controller.tableView(controller.tableView, numberOfRowsInSection: 0) {
            let cell = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: row, section: 0))
            if cell.accessibilityIdentifier == "settings-seller-tags-cell" {
                foundToggle = cell.accessoryView as? UISwitch
            }
        }
        let toggle = try #require(foundToggle)
        #expect(toggle.isOn == true)

        toggle.isOn = false
        toggle.sendActions(for: .valueChanged)
        #expect(sellerSettings.isEnabled == false)
    }
}
