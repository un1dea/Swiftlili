import Foundation

// MARK: - 番剧（PGC）接口
//
// 全部是网页端公开接口，**不登录也能用**（实测）。和普通视频的两点区别：
// 1. 大部分 PGC 接口的外层信封是 `result` 而不是 `data`（`PGCEnvelope`）；
// 2. 分集的 `bvid` / `cid` 可以直接走普通视频的详情 / 播放 / 弹幕 / 评论接口，所以播放不需要单独的 PGC 播放地址接口。

public struct PGCEnvelope<Value: Decodable & Sendable>: Decodable, Sendable {
    public let code: Int
    public let message: String
    public let result: Value?
}

/// 列表里的一部番剧（索引 / 排行 / 搜索共用）。
public struct BangumiCard: Identifiable, Hashable, Sendable {
    public let seasonID: Int64
    public let title: String
    public let cover: URL?
    /// 16:9 的横版封面（排行榜才有，做 Hero 用）。
    public let horizontalCover: URL?
    /// 更新进度 / 集数文案："全12话"、"更新至第1283话"。
    public let subtitle: String
    /// 角标："大会员" / "独家" / "会员抢先"。
    public let badge: String
    /// 评分文案："9.7" / "8.8分"，没有就是空串。
    public let score: String
    /// 追番数 / 播放数文案。
    public let follow: String
    public let rank: Int?

    public var id: Int64 { seasonID }

    public init(seasonID: Int64, title: String, cover: URL?, horizontalCover: URL?, subtitle: String,
                badge: String, score: String, follow: String, rank: Int?) {
        self.seasonID = seasonID; self.title = title; self.cover = cover; self.horizontalCover = horizontalCover
        self.subtitle = subtitle; self.badge = badge; self.score = score; self.follow = follow; self.rank = rank
    }
}

private func secureURL(_ value: String?) -> URL? {
    guard var s = value, !s.isEmpty else { return nil }
    if s.hasPrefix("//") { s = "https:" + s }
    return URL(string: s.replacingOccurrences(of: "http://", with: "https://"))
}

/// 搜索结果里的标题带 `<em class="keyword">` 高亮标签和 HTML 实体。
public func bangumiPlainTitle(_ raw: String) -> String {
    var s = raw.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
    for (k, v) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&#34;", "\"")] {
        s = s.replacingOccurrences(of: k, with: v)
    }
    return s
}

// MARK: 索引

public struct BangumiIndexEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<BangumiIndexPayload>
    public let host = "api.bilibili.com"
    public let path = "/pgc/season/index/result"
    public let page: Int
    public let order: String
    public let filters: [String: String]
    public var queryItems: [URLQueryItem] {
        // 参数要原样传全，缺了会报错。-1 = 不筛选。
        var q: [String: String] = [
            "st": "1", "order": order, "season_version": "-1", "spoken_language_type": "-1", "area": "-1",
            "is_finish": "-1", "copyright": "-1", "season_status": "-1", "season_month": "-1", "year": "-1",
            "style_id": "-1", "sort": "0", "season_type": "1", "pagesize": "24", "type": "1", "page": String(page),
        ]
        for (k, v) in filters { q[k] = v }
        return q.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
    }
    public init(page: Int, order: String = "3", filters: [String: String] = [:]) {
        self.page = page; self.order = order; self.filters = filters
    }
}

public struct BangumiIndexPayload: Decodable, Sendable {
    public let cards: [BangumiCard]
    public let hasNext: Bool
    public let total: Int

