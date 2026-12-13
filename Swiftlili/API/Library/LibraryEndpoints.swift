import Foundation

struct HistoryEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<HistoryPayload>
    var max: Int64 = 0
    var viewAt: Int = 0
    var business = ""
    /// 类型过滤：archive 视频 / live 直播 / all 全部。
    var type = "all"
    let host = "api.bilibili.com"
    let path = "/x/web-interface/history/cursor"
    var queryItems: [URLQueryItem] {
        [
            .init(name: "max", value: String(max)),
            .init(name: "view_at", value: String(viewAt)),
            .init(name: "business", value: business),
            .init(name: "type", value: type)
        ]
    }
}

struct WatchLaterEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<WatchLaterPayload>
    let host = "api.bilibili.com"
    let path = "/x/v2/history/toview/web"
}

struct FavoriteFoldersEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<FavoriteFoldersPayload>
    let mid: Int64
    var rid: Int64? = nil
    let host = "api.bilibili.com"
    let path = "/x/v3/fav/folder/created/list-all"
    var queryItems: [URLQueryItem] {
        var items: [URLQueryItem] = [.init(name: "up_mid", value: String(mid))]
        if let rid {
            items.append(.init(name: "rid", value: String(rid)))
            items.append(.init(name: "type", value: "2"))
        }
        return items
    }
}

struct FavoriteResourcesEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<FavoriteResourcesPayload>
    let folderID: Int64
    let page: Int
    let host = "api.bilibili.com"
    let path = "/x/v3/fav/resource/list"
    var queryItems: [URLQueryItem] {
        [.init(name: "media_id", value: String(folderID)), .init(name: "pn", value: String(page)),
         .init(name: "ps", value: "20"), .init(name: "platform", value: "web")]
    }
}

struct AddToWatchLaterEndpoint: BiliEndpoint {
    typealias Response = LibraryActionResponse
    let aid: Int64
    let csrf: String
    let host = "api.bilibili.com"
    let path = "/x/v2/history/toview/add"
    let method: HTTPMethod = .post
    var bodyItems: [URLQueryItem] {
        [
            .init(name: "aid", value: String(aid)),
            .init(name: "csrf", value: csrf)
        ]
    }
}

struct RemoveFromWatchLaterEndpoint: BiliEndpoint {
    typealias Response = LibraryActionResponse
    let aid: Int64
    let csrf: String
    let host = "api.bilibili.com"
    let path = "/x/v2/history/toview/del"
    let method: HTTPMethod = .post
    var bodyItems: [URLQueryItem] {
        [
            .init(name: "aid", value: String(aid)),
            .init(name: "csrf", value: csrf)
        ]
    }
}

struct AddToFavoriteEndpoint: BiliEndpoint {
    typealias Response = LibraryActionResponse
    let aid: Int64
    let folderID: Int64
    let csrf: String
    let host = "api.bilibili.com"
    let path = "/x/v3/fav/resource/deal"
    let method: HTTPMethod = .post
    var bodyItems: [URLQueryItem] {
        [
            .init(name: "rid", value: String(aid)),
            .init(name: "type", value: "2"),
            .init(name: "add_media_ids", value: String(folderID)),
            .init(name: "del_media_ids", value: ""),
            .init(name: "csrf", value: csrf)
        ]
    }
}

struct RemoveFromFavoriteEndpoint: BiliEndpoint {
    typealias Response = LibraryActionResponse
    let aid: Int64
    let folderID: Int64
    let csrf: String
    let host = "api.bilibili.com"
    let path = "/x/v3/fav/resource/deal"
    let method: HTTPMethod = .post
    var bodyItems: [URLQueryItem] {
        [
            .init(name: "rid", value: String(aid)),
            .init(name: "type", value: "2"),
            .init(name: "add_media_ids", value: ""),
            .init(name: "del_media_ids", value: String(folderID)),
            .init(name: "csrf", value: csrf)
        ]
    }
}

struct RemoveFromFavoriteFoldersEndpoint: BiliEndpoint {
    typealias Response = LibraryActionResponse
    let aid: Int64
    let folderIDs: [Int64]
    let csrf: String
    let host = "api.bilibili.com"
    let path = "/x/v3/fav/resource/deal"
    let method: HTTPMethod = .post
    var bodyItems: [URLQueryItem] {
        [
            .init(name: "rid", value: String(aid)),
            .init(name: "type", value: "2"),
            .init(name: "add_media_ids", value: ""),
            .init(name: "del_media_ids", value: folderIDs.map(String.init).joined(separator: ",")),
            .init(name: "csrf", value: csrf)
        ]
    }
}

struct LibraryActionResponse: Decodable, Sendable {
    let code: Int
    let message: String
}

struct HistoryPayload: Decodable, Sendable {
    struct Cursor: Decodable, Sendable {
        let max: Int64
        let viewAt: Int
        let business: String
        let pageSize: Int?

        enum CodingKeys: String, CodingKey {
            case max, business
            case viewAt = "view_at"
            case pageSize = "ps"
        }
    }

    let cursor: Cursor
    let list: [HistoryItem]
}
struct HistoryItem: Decodable, Sendable {
    struct Identity: Decodable, Sendable { let bvid: String?; let business: String; let oid: Int64? }
    let title: String; let cover: String; let authorName: String; let authorMid: Int64
    let duration: Int; let progress: Int; let viewAt: Int; let history: Identity
    /// 直播记录：1 直播中，0 未开播，2 轮播。
    let liveStatus: Int?
    enum CodingKeys: String, CodingKey {
        case title, cover, duration, progress, history
        case liveStatus = "live_status"
        case authorName = "author_name"; case authorMid = "author_mid"; case viewAt = "view_at"
    }
}

struct WatchLaterPayload: Decodable, Sendable { let count: Int; let list: [WatchLaterItem] }
struct WatchLaterItem: Decodable, Sendable {
    struct Owner: Decodable, Sendable { let mid: Int64; let name: String }
    struct Stat: Decodable, Sendable { let view: Int; let danmaku: Int?; let reply: Int? }
    let bvid: String; let title: String; let pic: String; let duration: Int; let owner: Owner; let stat: Stat
}

struct FavoriteFoldersPayload: Decodable, Sendable { let list: [FavoriteFolder]? }
struct FavoriteFolder: Decodable, Sendable, Identifiable {
    let id: Int64
    let title: String
    let mediaCount: Int
    let favState: Int?
    enum CodingKeys: String, CodingKey {
        case id, title
        case mediaCount = "media_count"
        case favState = "fav_state"
    }
}
struct FavoriteResourcesPayload: Decodable, Sendable { let medias: [FavoriteMedia]?; let hasMore: Bool; enum CodingKeys: String, CodingKey { case medias; case hasMore = "has_more" } }
struct FavoriteMedia: Decodable, Sendable {
    struct Upper: Decodable, Sendable { let mid: Int64; let name: String }
    struct Count: Decodable, Sendable { let play: Int; let danmaku: Int? }
    let bvid: String; let title: String; let cover: String; let upper: Upper; let duration: Int; let cntInfo: Count
    enum CodingKeys: String, CodingKey { case bvid, title, cover, upper, duration; case cntInfo = "cnt_info" }
}
