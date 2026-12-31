import Foundation

public struct DynamicFeedEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<DynamicPayload>
    public let offset: String?
    public let page: Int
    /// "all" 全部 / "video" 只要视频投稿。
    public let type: String
    /// 只看某一位；请求后 B 站会把 TA 的「有更新」标记清掉。
    public let hostMid: Int64?
    public let host = "api.bilibili.com"
    public let path = "/x/polymer/web-dynamic/v1/feed/all"
    public var queryItems: [URLQueryItem] {
        var items = [
            URLQueryItem(name: "type", value: type),
            URLQueryItem(name: "page", value: String(page)),
            // B 站的新图文/纯文字动态使用 Opus 数据结构。没有这个特性标记时，
            // 部分 DYNAMIC_TYPE_DRAW 只会返回空的 draw.items，页面只能显示作者信息。
            URLQueryItem(name: "features", value: "itemOpusStyle")
        ]
        if let offset, !offset.isEmpty {
            items.append(URLQueryItem(name: "offset", value: offset))
        }
        if let hostMid { items.append(URLQueryItem(name: "host_mid", value: String(hostMid))) }
        return items
    }
    public init(offset: String?, page: Int, type: String = "all", hostMid: Int64? = nil) {
        self.offset = offset; self.page = page; self.type = type; self.hostMid = hostMid
    }
}

/// 评论对象：决定 `type` 与 `oid`。
///
/// 原先四个评论端点都把 `type` 写死成 `"1"`（视频），所以**只有视频能评论**。
/// 动态详情要用同一套评论 UI，就得先把这里泛化出来。
public struct CommentSubject: Equatable, Sendable {
    /// B 站评论区类型代码：1 视频 / 12 专栏 / 17 动态 / 11 相册 / 14 音频。
    public let type: Int
    /// 该评论区对应的 id（视频是 aid，动态是动态 id）。
    public let oid: Int64

    public static func video(aid: Int64) -> CommentSubject { .init(type: 1, oid: aid) }
    public static func dynamic(id: Int64) -> CommentSubject { .init(type: 17, oid: id) }
}

public struct CommentsEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<CommentsPayload>
    public let subject: CommentSubject
    /// 上一页响应里的 `cursor.pagination_reply.next_offset`，**原样回传**。
    /// 第一页传空串。不要试图解析它的内容：文档示例是结构化 JSON，
    /// 而真实浏览器流量里是不透明的 base64，两种格式都要能用。
    public let offset: String
    public let mode: Int
    /// 只有第一页带 `seek_rpid=`；后续页必须整个省略（算 w_rid 时也不能带）。
    public let isFirstPage: Bool
    public let host = "api.bilibili.com"
    public let path = "/x/v2/reply/wbi/main"

    /// 必须是**存储属性**：同一个名字在协议扩展里有默认实现 `nil`，
    /// 计算属性在泛型上下文（`APIClient.send<E>`）里会被默认实现遮蔽，
    /// 导致签名参数整个丢失、请求退化成"无 query 的裸 URL"，
    /// 服务端只会回一个让人摸不着头脑的 `-403 访问权限不足`。
    /// 存储属性由于是初始化时就写死的成员，不会被遮蔽。
    public let signedItems: [String: String]?

    public init(subject: CommentSubject, offset: String, mode: Int, isFirstPage: Bool) {
        self.subject = subject
        self.offset = offset
        self.mode = mode
        self.isFirstPage = isFirstPage
        var values = [
            "type": String(subject.type),
            "oid": String(subject.oid),
            "mode": String(mode),
            // 这里**不发** `next`。它已弃用且优先级高于 pagination_str，
            // 发了会把游标翻页顶掉（文档原话："不推荐, 已弃用, 优先级比 pagination_str 高"）。
            "pagination_str": Self.paginationString(offset: offset),
            "plat": "1",
            "web_location": "1315875"
        ]
        // 只有第一页带 `seek_rpid=`；后续页必须整个省略（算 w_rid 时也不能带）。
        if isFirstPage { values["seek_rpid"] = "" }
        self.signedItems = values
    }

    /// `pagination_str` 是"套着字符串皮的 JSON 对象"，percent-encode 后作为**单个**查询参数值。
    public static func paginationString(offset: String) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: ["offset": offset],
            options: [.sortedKeys]
        ) else { return #"{"offset":""}"# }
        return String(data: data, encoding: .utf8) ?? #"{"offset":""}"#
    }
}

