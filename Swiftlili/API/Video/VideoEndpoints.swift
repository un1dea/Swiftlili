import Foundation

struct VideoDetailEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<VideoDetailPayload>
    let bvid: String
    let host = "api.bilibili.com"
    let path = "/x/web-interface/view"
    var queryItems: [URLQueryItem] { [.init(name: "bvid", value: bvid)] }
}

struct VideoRelationEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<VideoRelationPayload>
    let aid: Int64
    let host = "api.bilibili.com"
    let path = "/x/web-interface/archive/relation"
    var queryItems: [URLQueryItem] { [.init(name: "aid", value: String(aid))] }
}

struct RelatedVideosEndpoint: BiliEndpoint {
    typealias Response = RelatedVideosResponse
    let bvid: String
    let host = "api.bilibili.com"
    let path = "/x/web-interface/archive/related"
    var queryItems: [URLQueryItem] { [.init(name: "bvid", value: bvid)] }
}

struct LikeVideoEndpoint: BiliEndpoint {
    typealias Response = VideoActionResponse
    let aid: Int64
    let isLike: Bool
    let csrf: String
    let host = "api.bilibili.com"
    let path = "/x/web-interface/archive/like"
    let method: HTTPMethod = .post
    var bodyItems: [URLQueryItem] {
        [
            .init(name: "aid", value: String(aid)),
            .init(name: "like", value: isLike ? "1" : "2"),
            .init(name: "csrf", value: csrf)
        ]
    }
}

struct CoinVideoEndpoint: BiliEndpoint {
    typealias Response = VideoActionResponse
    let aid: Int64
    let count: Int
    let csrf: String
    let host = "api.bilibili.com"
    let path = "/x/web-interface/coin/add"
    let method: HTTPMethod = .post
    var bodyItems: [URLQueryItem] {
        [
            .init(name: "aid", value: String(aid)),
            .init(name: "multiply", value: String(count)),
            // `select_like=1` 表示"投币时若尚未点赞则一并点赞"，与网页端一致。
            // 旧值恒为 "0"，后果是**投币永远不会连带点赞**（投完币点赞按钮
            // 仍是未点赞），而这正是投币弹窗里那句"同时点赞"的语义。
            .init(name: "select_like", value: "1"),
            .init(name: "csrf", value: csrf)
        ]
    }
}

struct SendDanmakuEndpoint: BiliEndpoint {
    typealias Response = VideoActionResponse
    let bvid: String
    let cid: Int64
    let message: String
    let progressMilliseconds: Int
    let csrf: String
    let host = "api.bilibili.com"
    let path = "/x/v2/dm/post"
    let method: HTTPMethod = .post

    var bodyItems: [URLQueryItem] {
        [
            .init(name: "type", value: "1"),
            .init(name: "oid", value: String(cid)),
            .init(name: "bvid", value: bvid),
            .init(name: "msg", value: message),
            .init(name: "progress", value: String(progressMilliseconds)),
            .init(name: "color", value: "16777215"),
            .init(name: "fontsize", value: "25"),
            .init(name: "pool", value: "0"),
            .init(name: "mode", value: "1"),
            .init(name: "rnd", value: String(Int(Date().timeIntervalSince1970))),
            .init(name: "csrf", value: csrf),
            .init(name: "csrf_token", value: csrf)
        ]
    }
}

struct PlayURLEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<PlayURLPayload>
    let bvid: String
    let cid: Int64
    let quality: Int
    let host = "api.bilibili.com"
    let path = "/x/player/playurl"
    var queryItems: [URLQueryItem] {
        [.init(name: "bvid", value: bvid), .init(name: "cid", value: String(cid)),
         .init(name: "qn", value: String(quality)), .init(name: "fnver", value: "0"),
         .init(name: "fnval", value: "4048"), .init(name: "fourk", value: "1")]
    }
}

struct HistoryHeartbeatEndpoint: BiliEndpoint {
    typealias Response = HeartbeatResponse
    let aid: Int64
    let bvid: String
    let cid: Int64
    let playedTime: Int
    let realTime: Int
    let startTimestamp: Int
    let csrf: String
    let host = "api.bilibili.com"
    let path = "/x/click-interface/web/heartbeat"
    let method: HTTPMethod = .post
    var bodyItems: [URLQueryItem] {
        [
            .init(name: "aid", value: String(aid)),
            .init(name: "bvid", value: bvid),
            .init(name: "cid", value: String(cid)),
            .init(name: "played_time", value: String(playedTime)),
            .init(name: "realtime", value: String(realTime)),
            .init(name: "start_ts", value: String(startTimestamp)),
            .init(name: "type", value: "3"),
            .init(name: "dt", value: "2"),
            .init(name: "play_type", value: "0"),
            .init(name: "csrf", value: csrf)
        ]
    }
}

struct HeartbeatResponse: Decodable, Sendable {
    let code: Int
    let message: String
}

struct VideoActionResponse: Decodable, Sendable {
    let code: Int
    let message: String
}

struct RelatedVideosResponse: Decodable, Sendable {
    let code: Int
    let message: String
    let data: [APIVideo]

    private enum CodingKeys: String, CodingKey { case code, message, data }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decode(Int.self, forKey: .code)
        message = try container.decode(String.self, forKey: .message)
        data = (try? container.decode([Lossy<APIVideo>].self, forKey: .data).compactMap(\.value)) ?? []
    }
}

struct VideoRelationPayload: Decodable, Sendable {
    let favorite: Bool
    let like: Bool
    let coin: Int
}

