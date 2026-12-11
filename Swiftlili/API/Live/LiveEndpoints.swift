import Foundation

// MARK: - 直播接口
//
// 这一批接口都是实测过能用的（见 `LiveRoomViewModel` 的说明）：
// - 直播列表用旧版 `room/v1/Area/getRoomList`。新版 `xlive/web-interface/v1/second/getList`
//   不带浏览器指纹会回 `-352`（风控），旧版没有这个问题。
// - 取流 `getRoomPlayInfo` 不需要 WBI 签名；流地址要带 `Referer` 才能拉（播放器已经带了）。

/// 直播列表的一项。
struct LiveRoomSummary: Decodable, Sendable, Identifiable, Hashable {
    let roomID: Int64
    let uid: Int64
    let title: String
    let anchorName: String
    let online: Int
    let coverURL: URL?
    let faceURL: URL?
    let areaName: String

    var id: Int64 { roomID }

    private enum CodingKeys: String, CodingKey {
        case roomID = "roomid", uid, title, uname, online
        case userCover = "user_cover", cover, systemCover = "system_cover", face
        case areaName = "area_v2_name"
    }

    init(from decoder: Decoder) throws {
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

enum LiveURL {
    static func secure(_ value: String) -> URL? {
        guard !value.isEmpty else { return nil }
        let normalized = value.hasPrefix("//")
            ? "https:\(value)"
            : value.replacingOccurrences(of: "http://", with: "https://")
        return URL(string: normalized)
    }
}

/// 一级分区。`id == 0` 是"全部"。
struct LiveParentArea: Identifiable, Hashable, Sendable {
    let id: Int
    let title: String

    static let all: [LiveParentArea] = [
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

struct LiveRoomListEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<[LiveRoomSummary]>
    let parentAreaID: Int
    let page: Int
    let host = "api.live.bilibili.com"
    let path = "/room/v1/Area/getRoomList"
    var queryItems: [URLQueryItem] {
        [
            .init(name: "parent_area_id", value: String(parentAreaID)),
            .init(name: "area_id", value: "0"),
            .init(name: "sort_type", value: "online"),
            .init(name: "page", value: String(page)),
            .init(name: "page_size", value: "30")
        ]
    }
}

// MARK: - 房间信息

struct LiveRoomInfo: Decodable, Sendable {
    let roomID: Int64
    let uid: Int64
    let title: String
    let description: String
    /// 1 = 直播中，0 = 未开播，2 = 轮播。
    let liveStatus: Int
    let online: Int
    let areaName: String
    let parentAreaName: String
    let coverURL: URL?
    let liveTime: String

    var isLive: Bool { liveStatus == 1 }

    private enum CodingKeys: String, CodingKey {
        case roomID = "room_id", uid, title, description
        case liveStatus = "live_status", online
        case areaName = "area_name", parentAreaName = "parent_area_name"
        case userCover = "user_cover", keyframe
        case liveTime = "live_time"
    }

    init(from decoder: Decoder) throws {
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

struct LiveRoomInfoEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<LiveRoomInfo>
    let roomID: Int64
    let host = "api.live.bilibili.com"
    let path = "/room/v1/Room/get_info"
    var queryItems: [URLQueryItem] { [.init(name: "room_id", value: String(roomID))] }
}

// MARK: - 主播信息

struct LiveAnchorPayload: Decodable, Sendable {
    struct Info: Decodable, Sendable {
        let uid: Int64
        let name: String
        let faceURL: URL?
        private enum CodingKeys: String, CodingKey { case uid, uname, face }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            uid = (try? c.decode(Int64.self, forKey: .uid)) ?? 0
            name = (try? c.decode(String.self, forKey: .uname)) ?? ""
            faceURL = (try? c.decode(String.self, forKey: .face)).flatMap(LiveURL.secure)
        }
    }
    let info: Info
    /// 粉丝数。个别账号没有这个字段。
    let followerCount: Int?

    private enum CodingKeys: String, CodingKey { case info, followerCount = "follower_num" }
}

struct LiveAnchorEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<LiveAnchorPayload>
    let uid: Int64
    let host = "api.live.bilibili.com"
    let path = "/live_user/v1/Master/info"
    var queryItems: [URLQueryItem] { [.init(name: "uid", value: String(uid))] }
}

// MARK: - 取流

/// 一个清晰度档位。
struct LiveQuality: Identifiable, Hashable, Sendable {
    let qn: Int
    let title: String
    var id: Int { qn }
}

/// `getRoomPlayInfo` 的结果，整理成"能直接给播放器的候选地址"。
struct LivePlayInfo: Sendable {
    let roomID: Int64
    let isLive: Bool
    /// 这个房间支持的全部档位（含当前账号看不了的，服务端会降级）。
    let qualities: [LiveQuality]
    /// 服务端实际给出的档位。未登录时通常低于请求值。
    let currentQN: Int
    /// 按优先级排好的候选地址：HLS(fmp4) → HLS(ts) → FLV（AVFoundation 只认 HLS，FLV 留作兜底）。
    /// 逐个尝试，前面的失败就换下一个。
    let candidateURLs: [URL]
}

struct LivePlayInfoPayload: Decodable, Sendable {
    struct QNDesc: Decodable, Sendable { let qn: Int; let desc: String }
    struct URLInfo: Decodable, Sendable { let host: String; let extra: String }
    struct Codec: Decodable, Sendable {
        let codecName: String
        let currentQN: Int
        let baseURL: String
        let urlInfo: [URLInfo]
        private enum CodingKeys: String, CodingKey {
            case codecName = "codec_name", currentQN = "current_qn", baseURL = "base_url", urlInfo = "url_info"
        }
    }
    struct Format: Decodable, Sendable {
        let formatName: String
        let codec: [Codec]
        private enum CodingKeys: String, CodingKey { case formatName = "format_name", codec }
    }
    struct Stream: Decodable, Sendable {
        let protocolName: String
        let format: [Format]
        private enum CodingKeys: String, CodingKey { case protocolName = "protocol_name", format }
    }
    struct Playurl: Decodable, Sendable {
        let qnDescriptions: [QNDesc]
        let stream: [Stream]
        private enum CodingKeys: String, CodingKey { case qnDescriptions = "g_qn_desc", stream }
    }
    struct PlayurlInfo: Decodable, Sendable { let playurl: Playurl? }

    let roomID: Int64
    let liveStatus: Int
    let playurlInfo: PlayurlInfo?

    private enum CodingKeys: String, CodingKey {
        case roomID = "room_id", liveStatus = "live_status", playurlInfo = "playurl_info"
    }

    /// 整理成播放器能用的结构。**只取 AVC（H.264）**：HEVC 在部分机器上硬解不稳，
    /// 请求时已经带了 `codec=0` 只要 AVC，这里再兜一层。
    func makePlayInfo() -> LivePlayInfo {
        let playurl = playurlInfo?.playurl
        let qualities = (playurl?.qnDescriptions ?? [])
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

struct LivePlayInfoEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<LivePlayInfoPayload>
    let roomID: Int64
    /// 期望的档位。10000 = 原画；服务端会按账号权限降级。
    let qn: Int
    let host = "api.live.bilibili.com"
    let path = "/xlive/web-room/v2/index/getRoomPlayInfo"
    var queryItems: [URLQueryItem] {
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
}
