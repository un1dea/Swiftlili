import Foundation

/// UP 主的合集（season）和系列（series）。B 站是两套东西，主页上放在一起列。
public struct UserCollectionsEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<UserCollectionsPayload>
    public static let pageSize = 20   // 接口上限
    public let mid: Int64
    public let page: Int
    public let host = "api.bilibili.com"
    public let path = "/x/polymer/web-space/seasons_series_list"
    public var queryItems: [URLQueryItem] {
        [.init(name: "mid", value: String(mid)), .init(name: "page_num", value: String(page)),
         .init(name: "page_size", value: String(Self.pageSize))]
    }
    public init(mid: Int64, page: Int) { self.mid = mid; self.page = page }
}

public struct UserCollectionsPayload: Decodable, Sendable {
    public struct Meta: Decodable, Sendable {
        public let seasonID: Int64?
        public let seriesID: Int64?
        public let name: String?
        public let title: String?
        public let cover: String?
        public let total: Int?
        enum CodingKeys: String, CodingKey { case name, title, cover, total; case seasonID = "season_id"; case seriesID = "series_id" }
    }
    public struct Entry: Decodable, Sendable { public let meta: Meta }
    public struct Page: Decodable, Sendable { public let total: Int }
    public struct Lists: Decodable, Sendable {
        public let page: Page
        public let seasons: [Entry]?
        public let series: [Entry]?
        enum CodingKeys: String, CodingKey { case page; case seasons = "seasons_list"; case series = "series_list" }
    }
    public let lists: Lists
    enum CodingKeys: String, CodingKey { case lists = "items_lists" }
}

/// 合集里的视频。`reversed` 是相对默认顺序：合集按 UP 主排的顺序，系列默认最新在前。
public struct SeasonArchivesEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<CollectionArchivesPayload>
    public let mid: Int64
    public let seasonID: Int64
    public let reversed: Bool
    public let page: Int
    public let host = "api.bilibili.com"
    public let path = "/x/polymer/web-space/seasons_archives_list"
    public var queryItems: [URLQueryItem] {
        [.init(name: "mid", value: String(mid)), .init(name: "season_id", value: String(seasonID)),
         .init(name: "sort_reverse", value: reversed ? "true" : "false"),
         .init(name: "page_num", value: String(page)), .init(name: "page_size", value: "30")]
    }
}

public struct SeriesArchivesEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<CollectionArchivesPayload>
    public let mid: Int64
    public let seriesID: Int64
    public let reversed: Bool
    public let page: Int
    public let host = "api.bilibili.com"
    public let path = "/x/series/archives"
    public var queryItems: [URLQueryItem] {
        [.init(name: "mid", value: String(mid)), .init(name: "series_id", value: String(seriesID)),
         .init(name: "sort", value: reversed ? "asc" : "desc"), .init(name: "only_normal", value: "true"),
         .init(name: "pn", value: String(page)), .init(name: "ps", value: "30")]
    }
}

public struct CollectionArchivesPayload: Decodable, Sendable {
    public struct Stat: Decodable, Sendable { public let view: Int?; public let danmaku: Int? }
    public struct Archive: Decodable, Sendable {
        public let bvid: String
        public let title: String
        public let pic: String
        public let duration: Int
        public let pubdate: Int
        public let stat: Stat?
    }
    public struct Page: Decodable, Sendable { public let total: Int }
    public let archives: [Archive]?
    public let page: Page?
}