public struct CommentRepliesEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<CommentRepliesPayload>
    public let subject: CommentSubject
    public let root: Int64
    public let page: Int
    public let host = "api.bilibili.com"
    public let path = "/x/v2/reply/reply"
    public var queryItems: [URLQueryItem] {
        [.init(name: "type", value: String(subject.type)), .init(name: "oid", value: String(subject.oid)),
         .init(name: "root", value: String(root)), .init(name: "pn", value: String(page)),
         .init(name: "ps", value: "20")]
    }
    public init(subject: CommentSubject, root: Int64, page: Int) { self.subject = subject; self.root = root; self.page = page }
}

public struct AddCommentEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<AddCommentPayload>
    public let subject: CommentSubject
    public let message: String
    public let root: Int64?
    public let parent: Int64?
    public let atNameToMid: [String: Int64]
    public let pictures: [UploadedImage]
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/v2/reply/add"
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
        var items = [
            URLQueryItem(name: "type", value: String(subject.type)),
            URLQueryItem(name: "oid", value: String(subject.oid)),
            URLQueryItem(name: "message", value: message),
            URLQueryItem(name: "plat", value: "1"),
            URLQueryItem(name: "csrf", value: csrf)
        ]
        if let root { items.append(.init(name: "root", value: String(root))) }
        if let parent { items.append(.init(name: "parent", value: String(parent))) }
        if !atNameToMid.isEmpty, let json = Self.json(atNameToMid) { items.append(.init(name: "at_name_to_mid", value: json)) }
        if !pictures.isEmpty, let json = Self.json(pictures.map(\.json)) { items.append(.init(name: "pictures", value: json)) }
        return items
    }
    private static func json(_ value: Any) -> String? {
        (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) }
    }
    public init(subject: CommentSubject, message: String, root: Int64?, parent: Int64?,
                atNameToMid: [String: Int64] = [:], pictures: [UploadedImage] = [], csrf: String) {
        self.subject = subject; self.message = message; self.root = root; self.parent = parent
        self.atNameToMid = atNameToMid; self.pictures = pictures; self.csrf = csrf
    }
}

public struct DeleteCommentEndpoint: BiliEndpoint {
    public typealias Response = VideoActionResponse
    public let subject: CommentSubject
    public let rpid: Int64
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/v2/reply/del"
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
        [.init(name: "type", value: String(subject.type)), .init(name: "oid", value: String(subject.oid)),
         .init(name: "rpid", value: String(rpid)), .init(name: "csrf", value: csrf)]
    }
    public init(subject: CommentSubject, rpid: Int64, csrf: String) { self.subject = subject; self.rpid = rpid; self.csrf = csrf }
}

public struct LikeCommentEndpoint: BiliEndpoint {
    public typealias Response = VideoActionResponse
    public let subject: CommentSubject
    public let rpid: Int64
    public let isLike: Bool
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/v2/reply/action"
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
        [.init(name: "type", value: String(subject.type)), .init(name: "oid", value: String(subject.oid)),
         .init(name: "rpid", value: String(rpid)),
         .init(name: "action", value: isLike ? "1" : "0"), .init(name: "csrf", value: csrf)]
    }
    public init(subject: CommentSubject, rpid: Int64, isLike: Bool, csrf: String) { self.subject = subject; self.rpid = rpid; self.isLike = isLike; self.csrf = csrf }
}

public struct CommentNoteEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<CommentNotePayload>
    public let cvid: String
    public let host = "api.bilibili.com"
    public let path = "/x/note/publish/info"
    public var queryItems: [URLQueryItem] { [.init(name: "cvid", value: cvid)] }
    public init(cvid: String) { self.cvid = cvid }
}

// MARK: - 动态互动

/// 动态点赞 / 取消点赞。
///
/// 已实测：未登录返回 `{"code":-101,"message":"账号未登录"}` —— 端点存在
/// （鉴权在参数校验之前，所以这不能证明参数名，但能证明端点真实）。
///
/// 按文档（镜像 `docs/dynamic/action.md`）：
/// - 正文是 **JSON**（不是表单），根对象只有 `dyn_id_str` 与 `up`
/// - **没有 `type` 参数** —— 我上一版自己加了 `type`，是错的
/// - `up` 是三态动词：**0 切换 / 1 点赞 / 2 取消点赞**，不是布尔、也不是 UID
/// - `csrf` 放在 URL query 上
public struct DynamicThumbEndpoint: BiliEndpoint {
    public typealias Response = VideoActionResponse
    public let dynamicID: String
    public let isLike: Bool
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/dynamic/feed/dyn/thumb"
    public let method: HTTPMethod = .post

    public var queryItems: [URLQueryItem] { [.init(name: "csrf", value: csrf)] }

