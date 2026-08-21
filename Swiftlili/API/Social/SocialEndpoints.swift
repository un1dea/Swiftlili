import Foundation

struct DynamicFeedEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<DynamicPayload>
    let offset: String?
    let page: Int
    let host = "api.bilibili.com"
    let path = "/x/polymer/web-dynamic/v1/feed/all"
    var queryItems: [URLQueryItem] {
        var items = [
            URLQueryItem(name: "type", value: "all"),
            URLQueryItem(name: "page", value: String(page)),
            // B 站的新图文/纯文字动态使用 Opus 数据结构。没有这个特性标记时，
            // 部分 DYNAMIC_TYPE_DRAW 只会返回空的 draw.items，页面只能显示作者信息。
            URLQueryItem(name: "features", value: "itemOpusStyle")
        ]
        if let offset, !offset.isEmpty {
            items.append(URLQueryItem(name: "offset", value: offset))
        }
        return items
    }
}

struct CommentsEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<CommentsPayload>
    let aid: Int64
    let next: Int
    let mode: Int
    let host = "api.bilibili.com"
    let path = "/x/v2/reply/main"
    var queryItems: [URLQueryItem] {
        [.init(name: "type", value: "1"), .init(name: "oid", value: String(aid)),
         .init(name: "mode", value: String(mode)), .init(name: "next", value: String(next))]
    }
}

struct CommentRepliesEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<CommentRepliesPayload>
    let aid: Int64
    let root: Int64
    let page: Int
    let host = "api.bilibili.com"
    let path = "/x/v2/reply/reply"
    var queryItems: [URLQueryItem] {
        [.init(name: "type", value: "1"), .init(name: "oid", value: String(aid)),
         .init(name: "root", value: String(root)), .init(name: "pn", value: String(page)),
         .init(name: "ps", value: "20")]
    }
}

struct AddCommentEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<AddCommentPayload>
    let aid: Int64
    let message: String
    let root: Int64?
    let parent: Int64?
    let csrf: String
    let host = "api.bilibili.com"
    let path = "/x/v2/reply/add"
    let method: HTTPMethod = .post
    var bodyItems: [URLQueryItem] {
        var items = [
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "oid", value: String(aid)),
            URLQueryItem(name: "message", value: message),
            URLQueryItem(name: "plat", value: "1"),
            URLQueryItem(name: "csrf", value: csrf)
        ]
        if let root { items.append(.init(name: "root", value: String(root))) }
        if let parent { items.append(.init(name: "parent", value: String(parent))) }
        return items
    }
}

struct DeleteCommentEndpoint: BiliEndpoint {
    typealias Response = VideoActionResponse
    let aid: Int64
    let rpid: Int64
    let csrf: String
    let host = "api.bilibili.com"
    let path = "/x/v2/reply/del"
    let method: HTTPMethod = .post
    var bodyItems: [URLQueryItem] {
        [.init(name: "type", value: "1"), .init(name: "oid", value: String(aid)),
         .init(name: "rpid", value: String(rpid)), .init(name: "csrf", value: csrf)]
    }
}

struct LikeCommentEndpoint: BiliEndpoint {
    typealias Response = VideoActionResponse
    let aid: Int64
    let rpid: Int64
    let isLike: Bool
    let csrf: String
    let host = "api.bilibili.com"
    let path = "/x/v2/reply/action"
    let method: HTTPMethod = .post
    var bodyItems: [URLQueryItem] {
        [.init(name: "type", value: "1"), .init(name: "oid", value: String(aid)),
         .init(name: "rpid", value: String(rpid)),
         .init(name: "action", value: isLike ? "1" : "0"), .init(name: "csrf", value: csrf)]
    }
}

struct CommentNoteEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<CommentNotePayload>
    let cvid: String
    let host = "api.bilibili.com"
    let path = "/x/note/publish/info"
    var queryItems: [URLQueryItem] { [.init(name: "cvid", value: cvid)] }
}

struct DynamicPayload: Decodable, Sendable {
    let items: [DynamicItem]
    let hasMore: Bool
    let offset: String?
    enum CodingKeys: String, CodingKey {
        case items, offset
        case hasMore = "has_more"
    }
}
struct DynamicItem: Decodable, Sendable, Identifiable {
    struct Modules: Decodable, Sendable {
        struct Author: Decodable, Sendable { let mid: Int64; let name: String; let face: String; let pubTime: String; enum CodingKeys: String, CodingKey { case mid, name, face; case pubTime = "pub_time" } }
        struct Body: Decodable, Sendable {
            struct Description: Decodable, Sendable { let text: String }
            struct Major: Decodable, Sendable {
                struct Archive: Decodable, Sendable {
                    struct Stat: Decodable, Sendable { let play: String; let danmaku: String }
                    let bvid: String; let title: String; let cover: String; let desc: String
                    let durationText: String; let stat: Stat
                    enum CodingKeys: String, CodingKey { case bvid, title, cover, desc, stat; case durationText = "duration_text" }
                }
                struct Draw: Decodable, Sendable {
                    struct Picture: Decodable, Sendable { let src: String }
                    let items: [Picture]
                }
                struct Opus: Decodable, Sendable {
                    struct Picture: Decodable, Sendable { let url: String }
                    let title: String?
                    let summary: Description?
                    let pics: [Picture]?
                }
                let type: String
                let archive: Archive?
                let draw: Draw?
                let opus: Opus?
            }
            let desc: Description?
            let major: Major?
        }
        let moduleAuthor: Author; let moduleDynamic: Body
        enum CodingKeys: String, CodingKey { case moduleAuthor = "module_author"; case moduleDynamic = "module_dynamic" }
    }
    struct Original: Decodable, Sendable {
        let type: String
        let modules: Modules
    }
    let id: String; let type: String; let modules: Modules; let orig: Original?
    enum CodingKeys: String, CodingKey { case id = "id_str"; case type, modules, orig }
}

