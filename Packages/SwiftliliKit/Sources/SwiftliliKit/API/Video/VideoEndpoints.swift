import Foundation

public struct VideoDetailEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<VideoDetailPayload>
    public let bvid: String
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/view"
    public var queryItems: [URLQueryItem] { [.init(name: "bvid", value: bvid)] }
    public init(bvid: String) { self.bvid = bvid }
}

public struct VideoRelationEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<VideoRelationPayload>
    public let aid: Int64
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/archive/relation"
    public var queryItems: [URLQueryItem] { [.init(name: "aid", value: String(aid))] }
    public init(aid: Int64) { self.aid = aid }
}

public struct RelatedVideosEndpoint: BiliEndpoint {
    public typealias Response = RelatedVideosResponse
    public let bvid: String
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/archive/related"
    public var queryItems: [URLQueryItem] { [.init(name: "bvid", value: bvid)] }
    public init(bvid: String) { self.bvid = bvid }
}

public struct LikeVideoEndpoint: BiliEndpoint {
    public typealias Response = VideoActionResponse
    public let aid: Int64
    public let isLike: Bool
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/archive/like"
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
        [
            .init(name: "aid", value: String(aid)),
            .init(name: "like", value: isLike ? "1" : "2"),
            .init(name: "csrf", value: csrf)
        ]
    }
    public init(aid: Int64, isLike: Bool, csrf: String) { self.aid = aid; self.isLike = isLike; self.csrf = csrf }
}

public struct CoinVideoEndpoint: BiliEndpoint {
    public typealias Response = VideoActionResponse
    public let aid: Int64
    public let count: Int
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/web-interface/coin/add"
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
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
    public init(aid: Int64, count: Int, csrf: String) { self.aid = aid; self.count = count; self.csrf = csrf }
}

public struct SendDanmakuEndpoint: BiliEndpoint {
    public typealias Response = DanmakuSendResponse
    public let bvid: String
    public let cid: Int64
    public let message: String
    public let progressMilliseconds: Int
    public let csrf: String
    /// 颜色（十进制 RGB，默认白）、模式（1 滚动 / 4 底部 / 5 顶部）、字号（25 标准 / 18 小）。
    public var color: Int = 16777215
    public var mode: Int = 1
    public var fontSize: Int = 25
    public let host = "api.bilibili.com"
    public let path = "/x/v2/dm/post"
    public let method: HTTPMethod = .post

    public var bodyItems: [URLQueryItem] {
        [
            .init(name: "type", value: "1"),
            .init(name: "oid", value: String(cid)),
            .init(name: "bvid", value: bvid),
            .init(name: "msg", value: message),
            .init(name: "progress", value: String(progressMilliseconds)),
            .init(name: "color", value: String(color)),
            .init(name: "fontsize", value: String(fontSize)),
            .init(name: "pool", value: "0"),
            .init(name: "mode", value: String(mode)),
            .init(name: "rnd", value: String(Int(Date().timeIntervalSince1970))),
            .init(name: "csrf", value: csrf),
            .init(name: "csrf_token", value: csrf)
        ]
    }
    public init(bvid: String, cid: Int64, message: String, progressMilliseconds: Int, csrf: String,
                color: Int = 16777215, mode: Int = 1, fontSize: Int = 25) {
        self.bvid = bvid; self.cid = cid; self.message = message; self.progressMilliseconds = progressMilliseconds; self.csrf = csrf
        self.color = color; self.mode = mode; self.fontSize = fontSize
    }
}

public struct PlayURLEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<PlayURLPayload>
    public let bvid: String
    public let cid: Int64
    public let quality: Int
    public let host = "api.bilibili.com"
    public let path = "/x/player/playurl"
    public var queryItems: [URLQueryItem] {
        [.init(name: "bvid", value: bvid), .init(name: "cid", value: String(cid)),
         .init(name: "qn", value: String(quality)), .init(name: "fnver", value: "0"),
         .init(name: "fnval", value: "4048"), .init(name: "fourk", value: "1")]
    }
    public init(bvid: String, cid: Int64, quality: Int) { self.bvid = bvid; self.cid = cid; self.quality = quality }
}

