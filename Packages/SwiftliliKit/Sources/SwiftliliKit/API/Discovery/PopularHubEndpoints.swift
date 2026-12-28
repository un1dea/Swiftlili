import Foundation

// 官网「热门」聚合页（bilibili.com/v/popular）的各个栏目。综合热门用 `PopularEndpoint`，番剧类排行用 `BangumiRankEndpoint`。

/// 列表项 = 普通视频字段 + 栏目自带的一句话（推荐理由 / 入选成就）。
public struct HubVideo: Decodable, Sendable {
    public let video: APIVideo
    public let note: String
    private struct Reason: Decodable { let content: String? }
    private enum CodingKeys: String, CodingKey { case reason = "rcmd_reason", achievement }

    public init(from decoder: Decoder) throws {
        video = try APIVideo(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // 综合热门的 `rcmd_reason` 是对象，每周必看的是字符串。
        // 入站必刷的入选理由在 `achievement`，它的 `rcmd_reason` 是个空对象，所以取第一个非空的。
        note = [try? c.decode(String.self, forKey: .achievement),
                try? c.decode(String.self, forKey: .reason),
                (try? c.decode(Reason.self, forKey: .reason))?.content]
            .compactMap { $0 }.first { !$0.isEmpty } ?? ""
    }
}

public struct HubVideoList: Decodable, Sendable {
    public let list: [HubVideo]
    public let noMore: Bool
    private enum CodingKeys: String, CodingKey { case list, noMore = "no_more" }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        list = try c.decode([Lossy<HubVideo>].self, forKey: .list).compactMap(\.value)
        noMore = (try? c.decode(Bool.self, forKey: .noMore)) ?? false
    }
}

/// 综合热门（带推荐理由）。
public struct HubPopularEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<HubVideoList>
    public let page: Int
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/popular"
    public var queryItems: [URLQueryItem] { [.init(name: "pn", value: String(page)), .init(name: "ps", value: "20")] }
    public init(page: Int) { self.page = page }
}

/// 每周必看的期数列表（新的在前）。
public struct WeeklyPeriodsEndpoint: BiliEndpoint {
    public struct Payload: Decodable, Sendable { public let list: [WeeklyPeriod] }
    public typealias Response = BiliEnvelope<Payload>
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/popular/series/list"
    public var signedItems: [String: String]? { ["web_location": "333.934"] }
    public init() {}
}

public struct WeeklyPeriod: Decodable, Sendable, Identifiable, Hashable {
    public let number: Int
    /// "2026第405期 12.18 - 12.24"
    public let name: String
    public let subject: String?
    public var id: Int { number }
}

public struct WeeklyEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<HubVideoList>
    public let number: Int
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/popular/series/one"
    public var signedItems: [String: String]? { ["number": String(number), "web_location": "333.934"] }
    public init(number: Int) { self.number = number }
}

/// 入站必刷：固定的近百个，一次给全。
public struct PreciousEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<HubVideoList>
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/popular/precious"
    public var queryItems: [URLQueryItem] { [.init(name: "page", value: "1"), .init(name: "page_size", value: "100")] }
    public init() {}
}

/// 投稿分区排行榜；`rid` 0 是全站。
public struct VideoRankEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<HubVideoList>
    public let rid: Int
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/ranking/v2"
    public var signedItems: [String: String]? { ["rid": String(rid), "type": "all", "web_location": "333.934"] }
    public init(rid: Int) { self.rid = rid }
}

/// 番剧以外的 PGC 排行（国创 4、纪录片 3、电影 2、电视剧 5、综艺 7）。
public struct SeasonRankEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<BangumiRankPayload>
    public let seasonType: Int
    public let host = "api.bilibili.com"
    public let path = "/pgc/season/rank/web/list"
    public var queryItems: [URLQueryItem] { [.init(name: "day", value: "3"), .init(name: "season_type", value: String(seasonType))] }
    public init(seasonType: Int) { self.seasonType = seasonType }
}

// MARK: 全站音乐榜

public enum MusicChartKind: Int, CaseIterable, Sendable {
    case hot = 1, remix = 3
    public var title: String { self == .hot ? "热歌榜" : "二创榜" }
}

public struct MusicPeriod: Decodable, Sendable, Identifiable, Hashable {
    public let id: Int
    /// 第几期（接口字段名就是 `priod`）。
    public let number: Int
    public let publishTime: Int
    private enum CodingKeys: String, CodingKey { case id = "ID", number = "priod", publishTime = "publish_time" }
}

