import Foundation
import Testing
#if canImport(NodeSeekCore)
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

struct NodeSeekSellerDirectoryTests {
    @Test func parsesDynamicMetaAndBadgesWithWeakLevelAndDeletedCount() throws {
        let metaJSON = """
        {
          "site": "https://nodeseek-seller.pages.dev",
          "updated": "2026-12-16 14:55",
          "labels": {
            "flip": { "name": "倒买倒卖", "color": "#c0392b" },
            "long_sell": { "name": "长期挂单", "color": "#a96500" },
            "bulk_sell": { "name": "多台出货", "color": "#a96500" },
            "cross": { "name": "有收有出", "color": "#8a949d" }
          }
        }
        """.data(using: .utf8)!

        let badgesJSON = """
        {
          "73260": {
            "name": "netmax",
            "tags": [
              {"code": "flip", "name": "旧名字", "level": "strong"},
              {"code": "long_sell", "name": "长期挂单", "level": "strong"},
              {"code": "bulk_sell", "name": "多台出货", "level": "weak"}
            ],
            "primary": "flip",
            "sells": 10,
            "buys": 2,
            "done": 10,
            "deleted": 2,
            "space": "https://www.nodeseek.com/space/73260"
          },
          "64676": {
            "name": "Liu2011",
            "tags": [
              {"code": "cross", "level": "weak"}
            ],
            "primary": "cross",
            "sells": 8,
            "buys": 3,
            "done": 3,
            "deleted": 0
          }
        }
        """.data(using: .utf8)!

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = try NodeSeekSellerDirectory.parseSnapshot(
            metaData: metaJSON,
            badgesData: badgesJSON,
            fetchedAt: now
        )

        #expect(snapshot.updatedText == "2026-12-16 14:55")
        #expect(!snapshot.isExpired(now: now.addingTimeInterval(1800)))
        #expect(snapshot.isExpired(now: now.addingTimeInterval(3601)))

        let netmax = try #require(snapshot.badge(forUID: 73260))
        #expect(netmax.username == "netmax")
        #expect(netmax.primaryTag.name == "倒买倒卖")
        #expect(netmax.primaryTag.colorHex == "#c0392b")
        #expect(!netmax.primaryTag.isWeak)
        #expect(netmax.allTags.count == 3)
        #expect(netmax.allTags[2].isWeak)
        #expect(netmax.badgeTitleText == "倒买倒卖 +2")
        #expect(netmax.deletedSuffixText == "已删 2")
        #expect(netmax.compactDisplayText == "倒买倒卖 +2 · 已删 2")
        #expect(netmax.archiveURL.absoluteString == "https://nodeseek-seller.pages.dev/u/73260.html")
        #expect(netmax.sells == 10)
        #expect(netmax.buys == 2)
        #expect(netmax.done == 10)

        let liu = try #require(snapshot.badge(forUID: 64676))
        #expect(liu.primaryTag.isWeak)
        #expect(liu.badgeTitleText == "有收有出")
        #expect(liu.deletedSuffixText == nil)
        #expect(liu.compactDisplayText == "有收有出")
    }

    @Test func fallsBackGracefullyWhenMetaIsMissingOrNewLabelAppears() throws {
        let badgesJSON = """
        {
          "10001": {
            "name": "tester",
            "tags": [
              {"code": "brand_new_code", "name": "新增标签", "level": "strong"}
            ],
            "primary": "brand_new_code",
            "deleted": 0
          }
        }
        """.data(using: .utf8)!

        let snapshot = try NodeSeekSellerDirectory.parseSnapshot(metaData: nil, badgesData: badgesJSON)
        let badge = try #require(snapshot.badge(forUID: 10001))
        #expect(badge.primaryTag.name == "新增标签")
        #expect(badge.primaryTag.colorHex == NodeSeekSellerDirectory.defaultFallbackColorHex)
    }

    @Test func extractsUIDFromProfileAndAvatarURLs() {
        #expect(NodeSeekSellerDirectory.extractUID(
            profileURL: URL(string: "https://www.nodeseek.com/space/73260#/general"),
            avatarURL: nil
        ) == 73260)
        #expect(NodeSeekSellerDirectory.extractUID(
            profileURL: nil,
            avatarURL: URL(string: "https://www.nodeseek.com/avatar/53619.png")
        ) == 53619)
        #expect(NodeSeekSellerDirectory.extractUID(profileURL: nil, avatarURL: nil) == nil)
    }
}
