import Foundation
import SwiftliliKit

public struct Video: Identifiable, Hashable {
    public let id: String
    public let title: String
    public let creator: String
    public let views: String
    public let published: String
    public let duration: String
    public let thumbnailURL: URL?
    public let ownerID: Int64?
    /// 弹幕数 / 评论数（带单位的展示文字；接口没给就是空串）。
    public var danmaku = ""
    public var comments = ""
    /// 直播间号：不为空表示这是一条直播（历史记录里的直播），`id` 形如 `live:<房间号>`。
    public var liveRoomID: Int64?
    /// 从历史记录进入时，接口给的上次观看位置（秒）；其它入口为空。
    public var resumeSeconds: Int?
    /// 直播间当前没有开播（历史 / 搜索里的直播记录）。
    public var liveOffline = false
    /// 番剧分集：所属番剧的 season_id（视频页据此显示选集）。
    public var seasonID: Int64?
    /// 浏览记录条目的删除标识；只有历史记录里的条目有。
    public var historyKey: String?
    /// 收藏夹里的条目标识 `编号:类型`，移动 / 取消收藏用；只有收藏夹列表里的条目有。
    public var favoriteResource: String?
    /// 历史记录里的观看进度（0...1，看完为 1）；没有进度就是 nil。
    public var watchedFraction: Double?
    /// 画面宽高比：列表接口带尺寸时才有，视频页据此先把画面区摆成对应比例。
    public var aspect: Double?
    /// 封面左上角的标签（推荐理由）。
    public var tag = ""
    /// 首页推荐条目才有：上报「不感兴趣」用。
    public var feedback: FeedFeedback?
    /// 已经上报过的不感兴趣原因；卡片据此盖住封面。
    public var disliked: DislikeReason?
    public var isLive: Bool { liveRoomID != nil }
    public var bvid: String { id }
    /// UP 主主页的合集 / 系列卡片（见 `UserCollection.card`）：不是视频。
    public static let collectionPrefix = "collection:"
    public var isCollection: Bool { id.hasPrefix(Self.collectionPrefix) }

    public init(_ api: APIVideo) {
        id = api.bvid; title = api.title; creator = api.owner.name
        views = "\(Formatters.count(api.stat.view ?? 0))播放"
        published = Formatters.relativeDate(api.pubdate); duration = Formatters.duration(api.duration)
        thumbnailURL = URL(string: api.pic.replacingOccurrences(of: "http://", with: "https://"))
        ownerID = api.owner.mid
        aspect = api.dimension?.aspect
        danmaku = Self.countText(api.stat.danmaku, "弹幕"); comments = Self.countText(api.stat.reply, "评论")
    }

    public init(_ api: SearchVideo) {
        id = api.bvid; title = Formatters.plainTitle(api.title); creator = api.author
        views = "\(Formatters.count(api.play ?? 0))播放"; published = Formatters.relativeDate(api.pubdate)
        duration = Formatters.normalizedDuration(api.duration); thumbnailURL = URL(string: api.pic.hasPrefix("//") ? "https:\(api.pic)" : api.pic)
        ownerID = nil
        danmaku = Self.countText(api.danmaku, "弹幕"); comments = Self.countText(api.review, "评论")
    }

    public init(id: String, title: String, creator: String, views: String, published: String, duration: String, thumbnailURL: URL?, ownerID: Int64?,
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
    public var statsLine: String { [views, danmaku, comments, published].filter { !$0.isEmpty }.joined(separator: " · ") }
}
