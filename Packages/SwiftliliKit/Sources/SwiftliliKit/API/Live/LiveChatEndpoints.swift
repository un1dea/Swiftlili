import Foundation

// MARK: - 直播消息（弹幕 / 礼物 / 进场）用到的接口

/// 弹幕服务器地址与进房令牌。**需要 WBI 签名**（不签名回 `-352`）。
public struct LiveDanmuInfoPayload: Decodable, Sendable {
    public struct Host: Decodable, Sendable {
        public let host: String
        public let wssPort: Int
        private enum CodingKeys: String, CodingKey { case host, wssPort = "wss_port" }
    }
    public let token: String
    public let hostList: [Host]
    private enum CodingKeys: String, CodingKey { case token, hostList = "host_list" }
}

public struct LiveDanmuInfoEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<LiveDanmuInfoPayload>
    public let roomID: Int64
    public let host = "api.live.bilibili.com"
    public let path = "/xlive/web-room/v1/index/getDanmuInfo"
    public var signedItems: [String: String]? { ["id": String(roomID), "type": "0"] }
    public init(roomID: Int64) { self.roomID = roomID }
}

/// 礼物配置：用来把消息里的礼物 ID 换成图标。不需要登录。
public struct LiveGiftConfigPayload: Decodable, Sendable {
    public struct Gift: Decodable, Sendable {
        public let id: Int
        public let name: String
        public let imageURL: URL?
        private enum CodingKeys: String, CodingKey { case id, name, imgBasic = "img_basic", webp }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(Int.self, forKey: .id)
            name = (try? c.decode(String.self, forKey: .name)) ?? ""
            let raw = (try? c.decode(String.self, forKey: .imgBasic)).flatMap { $0.isEmpty ? nil : $0 }
                ?? (try? c.decode(String.self, forKey: .webp))
            imageURL = raw.flatMap(LiveURL.secure)
        }
    }
    public let list: [Gift]

    private enum CodingKeys: String, CodingKey { case list }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        list = (try? c.decode([Lossy<Gift>].self, forKey: .list).compactMap(\.value)) ?? []
    }
}

public struct LiveGiftConfigEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<LiveGiftConfigPayload>
    public let roomID: Int64
    public let host = "api.live.bilibili.com"
    public let path = "/xlive/web-room/v1/giftPanel/roomGiftConfig"
    public var queryItems: [URLQueryItem] {
        [
            .init(name: "room_id", value: String(roomID)),
            .init(name: "platform", value: "pc"),
            .init(name: "source", value: "live"),
            .init(name: "build", value: "0"),
            .init(name: "area_parent_id", value: "0"),
            .init(name: "area_id", value: "0")
        ]
    }
    public init(roomID: Int64) { self.roomID = roomID }
}

/// 荣耀等级勋章的图片表（网页端同一份配置）。不需要登录。
public struct LiveWealthAssetsEndpoint: BiliEndpoint {
    public struct Payload: Decodable, Sendable {
        /// 又一层 JSON 字符串。
        public let content: String
    }
    public typealias Response = BiliEnvelope<Payload>

    public let host = "api.live.bilibili.com"
    public let path = "/xlive/general-interface/v1/content/get"
    public var queryItems: [URLQueryItem] { [.init(name: "key", value: "wealth")] }

    public static func icons(in content: String) -> [Int: URL] {
        struct Assets: Decodable {
            struct Medal: Decodable { let id: Int; let url: String }
            let wealth_level_medal: [Medal]
        }
        guard let assets = try? JSONDecoder().decode(Assets.self, from: Data(content.utf8)) else { return [:] }
        return assets.wealth_level_medal.reduce(into: [:]) { $0[$1.id] = LiveURL.secure($1.url) }
    }

    public init() {}
}

/// 匿名访客的设备标识。自动生成，不涉及账号。
public struct FingerSPIPayload: Decodable, Sendable {
    public let b3: String
    private enum CodingKeys: String, CodingKey { case b3 = "b_3" }
}

public struct FingerSPIEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<FingerSPIPayload>
    public let host = "api.bilibili.com"
    public let path = "/x/frontend/finger/spi"
    public init() {}
}
