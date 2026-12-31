import Compression
import Foundation

// MARK: - 直播消息协议
//
// B 站直播间的实时消息走 WebSocket（`wss://<host>:443/sub`），二进制帧：
//
//   | 包长(4) | 头长(2)=16 | 版本(2) | 操作码(4) | 序号(4) | 正文 |
//
// - 版本 0：正文是 JSON；1：正文是 4 字节人气值；2：正文是 zlib 压缩的**一串包**；3：brotli。
//   认证包里声明 `protover = 2`，服务器就只会发 zlib，不用实现 brotli。
// - 操作码 7 = 认证，8 = 认证回复，2 = 心跳，3 = 心跳回复（正文是人气值），5 = 业务消息。
// - 业务消息是 JSON，`cmd` 区分类型。较新的 `INTERACT_WORD_V2` / `SEND_GIFT_V2`
//   把内容放进 `data.pb`（base64 的 protobuf），下面带了一个最小的 protobuf 读取器。

public enum LiveChatPacket {
    public static func encode(op: UInt32, body: Data) -> Data {
        var data = Data()
        func be32(_ value: UInt32) { var v = value.bigEndian; data.append(Data(bytes: &v, count: 4)) }
        func be16(_ value: UInt16) { var v = value.bigEndian; data.append(Data(bytes: &v, count: 2)) }
        be32(UInt32(16 + body.count))
        be16(16)
        be16(1)
        be32(op)
        be32(1)
        data.append(body)
        return data
    }

    public struct Unpacked {
        /// 业务消息的 JSON 正文（已解压、已拆包）。
        public var messages: [Data] = []
        /// 认证回复（操作码 8）的正文。
        public var authReply: Data?
        /// 心跳回复里的人气值。
        public var popularity: Int?
    }

    /// 把收到的一帧拆成消息。一帧里可以有多个包；版本 2 的包里还套着一串包，要递归。
    public static func unpack(_ data: Data) -> Unpacked {
        var result = Unpacked()
        collect(data, into: &result)
        return result
    }

    private static func collect(_ data: Data, into result: inout Unpacked) {
        var offset = 0
        let bytes = [UInt8](data)
        func u32(_ o: Int) -> Int {
            Int(bytes[o]) << 24 | Int(bytes[o + 1]) << 16 | Int(bytes[o + 2]) << 8 | Int(bytes[o + 3])
        }
        func u16(_ o: Int) -> Int { Int(bytes[o]) << 8 | Int(bytes[o + 1]) }

        while offset + 16 <= bytes.count {
            let length = u32(offset)
            let headerLength = u16(offset + 4)
            let version = u16(offset + 6)
            let op = u32(offset + 8)
            guard length >= 16, headerLength >= 16, offset + length <= bytes.count else { break }
            let body = Data(bytes[(offset + headerLength)..<(offset + length)])
            switch op {
            case 5:
                if version == 2 {
                    // B 站用的是带 2 字节头的 zlib 流；Compression 框架要的是裸 deflate，所以去掉头。
                    if body.count > 2,
                       let raw = try? (body.dropFirst(2) as NSData).decompressed(using: .zlib) {
                        collect(raw as Data, into: &result)
                    }
                } else if version == 0 {
                    result.messages.append(body)
                }
                // 版本 3（brotli）不会出现：认证时声明了 protover=2。
            case 8:
                result.authReply = body
            case 3:
                if body.count >= 4 { result.popularity = u32Body(body) }
            default:
                break
            }
            offset += length
        }
    }

    private static func u32Body(_ body: Data) -> Int {
        let b = [UInt8](body)
        return Int(b[0]) << 24 | Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
    }
}

// MARK: - 最小 protobuf 读取器

/// 只支持这里用得到的：varint、长度前缀（字符串 / 嵌套消息）、其余类型只跳过。
public struct ProtoReader {
    public struct Field {
        public let number: Int
        public let varint: UInt64?
        public let bytes: Data?
        public var string: String? { bytes.flatMap { String(data: $0, encoding: .utf8) } }
        public var message: [Field] { bytes.map { ProtoReader.parse($0) } ?? [] }
    }

