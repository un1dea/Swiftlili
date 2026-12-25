import Foundation

// MARK: - 直播接口
//
// 这一批接口都是实测过能用的（见 `LiveRoomViewModel` 的说明）：
// - 直播列表用旧版 `room/v1/Area/getRoomList`。新版 `xlive/web-interface/v1/second/getList`
//   不带浏览器指纹会回 `-352`（风控），旧版没有这个问题。
// - 取流 `getRoomPlayInfo` 不需要 WBI 签名；流地址要带 `Referer` 才能拉（播放器已经带了）。

/// 直播列表的一项。
public struct LiveRoomSummary: Decodable, Sendable, Identifiable, Hashable {
    public let roomID: Int64
    public let uid: Int64
    public let title: String
    public let anchorName: String
    public let online: Int
    public let coverURL: URL?
    public let faceURL: URL?
    public let areaName: String

    public var id: Int64 { roomID }

    private enum CodingKeys: String, CodingKey {
        case roomID = "roomid", uid, title, uname, online
        case userCover = "user_cover", cover, systemCover = "system_cover", face
        case areaName = "area_v2_name"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        roomID = try c.decode(Int64.self, forKey: .roomID)
        uid = (try? c.decode(Int64.self, forKey: .uid)) ?? 0
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        anchorName = (try? c.decode(String.self, forKey: .uname)) ?? ""
        online = (try? c.decode(Int.self, forKey: .online)) ?? 0
        let cover = (try? c.decode(String.self, forKey: .userCover)).flatMap { $0.isEmpty ? nil : $0 }
            ?? (try? c.decode(String.self, forKey: .cover)).flatMap { $0.isEmpty ? nil : $0 }
            ?? (try? c.decode(String.self, forKey: .systemCover))
        coverURL = cover.flatMap(LiveURL.secure)
        faceURL = (try? c.decode(String.self, forKey: .face)).flatMap(LiveURL.secure)
        areaName = (try? c.decode(String.self, forKey: .areaName)) ?? ""
    }
}

public enum LiveURL {
    public static func secure(_ value: String) -> URL? {
        guard !value.isEmpty else { return nil }
        let normalized = value.hasPrefix("//")
            ? "https:\(value)"
            : value.replacingOccurrences(of: "http://", with: "https://")
        return URL(string: normalized)
    }
}

/// 一级分区。`id == 0` 是"全部"。
public struct LiveParentArea: Identifiable, Hashable, Sendable {
    public let id: Int
    public let title: String

    public static let all: [LiveParentArea] = [
        .init(id: 0, title: "推荐"),
        .init(id: 2, title: "网游"),
        .init(id: 3, title: "手游"),
        .init(id: 6, title: "单机游戏"),
        .init(id: 1, title: "娱乐"),
        .init(id: 9, title: "虚拟主播"),
        .init(id: 10, title: "生活"),
        .init(id: 11, title: "知识")
    ]
}

public struct LiveRoomListEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<[LiveRoomSummary]>
    public let parentAreaID: Int
    public let page: Int
    public let host = "api.live.bilibili.com"
    public let path = "/room/v1/Area/getRoomList"
    public var queryItems: [URLQueryItem] {
        [
            .init(name: "parent_area_id", value: String(parentAreaID)),
            .init(name: "area_id", value: "0"),
            .init(name: "sort_type", value: "online"),
            .init(name: "page", value: String(page)),
            .init(name: "page_size", value: "30")
        ]
    }
    public init(parentAreaID: Int, page: Int) { self.parentAreaID = parentAreaID; self.page = page }
}

// MARK: - 房间信息

public struct LiveRoomInfo: Decodable, Sendable {
    public let roomID: Int64
    public let uid: Int64
    public let title: String
    public let description: String
    /// 1 = 直播中，0 = 未开播，2 = 轮播。
    public let liveStatus: Int
    public let online: Int
    public let areaName: String
    public let parentAreaName: String
    public let coverURL: URL?
    public let liveTime: String

    public var isLive: Bool { liveStatus == 1 }

