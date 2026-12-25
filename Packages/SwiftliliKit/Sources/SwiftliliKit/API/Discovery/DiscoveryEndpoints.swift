import Foundation

public struct RecommendedEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<RecommendedPayload>
    public let page: Int
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/index/top/feed/rcmd"
    public var queryItems: [URLQueryItem] {
        [.init(name: "ps", value: "20"), .init(name: "fresh_idx", value: String(page)),
         .init(name: "feed_version", value: "V8")]
    }
    public init(page: Int) { self.page = page }
}

public struct PopularEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<PopularPayload>
    public let page: Int
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/popular"
    public var queryItems: [URLQueryItem] { [.init(name: "pn", value: String(page)), .init(name: "ps", value: "20")] }
    public init(page: Int) { self.page = page }
}

public struct SearchEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<SearchPayload>
    public let keyword: String
    public let page: Int
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/search/all/v2"
    public var queryItems: [URLQueryItem] {
        [.init(name: "keyword", value: keyword), .init(name: "page", value: String(page))]
    }
    public init(keyword: String, page: Int) { self.keyword = keyword; self.page = page }
}

public struct UserSearchEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<UserSearchPayload>
    public let signedItems: WBISigner.SignedQuery
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/wbi/search/type"
    public var queryItems: [URLQueryItem] { signedItems.items }
    public init(signedItems: WBISigner.SignedQuery) { self.signedItems = signedItems }
}

public struct LiveSearchEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<LiveSearchPayload>
    public let signedItems: WBISigner.SignedQuery
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/wbi/search/type"
    public var queryItems: [URLQueryItem] { signedItems.items }
    public init(signedItems: WBISigner.SignedQuery) { self.signedItems = signedItems }
}

/// `search_type=live_room` 的结果：直接是直播间数组。
public struct LiveSearchPayload: Decodable, Sendable {
    public let rooms: [SearchLiveRoom]
    private enum CodingKeys: String, CodingKey { case result }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rooms = (try? c.decode([Lossy<SearchLiveRoom>].self, forKey: .result).compactMap(\.value)) ?? []
    }
}

public struct SearchLiveRoom: Decodable, Sendable {
    public let roomid: Int64
    public let title: String
    public let uname: String
    public let uid: Int64?
    public let cover: String?
    public let userCover: String?
    public let online: Int?
    public let areaName: String?
    public let liveStatus: Int?
    public enum CodingKeys: String, CodingKey {
        case roomid, title, uname, uid, cover, online
        case userCover = "user_cover"; case areaName = "cate_name"; case liveStatus = "live_status"
    }
}

public struct SearchSuggestionEndpoint: BiliEndpoint {
    public typealias Response = SearchSuggestionResponse
    public let keyword: String
    public let host = "s.search.bilibili.com"
    public let path = "/main/suggest"
    public var queryItems: [URLQueryItem] {
        [
            .init(name: "term", value: keyword),
            .init(name: "main_ver", value: "v1")
        ]
    }
    public init(keyword: String) { self.keyword = keyword }
}

public struct SearchSuggestionResponse: Decodable, Sendable {
    public let code: Int
    public let result: SearchSuggestionPayload?
}

public struct SearchSuggestionPayload: Decodable, Sendable {
    public let tag: [SearchSuggestion]
}

public struct SearchSuggestion: Decodable, Sendable {
    public let value: String
}

public struct UserSearchPayload: Decodable, Sendable {
    public let result: [SearchUser]
    public let numPages: Int
    public var users: [SearchUser] { result }

    private enum CodingKeys: String, CodingKey {
        case result
        case numPages = "numPages"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        result = (try? container.decode([Lossy<SearchUser>].self, forKey: .result).compactMap(\.value)) ?? []
        numPages = (try? container.decode(Int.self, forKey: .numPages)) ?? 0
    }
}

public struct SearchUser: Decodable, Sendable, Identifiable {
    public let mid: Int64
    public let uname: String
    public let usign: String?
    public let upic: String
    public let fans: Int?
    public let videos: Int?
    public var id: Int64 { mid }
}

public struct Lossy<Value: Decodable & Sendable>: Decodable, Sendable {
    public let value: Value?
    public init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

public struct RecommendedPayload: Decodable, Sendable {
    public let item: [APIVideo]
    private enum CodingKeys: String, CodingKey { case item }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        item = try container.decode([Lossy<APIVideo>].self, forKey: .item).compactMap(\.value)
    }
}
public struct PopularPayload: Decodable, Sendable { public let list: [APIVideo]; public let noMore: Bool?; enum CodingKeys: String, CodingKey { case list; case noMore = "no_more" } }

public struct SearchPayload: Decodable, Sendable {
    public let result: [SearchResultBlock]
    public var videos: [SearchVideo] { result.first(where: { $0.resultType == "video" })?.data ?? [] }
    private enum CodingKeys: String, CodingKey { case result }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        result = (try? container.decode([Lossy<SearchResultBlock>].self, forKey: .result).compactMap(\.value)) ?? []
    }
}

public struct SearchResultBlock: Decodable, Sendable {
    public let resultType: String
    public let data: [SearchVideo]?
    public enum CodingKeys: String, CodingKey { case resultType = "result_type"; case data }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        resultType = try container.decode(String.self, forKey: .resultType)
        data = resultType == "video" ? try container.decodeIfPresent([Lossy<SearchVideo>].self, forKey: .data)?.compactMap(\.value) : nil
    }
}

public struct SearchVideo: Decodable, Sendable {
    public let bvid: String
    public let title: String
    public let pic: String
    public let author: String
    public let play: Int?
    public let danmaku: Int?
    /// 评论数
    public let review: Int?
    public let duration: String?
    public let pubdate: Int?
}

public struct APIVideo: Decodable, Sendable {
    public struct Owner: Decodable, Sendable { public let mid: Int64; public let name: String }
    public struct Stat: Decodable, Sendable { public let view: Int?; public let danmaku: Int?; public let reply: Int? }
    public let bvid: String
    public let title: String
    public let pic: String
    public let owner: Owner
    public let stat: Stat
    public let duration: Int
    public let pubdate: Int?
    public var dimension: VideoDetailPayload.Dimension? = nil
}