    public static func parse(_ data: Data) -> [Field] {
        let bytes = [UInt8](data)
        var index = 0
        var fields: [Field] = []

        func readVarint() -> UInt64? {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while index < bytes.count, shift < 64 {
                let byte = bytes[index]
                index += 1
                result |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return result }
                shift += 7
            }
            return nil
        }

        while index < bytes.count {
            guard let tag = readVarint() else { break }
            let number = Int(tag >> 3)
            switch tag & 7 {
            case 0:
                guard let value = readVarint() else { return fields }
                fields.append(Field(number: number, varint: value, bytes: nil))
            case 2:
                guard let length = readVarint(), index + Int(length) <= bytes.count else { return fields }
                fields.append(Field(number: number, varint: nil, bytes: Data(bytes[index..<(index + Int(length))])))
                index += Int(length)
            case 1:
                index += 8
            case 5:
                index += 4
            default:
                return fields
            }
        }
        return fields
    }
}

// MARK: - 解析后的消息

public struct LiveMedal: Equatable, Sendable {
    public let name: String
    public let level: Int
    /// 粉丝牌底色（0xRRGGBB）。
    public let color: Int
}

public struct LiveDanmakuMessage: Equatable, Sendable {
    public let userID: Int64
    public let userName: String
    public let text: String
    /// 在本房间的大航海：0 没有，1 总督，2 提督，3 舰长。
    public let guardLevel: Int
    public let guardIconURL: URL?
    /// 荣耀等级，0 没有。图标按等级查 `LiveChatModel.wealthIcons`。
    public let wealthLevel: Int
    public let medal: LiveMedal?
    /// 表情包弹幕（整条就是一张大表情）的图片。
    public let stickerURL: URL?
    /// 大表情的宽高比，图没到时按它占位。
    public var stickerAspect: Double = 1
    /// 文字里的小表情：`[喝彩]` → 图片地址。
    public let emotes: [String: URL]
    /// 当前登录账号自己发的。
    public var isOwn = false
}

public struct LiveGiftMessage: Equatable, Sendable {
    public let userName: String
    public let faceURL: URL?
    public let giftID: Int
    public let giftName: String
    public let count: Int
    /// 消息自带的礼物图。房间的礼物配置里没有粉丝团灯牌这类礼物，优先用这个。
    public var imageURL: URL?
}

public struct LiveSuperChatMessage: Equatable, Sendable {
    public let userName: String
    public let text: String
    public let price: Int
    public let medal: LiveMedal?
}

public enum LiveChatEvent: Sendable {
    case danmaku(LiveDanmakuMessage)
    case gift(LiveGiftMessage)
    case superChat(LiveSuperChatMessage)
    case enter(userName: String)
    case follow(userName: String)
    case guardBuy(userName: String, giftName: String)
    case watched(Int)
    case onlineRank(Int)
    case liveStarted
    case liveEnded
}

public enum LiveChatParser {
    public static func parse(_ body: Data) -> LiveChatEvent? {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let rawCmd = json["cmd"] as? String else { return nil }
        // `DANMU_MSG:4:0:2:2:2:0` 这类带后缀的，只取冒号前面。
        let cmd = rawCmd.components(separatedBy: ":").first ?? rawCmd
        switch cmd {
        case "DANMU_MSG": return parseDanmaku(json)
        case "SEND_GIFT": return parseGiftJSON(json)
        case "SEND_GIFT_V2": return parseGiftPB(json)
        case "INTERACT_WORD": return parseInteractJSON(json)
        case "INTERACT_WORD_V2": return parseInteractPB(json)
        case "SUPER_CHAT_MESSAGE": return parseSuperChat(json)
        case "GUARD_BUY": return parseGuardBuy(json)
        case "WATCHED_CHANGE":
            if let num = (json["data"] as? [String: Any])?["num"] as? Int { return .watched(num) }
        case "ONLINE_RANK_COUNT":
            if let data = json["data"] as? [String: Any],
               let count = (data["online_count"] as? Int) ?? (data["count"] as? Int) { return .onlineRank(count) }
        case "LIVE": return .liveStarted
        case "PREPARING": return .liveEnded
        default: break
        }
        return nil
    }