    private enum CodingKeys: String, CodingKey {
        case roomID = "room_id", uid, title, description
        case liveStatus = "live_status", online
        case areaName = "area_name", parentAreaName = "parent_area_name"
        case userCover = "user_cover", keyframe
        case liveTime = "live_time"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        roomID = try c.decode(Int64.self, forKey: .roomID)
        uid = (try? c.decode(Int64.self, forKey: .uid)) ?? 0
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        description = (try? c.decode(String.self, forKey: .description)) ?? ""
        liveStatus = (try? c.decode(Int.self, forKey: .liveStatus)) ?? 0
        online = (try? c.decode(Int.self, forKey: .online)) ?? 0
        areaName = (try? c.decode(String.self, forKey: .areaName)) ?? ""
        parentAreaName = (try? c.decode(String.self, forKey: .parentAreaName)) ?? ""
        let cover = (try? c.decode(String.self, forKey: .userCover)).flatMap { $0.isEmpty ? nil : $0 }
            ?? (try? c.decode(String.self, forKey: .keyframe))
        coverURL = cover.flatMap(LiveURL.secure)
        liveTime = (try? c.decode(String.self, forKey: .liveTime)) ?? ""
    }
}

public struct LiveRoomInfoEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<LiveRoomInfo>
    public let roomID: Int64
    public let host = "api.live.bilibili.com"
    public let path = "/room/v1/Room/get_info"
    public var queryItems: [URLQueryItem] { [.init(name: "room_id", value: String(roomID))] }
    public init(roomID: Int64) { self.roomID = roomID }
}

// MARK: - 主播信息

public struct LiveAnchorPayload: Decodable, Sendable {
    public struct Info: Decodable, Sendable {
        public let uid: Int64
        public let name: String
        public let faceURL: URL?
        private enum CodingKeys: String, CodingKey { case uid, uname, face }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            uid = (try? c.decode(Int64.self, forKey: .uid)) ?? 0
            name = (try? c.decode(String.self, forKey: .uname)) ?? ""
            faceURL = (try? c.decode(String.self, forKey: .face)).flatMap(LiveURL.secure)
        }
    }
    public let info: Info
    /// 粉丝数。个别账号没有这个字段。
    public let followerCount: Int?

    private enum CodingKeys: String, CodingKey { case info, followerCount = "follower_num" }
}

public struct LiveAnchorEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<LiveAnchorPayload>
    public let uid: Int64
    public let host = "api.live.bilibili.com"
    public let path = "/live_user/v1/Master/info"
    public var queryItems: [URLQueryItem] { [.init(name: "uid", value: String(uid))] }
    public init(uid: Int64) { self.uid = uid }
}

// MARK: - 取流

/// 一个清晰度档位。
public struct LiveQuality: Identifiable, Hashable, Sendable {
    public let qn: Int
    public let title: String
    public var id: Int { qn }
}

/// `getRoomPlayInfo` 的结果，整理成"能直接给播放器的候选地址"。
public struct LivePlayInfo: Sendable {
    public let roomID: Int64
    public let isLive: Bool
    /// 这个房间支持的全部档位（含当前账号看不了的，服务端会降级）。
    public let qualities: [LiveQuality]
    /// 服务端实际给出的档位。未登录时通常低于请求值。
    public let currentQN: Int
    /// 按优先级排好的候选地址：HLS(fmp4) → HLS(ts) → FLV（AVFoundation 只认 HLS，FLV 留作兜底）。
    /// 逐个尝试，前面的失败就换下一个。
    public let candidateURLs: [URL]
}

public struct LivePlayInfoPayload: Decodable, Sendable {
    public struct QNDesc: Decodable, Sendable { public let qn: Int; public let desc: String }
    public struct URLInfo: Decodable, Sendable { public let host: String; public let extra: String }
    public struct Codec: Decodable, Sendable {
        public let codecName: String
        public let currentQN: Int
        public let baseURL: String
        public let urlInfo: [URLInfo]
        /// 这个房间、这个账号**真正能选**的档位（`g_qn_desc` 是全站所有档位的全集，不能直接当菜单）。
        public let acceptQN: [Int]?
        private enum CodingKeys: String, CodingKey {
            case codecName = "codec_name", currentQN = "current_qn", baseURL = "base_url", urlInfo = "url_info"
            case acceptQN = "accept_qn"
        }
    }
    public struct Format: Decodable, Sendable {
        public let formatName: String
        public let codec: [Codec]
        private enum CodingKeys: String, CodingKey { case formatName = "format_name", codec }
    }
    public struct Stream: Decodable, Sendable {
        public let protocolName: String
        public let format: [Format]
        private enum CodingKeys: String, CodingKey { case protocolName = "protocol_name", format }
    }
    public struct Playurl: Decodable, Sendable {
        public let qnDescriptions: [QNDesc]
        public let stream: [Stream]
        private enum CodingKeys: String, CodingKey { case qnDescriptions = "g_qn_desc", stream }
    }
    public struct PlayurlInfo: Decodable, Sendable { public let playurl: Playurl? }