    private struct Item: Decodable {
        let seasonID: Int64
        let title: String
        let cover: String?
        let indexShow: String?
        let badge: String?
        let score: String?
        let order: String?
        enum CodingKeys: String, CodingKey {
            case seasonID = "season_id", title, cover, indexShow = "index_show", badge, score, order
        }
    }
    private enum CodingKeys: String, CodingKey { case list, hasNext = "has_next", total }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let items = (try? c.decode([Lossy<Item>].self, forKey: .list).compactMap(\.value)) ?? []
        cards = items.map {
            BangumiCard(seasonID: $0.seasonID, title: $0.title, cover: secureURL($0.cover), horizontalCover: nil,
                        subtitle: $0.indexShow ?? "", badge: $0.badge ?? "", score: $0.score ?? "", follow: $0.order ?? "", rank: nil)
        }
        hasNext = ((try? c.decode(Int.self, forKey: .hasNext)) ?? 0) == 1
        total = (try? c.decode(Int.self, forKey: .total)) ?? 0
    }
}

// MARK: 筛选条件

public struct BangumiConditionEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<BangumiCondition>
    public let host = "api.bilibili.com"
    public let path = "/pgc/season/index/condition"
    public var queryItems: [URLQueryItem] { [.init(name: "season_type", value: "1"), .init(name: "type", value: "0")] }
    public init() {}
}

public struct BangumiCondition: Decodable, Sendable {
    public struct Value: Decodable, Hashable, Sendable { public let keyword: String; public let name: String }
    public struct Filter: Decodable, Identifiable, Sendable {
        public let field: String
        public let name: String
        public let values: [Value]
        public var id: String { field }
    }
    public struct Order: Decodable, Identifiable, Sendable {
        public let field: String
        public let name: String
        public var id: String { field }
    }
    public let filters: [Filter]
    public let orders: [Order]
    private enum CodingKeys: String, CodingKey { case filter, order }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        filters = (try? c.decode([Filter].self, forKey: .filter)) ?? []
        orders = (try? c.decode([Order].self, forKey: .order)) ?? []
    }
}

// MARK: 排行榜

public struct BangumiRankEndpoint: BiliEndpoint {
    public typealias Response = PGCEnvelope<BangumiRankPayload>
    public let host = "api.bilibili.com"
    public let path = "/pgc/web/rank/list"
    /// 番剧（`season_type=1`）的三日榜和周榜服务器给的是同一份，所以只有一个榜。
    public var queryItems: [URLQueryItem] { [.init(name: "day", value: "3"), .init(name: "season_type", value: "1")] }
    public init() {}
}

public struct BangumiRankPayload: Decodable, Sendable {
    public let cards: [BangumiCard]
    private struct Item: Decodable {
        struct NewEp: Decodable { let indexShow: String?; enum CodingKeys: String, CodingKey { case indexShow = "index_show" } }
        struct Stat: Decodable { let view: Int64?; let follow: Int64?; let seriesFollow: Int64?
            enum CodingKeys: String, CodingKey { case view, follow, seriesFollow = "series_follow" } }
        let seasonID: Int64
        let title: String
        let cover: String?
        let horizontal: String?
        let badge: String?
        let rating: String?
        let rank: Int?
        let newEp: NewEp?
        let stat: Stat?
        enum CodingKeys: String, CodingKey {
            case seasonID = "season_id", title, cover, horizontal = "ss_horizontal_cover", badge, rating, rank, newEp = "new_ep", stat
        }
    }
    private enum CodingKeys: String, CodingKey { case list }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let items = (try? c.decode([Lossy<Item>].self, forKey: .list).compactMap(\.value)) ?? []
        cards = items.enumerated().map { offset, i in
            BangumiCard(seasonID: i.seasonID, title: i.title, cover: secureURL(i.cover), horizontalCover: secureURL(i.horizontal),
                        subtitle: i.newEp?.indexShow ?? "", badge: i.badge ?? "", score: i.rating ?? "",
                        follow: i.stat?.seriesFollow.map { Self.count($0) + "追番" } ?? "", rank: i.rank ?? offset + 1)
        }
    }
    static func count(_ n: Int64) -> String {
        n >= 100_000_000 ? String(format: "%.1f亿", Double(n) / 1e8) : (n >= 10_000 ? String(format: "%.1f万", Double(n) / 1e4) : "\(n)")
    }
}