public struct MusicPeriodsEndpoint: BiliEndpoint {
    /// 按年份分组。
    public struct Payload: Decodable, Sendable { public let list: [String: [MusicPeriod]] }
    public typealias Response = BiliEnvelope<Payload>
    public let kind: MusicChartKind
    public let host = "api.bilibili.com"
    public let path = "/x/copyright-music-publicity/toplist/all_period"
    public var queryItems: [URLQueryItem] { [.init(name: "list_type", value: String(kind.rawValue))] }
    public init(kind: MusicChartKind) { self.kind = kind }
}

public struct MusicTrack: Decodable, Sendable {
    public struct Arc: Decodable, Sendable { public let bvid: String?; public let cover: String?; public let title: String? }
    public let rank: Int
    /// 上一期的名次，0 是新上榜。
    public let lastRank: Int?
    public let title: String
    public let singer: String?
    public let heat: Int?
    public let creationBVID: String?
    public let creationCover: String?
    public let creationTitle: String?
    public let mvBVID: String?
    public let mvCover: String?
    public let arcs: [Arc]?
    private enum CodingKeys: String, CodingKey {
        case rank, lastRank = "last_rank", title = "music_title", singer, heat
        case creationBVID = "creation_bvid", creationCover = "creation_cover", creationTitle = "creation_title"
        case mvBVID = "mv_bvid", mvCover = "mv_cover", arcs = "arc_list"
    }

    /// 点这首歌打开哪个视频：热歌榜是代表作，二创榜是第一条投稿，都没有就用 MV。
    public var bvid: String? { [creationBVID, arcs?.first?.bvid, mvBVID].compactMap { $0 }.first { !$0.isEmpty } }
    public var videoTitle: String { [creationTitle, arcs?.first?.title].compactMap { $0 }.first { !$0.isEmpty } ?? "" }
    public var cover: URL? { Self.url([creationCover, arcs?.first?.cover, mvCover]) }
    /// 歌曲本身的方形封面，没有就退回视频封面。
    public var artwork: URL? { Self.url([mvCover, creationCover, arcs?.first?.cover]) }
    private static func url(_ candidates: [String?]) -> URL? {
        guard let raw = candidates.compactMap({ $0 }).first(where: { !$0.isEmpty }) else { return nil }
        return URL(string: raw.replacingOccurrences(of: "http://", with: "https://"))
    }
}

public struct MusicChartEndpoint: BiliEndpoint {
    public struct Payload: Decodable, Sendable { public let list: [MusicTrack] }
    public typealias Response = BiliEnvelope<Payload>
    public let periodID: Int
    public let host = "api.bilibili.com"
    public let path = "/x/copyright-music-publicity/toplist/music_list"
    public var queryItems: [URLQueryItem] { [.init(name: "list_id", value: String(periodID))] }
    public init(periodID: Int) { self.periodID = periodID }
}

// MARK: 手游热榜

public struct GameRankEndpoint: BiliEndpoint {
    public struct Item: Decodable, Sendable {
        public struct Archive: Decodable, Sendable {
            public struct Stat: Decodable, Sendable { public let view: Int?; public let danmaku: Int? }
            public let bvid: String
            public let pic: String
            public let title: String
            public let duration: Int
            public let stat: Stat
            public let owner: APIVideo.Owner
            private enum CodingKeys: String, CodingKey { case bvid = "bv_id", pic, title, duration, stat, owner }
        }
        public let rank: Int
        public let archive: Archive
        public let hours: Int?
        public let highest: Int?
        private enum CodingKeys: String, CodingKey { case rank, archive = "archive_info", hours = "cumulative_hours", highest = "highest_rank" }
    }
    public struct Payload: Decodable, Sendable {
        public let rankings: [Item]
        public let nextIndex: Int
        public let hasMore: Bool
        private enum CodingKeys: String, CodingKey { case rankings, nextIndex = "next_index", hasMore = "has_more" }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            rankings = try c.decode([Lossy<Item>].self, forKey: .rankings).compactMap(\.value)
            nextIndex = (try? c.decode(Int.self, forKey: .nextIndex)) ?? 0
            hasMore = (try? c.decode(Bool.self, forKey: .hasMore)) ?? false
        }
    }
    public typealias Response = BiliEnvelope<Payload>
    public let start: Int
    public let host = "line3-h5-pc-api.biligame.com"
    public let path = "/game/hot_ranking/latest/paged"
    public var queryItems: [URLQueryItem] { [.init(name: "start_index", value: String(start)), .init(name: "page_size", value: "20")] }
    /// 游戏站的域名不需要主站的登录态。
    public var sendsCookies: Bool { false }
    public init(start: Int) { self.start = start }
}
