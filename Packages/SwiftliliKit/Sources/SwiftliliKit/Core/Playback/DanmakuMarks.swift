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

    /// 本机生成的 ID（直播弹幕、没拿到服务器 ID 的自己的弹幕）带最高位，和服务器给的分开。
    /// 不能按数值大小猜：服务器的弹幕 ID 从 10 位（早年的弹幕）到 19 位都有。
    public static func localID(_ n: UInt64) -> UInt64 { n | 1 << 63 }
    public static func isLikeable(_ id: UInt64) -> Bool { id > 0 && id < 1 << 63 }

    public static func isLiked(_ id: UInt64) -> Bool { likedSet.contains(String(id)) }

    /// 本次运行里在这里点过 / 取消过的：服务器统计有延迟，批量同步时不覆盖它们。
    private static var touched: Set<UInt64> = []
    private static var checked: [UInt64: Date] = [:]

    /// 播放到之前批量查一遍自己点没点过（别的设备点的也能直接显示）。返回状态变了的弹幕 ID。
    public static func sync(ids: [UInt64], cid: Int64) async -> Set<UInt64> {
        guard csrf != nil else { return [] }
        let now = Date()
        let due = Array(ids.filter { isLikeable($0) && now.timeIntervalSince(checked[$0] ?? .distantPast) > 300 }.prefix(400))
        due.forEach { checked[$0] = now }
        var changed: Set<UInt64> = []
        for start in stride(from: 0, to: due.count, by: 50) {
            let batch = Array(due[start..<min(start + 50, due.count)])
            guard let response = try? await APIClient.shared.send(DanmakuLikeStatsEndpoint(cid: cid, ids: batch)),
                  response.code == 0, let data = response.data else {
                due[start...].forEach { checked[$0] = nil }   // 失败的下次再查
                break
            }
            for id in batch where !touched.contains(id) {
                guard let item = data[String(id)] else { continue }
                let mine = item.userLike == 1
                if mine != isLiked(id) { setLiked(mine, id: id); changed.insert(id) }
            }
        }
        return changed
    }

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
    /// 每条弹幕出场都要问一次，读 Cookie 很慢，隔几秒才重新读。
    private static var myHash: String? {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = cachedHash, now - cached.time < 5 { return cached.value }
        let value = readMyHash()
        cachedHash = (value, now)
        return value
    }
    private static var cachedHash: (value: String?, time: TimeInterval)?

    private static func readMyHash() -> String? {
        guard let mid = HTTPCookieStorage.shared.cookies?.first(where: {
            $0.name == "DedeUserID" && $0.domain.hasSuffix("bilibili.com")
        })?.value else { return nil }
        return senderHash(mid)
    }

    /// B 站标识弹幕发送者的方式：UID 的 CRC32（小写十六进制，不补零）。
    public static func senderHash(_ mid: String) -> String {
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
        // 服务器说“重复点赞 / 已经点过”（取消时“没点过”）：结果和想要的一致，照样记下。
        let alreadyDone = on
            ? response.code == 65006 || response.message.contains("重复") || response.message.contains("已点赞") || response.message.contains("已经")
            : response.code == 65004 || response.message.contains("重复") || response.message.contains("未")
        guard response.code == 0 || alreadyDone else {
            throw APIError.server(code: response.code, message: response.message)
        }
        touched.insert(id)
        setLiked(on, id: id)
    }

    /// 点赞数和自己是否点过。服务器统计有延迟，只用它补记“点过”，不反过来抹掉本机记录。
    public static func stats(id: UInt64, cid: Int64) async -> (likes: Int, liked: Bool)? {
        guard let response = try? await APIClient.shared.send(DanmakuLikeStatsEndpoint(cid: cid, ids: [id])),
              response.code == 0, let item = response.data?[String(id)] else { return nil }
        let mine = item.userLike == 1
        if mine { setLiked(true, id: id) }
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
    let cid: Int64, ids: [UInt64]
    let host = "api.bilibili.com"
    let path = "/x/v2/dm/thumbup/stats"
    var queryItems: [URLQueryItem] { [.init(name: "oid", value: String(cid)), .init(name: "ids", value: ids.map(String.init).joined(separator: ","))] }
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