// MARK: 时间表

public struct BangumiTimelineEndpoint: BiliEndpoint {
    public typealias Response = PGCEnvelope<[BangumiTimelineDay]>
    public let host = "api.bilibili.com"
    public let path = "/pgc/web/timeline"
    public var queryItems: [URLQueryItem] { [.init(name: "types", value: "1"), .init(name: "before", value: "6"), .init(name: "after", value: "6")] }
    public init() {}
}

public struct BangumiTimelineDay: Decodable, Identifiable, Sendable {
    public struct Episode: Decodable, Identifiable, Sendable {
        public let seasonID: Int64
        public let episodeID: Int64
        public let title: String
        public let pubIndex: String
        public let pubTime: String
        public let published: Bool
        public let cover: URL?
        public let epCover: URL?
        public var id: Int64 { episodeID }
        private enum CodingKeys: String, CodingKey {
            case seasonID = "season_id", episodeID = "episode_id", title, pubIndex = "pub_index", pubTime = "pub_time"
            case published, cover, epCover = "ep_cover"
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            seasonID = try c.decode(Int64.self, forKey: .seasonID)
            episodeID = (try? c.decode(Int64.self, forKey: .episodeID)) ?? 0
            title = (try? c.decode(String.self, forKey: .title)) ?? ""
            pubIndex = (try? c.decode(String.self, forKey: .pubIndex)) ?? ""
            pubTime = (try? c.decode(String.self, forKey: .pubTime)) ?? ""
            published = ((try? c.decode(Int.self, forKey: .published)) ?? 0) == 1
            cover = secureURL(try? c.decode(String.self, forKey: .cover))
            epCover = secureURL(try? c.decode(String.self, forKey: .epCover))
        }
    }
    public let date: String
    public let dateTimestamp: Int
    public let dayOfWeek: Int
    public let isToday: Bool
    public let episodes: [Episode]
    public var id: Int { dateTimestamp }
    private enum CodingKeys: String, CodingKey {
        case date, dateTimestamp = "date_ts", dayOfWeek = "day_of_week", isToday = "is_today", episodes
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = (try? c.decode(String.self, forKey: .date)) ?? ""
        dateTimestamp = (try? c.decode(Int.self, forKey: .dateTimestamp)) ?? 0
        dayOfWeek = (try? c.decode(Int.self, forKey: .dayOfWeek)) ?? 0
        isToday = ((try? c.decode(Int.self, forKey: .isToday)) ?? 0) == 1
        episodes = (try? c.decode([Lossy<Episode>].self, forKey: .episodes).compactMap(\.value)) ?? []
    }
}

// MARK: 番剧详情

public struct BangumiSeasonEndpoint: BiliEndpoint {
    public typealias Response = PGCEnvelope<BangumiSeason>
    public let host = "api.bilibili.com"
    public let path = "/pgc/view/web/season"
    private let query: URLQueryItem
    public var queryItems: [URLQueryItem] { [query] }
    public init(seasonID: Int64) { query = .init(name: "season_id", value: String(seasonID)) }
    public init(episodeID: Int64) { query = .init(name: "ep_id", value: String(episodeID)) }
}

public struct BangumiEpisode: Identifiable, Hashable, Sendable {
    public let epID: Int64
    public let aid: Int64
    public let cid: Int64
    public let bvid: String
    /// "1" / "SP1" / "PV"。
    public let number: String
    public let longTitle: String
    /// "第1话 残酷"。
    public let showTitle: String
    public let badge: String
    public let cover: URL?
    public let durationSeconds: Int
    /// 画面宽高比；剧集信息里没给就是 nil。
    public var aspect: Double? = nil
    public var id: Int64 { epID }
}

public extension BangumiEpisode {
    /// 分集名："第2话 吃七草粥"。
    var displayName: String {
        if !showTitle.isEmpty { return showTitle }
        return longTitle.isEmpty ? "第\(number)话" : "第\(number)话 \(longTitle)"
    }
}