public struct HistoryHeartbeatEndpoint: BiliEndpoint {
    public typealias Response = HeartbeatResponse
    public let aid: Int64
    public let bvid: String
    public let cid: Int64
    public let playedTime: Int
    public let realTime: Int
    public let startTimestamp: Int
    public let csrf: String
    /// 番剧分集：带上后账号里的追番进度才会更新。
    public let episode: (epID: Int64, seasonID: Int64, seasonType: Int)?
    public let host = "api.bilibili.com"
    public let path = "/x/click-interface/web/heartbeat"
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
        var items: [URLQueryItem] = [
            .init(name: "aid", value: String(aid)),
            .init(name: "bvid", value: bvid),
            .init(name: "cid", value: String(cid)),
            .init(name: "played_time", value: String(playedTime)),
            .init(name: "realtime", value: String(realTime)),
            .init(name: "start_ts", value: String(startTimestamp)),
            .init(name: "type", value: episode == nil ? "3" : "4"),
            .init(name: "dt", value: "2"),
            .init(name: "play_type", value: "0"),
            .init(name: "csrf", value: csrf)
        ]
        if let episode {
            items += [
                .init(name: "epid", value: String(episode.epID)),
                .init(name: "sid", value: String(episode.seasonID)),
                .init(name: "sub_type", value: String(episode.seasonType))
            ]
        }
        return items
    }
    public init(aid: Int64, bvid: String, cid: Int64, playedTime: Int, realTime: Int, startTimestamp: Int, csrf: String, episode: (epID: Int64, seasonID: Int64, seasonType: Int)? = nil) { self.aid = aid; self.bvid = bvid; self.cid = cid; self.playedTime = playedTime; self.realTime = realTime; self.startTimestamp = startTimestamp; self.csrf = csrf; self.episode = episode }
}

public struct HeartbeatResponse: Decodable, Sendable {
    public let code: Int
    public let message: String
}

public struct VideoActionResponse: Decodable, Sendable {
    public let code: Int
    public let message: String
}

public struct RelatedVideosResponse: Decodable, Sendable {
    public let code: Int
    public let message: String
    public let data: [APIVideo]

    private enum CodingKeys: String, CodingKey { case code, message, data }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decode(Int.self, forKey: .code)
        message = try container.decode(String.self, forKey: .message)
        data = (try? container.decode([Lossy<APIVideo>].self, forKey: .data).compactMap(\.value)) ?? []
    }
}

public struct VideoRelationPayload: Decodable, Sendable {
    public let favorite: Bool
    public let like: Bool
    public let coin: Int
}

public struct VideoDetailPayload: Decodable, Sendable {
    public struct Owner: Decodable, Sendable { public let mid: Int64; public let name: String; public let face: String }
    public struct Dimension: Decodable, Sendable {
        public let width: Int; public let height: Int; public let rotate: Int?
        /// 显示宽高比（`rotate` 为 1 时宽高对调）。
        public var aspect: Double? {
            guard width > 0, height > 0 else { return nil }
            return rotate == 1 ? Double(height) / Double(width) : Double(width) / Double(height)
        }
    }
    public struct Page: Decodable, Sendable {
        public let cid: Int64; public let page: Int; public let part: String; public let duration: Int
        public var dimension: Dimension? = nil
        /// 这一 P 的首帧截图；老稿件没有。
        public var firstFrame: String? = nil
        private enum CodingKeys: String, CodingKey { case cid, page, part, duration, dimension, firstFrame = "first_frame" }
    }
    public struct Stat: Decodable, Sendable { public let view: Int; public let danmaku: Int; public let reply: Int; public let favorite: Int; public let coin: Int; public let share: Int; public let like: Int }
    public let bvid: String
    public let aid: Int64
    public let title: String
    public let desc: String
    public let pic: String
    public let owner: Owner
    public let pages: [Page]
    public let stat: Stat
    /// 发布时间（Unix 秒）。
    public let pubdate: Int?
    /// 视频合集（B 站叫 `ugc_season`）。**不在任何合集里的稿件没有这个字段**，
    /// 所以必须可选；缺失不是错误。
    ///
    /// 实测：这个字段一次带回**整个合集**的全部剧集（例：61 集全在里面），
    /// 所以连续播放不需要再打 `seasons_archives_list` 那个分页接口。
    public let season: VideoSeason?
    /// 充电专属稿件，以及当前账号能不能看完整版（给 UP 主充过电才能）。
    public let isUpowerExclusive: Bool?
    public let isUpowerPlay: Bool?
    /// 番剧分集稿件会带跳转地址（`…/bangumi/play/ep123`）。
    public let redirectURL: String?