    public var jsonBody: String? {
        // 两个字段名固定、值也固定，不需要 JSONSerialization。
        let id = dynamicID.replacingOccurrences(of: "\"", with: "")
        return #"{"dyn_id_str":"\#(id)","up":\#(isLike ? 1 : 2)}"#
    }
    public init(dynamicID: String, isLike: Bool, csrf: String) { self.dynamicID = dynamicID; self.isLike = isLike; self.csrf = csrf }
}

/// 转发一条动态（可附一句话）。
///
/// `POST /x/dynamic/feed/create/dyn?csrf=…&platform=web`，JSON 正文：
/// `scene=4` 表示转发，被转发的动态放在 `web_repost_src.dyn_id_str`。
/// 成功时 `data.dyn_id_str` 是新生成的转发动态 id。
public struct DynamicRepostEndpoint: BiliEndpoint {
    public typealias Response = VideoActionResponse
    public let dynamicID: String
    public let content: ComposedContent
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/dynamic/feed/create/dyn"
    public let method: HTTPMethod = .post

    public var queryItems: [URLQueryItem] {
        [.init(name: "csrf", value: csrf), .init(name: "platform", value: "web")]
    }

    public var jsonBody: String? {
        let contents = content.nodes.map(\.json)
        let body: [String: Any] = [
            "dyn_req": [
                "content": ["contents": contents],
                "scene": 4,
                "meta": ["app_meta": ["from": "create.dynamic.web", "mobi_app": "web"]]
            ],
            "web_repost_src": ["dyn_id_str": dynamicID]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public init(dynamicID: String, content: ComposedContent, csrf: String) {
        self.dynamicID = dynamicID; self.content = content; self.csrf = csrf
    }
}

/// 动态点赞的**旧版**端点（表单编码，参数名是 `dynamic_id`）。
///
/// 镜像里同时记录了新旧两条路径。新版 `/x/dynamic/feed/dyn/thumb` 用的是
/// JSON 正文 + `dyn_id_str`，实测已进入参数校验（返回 `4100001 参数错误`），
/// 但具体哪个取值不合规还无法在未登录状态下确认 —— 所以这里保留一条回退路径，
/// 两条都失败时会把两个错误码都报出来，便于定位。
public struct LegacyDynamicThumbEndpoint: BiliEndpoint {
    public typealias Response = VideoActionResponse
    public let dynamicID: String
    public let isLike: Bool
    public let csrf: String
    public let host = "api.vc.bilibili.com"
    public let path = "/dynamic_like/v1/dynamic_like/thumb"
    public let method: HTTPMethod = .post
    public var bodyItems: [URLQueryItem] {
        [
            .init(name: "dynamic_id", value: dynamicID),
            .init(name: "up", value: isLike ? "1" : "2"),
            .init(name: "csrf", value: csrf)
        ]
    }
    public init(dynamicID: String, isLike: Bool, csrf: String) { self.dynamicID = dynamicID; self.isLike = isLike; self.csrf = csrf }
}

/// 单条动态详情。用于动态详情页（拉取正文、发布者与互动统计）。
///
/// 走 `/x/polymer/web-dynamic/desktop/v1/detail`，**不需要 WBI 签名**。
/// 实测：`/x/polymer/web-dynamic/v1/detail` 即使正确签名也返回 `-352`；
/// 而 desktop 路径只要带浏览器 User-Agent 就返回 `code 0` 全量数据
/// —— 这正对应文档里那句 `鉴权方式: Cookie (User-Agent) (必要)`。
/// `APIClient` 全局已经带浏览器 UA，所以这里不需要额外处理。
public struct DynamicDetailEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<DynamicDetailPayload>
    public let dynamicID: String
    public let host = "api.bilibili.com"
    public let path = "/x/polymer/web-dynamic/desktop/v1/detail"
    public var queryItems: [URLQueryItem] { [.init(name: "id", value: dynamicID)] }
    public init(dynamicID: String) { self.dynamicID = dynamicID }
}

public struct DynamicDetailPayload: Decodable, Sendable {
    public let item: DynamicItem?
}

/// 某个 UP 主**自己的**动态（主页的「动态」标签页）。
///
/// 与 `feed/all`（我关注的 UP 主动态）不同，这个接口更严：加上 WBI 签名更稳，
/// 签名对不需要签名的接口是无害的。
public struct SpaceDynamicEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<DynamicPayload>
    public let mid: Int64
    public let offset: String?
    public let host = "api.bilibili.com"
    public let path = "/x/polymer/web-dynamic/v1/feed/space"
    public let signedItems: [String: String]?

    public init(mid: Int64, offset: String?) {
        self.mid = mid
        self.offset = offset
        var values = [
            "host_mid": String(mid),
            // 与 feed/all 同样的理由：没有这个标记时，部分图文动态会返回空的图片列表。
            "features": "itemOpusStyle",
            "timezone_offset": "-480"
        ]
        if let offset, !offset.isEmpty { values["offset"] = offset }
        self.signedItems = values
    }
}