public extension BangumiSeason {
    /// 播放页标题："番剧名 分集名"。分集稿件自己的标题只是"【合集】番剧名 2"这类编号，不拿来显示。
    func playbackTitle(bvid: String) -> String? {
        guard let episode = episodes.first(where: { $0.bvid == bvid }) else { return nil }
        let name = episode.displayName
        if name.contains(title) { return name }
        // 电影等只有一集的，分集名常是"正片"。
        return name == "正片" ? title : "\(title) \(name)"
    }
}

public struct BangumiSeasonRef: Identifiable, Hashable, Sendable {
    public let seasonID: Int64
    public let title: String
    public let cover: URL?
    public let badge: String
    public var id: Int64 { seasonID }
}

public struct BangumiSeason: Decodable, Sendable {
    public let seasonID: Int64
    public let title: String
    public let cover: URL?
    public let evaluate: String
    public let actors: String
    public let staff: String
    public let styles: [String]
    public let areas: [String]
    public let score: Double?
    public let ratingCount: Int
    public let views: Int64
    public let danmakus: Int64
    public let followText: String
    public let newEpDesc: String
    public let isFinish: Bool
    public let pubTimeShow: String
    public let episodes: [BangumiEpisode]
    public let seasons: [BangumiSeasonRef]
    /// 1 番剧 / 2 电影 / 3 纪录片 / 4 国创 / 5 电视剧，上报观看进度时要带。
    public let type: Int
    /// 账号记录的观看进度（登录后才有）。`seconds == -1` 表示这一集已看完。
    public let accountProgress: (epID: Int64, seconds: Int)?

    private struct UserStatus: Decodable {
        struct Progress: Decodable {
            let lastEpID: Int64?; let lastTime: Int?
            enum CodingKeys: String, CodingKey { case lastEpID = "last_ep_id", lastTime = "last_time" }
        }
        let progress: Progress?
    }

    private struct Ep: Decodable {
        let id: Int64; let aid: Int64; let cid: Int64; let bvid: String
        let title: String?; let longTitle: String?; let showTitle: String?; let badge: String?
        let cover: String?; let duration: Int?
        let dimension: VideoDetailPayload.Dimension?
        enum CodingKeys: String, CodingKey {
            case id, aid, cid, bvid, title, longTitle = "long_title", showTitle = "show_title", badge, cover, duration, dimension
        }
    }
    private struct Ref: Decodable {
        let seasonID: Int64; let title: String?; let seasonTitle: String?; let cover: String?; let badge: String?
        enum CodingKeys: String, CodingKey { case seasonID = "season_id", title, seasonTitle = "season_title", cover, badge }
    }
    private struct Named: Decodable { let name: String? }
    private struct Rating: Decodable { let score: Double?; let count: Int? }
    private struct Stat: Decodable { let views: Int64?; let danmakus: Int64?; let followText: String?
        enum CodingKeys: String, CodingKey { case views, danmakus, followText = "follow_text" } }
    private struct NewEp: Decodable { let desc: String? }
    private struct Publish: Decodable { let isFinish: Int?; let pubTimeShow: String?
        enum CodingKeys: String, CodingKey { case isFinish = "is_finish", pubTimeShow = "pub_time_show" } }

