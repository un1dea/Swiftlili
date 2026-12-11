import Foundation

// MARK: - 直播消息（弹幕 / 礼物 / 进场）用到的接口

/// 弹幕服务器地址与进房令牌。**需要 WBI 签名**（不签名回 `-352`）。
struct LiveDanmuInfoPayload: Decodable, Sendable {
    struct Host: Decodable, Sendable {
        let host: String
        let wssPort: Int
        private enum CodingKeys: String, CodingKey { case host, wssPort = "wss_port" }
    }
    let token: String
    let hostList: [Host]
    private enum CodingKeys: String, CodingKey { case token, hostList = "host_list" }
}

struct LiveDanmuInfoEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<LiveDanmuInfoPayload>
    let roomID: Int64
    let host = "api.live.bilibili.com"
    let path = "/xlive/web-room/v1/index/getDanmuInfo"
    var signedItems: [String: String]? { ["id": String(roomID), "type": "0"] }
}

/// 礼物配置：用来把消息里的礼物 ID 换成图标。不需要登录。
struct LiveGiftConfigPayload: Decodable, Sendable {
    struct Gift: Decodable, Sendable {
        let id: Int
        let name: String
        let imageURL: URL?
        private enum CodingKeys: String, CodingKey { case id, name, imgBasic = "img_basic", webp }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(Int.self, forKey: .id)
            name = (try? c.decode(String.self, forKey: .name)) ?? ""
            let raw = (try? c.decode(String.self, forKey: .imgBasic)).flatMap { $0.isEmpty ? nil : $0 }
                ?? (try? c.decode(String.self, forKey: .webp))
            imageURL = raw.flatMap(LiveURL.secure)
        }
    }
    let list: [Gift]

    private enum CodingKeys: String, CodingKey { case list }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        list = (try? c.decode([Lossy<Gift>].self, forKey: .list).compactMap(\.value)) ?? []
    }
}

struct LiveGiftConfigEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<LiveGiftConfigPayload>
    let roomID: Int64
    let host = "api.live.bilibili.com"
    let path = "/xlive/web-room/v1/giftPanel/roomGiftConfig"
    var queryItems: [URLQueryItem] {
        [
            .init(name: "room_id", value: String(roomID)),
            .init(name: "platform", value: "pc"),
            .init(name: "source", value: "live"),
            .init(name: "build", value: "0"),
            .init(name: "area_parent_id", value: "0"),
            .init(name: "area_id", value: "0")
        ]
    }
}

/// 匿名访客的设备标识。自动生成，不涉及账号。
struct FingerSPIPayload: Decodable, Sendable {
    let b3: String
    private enum CodingKeys: String, CodingKey { case b3 = "b_3" }
}

struct FingerSPIEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<FingerSPIPayload>
    let host = "api.bilibili.com"
    let path = "/x/frontend/finger/spi"
}