struct CommentsPayload: Decodable, Sendable {
    struct Cursor: Decodable, Sendable {
        let next: Int
        let isEnd: Bool
        let allCount: Int
        enum CodingKeys: String, CodingKey { case next; case isEnd = "is_end"; case allCount = "all_count" }
    }
    let cursor: Cursor
    let replies: [Comment]

    private enum CodingKeys: String, CodingKey { case cursor, replies }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cursor = try container.decode(Cursor.self, forKey: .cursor)
        replies = (try? container.decode([Lossy<Comment>].self, forKey: .replies).compactMap(\.value)) ?? []
    }
}

struct CommentRepliesPayload: Decodable, Sendable {
    struct Page: Decodable, Sendable { let num: Int; let size: Int; let count: Int }
    let page: Page
    let replies: [Comment]

    private enum CodingKeys: String, CodingKey { case page, replies }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        page = try container.decode(Page.self, forKey: .page)
        replies = (try? container.decode([Lossy<Comment>].self, forKey: .replies).compactMap(\.value)) ?? []
    }
}

struct AddCommentPayload: Decodable, Sendable { let reply: Comment }

struct Comment: Decodable, Sendable, Identifiable {
    struct Member: Decodable, Sendable {
        let mid: String
        let uname: String
        let avatar: String

        private enum CodingKeys: String, CodingKey { case mid, uname, avatar }
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            mid = (try? container.decode(String.self, forKey: .mid))
                ?? String((try? container.decode(Int64.self, forKey: .mid)) ?? 0)
            uname = (try? container.decode(String.self, forKey: .uname)) ?? "未知用户"
            avatar = (try? container.decode(String.self, forKey: .avatar)) ?? ""
        }
    }
    struct Content: Decodable, Sendable {
        struct Picture: Decodable, Sendable, Identifiable {
            let source: String
            let width: Int
            let height: Int
            var id: String { source }
            enum CodingKeys: String, CodingKey {
                case source = "img_src"; case width = "img_width"; case height = "img_height"
            }
        }
        let message: String
        let pictures: [Picture]
        private enum CodingKeys: String, CodingKey { case message, pictures }
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            message = (try? container.decode(String.self, forKey: .message)) ?? ""
            pictures = (try? container.decode([Picture].self, forKey: .pictures)) ?? []
        }
    }
    struct ReplyControl: Decodable, Sendable {
        let timeDescription: String?
        enum CodingKeys: String, CodingKey { case timeDescription = "time_desc" }
    }

    let rpid: Int64
    let ctime: Int
    var like: Int
    var action: Int
    let member: Member
    let content: Content
    let root: Int64
    let parent: Int64
    var replyCount: Int
    var replies: [Comment]
    let noteCVID: String?
    let replyControl: ReplyControl?
    var id: Int64 { rpid }

    private enum CodingKeys: String, CodingKey {
        case rpid, ctime, like, action, member, content, root, parent, replies
        case replyCount = "rcount"
        case noteCVID = "note_cvid_str"
        case replyControl = "reply_control"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rpid = try container.decode(Int64.self, forKey: .rpid)
        ctime = (try? container.decode(Int.self, forKey: .ctime)) ?? 0
        like = (try? container.decode(Int.self, forKey: .like)) ?? 0
        action = (try? container.decode(Int.self, forKey: .action)) ?? 0
        member = try container.decode(Member.self, forKey: .member)
        content = try container.decode(Content.self, forKey: .content)
        root = (try? container.decode(Int64.self, forKey: .root)) ?? 0
        parent = (try? container.decode(Int64.self, forKey: .parent)) ?? 0
        replyCount = (try? container.decode(Int.self, forKey: .replyCount)) ?? 0
        replies = (try? container.decode([Lossy<Comment>].self, forKey: .replies).compactMap(\.value)) ?? []
        noteCVID = (try? container.decode(String.self, forKey: .noteCVID))
            ?? (try? container.decode(Int64.self, forKey: .noteCVID)).map(String.init)
        replyControl = try? container.decode(ReplyControl.self, forKey: .replyControl)
    }
}

struct CommentNotePayload: Decodable, Sendable {
    let title: String?
    let summary: String?
    let content: String?
    let imageURLs: [String]

    private enum CodingKeys: String, CodingKey {
        case title, summary, content
        case imageURLs = "image_urls"
    }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try? container.decode(String.self, forKey: .title)
        summary = try? container.decode(String.self, forKey: .summary)
        content = try? container.decode(String.self, forKey: .content)
        imageURLs = (try? container.decode([String].self, forKey: .imageURLs)) ?? []
    }
}
