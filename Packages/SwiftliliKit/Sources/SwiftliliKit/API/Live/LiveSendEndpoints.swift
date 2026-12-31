import Foundation

/// 在直播间发一条弹幕（网页端同一个接口）。
public struct SendLiveDanmakuEndpoint: BiliEndpoint {
    public struct Response: Decodable, Sendable {
        public let code: Int
        public let message: String?
        public let msg: String?
    }

    public let roomID: Int64
    public let message: String
    public let csrf: String
    /// `message` 是大表情的标识。
    public var isEmoticon = false
    public let host = "api.live.bilibili.com"
    public let path = "/msg/send"
    public let method: HTTPMethod = .post
    public var signedItems: [String: String]? { ["web_location": "444.8"] }

    public var bodyItems: [URLQueryItem] {
        let emoticon: [URLQueryItem] = isEmoticon
            ? [.init(name: "dm_type", value: "1"), .init(name: "emoticonOptions", value: "[object Object]")] : []
        return emoticon + [
            .init(name: "bubble", value: "0"),
            .init(name: "msg", value: message),
            .init(name: "color", value: "16777215"),
            .init(name: "mode", value: "1"),
            .init(name: "fontsize", value: "25"),
            .init(name: "room_type", value: "0"),
            .init(name: "jumpfrom", value: "0"),
            .init(name: "reply_mid", value: "0"),
            .init(name: "reply_attr", value: "0"),
            .init(name: "reply_dmid", value: ""),
            .init(name: "rnd", value: String(Int(Date().timeIntervalSince1970))),
            .init(name: "roomid", value: String(roomID)),
            .init(name: "csrf", value: csrf),
            .init(name: "csrf_token", value: csrf)
        ]
    }

    public init(roomID: Int64, message: String, csrf: String, isEmoticon: Bool = false) {
        self.roomID = roomID; self.message = message; self.csrf = csrf; self.isEmoticon = isEmoticon
    }
}

/// 当前账号在这个直播间的发言限制（字数随等级、大航海放宽）。
public struct LiveDanmuLimitEndpoint: BiliEndpoint {
    public struct Payload: Decodable, Sendable {
        public struct Property: Decodable, Sendable {
            public struct Danmu: Decodable, Sendable { public let length: Int }
            public let danmu: Danmu
        }
        public let property: Property
    }
    public typealias Response = BiliEnvelope<Payload>

    public let roomID: Int64
    public let host = "api.live.bilibili.com"
    public let path = "/xlive/web-room/v1/index/getInfoByUser"
    public var signedItems: [String: String]? { ["room_id": String(roomID)] }

    public init(roomID: Int64) { self.roomID = roomID }
}

// MARK: - 表情

/// 当前账号在这个直播间能看到的表情包。
public struct LiveEmoticonsEndpoint: BiliEndpoint {
    public struct Payload: Decodable, Sendable {
        struct Package: Decodable, Sendable {
            struct Item: Decodable, Sendable {
                let emoji: String?
                let url: String?
                let width: Int?
                let height: Int?
                let perm: Int?
                let emoticon_id: Int?
                let emoticon_unique: String?
                let unlock_show_text: String?
            }
            let pkg_id: Int
            let pkg_name: String?
            /// 3 是小黄脸：插进文字里一起发；其余是单独发送的大表情。
            let pkg_type: Int?
            let current_cover: String?
            let emoticons: [Item]?
        }
        let data: [Package]?

        public var packages: [EmotePackage] {
            (data ?? []).compactMap { package in
                let inline = package.pkg_type == 3
                let items = package.emoticons ?? []
                let emotes = items.enumerated().compactMap { index, item -> EmotePackage.Emote? in
                    guard let text = item.emoji, !text.isEmpty, let url = item.url,
                          inline || item.emoticon_unique?.isEmpty == false else { return nil }
                    let locked = item.perm == 0
                    let note = item.unlock_show_text ?? ""
                    return .init(id: item.emoticon_id ?? index, text: text, url: url,
                                 unique: inline ? nil : item.emoticon_unique,
                                 lock: locked ? (note.isEmpty ? "未解锁" : "需\(note)解锁") : nil)
                }
                guard !emotes.isEmpty else { return nil }
                let wide = !inline && (items.first.map { ($0.width ?? 0) * 2 > ($0.height ?? 0) * 3 } ?? false)
                // 小黄脸那一包接口给的名字是 "emoji"。
                return EmotePackage(id: package.pkg_id, name: inline ? "小表情" : package.pkg_name ?? "", iconURL: package.current_cover ?? "",
                                    emotes: emotes, isLarge: !inline, isWide: wide)
            }
        }
    }
    public typealias Response = BiliEnvelope<Payload>

    public let roomID: Int64
    public let host = "api.live.bilibili.com"
    public let path = "/xlive/web-ucenter/v2/emoticon/GetEmoticons"
    public var queryItems: [URLQueryItem] { [.init(name: "platform", value: "pc"), .init(name: "room_id", value: String(roomID))] }

    public init(roomID: Int64) { self.roomID = roomID }
}