    private enum CodingKeys: String, CodingKey {
        case seasonID = "season_id", title, cover, evaluate, actors, staff, styles, areas, rating, stat
        case newEp = "new_ep", publish, episodes, seasons, type, userStatus = "user_status"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seasonID = try c.decode(Int64.self, forKey: .seasonID)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        cover = secureURL(try? c.decode(String.self, forKey: .cover))
        evaluate = (try? c.decode(String.self, forKey: .evaluate)) ?? ""
        actors = (try? c.decode(String.self, forKey: .actors)) ?? ""
        staff = (try? c.decode(String.self, forKey: .staff)) ?? ""
        styles = (try? c.decode([String].self, forKey: .styles)) ?? []
        areas = ((try? c.decode([Named].self, forKey: .areas)) ?? []).compactMap(\.name)
        let rating = try? c.decode(Rating.self, forKey: .rating)
        score = rating?.score; ratingCount = rating?.count ?? 0
        let stat = try? c.decode(Stat.self, forKey: .stat)
        views = stat?.views ?? 0; danmakus = stat?.danmakus ?? 0; followText = stat?.followText ?? ""
        newEpDesc = (try? c.decode(NewEp.self, forKey: .newEp))?.desc ?? ""
        let publish = try? c.decode(Publish.self, forKey: .publish)
        isFinish = (publish?.isFinish ?? 0) == 1
        pubTimeShow = publish?.pubTimeShow ?? ""
        type = (try? c.decode(Int.self, forKey: .type)) ?? 1
        let progress = (try? c.decode(UserStatus.self, forKey: .userStatus))?.progress
        accountProgress = progress?.lastEpID.flatMap { $0 > 0 ? (epID: $0, seconds: progress?.lastTime ?? 0) : nil }
        episodes = ((try? c.decode([Lossy<Ep>].self, forKey: .episodes)) ?? []).compactMap(\.value).map {
            BangumiEpisode(epID: $0.id, aid: $0.aid, cid: $0.cid, bvid: $0.bvid, number: $0.title ?? "",
                           longTitle: $0.longTitle ?? "", showTitle: $0.showTitle ?? "", badge: $0.badge ?? "",
                           cover: secureURL($0.cover), durationSeconds: ($0.duration ?? 0) / 1000, aspect: $0.dimension?.aspect)
        }
        seasons = ((try? c.decode([Lossy<Ref>].self, forKey: .seasons)) ?? []).compactMap(\.value).map {
            BangumiSeasonRef(seasonID: $0.seasonID, title: $0.seasonTitle ?? $0.title ?? "", cover: secureURL($0.cover), badge: $0.badge ?? "")
        }
    }
}

// MARK: 搜索

public struct BangumiSearchEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<BangumiSearchPayload>
    public let signedItems: WBISigner.SignedQuery
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/wbi/search/type"
    public var queryItems: [URLQueryItem] { signedItems.items }
    public init(signedItems: WBISigner.SignedQuery) { self.signedItems = signedItems }
}

public struct BangumiSearchPayload: Decodable, Sendable {
    public let cards: [BangumiCard]
    public let numPages: Int?
    private struct Score: Decodable { let score: Double? }
    private struct Badge: Decodable { let text: String? }
    private struct Item: Decodable {
        let seasonID: Int64; let title: String; let cover: String?; let indexShow: String?
        let styles: String?; let areas: String?; let mediaScore: Score?; let badges: [Badge]?
        enum CodingKeys: String, CodingKey {
            case seasonID = "season_id", title, cover, indexShow = "index_show", styles, areas
            case mediaScore = "media_score", badges
        }
    }
    private enum CodingKeys: String, CodingKey { case result, numPages }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let items = (try? c.decode([Lossy<Item>].self, forKey: .result).compactMap(\.value)) ?? []
        numPages = try? c.decode(Int.self, forKey: .numPages)
        cards = items.map { i in
            let sub = [i.areas, i.indexShow].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            return BangumiCard(seasonID: i.seasonID, title: bangumiPlainTitle(i.title), cover: secureURL(i.cover), horizontalCover: nil,
                               subtitle: sub,
                               badge: i.badges?.compactMap(\.text).first { $0.contains("会员") || $0.contains("独家") || $0.contains("免费") } ?? "",
                               score: i.mediaScore?.score.flatMap { $0 > 0 ? String(format: "%.1f", $0) : nil } ?? "", follow: "", rank: nil)
        }
    }
}
