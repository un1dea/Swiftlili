import Foundation

/// 消息中心的三类。
public enum MessageKind: String, CaseIterable, Identifiable, Sendable {
    case reply, at, like
    public var id: String { rawValue }
    public var title: String {
        switch self { case .reply: "回复我的"; case .at: "@ 我的"; case .like: "收到的赞" }
    }
}

/// 未读数。
public struct MessageUnreadEndpoint: BiliEndpoint {
    public struct Payload: Decodable, Sendable {
        let at, reply, like, recvReply, recvLike: Int?
        enum CodingKeys: String, CodingKey { case at, reply, like, recvReply = "recv_reply", recvLike = "recv_like" }
        public func count(_ kind: MessageKind) -> Int {
            switch kind {
            case .at: at ?? 0
            case .reply: max(reply ?? 0, recvReply ?? 0)
            case .like: max(like ?? 0, recvLike ?? 0)
            }
        }
    }
    public typealias Response = BiliEnvelope<Payload>
    public let host = "api.bilibili.com"
    public let path = "/x/msgfeed/unread"
    public var queryItems: [URLQueryItem] { [.init(name: "build", value: "0"), .init(name: "mobi_app", value: "web")] }
    public init() {}
}

/// 翻页游标：上一页最后给的 `id` 和 `time`。
public struct MessageCursor: Decodable, Sendable, Equatable {
    public let isEnd: Bool
    public let id: Int64
    public let time: Int64
    enum CodingKeys: String, CodingKey { case id, time, isEnd = "is_end" }
}

struct MessageFeedPayload: Decodable, Sendable {
    let cursor: MessageCursor?
    let items: [Lossy<MessageRaw>]
}

/// 「赞」多套了一层 `total`。
struct MessageLikePayload: Decodable, Sendable { let total: MessageFeedPayload }

struct MessageRaw: Decodable, Sendable {
    struct User: Decodable, Sendable { let mid: Int64; let nickname: String?; let avatar: String? }
    struct Item: Decodable, Sendable {
        let type, title, desc, image, uri, business: String?
        let nativeURI, sourceContent, targetReplyContent, rootReplyContent: String?
        let businessID, subjectID, rootID, sourceID: Int64?
        enum CodingKeys: String, CodingKey {
            case type, title, desc, image, uri, business
            case nativeURI = "native_uri", sourceContent = "source_content"
            case targetReplyContent = "target_reply_content", rootReplyContent = "root_reply_content"
            case businessID = "business_id", subjectID = "subject_id", rootID = "root_id", sourceID = "source_id"
        }
    }
    let id: Int64
    let user: User?
    let users: [User]?
    let item: Item
    let counts: Int?
    let replyTime, atTime, likeTime: Int64?
    enum CodingKeys: String, CodingKey {
        case id, user, users, item, counts
        case replyTime = "reply_time", atTime = "at_time", likeTime = "like_time"
    }
}

struct MessageFeedEndpoint<Payload: Decodable & Sendable>: BiliEndpoint {
    typealias Response = BiliEnvelope<Payload>
    let kind: MessageKind
    let cursor: MessageCursor?
    let host = "api.bilibili.com"
    var path: String { "/x/msgfeed/\(kind.rawValue)" }
    var queryItems: [URLQueryItem] {
        var items: [URLQueryItem] = [.init(name: "platform", value: "web"), .init(name: "build", value: "0"),
                                     .init(name: "mobi_app", value: "web")]
        if let cursor {
            items.append(.init(name: "id", value: String(cursor.id)))
            items.append(.init(name: "\(kind.rawValue)_time", value: String(cursor.time)))
        }
        return items
    }
}
