import Foundation

/// 动态页顶部的头像条：一次返回关注的人里谁在直播、谁有更新，顺序由 B 站按亲密程度排好。需要登录。
public struct FollowPortalEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<FollowPortalPayload>
    public let host = "api.bilibili.com"
    public let path = "/x/polymer/web-dynamic/v1/portal"
    public var queryItems: [URLQueryItem] { [.init(name: "up_list_more", value: "1")] }
    public init() {}
}

public struct FollowPortalPayload: Decodable, Sendable {
    public struct Live: Decodable, Sendable {
        public let mid: Int64
        public let uname: String
        public let face: String
        public let roomID: Int64
        enum CodingKeys: String, CodingKey { case mid, uname, face; case roomID = "room_id" }
    }
    public struct Up: Decodable, Sendable {
        public let mid: Int64
        public let uname: String
        public let face: String
        public let hasUpdate: Bool
        enum CodingKeys: String, CodingKey { case mid, uname, face; case hasUpdate = "has_update" }
    }
    private struct List<Item: Decodable>: Decodable { let items: [Item]? }

    public let lives: [Live]
    public let ups: [Up]

    enum CodingKeys: String, CodingKey { case lives = "live_users", ups = "up_list" }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // 没有人在直播时 `live_users` 是 null；`up_list` 有对象和数组两种写法。
        lives = (try? c.decode(List<Live>.self, forKey: .lives))?.items ?? []
        ups = (try? c.decode(List<Up>.self, forKey: .ups))?.items ?? (try? c.decode([Up].self, forKey: .ups)) ?? []
    }
}