struct VideoDetailPayload: Decodable, Sendable {
    struct Owner: Decodable, Sendable { let mid: Int64; let name: String; let face: String }
    struct Page: Decodable, Sendable { let cid: Int64; let page: Int; let part: String; let duration: Int }
    struct Stat: Decodable, Sendable { let view: Int; let danmaku: Int; let reply: Int; let favorite: Int; let coin: Int; let share: Int; let like: Int }
    let bvid: String
    let aid: Int64
    let title: String
    let desc: String
    let pic: String
    let owner: Owner
    let pages: [Page]
    let stat: Stat
    /// 视频合集（B 站叫 `ugc_season`）。**不在任何合集里的稿件没有这个字段**，
    /// 所以必须可选；缺失不是错误。
    ///
    /// 实测：这个字段一次带回**整个合集**的全部剧集（例：61 集全在里面），
    /// 所以连续播放不需要再打 `seasons_archives_list` 那个分页接口。
    let season: VideoSeason?

    enum CodingKeys: String, CodingKey {
        case bvid, aid, title, desc, pic, owner, pages, stat
        case season = "ugc_season"
    }
}

struct VideoSeason: Decodable, Sendable {
    struct Section: Decodable, Sendable {
        let id: Int64?
        let title: String
        let episodes: [Episode]
    }

    struct Episode: Decodable, Sendable {
        /// 合集内的单集 id（`arc.aid` 之外的另一个编号，界面排序用不上，保留备查）。
        let id: Int64?
        let aid: Int64
        let bvid: String
        let cid: Int64
        let title: String
        /// 剧集时长。**实测单集对象顶层没有 `duration`**，只有 `arc.duration`
        /// 与 `page.duration`；两个都缺时才退化成 0。
        let arcDuration: Int?
        let pageDuration: Int?

        var duration: Int { arcDuration ?? pageDuration ?? 0 }

        private struct Arc: Decodable, Sendable { let duration: Int? }
        private struct Page: Decodable, Sendable { let duration: Int? }
        private enum CodingKeys: String, CodingKey {
            case id, aid, bvid, cid, title, arc, page
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decodeIfPresent(Int64.self, forKey: .id)
            aid = try container.decode(Int64.self, forKey: .aid)
            bvid = try container.decode(String.self, forKey: .bvid)
            cid = try container.decode(Int64.self, forKey: .cid)
            title = try container.decode(String.self, forKey: .title)
            arcDuration = (try? container.decodeIfPresent(Arc.self, forKey: .arc))??.duration
            pageDuration = (try? container.decodeIfPresent(Page.self, forKey: .page))??.duration
        }
    }

    let id: Int64?
    let title: String
    let sections: [Section]
    /// 付费合集。**不因此阻止播放** —— 是否真的有权限由 playurl 说话，
    /// 预判容易误伤能看的稿件。
    let isPaySeason: Bool?

    enum CodingKeys: String, CodingKey {
        case id, title, sections
        case isPaySeason = "is_pay_season"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(Int64.self, forKey: .id)
        title = (try? container.decode(String.self, forKey: .title)) ?? "合集"
        sections = (try? container.decode([Section].self, forKey: .sections)) ?? []
        isPaySeason = try? container.decodeIfPresent(Bool.self, forKey: .isPaySeason)
    }
}

struct PlayURLPayload: Decodable, Sendable {
    let quality: Int
    let acceptQuality: [Int]
    let acceptDescription: [String]
    let supportFormats: [PlayURLFormat]?
    let dash: DASH
    enum CodingKeys: String, CodingKey {
        case quality, dash
        case acceptQuality = "accept_quality"
        case acceptDescription = "accept_description"
        case supportFormats = "support_formats"
    }

    init(quality: Int, acceptQuality: [Int], acceptDescription: [String],
         supportFormats: [PlayURLFormat]? = nil, dash: DASH) {
        self.quality = quality; self.acceptQuality = acceptQuality
        self.acceptDescription = acceptDescription; self.supportFormats = supportFormats
        self.dash = dash
    }
}

struct PlayURLFormat: Decodable, Sendable {
    let quality: Int
    let newDescription: String?
    let needVIP: Bool?
    let needLogin: Bool?

    enum CodingKeys: String, CodingKey {
        case quality
        case newDescription = "new_description"
        case needVIP = "need_vip"
        case needLogin = "need_login"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        quality = try container.decode(Int.self, forKey: .quality)
        newDescription = try container.decodeIfPresent(String.self, forKey: .newDescription)
        needVIP = Self.decodeFlexibleBool(container, key: .needVIP)
        needLogin = Self.decodeFlexibleBool(container, key: .needLogin)
    }

    private static func decodeFlexibleBool(
        _ container: KeyedDecodingContainer<CodingKeys>,
        key: CodingKeys
    ) -> Bool? {
        if let value = try? container.decodeIfPresent(Bool.self, forKey: key) { return value }
        if let value = try? container.decodeIfPresent(Int.self, forKey: key) { return value != 0 }
        return nil
    }
}

struct DASH: Decodable, Sendable {
    let duration: Int
    let video: [DASHStream]
    let audio: [DASHStream]
}

struct DASHStream: Decodable, Sendable {
    let id: Int
    let baseURL: String
    let backupURL: [String]?
    let bandwidth: Int
    let codecid: Int
    let codecs: String
    let width: Int?
    let height: Int?
    enum CodingKeys: String, CodingKey {
        case id, bandwidth, codecid, codecs, width, height
        case baseURL = "baseUrl"
        case backupURL = "backupUrl"
    }
}