public struct DynamicPayload: Decodable, Sendable {
    public let items: [DynamicItem]
    public let hasMore: Bool
    public let offset: String?
    public enum CodingKeys: String, CodingKey {
        case items, offset
        case hasMore = "has_more"
    }
}
public struct DynamicItem: Decodable, Sendable, Identifiable {
    public struct Modules: Decodable, Sendable {
        /// 动态的互动统计。原先**完全没有解码** `module_stat`，
        /// 所以连"这条动态有几个赞"都拿不到，也就没法做互动 UI。
        public struct Stat: Decodable, Sendable {
            /// 一项互动计数。
            ///
            /// 「当前用户是否已做过该操作」的字段名**两个接口不一样**，都要认：
            /// - 动态列表（`feed/all`、`feed/space`）：`status`
            /// - 动态详情（`polymer/web-dynamic/desktop/v1/detail`）：`like_state`
            /// 我原先用的 `has_like` 是错的 —— 它在动态文档里**一次都没出现**
            /// （那是笔记 API 的字段）。认不出来的后果就是"赞过了还显示未赞"。
            public struct Counter: Decodable, Sendable {
                public let count: Int
                public let isActive: Bool
                /// 评论项会带这两个字段，可直接作为评论 `oid` 的来源。
                public let commentID: String?
                public let commentType: Int?

