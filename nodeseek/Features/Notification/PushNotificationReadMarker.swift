import Foundation

/// 点推送横幅直达帖子时，把这条评论对应的 @ 和回复通知标为已读，与在通知列表里点开保持一致。
/// 推送不带通知 ID，只能现查列表按帖子和楼层匹配；缺少楼层时定位不到具体评论，保持未读。
@MainActor
enum PushNotificationReadMarker {
    @discardableResult
    static func markRead(
        postID: String,
        floor: String?,
        fallbackNotificationID: Int? = nil,
        fallbackTab: NodeSeekNotificationTab? = nil,
        client: NodeSeekNotificationClientProtocol? = nil
    ) async -> [NodeSeekNotificationTab: Int] {
        let client = client ?? SharedNotificationClient.shared
        var markedCounts: [NodeSeekNotificationTab: Int] = [:]

        if let post = Int(postID), let floor = floor.flatMap(Int.init) {
            for tab in [NodeSeekNotificationTab.atMe, .reply] {
                do {
                    let records = tab == .atMe ? try await client.loadAtMe() : try await client.loadReplies()
                    let ids = records
                        .filter { $0.postID == post && $0.floorID == floor && !$0.isViewed }
                        .map(\.id)
                    guard !ids.isEmpty else { continue }
                    AppLog.info(.service, "[通知已读] 推送打开帖子 tab=\(tab.title), post=\(post), floor=\(floor), records=\(ids)")
                    try await client.markViewed(ids: ids, tab: tab)
                    markedCounts[tab, default: 0] += ids.count
                } catch {
                    AppLog.warning(.service, "[通知已读] 推送打开帖子标记失败 tab=\(tab.title), post=\(post), floor=\(floor): \(error.localizedDescription)")
                }
            }
        } else if fallbackNotificationID == nil {
            AppLog.info(.service, "[通知已读] 推送缺少帖子或楼层，跳过标记 post=\(postID), floor=\(floor ?? "nil")")
            return [:]
        }

        // 若已知精确通知 ID 但列表查询未命中（或缺少楼层），直接按 ID 补标已读，避免红点残留。
        if let fallbackID = fallbackNotificationID, fallbackID > 0,
           let tab = fallbackTab, markedCounts[tab] == nil {
            do {
                AppLog.info(.service, "[通知已读] 按通知编号兜底标已读 tab=\(tab.title), id=\(fallbackID)")
                try await client.markViewed(ids: [fallbackID], tab: tab)
                markedCounts[tab, default: 0] += 1
            } catch {
                AppLog.warning(.service, "[通知已读] 兜底标已读失败 tab=\(tab.title), id=\(fallbackID): \(error.localizedDescription)")
            }
        }

        if !markedCounts.isEmpty {
            NotificationCenter.default.post(name: .nodeSeekNotificationReadStateDidChange, object: nil)
        }
        return markedCounts
    }
}
