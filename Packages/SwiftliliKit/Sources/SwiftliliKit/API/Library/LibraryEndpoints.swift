import Foundation

public struct HistoryEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<HistoryPayload>
    public var max: Int64 = 0
    public var viewAt: Int = 0
    public var business = ""
    /// 类型过滤：archive 视频 / live 直播 / all 全部。
    public var type = "all"
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/history/cursor"
    public var queryItems: [URLQueryItem] {
        [
            .init(name: "max", value: String(max)),
            .init(name: "view_at", value: String(viewAt)),
            .init(name: "business", value: business),
            .init(name: "type", value: type)
        ]
    }
    public init(max: Int64 = 0, viewAt: Int = 0, business: String = "", type: String = "all") { self.max = max; self.viewAt = viewAt; self.business = business; self.type = type }
}

/// 搜索浏览记录（需登录）。`business`：all / archive / live。
public struct HistorySearchEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<HistorySearchPayload>
    public let keyword: String
    public let page: Int
    public let business: String
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/history/search"
    public var queryItems: [URLQueryItem] {
        [
            .init(name: "pn", value: String(page)),
            .init(name: "keyword", value: keyword),
            .init(name: "business", value: business)
        ]
    }
    public init(keyword: String, page: Int = 1, business: String = "all") { self.keyword = keyword; self.page = page; self.business = business }
}

public struct HistorySearchPayload: Decodable, Sendable {
    public let hasMore: Bool
    /// 没有结果时接口给 null。
    public let list: [HistoryItem]?
    public enum CodingKeys: String, CodingKey { case list; case hasMore = "has_more" }
}

public struct WatchLaterEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<WatchLaterPayload>
    public let host = "api.bilibili.com"
    public let path = "/x/v2/history/toview/web"
    public init() {}
}

public struct FavoriteFoldersEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<FavoriteFoldersPayload>
    public let mid: Int64
    public var rid: Int64? = nil
    public let host = "api.bilibili.com"
    public let path = "/x/v3/fav/folder/created/list-all"
    public var queryItems: [URLQueryItem] {
        var items: [URLQueryItem] = [.init(name: "up_mid", value: String(mid))]
        if let rid {
            items.append(.init(name: "rid", value: String(rid)))
            items.append(.init(name: "type", value: "2"))
        }
        return items
    }
    public init(mid: Int64, rid: Int64? = nil) { self.mid = mid; self.rid = rid }
}

public struct FavoriteResourcesEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<FavoriteResourcesPayload>
    public let folderID: Int64
    public let page: Int
    public let host = "api.bilibili.com"
    public let path = "/x/v3/fav/resource/list"
    public var queryItems: [URLQueryItem] {
        [.init(name: "media_id", value: String(folderID)), .init(name: "pn", value: String(page)),
         .init(name: "ps", value: "20"), .init(name: "platform", value: "web")]
    }
    public init(folderID: Int64, page: Int) { self.folderID = folderID; self.page = page }
}

public struct AddToWatchLaterEndpoint: BiliEndpoint {
    public typealias Response = LibraryActionResponse
    public let aid: Int64
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/v2/history/toview/add"
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
        [
            .init(name: "aid", value: String(aid)),
            .init(name: "csrf", value: csrf)
        ]
    }
    public init(aid: Int64, csrf: String) { self.aid = aid; self.csrf = csrf }
}

public struct RemoveFromWatchLaterEndpoint: BiliEndpoint {
    public typealias Response = LibraryActionResponse
    public let aid: Int64
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/v2/history/toview/del"
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
        [
            .init(name: "aid", value: String(aid)),
            .init(name: "csrf", value: csrf)
        ]
    }
    public init(aid: Int64, csrf: String) { self.aid = aid; self.csrf = csrf }
}

public struct AddToFavoriteEndpoint: BiliEndpoint {
    public typealias Response = LibraryActionResponse
    public let aid: Int64
    public let folderID: Int64
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/v3/fav/resource/deal"
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
        [
            .init(name: "rid", value: String(aid)),
            .init(name: "type", value: "2"),
            .init(name: "add_media_ids", value: String(folderID)),
            .init(name: "del_media_ids", value: ""),
            .init(name: "csrf", value: csrf)
        ]
    }
    public init(aid: Int64, folderID: Int64, csrf: String) { self.aid = aid; self.folderID = folderID; self.csrf = csrf }
}

public struct RemoveFromFavoriteEndpoint: BiliEndpoint {
    public typealias Response = LibraryActionResponse
    public let aid: Int64
    public let folderID: Int64
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/v3/fav/resource/deal"
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
        [
            .init(name: "rid", value: String(aid)),
            .init(name: "type", value: "2"),
            .init(name: "add_media_ids", value: ""),
            .init(name: "del_media_ids", value: String(folderID)),
            .init(name: "csrf", value: csrf)
        ]
    }
    public init(aid: Int64, folderID: Int64, csrf: String) { self.aid = aid; self.folderID = folderID; self.csrf = csrf }
}