                public init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    count = (try? c.decode(Int.self, forKey: .count)) ?? 0
                    let status = try? c.decodeIfPresent(Bool.self, forKey: .status)
                    let likeState = try? c.decodeIfPresent(Bool.self, forKey: .likeState)
                    isActive = (status ?? nil) ?? (likeState ?? nil) ?? false
                    commentID = (try? c.decodeIfPresent(String.self, forKey: .commentID))
                        ?? (try? c.decodeIfPresent(Int64.self, forKey: .commentID)).map(String.init)
                        ?? nil
                    commentType = (try? c.decodeIfPresent(Int.self, forKey: .commentType)) ?? nil
                }
                private enum CodingKeys: String, CodingKey {
                    case count, status
                    case likeState = "like_state"
                    case commentID = "comment_id"
                    case commentType = "comment_type"
                }
            }
            public let like: Counter?
            public let comment: Counter?
            public let forward: Counter?

            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                like = try? c.decodeIfPresent(Counter.self, forKey: .like)
                comment = try? c.decodeIfPresent(Counter.self, forKey: .comment)
                forward = try? c.decodeIfPresent(Counter.self, forKey: .forward)
            }
            private enum CodingKeys: String, CodingKey { case like, comment, forward }
        }
        public struct Author: Decodable, Sendable { public let mid: Int64; public let name: String; public let face: String; public let pubTime: String; enum CodingKeys: String, CodingKey { case mid, name, face; case pubTime = "pub_time" } }
        public struct Body: Decodable, Sendable {
            /// 正文。表情在 `text` 里是 `[doge]` 这样的占位文本，图片地址在 `rich_text_nodes` 的表情节点里。
            public struct Description: Decodable, Sendable {
                public let text: String
                public let emotes: [String: Comment.Content.Emote]

                private enum CodingKeys: String, CodingKey { case text; case nodes = "rich_text_nodes" }
                private struct Node: Decodable {
                    struct Emoji: Decodable {
                        let text: String?; let iconURL: String?; let size: Int?
                        enum CodingKeys: String, CodingKey { case text, size; case iconURL = "icon_url" }
                    }
                    let emoji: Emoji?
                }
                public init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    text = try c.decode(String.self, forKey: .text)
                    var emotes: [String: Comment.Content.Emote] = [:]
                    for node in (try? c.decode([Lossy<Node>].self, forKey: .nodes)) ?? [] {
                        guard let emoji = node.value?.emoji, let key = emoji.text, let url = emoji.iconURL, !url.isEmpty else { continue }
                        emotes[key] = .init(url: url, size: emoji.size ?? 1)
                    }
                    self.emotes = emotes
                }
            }
            public struct Major: Decodable, Sendable {
                public struct Archive: Decodable, Sendable {
                    public struct Stat: Decodable, Sendable { public let play: String; public let danmaku: String }
                    public let bvid: String; public let title: String; public let cover: String; public let desc: String
                    public let durationText: String; public let stat: Stat
                    public enum CodingKeys: String, CodingKey { case bvid, title, cover, desc, stat; case durationText = "duration_text" }
                }
                public struct Draw: Decodable, Sendable {
                    public struct Picture: Decodable, Sendable { public let src: String }
                    public let items: [Picture]
                }
                public struct Opus: Decodable, Sendable {
                    public struct Picture: Decodable, Sendable { public let url: String }
                    public let title: String?
                    public let summary: Description?
                    public let pics: [Picture]?
                }
                /// 开播动态与直播间分享使用不同的字段，统一成直播卡片数据。
                public struct Live: Decodable, Sendable {
                    public let roomID: Int64?
                    public let title: String
                    public let cover: String
                    public let area: String
                    public let viewers: String
                    public let status: Int?

                    private enum CodingKeys: String, CodingKey {
                        case id, title, cover, status = "live_status"
                        case roomID = "room_id", liveState = "live_state"
                        case area = "area_name", descFirst = "desc_first", descSecond = "desc_second"
                        case watchedShow = "watched_show"
                    }
                    private struct Watched: Decodable { let textLarge: String?; enum CodingKeys: String, CodingKey { case textLarge = "text_large" } }
                    public init(from decoder: Decoder) throws {
                        let c = try decoder.container(keyedBy: CodingKeys.self)
                        roomID = (try? c.decode(Int64.self, forKey: .roomID))
                            ?? (try? c.decode(String.self, forKey: .roomID)).flatMap(Int64.init)
                            ?? (try? c.decode(Int64.self, forKey: .id))
                            ?? (try? c.decode(String.self, forKey: .id)).flatMap(Int64.init)
                        title = (try? c.decode(String.self, forKey: .title)) ?? ""
                        cover = (try? c.decode(String.self, forKey: .cover)) ?? ""
                        area = (try? c.decode(String.self, forKey: .area)) ?? (try? c.decode(String.self, forKey: .descFirst)) ?? ""
                        viewers = (try? c.decode(Watched.self, forKey: .watchedShow).textLarge) ?? (try? c.decode(String.self, forKey: .descSecond)) ?? ""
                        status = (try? c.decode(Int.self, forKey: .status)) ?? (try? c.decode(Int.self, forKey: .liveState))
                    }
                }
                public struct LiveRecommendation: Decodable, Sendable {
                    public let live: Live?
                    private struct Content: Decodable { let livePlayInfo: Live?; enum CodingKeys: String, CodingKey { case livePlayInfo = "live_play_info" } }
                    private enum CodingKeys: String, CodingKey { case content }
                    public init(from decoder: Decoder) throws {
                        let c = try decoder.container(keyedBy: CodingKeys.self)
                        if let text = try? c.decode(String.self, forKey: .content), let data = text.data(using: .utf8) {
                            live = (try? JSONDecoder().decode(Content.self, from: data))?.livePlayInfo
                        } else {
                            live = (try? c.decode(Content.self, forKey: .content))?.livePlayInfo
                        }
                    }
                }
                /// 番剧、专栏、音乐、课程、合集、通用链接：字段大同小异，统一成一张链接卡片。
                public struct LinkCard: Decodable, Sendable {
                    public let title: String
                    public let cover: String
                    public let summary: String
                    public let badge: String
                    public let jumpURL: String
                    public let seasonID: Int64?
                    public let bvid: String?

                    private enum CodingKeys: String, CodingKey {
                        case title, cover, covers, desc, label, badge, bvid
                        case subTitle = "sub_title", jumpURL = "jump_url", seasonID = "season_id"
                    }
                    private struct Badge: Decodable { let text: String? }
                    public init(from decoder: Decoder) throws {
                        let c = try decoder.container(keyedBy: CodingKeys.self)
                        title = try c.decode(String.self, forKey: .title)
                        cover = (try? c.decode(String.self, forKey: .cover)) ?? (try? c.decode([String].self, forKey: .covers))?.first ?? ""
                        summary = [CodingKeys.desc, .subTitle, .label]
                            .compactMap { try? c.decode(String.self, forKey: $0) }.first { !$0.isEmpty } ?? ""
                        badge = (try? c.decode(Badge.self, forKey: .badge).text) ?? ""
                        jumpURL = (try? c.decode(String.self, forKey: .jumpURL)) ?? ""
                        seasonID = (try? c.decode(Int64.self, forKey: .seasonID))
                        bvid = try? c.decode(String.self, forKey: .bvid)
                    }
                }
                /// 原内容没了（被删、不可见）时接口给的说明。
                public struct Missing: Decodable, Sendable { public let tips: String }
                public let type: String
                public let link: LinkCard?
                public let missing: Missing?
                public let archive: Archive?
                public let draw: Draw?
                public let opus: Opus?
                public let live: Live?
                public let liveRecommendation: LiveRecommendation?
                private enum CodingKeys: String, CodingKey {
                    case type, archive, draw, opus, live, pgc, article, music, common, courses, medialist, none
                    case liveRecommendation = "live_rcmd", season = "ugc_season"
                }
                public init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    type = (try? c.decode(String.self, forKey: .type)) ?? ""
                    archive = try? c.decode(Archive.self, forKey: .archive)
                    draw = try? c.decode(Draw.self, forKey: .draw)
                    opus = try? c.decode(Opus.self, forKey: .opus)
                    live = try? c.decode(Live.self, forKey: .live)
                    liveRecommendation = try? c.decode(LiveRecommendation.self, forKey: .liveRecommendation)
                    link = [CodingKeys.pgc, .article, .music, .common, .courses, .medialist, .season]
                        .lazy.compactMap { try? c.decode(LinkCard.self, forKey: $0) }.first
                    missing = try? c.decode(Missing.self, forKey: .none)
                }
            }
            /// 正文下面的附加卡片。目前只解 UP 主推荐的商品（`ADDITIONAL_TYPE_GOODS`）；
            /// 其它类型或字段对不上时 `goods` 为 nil，不影响整条动态解码。
            public struct Additional: Decodable, Sendable {
                public struct Goods: Sendable, Identifiable {
                    public let id: Int
                    public let name: String
                    public let cover: String
                    /// 带 ¥ 的展示价，拿不到为空串。
                    public let price: String
                    public let jumpURL: String
                }
                public let headText: String
                public let goods: [Goods]

                private enum CodingKeys: String, CodingKey { case goods }
                private enum GoodsKeys: String, CodingKey { case items; case headText = "head_text" }
                private struct Raw: Decodable {
                    let name: String?; let cover: String?; let jumpURL: String?; let price: String?
                    private enum CodingKeys: String, CodingKey { case name, cover, price; case jumpURL = "jump_url" }
                    init(from decoder: Decoder) throws {
                        let c = try decoder.container(keyedBy: CodingKeys.self)
                        name = try? c.decode(String.self, forKey: .name)
                        cover = try? c.decode(String.self, forKey: .cover)
                        jumpURL = try? c.decode(String.self, forKey: .jumpURL)
                        price = (try? c.decode(String.self, forKey: .price))
                            ?? (try? c.decode(Double.self, forKey: .price)).map { String(format: "%.2f", $0) }
                    }
                }

                public init(from decoder: Decoder) throws {
                    let container = try decoder.container(keyedBy: CodingKeys.self)
                    let box = try? container.nestedContainer(keyedBy: GoodsKeys.self, forKey: .goods)
                    headText = (try? box?.decode(String.self, forKey: .headText)) ?? ""
                    let raw = (try? box?.decode([Raw].self, forKey: .items)) ?? []
                    goods = raw.enumerated().compactMap { index, item in
                        guard let name = item.name, let url = item.jumpURL, !url.isEmpty else { return nil }
                        let price = item.price ?? ""
                        return Goods(id: index, name: name, cover: item.cover ?? "",
                                     price: price.isEmpty || price.hasPrefix("¥") ? price : "¥\(price)", jumpURL: url)
                    }
                }
            }
            public let desc: Description?
            public let major: Major?
            public let additional: Additional?
        }
        public let moduleAuthor: Author; public let moduleDynamic: Body
        public let moduleStat: Stat?
        public enum CodingKeys: String, CodingKey {
            case moduleAuthor = "module_author"
            case moduleDynamic = "module_dynamic"
            case moduleStat = "module_stat"
        }
    }
    public struct Original: Decodable, Sendable {
        public let type: String
        public let modules: Modules
        public let id: String?
        private enum CodingKeys: String, CodingKey { case type, modules; case id = "id_str" }
    }
    /// 动态的基础信息。评论区对象（`comment_id_str` + `comment_type`）就在这里，
    /// 服务端明确告诉你该用哪个 id 和哪个 type 去拉评论 —— 比硬编码"动态 id + type 17"可靠得多。
    ///
    /// 实测：**转发类型的动态没有自己的评论区**，用动态 id 当评论对象会被服务端
    /// 拒绝（`-404 啥都木有`）。所以必须优先用 `basic` 里给的字段。
    public struct Basic: Decodable, Sendable {
        public let commentIDStr: String?
        public let commentType: Int?
        public let ridStr: String?

        public enum CodingKeys: String, CodingKey {
            case commentIDStr = "comment_id_str"
            case commentType = "comment_type"
            case ridStr = "rid_str"
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            commentIDStr = (try? c.decodeIfPresent(String.self, forKey: .commentIDStr))
                ?? (try? c.decodeIfPresent(Int64.self, forKey: .commentIDStr)).map(String.init)
                ?? nil
            commentType = (try? c.decodeIfPresent(Int.self, forKey: .commentType)) ?? nil
            ridStr = (try? c.decodeIfPresent(String.self, forKey: .ridStr))
                ?? (try? c.decodeIfPresent(Int64.self, forKey: .ridStr)).map(String.init)
                ?? nil
        }
    }

    public let id: String; public let type: String; public let modules: Modules; public let orig: Original?
    public let basic: Basic?
    public enum CodingKeys: String, CodingKey { case id = "id_str"; case type, modules, orig, basic }

    /// 评论接口的 `oid` 要数字，而动态 id 是以字符串下发的（雪花 id 超出 Int32 但未超 Int64）。
    public var numericID: Int64? { Int64(id) }
    public var likeCount: Int { modules.moduleStat?.like?.count ?? 0 }
    public var commentCount: Int { modules.moduleStat?.comment?.count ?? 0 }
    public var forwardCount: Int { modules.moduleStat?.forward?.count ?? 0 }
    public var isLiked: Bool { modules.moduleStat?.like?.isActive ?? false }

    /// 评论区对象：优先用服务端给的 `comment_id` + `comment_type`
    /// （图文动态可能是 `comment_type=11` 相册，而不总是 17），
    /// 拿不到再退回 `type=17` + 动态 id。
    public var commentSubject: CommentSubject? {
        // 优先用服务端在 basic 里给的评论对象（转发动态会指向被转发的原动态）。
        if let id = basic?.commentIDStr, let type = basic?.commentType, let oid = Int64(id) {
            return CommentSubject(type: type, oid: oid)
        }
        // 退而求其次：module_stat.comment 里也可能带。
        if let id = modules.moduleStat?.comment?.commentID,
           let type = modules.moduleStat?.comment?.commentType,
           let oid = Int64(id) {
            return CommentSubject(type: type, oid: oid)
        }
        // 最后才用"动态 id + type 17"。转发动态走到这一步会拿到 -404，
        // 所以界面上要把它当成"这条动态没有评论区"来处理，而不是当成加载失败。
        if let oid = numericID { return .dynamic(id: oid) }
        return nil
    }

    /// 这条动态类型是否**没有自己的评论区**（转发类型：评论挂在被转发的原动态上）。
    public var isForwardType: Bool { type == "DYNAMIC_TYPE_FORWARD" }
}