    public let roomID: Int64
    public let liveStatus: Int
    public let playurlInfo: PlayurlInfo?
    /// 竖屏直播（主播竖着推流）。
    public let isPortrait: Bool?

    private enum CodingKeys: String, CodingKey {
        case roomID = "room_id", liveStatus = "live_status", playurlInfo = "playurl_info"
        case isPortrait = "is_portrait"
    }

    /// 整理成播放器能用的结构。**只取 AVC（H.264）**：HEVC 在部分机器上硬解不稳，
    /// 请求时已经带了 `codec=0` 只要 AVC，这里再兜一层。
    public func makePlayInfo() -> LivePlayInfo {
        let playurl = playurlInfo?.playurl
        // 真实可选档位 = 各编码的 accept_qn 取并集；接口没给时才退回全集。
        var accepted = Set<Int>()
        for stream in playurl?.stream ?? [] {
            for format in stream.format { for codec in format.codec { accepted.formUnion(codec.acceptQN ?? []) } }
        }
        let qualities = (playurl?.qnDescriptions ?? [])
            .filter { accepted.isEmpty || accepted.contains($0.qn) }
            .map { LiveQuality(qn: $0.qn, title: $0.desc) }

        var flv: [URL] = []
        var hlsTS: [URL] = []
        var hlsFMP4: [URL] = []
        var currentQN = 0
        for stream in playurl?.stream ?? [] {
            for format in stream.format {
                guard let codec = format.codec.first(where: { $0.codecName == "avc" }) ?? format.codec.first else { continue }
                currentQN = max(currentQN, codec.currentQN)
                let urls = codec.urlInfo.compactMap { URL(string: $0.host + codec.baseURL + $0.extra) }
                switch (stream.protocolName, format.formatName) {
                case ("http_stream", "flv"): flv += urls
                case ("http_hls", "ts"): hlsTS += urls
                case ("http_hls", "fmp4"): hlsFMP4 += urls
                default: break
                }
            }
        }
        return LivePlayInfo(
            roomID: roomID,
            isLive: liveStatus == 1,
            qualities: qualities,
            currentQN: currentQN,
            candidateURLs: hlsFMP4 + hlsTS + flv
        )
    }
}

public struct LivePlayInfoEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<LivePlayInfoPayload>
    public let roomID: Int64
    /// 期望的档位。10000 = 原画；服务端会按账号权限降级。
    public let qn: Int
    public let host = "api.live.bilibili.com"
    public let path = "/xlive/web-room/v2/index/getRoomPlayInfo"
    public var queryItems: [URLQueryItem] {
        [
            .init(name: "room_id", value: String(roomID)),
            .init(name: "protocol", value: "0,1"),
            .init(name: "format", value: "0,1,2"),
            .init(name: "codec", value: "0"),
            .init(name: "qn", value: String(qn)),
            .init(name: "platform", value: "web"),
            .init(name: "ptype", value: "8")
        ]
    }
    public init(roomID: Int64, qn: Int) { self.roomID = roomID; self.qn = qn }
}

/// 进入直播间的上报（网页端进房时调用）。B 站的「历史记录 › 直播」就是靠它生成的，
/// 不调它，看直播不会留下任何历史。需要登录（`bili_jct`），没有就什么都不做。
public struct LiveRoomEntryEndpoint: BiliEndpoint {
    public typealias Response = HeartbeatResponse
    public let roomID: Int64
    public let csrf: String
    public let host = "api.live.bilibili.com"
    public let path = "/xlive/web-room/v1/index/roomEntryAction"
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
        [
            .init(name: "room_id", value: String(roomID)),
            .init(name: "platform", value: "pc_link"),
            .init(name: "csrf_token", value: csrf),
            .init(name: "csrf", value: csrf),
            .init(name: "visit_id", value: "")
        ]
    }
    public init(roomID: Int64, csrf: String) { self.roomID = roomID; self.csrf = csrf }

    /// 读 Cookie 里的 `bili_jct`，未登录返回 nil。
    public static func reportEntry(roomID: Int64) {
        guard let csrf = HTTPCookieStorage.shared.cookies?
            .first(where: { $0.name == "bili_jct" && $0.domain.hasSuffix("bilibili.com") })?.value else { return }
        Task {
            let r = try? await APIClient.shared.send(LiveRoomEntryEndpoint(roomID: roomID, csrf: csrf))
            #if DEBUG
            print("[liveEntry] room=\(roomID) code=\(r?.code ?? -999) msg=\(r?.message ?? "nil")")
            #endif
        }
    }
}