public struct RemoveFromFavoriteFoldersEndpoint: BiliEndpoint {
    public typealias Response = LibraryActionResponse
    public let aid: Int64
    public let folderIDs: [Int64]
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/v3/fav/resource/deal"
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
        [
            .init(name: "rid", value: String(aid)),
            .init(name: "type", value: "2"),
            .init(name: "add_media_ids", value: ""),
            .init(name: "del_media_ids", value: folderIDs.map(String.init).joined(separator: ",")),
            .init(name: "csrf", value: csrf)
        ]
    }
    public init(aid: Int64, folderIDs: [Int64], csrf: String) { self.aid = aid; self.folderIDs = folderIDs; self.csrf = csrf }
}

/// 删除一条浏览记录。`key` 见 `HistoryItem.deleteKey`。
public struct DeleteHistoryEndpoint: BiliEndpoint {
    public typealias Response = LibraryActionResponse
    public let key: String
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/v2/history/delete"
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
        [
            .init(name: "kid", value: key),
            .init(name: "csrf", value: csrf)
        ]
    }
    public init(key: String, csrf: String) { self.key = key; self.csrf = csrf }
}

public struct LibraryActionResponse: Decodable, Sendable {
    public let code: Int
    public let message: String
}

public struct HistoryPayload: Decodable, Sendable {
    public struct Cursor: Decodable, Sendable {
        public let max: Int64
        public let viewAt: Int
        public let business: String
        public let pageSize: Int?

        public enum CodingKeys: String, CodingKey {
            case max, business
            case viewAt = "view_at"
            case pageSize = "ps"
        }
    }

    public let cursor: Cursor
    public let list: [HistoryItem]
}
public struct HistoryItem: Decodable, Sendable {
    public struct Identity: Decodable, Sendable { public var bvid: String?; public let business: String; public let oid: Int64?; public let epid: Int64? }
    public let title: String; public let cover: String; public let authorName: String; public let authorMid: Int64
    public let duration: Int; public let progress: Int; public let viewAt: Int; public var history: Identity
    /// 直播记录：1 直播中，0 未开播，2 轮播。
    public let liveStatus: Int?
    public enum CodingKeys: String, CodingKey {
        case title, cover, duration, progress, history
        case liveStatus = "live_status"
        case authorName = "author_name"; case authorMid = "author_mid"; case viewAt = "view_at"
    }
    /// 删除接口用的记录标识：`类型_编号`（视频是稿件号，番剧是 season_id，直播是房间号）。
    public var deleteKey: String? { history.oid.map { "\(history.business)_\($0)" } }
}

public struct WatchLaterPayload: Decodable, Sendable { public let count: Int; public let list: [WatchLaterItem] }
public struct WatchLaterItem: Decodable, Sendable {
    public struct Owner: Decodable, Sendable { public let mid: Int64; public let name: String }
    public struct Stat: Decodable, Sendable { public let view: Int; public let danmaku: Int?; public let reply: Int? }
    public let bvid: String; public let title: String; public let pic: String; public let duration: Int; public let owner: Owner; public let stat: Stat
    public var dimension: VideoDetailPayload.Dimension? = nil
}

public struct FavoriteFoldersPayload: Decodable, Sendable { public let list: [FavoriteFolder]? }
public struct FavoriteFolder: Decodable, Sendable, Identifiable {
    public let id: Int64
    public let title: String
    public let mediaCount: Int
    public let favState: Int?
    public enum CodingKeys: String, CodingKey {
        case id, title
        case mediaCount = "media_count"
        case favState = "fav_state"
    }
    public init(id: Int64, title: String, mediaCount: Int, favState: Int?) { self.id = id; self.title = title; self.mediaCount = mediaCount; self.favState = favState }
}
public struct FavoriteResourcesPayload: Decodable, Sendable { public let medias: [FavoriteMedia]?; public let hasMore: Bool; enum CodingKeys: String, CodingKey { case medias; case hasMore = "has_more" } }
public struct FavoriteMedia: Decodable, Sendable {
    public struct Upper: Decodable, Sendable { public let mid: Int64; public let name: String }
    public struct Count: Decodable, Sendable { public let play: Int; public let danmaku: Int? }
    public let bvid: String; public let title: String; public let cover: String; public let upper: Upper; public let duration: Int; public let cntInfo: Count
    public enum CodingKeys: String, CodingKey { case bvid, title, cover, upper, duration; case cntInfo = "cnt_info" }
}