public struct CommentsPayload: Decodable, Sendable {
    public struct Cursor: Decodable, Sendable {
        public let isEnd: Bool
        public let allCount: Int
        /// 游标翻页的下一段偏移。第一页为空，被降级（例如未登录）时整个对象是 `{}`，
        /// 所以这里必须是可选、且要容忍"存在但为空"。
        public let nextOffset: String?

        public enum CodingKeys: String, CodingKey {
            case isEnd = "is_end"
            case allCount = "all_count"
            case paginationReply = "pagination_reply"
        }
        private enum PaginationKeys: String, CodingKey { case nextOffset = "next_offset" }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            isEnd = (try? container.decode(Bool.self, forKey: .isEnd)) ?? false
            allCount = (try? container.decode(Int.self, forKey: .allCount)) ?? 0
            // 文档把 pagination_reply 标成 str，实际是对象，而且可能是 {}。
            // 先按对象解，解不到就当没有偏移。
            if let nested = try? container.nestedContainer(keyedBy: PaginationKeys.self, forKey: .paginationReply) {
                let value = try? nested.decode(String.self, forKey: .nextOffset)
                nextOffset = (value?.isEmpty == false) ? value : nil
            } else {
                nextOffset = nil
            }
        }
    }

    public let cursor: Cursor
    public let replies: [Comment]
    /// UP 主置顶评论。文档标成 obj、实测是数组，这里按数组解并只取第一条。
    public let pinnedReply: Comment?

    private enum CodingKeys: String, CodingKey { case cursor, replies, topReplies = "top_replies" }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cursor = try container.decode(Cursor.self, forKey: .cursor)
        replies = (try? container.decode([Lossy<Comment>].self, forKey: .replies).compactMap(\.value)) ?? []
        let pinned = (try? container.decode([Lossy<Comment>].self, forKey: .topReplies).compactMap(\.value)) ?? []
        pinnedReply = pinned.first
    }
}