    /// 是番剧分集时给出 ep_id：视频页据此按番剧打开（历史、搜索等任何入口都一样）。
    public var bangumiEpisodeID: Int64? {
        guard let redirectURL, let range = redirectURL.range(of: "/bangumi/play/ep") else { return nil }
        return Int64(redirectURL[range.upperBound...].prefix { $0.isNumber })
    }

    /// 当前账号看不了的充电专属视频给出提示文案；能正常播放时为 nil。不支持试看。
    public var chargeNotice: String? {
        guard isUpowerExclusive == true, isUpowerPlay != true else { return nil }
        return "这是「\(owner.name)」的充电专属视频。请到哔哩哔哩官方 App 或网页为 UP 主开通包月充电后观看。"
    }

    public enum CodingKeys: String, CodingKey {
        case bvid, aid, title, desc, pic, owner, pages, stat, pubdate
        case season = "ugc_season"
        case isUpowerExclusive = "is_upower_exclusive"
        case isUpowerPlay = "is_upower_play"
        case redirectURL = "redirect_url"
    }
}

public struct VideoSeason: Decodable, Sendable {
    public struct Section: Decodable, Sendable {
        public let id: Int64?
        public let title: String
        public let episodes: [Episode]
    }

    public struct Episode: Decodable, Sendable {
        /// 合集内的单集 id（`arc.aid` 之外的另一个编号，界面排序用不上，保留备查）。
        public let id: Int64?
        public let aid: Int64
        public let bvid: String
        public let cid: Int64
        public let title: String
        /// 剧集时长。**实测单集对象顶层没有 `duration`**，只有 `arc.duration`
        /// 与 `page.duration`；两个都缺时才退化成 0。
        public let arcDuration: Int?
        public let pageDuration: Int?

        public var duration: Int { arcDuration ?? pageDuration ?? 0 }

        private struct Arc: Decodable, Sendable { let duration: Int? }
        private struct Page: Decodable, Sendable { let duration: Int? }
        private enum CodingKeys: String, CodingKey {
            case id, aid, bvid, cid, title, arc, page
        }

        public init(from decoder: Decoder) throws {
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

    public let id: Int64?
    public let title: String
    public let sections: [Section]
    /// 付费合集。**不因此阻止播放** —— 是否真的有权限由 playurl 说话，
    /// 预判容易误伤能看的稿件。
    public let isPaySeason: Bool?

    public enum CodingKeys: String, CodingKey {
        case id, title, sections
        case isPaySeason = "is_pay_season"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(Int64.self, forKey: .id)
        title = (try? container.decode(String.self, forKey: .title)) ?? "合集"
        sections = (try? container.decode([Section].self, forKey: .sections)) ?? []
        isPaySeason = try? container.decodeIfPresent(Bool.self, forKey: .isPaySeason)
    }
}

public struct PlayURLPayload: Decodable, Sendable {
    public let quality: Int
    public let acceptQuality: [Int]
    public let acceptDescription: [String]
    public let supportFormats: [PlayURLFormat]?
    public let dash: DASH
    public enum CodingKeys: String, CodingKey {
        case quality, dash
        case acceptQuality = "accept_quality"
        case acceptDescription = "accept_description"
        case supportFormats = "support_formats"
    }