    // MARK: 弹幕

    /// 大表情弹幕的文字常常是 `[表情包名_表情名]`，只留表情名。
    private static func stickerCaption(_ text: String) -> String {
        guard text.hasPrefix("["), text.hasSuffix("]") else { return text }
        let name = text.dropFirst().dropLast()
        return name.split(separator: "_").last.map(String.init) ?? text
    }

    /// 网页端内置的大航海小图标（总督 / 提督 / 舰长）。
    static let defaultGuardIcons = [
        1: "https://i0.hdslb.com/bfs/live/0d2b29717af2e7b1bbdc21a4fba8619636f82517.png",
        2: "https://i0.hdslb.com/bfs/live/405bffdfd78bb562e0394dd828f8bf69ea01f400.png",
        3: "https://i0.hdslb.com/bfs/live/00749d246e2b49b2328cb981de02142fb6aeceba.png"
    ]

    private static func parseDanmaku(_ json: [String: Any]) -> LiveChatEvent? {
        guard let info = json["info"] as? [Any], info.count >= 3,
              let text = info[1] as? String, !text.isEmpty,
              let user = info[2] as? [Any], user.count >= 2 else { return nil }
        let uid = (user[0] as? NSNumber)?.int64Value ?? 0
        let name = user[1] as? String ?? ""

        let guardLevel = info.count > 7 ? (info[7] as? Int) ?? 0 : 0
        let wealthLevel = info.count > 16 ? ((info[16] as? [Any])?.first as? Int) ?? 0 : 0
        var guardIcon = defaultGuardIcons[guardLevel].flatMap(LiveURL.secure)

        var medal: LiveMedal?
        if info.count > 3, let m = info[3] as? [Any], m.count >= 5,
           let mLevel = m[0] as? Int, let mName = m[1] as? String, !mName.isEmpty {
            medal = LiveMedal(name: mName, level: mLevel, color: (m[4] as? Int) ?? 0x5A5A5A)
        }

        var sticker: URL?
        var stickerAspect = 1.0
        var emotes: [String: URL] = [:]
        if let head = info.first as? [Any] {
            // 佩戴的粉丝牌和本房间同级时，消息自带的大航海图标比内置的清晰。
            if guardLevel > 0, head.count > 15, let user = (head[15] as? [String: Any])?["user"] as? [String: Any],
               let worn = user["medal"] as? [String: Any], worn["guard_level"] as? Int == guardLevel,
               let url = (worn["guard_icon"] as? String).flatMap(LiveURL.secure) {
                guardIcon = url
            }
            // 表情包弹幕：info[0][12] == 1，info[0][13] 是个对象（普通弹幕里是字符串 "{}"）。
            if head.count > 13, (head[12] as? Int) == 1, let dict = head[13] as? [String: Any],
               let url = dict["url"] as? String {
                sticker = LiveURL.secure(url)
                if let width = dict["width"] as? Double, let height = dict["height"] as? Double, width > 0, height > 0 {
                    stickerAspect = width / height
                }
            }
            // 文字里的小表情：info[0][15].extra 是个 JSON 字符串，里面有 emots。
            if head.count > 15, let extra = (head[15] as? [String: Any])?["extra"] as? String,
               let extraData = extra.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: extraData) as? [String: Any],
               let emots = parsed["emots"] as? [String: Any] {
                for (key, value) in emots {
                    if let url = (value as? [String: Any])?["url"] as? String, let secured = LiveURL.secure(url) {
                        emotes[key] = secured
                    }
                }
            }
        }
        var message = LiveDanmakuMessage(
            userID: uid, userName: name, text: sticker == nil ? text : stickerCaption(text), guardLevel: guardLevel,
            guardIconURL: guardIcon, wealthLevel: wealthLevel, medal: medal, stickerURL: sticker, emotes: emotes
        )
        message.stickerAspect = stickerAspect
        return .danmaku(message)
    }

    // MARK: 礼物

    private static func parseGiftJSON(_ json: [String: Any]) -> LiveChatEvent? {
        guard let data = json["data"] as? [String: Any],
              let name = data["uname"] as? String,
              let giftName = data["giftName"] as? String else { return nil }
        return .gift(LiveGiftMessage(
            userName: name,
            faceURL: (data["face"] as? String).flatMap(LiveURL.secure),
            giftID: (data["giftId"] as? Int) ?? 0,
            giftName: giftName,
            count: max(1, (data["num"] as? Int) ?? 1),
            imageURL: ((data["gift_info"] as? [String: Any])?["img_basic"] as? String).flatMap(LiveURL.secure)
        ))
    }

    /// `SEND_GIFT_V2`：字段 2 = 昵称，3 = 头像，10 = 礼物信息（1 = 礼物 ID，2 = 名称，3 = 数量，35.1 = 图片）。
    private static func parseGiftPB(_ json: [String: Any]) -> LiveChatEvent? {
        guard let pb = (json["data"] as? [String: Any])?["pb"] as? String,
              let data = Data(base64Encoded: pb) else { return nil }
        let fields = ProtoReader.parse(data)
        guard let name = fields.first(where: { $0.number == 2 })?.string,
              let gift = fields.first(where: { $0.number == 10 })?.message else { return nil }
        let giftName = gift.first(where: { $0.number == 2 })?.string ?? ""
        guard !giftName.isEmpty else { return nil }
        return .gift(LiveGiftMessage(
            userName: name,
            faceURL: fields.first(where: { $0.number == 3 })?.string.flatMap(LiveURL.secure),
            giftID: Int(gift.first(where: { $0.number == 1 })?.varint ?? 0),
            giftName: giftName,
            count: max(1, Int(gift.first(where: { $0.number == 3 })?.varint ?? 1)),
            imageURL: gift.first(where: { $0.number == 35 })?.message.first(where: { $0.number == 1 })?.string.flatMap(LiveURL.secure)
        ))
    }

    // MARK: 进场 / 关注

    private static func parseInteractJSON(_ json: [String: Any]) -> LiveChatEvent? {
        guard let data = json["data"] as? [String: Any],
              let name = data["uname"] as? String else { return nil }
        return interactEvent(type: (data["msg_type"] as? Int) ?? 1, name: name)
    }

    /// `INTERACT_WORD_V2`：字段 2 = 昵称，5 = 类型（1 进场，2 关注，3 分享）。
    private static func parseInteractPB(_ json: [String: Any]) -> LiveChatEvent? {
        guard let pb = (json["data"] as? [String: Any])?["pb"] as? String,
              let data = Data(base64Encoded: pb) else { return nil }
        let fields = ProtoReader.parse(data)
        guard let name = fields.first(where: { $0.number == 2 })?.string else { return nil }
        let type = Int(fields.first(where: { $0.number == 5 })?.varint ?? 1)
        return interactEvent(type: type, name: name)
    }

    private static func interactEvent(type: Int, name: String) -> LiveChatEvent? {
        switch type {
        case 1: return .enter(userName: name)
        case 2: return .follow(userName: name)
        default: return nil
        }
    }

    // MARK: 醒目留言 / 大航海

    private static func parseSuperChat(_ json: [String: Any]) -> LiveChatEvent? {
        guard let data = json["data"] as? [String: Any],
              let text = data["message"] as? String else { return nil }
        let user = data["user_info"] as? [String: Any]
        var medal: LiveMedal?
        if let m = data["medal_info"] as? [String: Any], let name = m["medal_name"] as? String, !name.isEmpty {
            medal = LiveMedal(name: name, level: (m["medal_level"] as? Int) ?? 0, color: (m["medal_color_start"] as? Int) ?? 0x5A5A5A)
        }
        return .superChat(LiveSuperChatMessage(
            userName: (user?["uname"] as? String) ?? "",
            text: text,
            price: (data["price"] as? Int) ?? 0,
            medal: medal
        ))
    }

    private static func parseGuardBuy(_ json: [String: Any]) -> LiveChatEvent? {
        guard let data = json["data"] as? [String: Any],
              let name = data["username"] as? String else { return nil }
        return .guardBuy(userName: name, giftName: (data["gift_name"] as? String) ?? "大航海")
    }
}
