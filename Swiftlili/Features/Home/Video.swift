import Foundation
import SwiftliliKit

struct Video: Identifiable, Hashable {
    let id: String
    let title: String
    let creator: String
    let views: String
    let published: String
    let duration: String
    let thumbnailURL: URL?
    let ownerID: Int64?
    /// 弹幕数 / 评论数（带单位的展示文字；接口没给就是空串）。
    var danmaku = ""
    var comments = ""
    /// 直播间号：不为空表示这是一条直播（历史记录里的直播），`id` 形如 `live:<房间号>`。
    var liveRoomID: Int64?
    var isLive: Bool { liveRoomID != nil }
    var bvid: String { id }

    init(_ api: APIVideo) {
        id = api.bvid; title = api.title; creator = api.owner.name
        views = "\(Formatters.count(api.stat.view ?? 0))播放"
        published = Formatters.relativeDate(api.pubdate); duration = Formatters.duration(api.duration)
        thumbnailURL = URL(string: api.pic.replacingOccurrences(of: "http://", with: "https://"))
        ownerID = api.owner.mid
        danmaku = Self.countText(api.stat.danmaku, "弹幕"); comments = Self.countText(api.stat.reply, "评论")
    }

    init(_ api: SearchVideo) {
        id = api.bvid; title = Formatters.plainTitle(api.title); creator = api.author
        views = "\(Formatters.count(api.play ?? 0))播放"; published = Formatters.relativeDate(api.pubdate)
        duration = Formatters.normalizedDuration(api.duration); thumbnailURL = URL(string: api.pic.hasPrefix("//") ? "https:\(api.pic)" : api.pic)
        ownerID = nil
        danmaku = Self.countText(api.danmaku, "弹幕"); comments = Self.countText(api.review, "评论")
    }

    init(id: String, title: String, creator: String, views: String, published: String, duration: String, thumbnailURL: URL?, ownerID: Int64?,
         danmaku: Int? = nil, comments: Int? = nil) {
        self.danmaku = Self.countText(danmaku, "弹幕"); self.comments = Self.countText(comments, "评论")
        self.id = id; self.title = title; self.creator = creator; self.views = views
        self.published = published; self.duration = duration; self.thumbnailURL = thumbnailURL; self.ownerID = ownerID
    }

    private static func countText(_ value: Int?, _ unit: String) -> String {
        guard let value else { return "" }
        return "\(Formatters.count(value))\(unit)"
    }

    /// 卡片 / 列表行上的统计行：播放 · 弹幕 · 评论 · 时间（没有的项自动略过）。
    var statsLine: String { [views, danmaku, comments, published].filter { !$0.isEmpty }.joined(separator: " · ") }
}