    public init(quality: Int, acceptQuality: [Int], acceptDescription: [String],
         supportFormats: [PlayURLFormat]? = nil, dash: DASH) {
        self.quality = quality; self.acceptQuality = acceptQuality
        self.acceptDescription = acceptDescription; self.supportFormats = supportFormats
        self.dash = dash
    }
}

public struct PlayURLFormat: Decodable, Sendable {
    public let quality: Int
    public let newDescription: String?
    public let needVIP: Bool?
    public let needLogin: Bool?

    public enum CodingKeys: String, CodingKey {
        case quality
        case newDescription = "new_description"
        case needVIP = "need_vip"
        case needLogin = "need_login"
    }

    public init(from decoder: Decoder) throws {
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

public struct DASH: Decodable, Sendable {
    public let duration: Int
    public let video: [DASHStream]
    public let audio: [DASHStream]
}

public struct DASHStream: Decodable, Sendable {
    public let id: Int
    public let baseURL: String
    public let backupURL: [String]?
    public let bandwidth: Int
    public let codecid: Int
    public let codecs: String
    public let width: Int?
    public let height: Int?
    /// 接口给的是字符串，如 "30.000"。
    public let frameRate: String?
    public enum CodingKeys: String, CodingKey {
        case id, bandwidth, codecid, codecs, width, height, frameRate
        case baseURL = "baseUrl"
        case backupURL = "backupUrl"
    }
}

/// 进度条缩略图：若干张拼图 + 每格对应的秒数。
public struct VideoShot: Decodable, Sendable {
    public let columns: Int
    public let rows: Int
    public let cellWidth: Int
    public let cellHeight: Int
    public let images: [String]
    public let index: [Int]

    private enum CodingKeys: String, CodingKey {
        case columns = "img_x_len", rows = "img_y_len", cellWidth = "img_x_size", cellHeight = "img_y_size", images = "image", index
    }

    /// 拼图里一格的像素大小。老稿件的接口会把单格尺寸给成 0，这时按行列数从拼图上分。
    public func cellPixelSize(sheetWidth: Int, sheetHeight: Int) -> CGSize {
        let width = CGFloat(sheetWidth) / CGFloat(max(columns, 1))
        guard cellWidth > 0, cellHeight > 0 else { return CGSize(width: width, height: CGFloat(sheetHeight) / CGFloat(max(rows, 1))) }
        return CGSize(width: width, height: width * CGFloat(cellHeight) / CGFloat(cellWidth))
    }

    /// `time` 秒处用哪一格（跨拼图连续编号）。`index` 开头多一个占位的 0，所以要减一。
    public func frame(at time: Double) -> Int? {
        guard columns > 0, rows > 0, !images.isEmpty, !index.isEmpty else { return nil }
        var low = 0, high = index.count
        while low < high {
            let mid = (low + high) / 2
            if Double(index[mid]) <= time { low = mid + 1 } else { high = mid }
        }
        return min(max(low - 2, 0), images.count * columns * rows - 1)
    }
}

public struct VideoShotEndpoint: BiliEndpoint {
    public struct Response: Decodable, Sendable {
        public let code: Int
        public let data: VideoShot?
    }
    public let bvid: String
    /// nil 时取第一个分 P（列表卡片的悬停预览手里只有 BV 号）。
    public let cid: Int64?
    public let host = "api.bilibili.com"
    public let path = "/x/player/videoshot"
    public var queryItems: [URLQueryItem] {
        [.init(name: "bvid", value: bvid)] + (cid.map { [.init(name: "cid", value: String($0))] } ?? []) + [.init(name: "index", value: "1")]
    }
    public init(bvid: String, cid: Int64? = nil) { self.bvid = bvid; self.cid = cid }
}
