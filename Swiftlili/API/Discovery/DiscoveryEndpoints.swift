import Foundation

struct RecommendedEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<RecommendedPayload>
    let page: Int
    let host = "api.bilibili.com"
    let path = "/x/web-interface/index/top/feed/rcmd"
    var queryItems: [URLQueryItem] {
        [.init(name: "ps", value: "20"), .init(name: "fresh_idx", value: String(page)),
         .init(name: "feed_version", value: "V8")]
    }
}

struct PopularEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<PopularPayload>
    let page: Int
    let host = "api.bilibili.com"
    let path = "/x/web-interface/popular"
    var queryItems: [URLQueryItem] { [.init(name: "pn", value: String(page)), .init(name: "ps", value: "20")] }
}

struct SearchEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<SearchPayload>
    let keyword: String
    let page: Int
    let host = "api.bilibili.com"
    let path = "/x/web-interface/search/all/v2"
    var queryItems: [URLQueryItem] {
        [.init(name: "keyword", value: keyword), .init(name: "page", value: String(page))]
    }
}

struct UserSearchEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<UserSearchPayload>
    let signedItems: WBISigner.SignedQuery
    let host = "api.bilibili.com"
    let path = "/x/web-interface/wbi/search/type"
    var queryItems: [URLQueryItem] { signedItems.items }
}

struct LiveSearchEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<LiveSearchPayload>
    let signedItems: WBISigner.SignedQuery
    let host = "api.bilibili.com"
    let path = "/x/web-interface/wbi/search/type"
    var queryItems: [URLQueryItem] { signedItems.items }
}

/// `search_type=live_room` 的结果：直接是直播间数组。
struct LiveSearchPayload: Decodable, Sendable {
    let rooms: [SearchLiveRoom]
    private enum CodingKeys: String, CodingKey { case result }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rooms = (try? c.decode([Lossy<SearchLiveRoom>].self, forKey: .result).compactMap(\.value)) ?? []
    }
}

struct SearchLiveRoom: Decodable, Sendable {
    let roomid: Int64
    let title: String
    let uname: String
    let uid: Int64?
    let cover: String?
    let userCover: String?
    let online: Int?
    let areaName: String?
    let liveStatus: Int?
    enum CodingKeys: String, CodingKey {
        case roomid, title, uname, uid, cover, online
        case userCover = "user_cover"; case areaName = "cate_name"; case liveStatus = "live_status"
    }
}

struct SearchSuggestionEndpoint: BiliEndpoint {
    typealias Response = SearchSuggestionResponse
    let keyword: String
    let host = "s.search.bilibili.com"
    let path = "/main/suggest"
    var queryItems: [URLQueryItem] {
        [
            .init(name: "term", value: keyword),
            .init(name: "main_ver", value: "v1")
        ]
    }
}

struct SearchSuggestionResponse: Decodable, Sendable {
    let code: Int
    let result: SearchSuggestionPayload?
}

struct SearchSuggestionPayload: Decodable, Sendable {
    let tag: [SearchSuggestion]
}

struct SearchSuggestion: Decodable, Sendable {
    let value: String
}

struct UserSearchPayload: Decodable, Sendable {
    let result: [SearchUser]
    let numPages: Int
    var users: [SearchUser] { result }

    private enum CodingKeys: String, CodingKey {
        case result
        case numPages = "numPages"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        result = (try? container.decode([Lossy<SearchUser>].self, forKey: .result).compactMap(\.value)) ?? []
        numPages = (try? container.decode(Int.self, forKey: .numPages)) ?? 0
    }
}

struct SearchUser: Decodable, Sendable, Identifiable {
    let mid: Int64
    let uname: String
    let usign: String?
    let upic: String
    let fans: Int?
    let videos: Int?
    var id: Int64 { mid }
}

struct Lossy<Value: Decodable & Sendable>: Decodable, Sendable {
    let value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

struct RecommendedPayload: Decodable, Sendable {
    let item: [APIVideo]
    private enum CodingKeys: String, CodingKey { case item }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        item = try container.decode([Lossy<APIVideo>].self, forKey: .item).compactMap(\.value)
    }
}
struct PopularPayload: Decodable, Sendable { let list: [APIVideo]; let noMore: Bool?; enum CodingKeys: String, CodingKey { case list; case noMore = "no_more" } }

struct SearchPayload: Decodable, Sendable {
    let result: [SearchResultBlock]
    var videos: [SearchVideo] { result.first(where: { $0.resultType == "video" })?.data ?? [] }
    private enum CodingKeys: String, CodingKey { case result }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        result = (try? container.decode([Lossy<SearchResultBlock>].self, forKey: .result).compactMap(\.value)) ?? []
    }
}

struct SearchResultBlock: Decodable, Sendable {
    let resultType: String
    let data: [SearchVideo]?
    enum CodingKeys: String, CodingKey { case resultType = "result_type"; case data }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        resultType = try container.decode(String.self, forKey: .resultType)
        data = resultType == "video" ? try container.decodeIfPresent([Lossy<SearchVideo>].self, forKey: .data)?.compactMap(\.value) : nil
    }
}

struct SearchVideo: Decodable, Sendable {
    let bvid: String
    let title: String
    let pic: String
    let author: String
    let play: Int?
    let danmaku: Int?
    /// 评论数
    let review: Int?
    let duration: String?
    let pubdate: Int?
}

struct APIVideo: Decodable, Sendable {
    struct Owner: Decodable, Sendable { let mid: Int64; let name: String }
    struct Stat: Decodable, Sendable { let view: Int?; let danmaku: Int?; let reply: Int? }
    let bvid: String
    let title: String
    let pic: String
    let owner: Owner
    let stat: Stat
    let duration: Int
    let pubdate: Int?
}