public struct CommentRepliesPayload: Decodable, Sendable {
    public struct Page: Decodable, Sendable { public let num: Int; public let size: Int; public let count: Int }
    public let page: Page
    public let replies: [Comment]
    /// 楼主那条评论。
    public let root: Comment?

    private enum CodingKeys: String, CodingKey { case page, replies, root }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        root = (try? container.decodeIfPresent(Comment.self, forKey: .root)) ?? nil
        page = try container.decode(Page.self, forKey: .page)
        replies = (try? container.decode([Lossy<Comment>].self, forKey: .replies).compactMap(\.value)) ?? []
    }
}

public struct AddCommentPayload: Decodable, Sendable { public let reply: Comment }

public struct Comment: Decodable, Sendable, Identifiable {
    public struct Member: Decodable, Sendable {
        public let mid: String
        public let uname: String
        public let avatar: String

        private enum CodingKeys: String, CodingKey { case mid, uname, avatar }
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            mid = (try? container.decode(String.self, forKey: .mid))
                ?? String((try? container.decode(Int64.self, forKey: .mid)) ?? 0)
            uname = (try? container.decode(String.self, forKey: .uname)) ?? "未知用户"
            avatar = (try? container.decode(String.self, forKey: .avatar)) ?? ""
        }
    }
    public struct Content: Decodable, Sendable {
        public struct Picture: Decodable, Sendable, Identifiable {
            public let source: String
            public let width: Int
            public let height: Int
            public var id: String { source }
            public enum CodingKeys: String, CodingKey {
                case source = "img_src"; case width = "img_width"; case height = "img_height"
            }
        }
        /// 评论里的表情包。正文里写的是 `[doge]` 这样的占位文本，
        /// 图片地址在 `content.emote` 里，键就是那段占位文本（含方括号）。
        public struct Emote: Decodable, Sendable, Equatable {
            public let url: String
            /// `meta.size`：1 = 小表情（跟文字一样高），2 = 大表情。
            public let size: Int
            public init(url: String, size: Int) { self.url = url; self.size = size }
            private enum CodingKeys: String, CodingKey { case url, meta }
            private struct Meta: Decodable { let size: Int? }
            public init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                url = (try? container.decode(String.self, forKey: .url)) ?? ""
                size = (try? container.decode(Meta.self, forKey: .meta))?.size ?? 1
            }
        }
        public let message: String
        public let pictures: [Picture]
        public let emotes: [String: Emote]
        private enum CodingKeys: String, CodingKey { case message, pictures, emote }
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            message = (try? container.decode(String.self, forKey: .message)) ?? ""
            pictures = (try? container.decode([Picture].self, forKey: .pictures)) ?? []
            // 没有表情时 `emote` 是 null；单个表情解析失败也不该拖垮整条评论。
            emotes = ((try? container.decode([String: Lossy<Emote>].self, forKey: .emote)) ?? [:])
                .compactMapValues(\.value)
                .filter { !$0.value.url.isEmpty }
        }
    }
    public struct ReplyControl: Decodable, Sendable {
        public let timeDescription: String?
        public enum CodingKeys: String, CodingKey { case timeDescription = "time_desc" }
    }

    public let rpid: Int64
    public let ctime: Int
    public var like: Int
    public var action: Int
    public let member: Member
    public let content: Content
    public let root: Int64
    public let parent: Int64
    public var replyCount: Int
    public var replies: [Comment]
    public let noteCVID: String?
    public let replyControl: ReplyControl?
    public var id: Int64 { rpid }

    private enum CodingKeys: String, CodingKey {
        case rpid, ctime, like, action, member, content, root, parent, replies
        case replyCount = "rcount"
        case noteCVID = "note_cvid_str"
        case replyControl = "reply_control"
    }

    public init(from decoder: Decoder) throws {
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

public struct CommentNotePayload: Decodable, Sendable {
    public let title: String?
    public let summary: String?
    public let content: String?
    /// 正文里插的图，按出现顺序。接口没有单独的图片列表，只能从 `content` 里取。
    public let imageURLs: [String]

    private enum CodingKeys: String, CodingKey { case title, summary, content }
    /// `content` 是富文本操作序列（JSON 字符串）；图片是 `{"insert":{"imageUpload":{"url":…}}}`。
    private struct Operation: Decodable {
        struct Insert: Decodable {
            struct Image: Decodable { let url: String? }
            let imageUpload: Image?
        }
        /// 文字是字符串，不是对象。
        let insert: Insert?
        private enum CodingKeys: String, CodingKey { case insert }
        init(from decoder: Decoder) throws {
            insert = try? decoder.container(keyedBy: CodingKeys.self).decode(Insert.self, forKey: .insert)
        }
    }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try? container.decode(String.self, forKey: .title)
        summary = try? container.decode(String.self, forKey: .summary)
        content = try? container.decode(String.self, forKey: .content)
        let operations = content.flatMap { try? JSONDecoder().decode([Operation].self, from: Data($0.utf8)) } ?? []
        var seen = Set<String>()
        imageURLs = operations.compactMap { $0.insert?.imageUpload?.url }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
