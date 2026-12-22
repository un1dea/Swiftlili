import Foundation

/// 弹幕上的"我的标记"：自己发过的、自己点过赞的。存在本机，拖进度 / 重进视频都不丢。
@MainActor
public enum DanmakuMarks {
    private struct Sent: Codable { let id: UInt64; let time: Double; let text: String; let color: UInt32; let mode: Int }

    private static let defaults = UserDefaults.standard
    private static let likedKey = "danmaku.liked"
    private static func sentKey(_ cid: Int64) -> String { "danmaku.sent.\(cid)" }

    private static var liked: [String] = defaults.stringArray(forKey: likedKey) ?? []
    private static var likedSet = Set(liked)
    private static var sentCache: [Int64: [Sent]] = [:]

    /// B 站服务器给的弹幕 ID 是 18–19 位；直播和本地占位 ID 小得多，不能点赞。
    public static func isLikeable(_ id: UInt64) -> Bool { id > 100_000_000_000_000_000 }

    public static func isLiked(_ id: UInt64) -> Bool { likedSet.contains(String(id)) }

    public static func setLiked(_ on: Bool, id: UInt64) {
        let key = String(id)
        guard on != likedSet.contains(key) else { return }
        if on { liked.append(key); likedSet.insert(key) }
        else { liked.removeAll { $0 == key }; likedSet.remove(key) }
        if liked.count > 2000 { liked.removeFirst(liked.count - 2000); likedSet = Set(liked) }
        defaults.set(liked, forKey: likedKey)
    }

    private static func sent(cid: Int64) -> [Sent] {
        if let cached = sentCache[cid] { return cached }
        let list = defaults.data(forKey: sentKey(cid)).flatMap { try? JSONDecoder().decode([Sent].self, from: $0) } ?? []
        sentCache[cid] = list
        return list
    }

    public static func addSent(_ m: DanmakuMessage, cid: Int64) {
        var list = sent(cid: cid)
        list.append(Sent(id: m.id, time: m.time, text: m.text, color: m.color, mode: m.mode))
        if list.count > 100 { list.removeFirst(list.count - 100) }
        sentCache[cid] = list
        defaults.set(try? JSONEncoder().encode(list), forKey: sentKey(cid))
    }

    /// 弹幕数据里带发送者 mid 的 CRC32；和当前登录账号一致就是自己发的（包括在别的设备上发的）。
    private static var myHash: String? {
        guard let mid = HTTPCookieStorage.shared.cookies?.first(where: {
            $0.name == "DedeUserID" && $0.domain.hasSuffix("bilibili.com")
        })?.value else { return nil }
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in mid.utf8 {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1))) }
        }
        return String(~crc, radix: 16)
    }

    public static func isOwn(_ m: DanmakuMessage, cid: Int64?) -> Bool {
        if !m.midHash.isEmpty, m.midHash == myHash { return true }
        guard let cid else { return false }
        return sent(cid: cid).contains { $0.id == m.id }
    }

    /// 把本机记录的、服务器数据里还没有的自己的弹幕补进列表。
    public static func merged(_ messages: [DanmakuMessage], cid: Int64?) -> [DanmakuMessage] {
        guard let cid else { return messages }
        let missing = sent(cid: cid).filter { own in
            !messages.contains { $0.id == own.id || ($0.text == own.text && abs($0.time - own.time) < 1) }
        }
        guard !missing.isEmpty else { return messages }
        let extra = missing.map {
            DanmakuMessage(id: $0.id, time: $0.time, text: $0.text, color: $0.color, mode: $0.mode, pool: 0, weight: 0, attr: 1)
        }
        return (messages + extra).sorted { $0.time < $1.time }
    }

    // MARK: 接口

    private static var csrf: String? {
        HTTPCookieStorage.shared.cookies?.first { $0.name == "bili_jct" && $0.domain.hasSuffix("bilibili.com") }?.value
    }

    /// 点赞 / 取消点赞；成功后写入本机记录。
    public static func like(_ on: Bool, id: UInt64, cid: Int64) async throws {
        guard let csrf else { throw APIError.server(code: -101, message: "请先登录") }
        let response = try await APIClient.shared.send(DanmakuLikeEndpoint(cid: cid, id: id, isLike: on, csrf: csrf))
        // 65004 = 已经点过赞、65006 = 没点过赞：结果和想要的一致。
        guard response.code == 0 || response.code == (on ? 65004 : 65006) else {
            throw APIError.server(code: response.code, message: response.message)
        }
        setLiked(on, id: id)
    }

    /// 点赞数和自己是否点过（以服务器为准，同步到本机记录）。
    public static func stats(id: UInt64, cid: Int64) async -> (likes: Int, liked: Bool)? {
        guard let response = try? await APIClient.shared.send(DanmakuLikeStatsEndpoint(cid: cid, id: id)),
              response.code == 0, let item = response.data?[String(id)] else { return nil }
        let mine = item.userLike == 1
        if csrf != nil { setLiked(mine, id: id) }
        return (item.likes ?? 0, mine)
    }
}

struct DanmakuLikeEndpoint: BiliEndpoint {
    typealias Response = VideoActionResponse
    let cid: Int64, id: UInt64, isLike: Bool, csrf: String
    let host = "api.bilibili.com"
    let path = "/x/v2/dm/thumbup/add"
    let method: HTTPMethod = .post
    var bodyItems: [URLQueryItem] {
        [.init(name: "oid", value: String(cid)), .init(name: "dmid", value: String(id)),
         .init(name: "op", value: isLike ? "1" : "2"), .init(name: "platform", value: "web_player"),
         .init(name: "csrf", value: csrf)]
    }
}

struct DanmakuLikeStatsResponse: Decodable, Sendable {
    struct Item: Decodable, Sendable {
        let likes: Int?
        let userLike: Int?
        enum CodingKeys: String, CodingKey { case likes; case userLike = "user_like" }
    }
    let code: Int
    let data: [String: Item]?
}

struct DanmakuLikeStatsEndpoint: BiliEndpoint {
    typealias Response = DanmakuLikeStatsResponse
    let cid: Int64, id: UInt64
    let host = "api.bilibili.com"
    let path = "/x/v2/dm/thumbup/stats"
    var queryItems: [URLQueryItem] { [.init(name: "oid", value: String(cid)), .init(name: "ids", value: String(id))] }
}

public struct DanmakuSendResponse: Decodable, Sendable {
    public let code: Int
    public let message: String
    /// 服务器分配的弹幕 ID（拿不到时为 nil）。
    public let dmid: UInt64?

    private struct Payload: Decodable { let dmid_str: String? }
    private enum CodingKeys: String, CodingKey { case code, message, data }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decode(Int.self, forKey: .code)
        message = try c.decode(String.self, forKey: .message)
        dmid = (try? c.decode(Payload.self, forKey: .data))?.dmid_str.flatMap(UInt64.init)
    }
}
