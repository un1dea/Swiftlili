import Foundation
import Combine

/// 消息指向的内容。
public enum MessageTarget: Hashable, Sendable {
    case video(bvid: String)
    case article(ArticleRef)
    case live(room: Int64)
    case web(URL)

    /// 从 B 站给的链接认出应用内能打开的页面。
    public init?(link: String) {
        var text = link.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("//") { text = "https:" + text }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        if scheme == "bilibili" {
            // bilibili://opus/detail/<id>
            if url.host == "opus", let id = parts.last, Int64(id) != nil { self = .article(.opus(id)); return }
            return nil
        }
        guard scheme == "https" || scheme == "http" else { return nil }
        let host = url.host?.lowercased() ?? ""
        guard host == "bilibili.com" || host.hasSuffix(".bilibili.com") else { self = .web(url); return }
        if host == "t.bilibili.com", let id = parts.first, Int64(id) != nil { self = .article(.opus(id)); return }
        if host == "live.bilibili.com", let id = parts.first, let room = Int64(id) { self = .live(room: room); return }
        if parts.count >= 2, parts[0] == "video", parts[1].hasPrefix("BV") { self = .video(bvid: parts[1]); return }
        if parts.count >= 2, parts[0] == "opus" || parts[0] == "dynamic", Int64(parts[1]) != nil { self = .article(.opus(parts[1])); return }
        if parts.count >= 2, parts[0] == "read", parts[1].hasPrefix("cv"), let id = Int64(parts[1].dropFirst(2)) {
            self = .article(.cv(id)); return
        }
        self = .web(url)
    }
}

/// 回复一条消息要用的评论区坐标。
public struct MessageReplyContext: Equatable, Sendable {
    public let subject: CommentSubject
    public let root: Int64
    public let parent: Int64
}

public struct MessageEntry: Identifiable, Equatable, Sendable {
    public struct User: Identifiable, Equatable, Sendable {
        public let mid: Int64
        public let name: String
        public let face: URL?
        public var id: Int64 { mid }
    }

    public let id: Int64
    public let kind: MessageKind
    public let users: [User]
    /// 一共多少人（赞会合并）。
    public let total: Int
    /// 「回复了我的评论」。
    public let action: String
    /// 对方写的内容；赞没有。
    public let content: String
    /// 被回复 / 被赞的那条内容。
    public let quote: String
    public let cover: URL?
    public let date: Date
    public let target: MessageTarget?
    public let reply: MessageReplyContext?
    /// `content`、`quote` 里表情占位对应的图。接口不给，取回列表后补（`MessageEmotes`）。
    public internal(set) var emotes: [String: Comment.Content.Emote] = [:]
    /// 这条消息所在的评论楼，表情包里没有的表情要从楼里查。
    let thread: (type: Int, oid: Int64, root: Int64)?

    public static func == (a: MessageEntry, b: MessageEntry) -> Bool {
        a.id == b.id && a.users == b.users && a.total == b.total && a.action == b.action && a.content == b.content
            && a.quote == b.quote && a.cover == b.cover && a.date == b.date && a.target == b.target
            && a.reply == b.reply && a.emotes == b.emotes
    }

    public var names: String {
        let shown = users.prefix(2).map(\.name).joined(separator: "、")
        return total > min(users.count, 2) ? "\(shown) 等 \(total) 人" : shown
    }

    init?(_ raw: MessageRaw, kind: MessageKind) {
        let users = (raw.users ?? raw.user.map { [$0] } ?? []).map {
            User(mid: $0.mid, name: $0.nickname ?? "", face: Self.image($0.avatar))
        }
        guard !users.isEmpty else { return nil }
        let item = raw.item
        id = raw.id
        self.kind = kind
        self.users = users
        total = max(raw.counts ?? users.count, users.count)
        date = Date(timeIntervalSince1970: TimeInterval(raw.replyTime ?? raw.atTime ?? raw.likeTime ?? 0))
        cover = Self.image(item.image)

        let noun = switch item.type ?? "" {
        case "video": "视频"
        case "reply": "评论"
        case "dynamic": "动态"
        case "album": "图文"
        case "article": "专栏"
        case "danmu": "弹幕"
        default: item.business ?? "内容"
        }
        let isComment = item.type == "reply"
        action = switch kind {
        case .reply: isComment ? "回复了我的评论" : "评论了我的\(noun)"
        case .at: isComment ? "在评论里 @ 了我" : "在\(noun)里 @ 了我"
        case .like: "赞了我的\(noun)"
        }
        content = kind == .like ? "" : (item.sourceContent.flatMap { $0.isEmpty ? nil : $0 } ?? item.title ?? "")
        let candidates = kind == .like ? [item.title, item.desc] : [item.targetReplyContent, item.rootReplyContent, item.title]
        quote = candidates.compactMap { $0 }.first { !$0.isEmpty && $0 != (kind == .like ? "" : item.sourceContent ?? "") } ?? ""

        target = [item.uri, item.nativeURI].compactMap { $0 }.lazy.compactMap(MessageTarget.init(link:)).first
            ?? (item.businessID == 17 ? item.subjectID.map { .article(.opus(String($0))) } : nil)

        // 回复通知一定是评论；@ 通知只有写在评论里的才能回。
        if kind == .reply || (kind == .at && isComment),
           let type = item.businessID, [1, 11, 12, 17].contains(type),
           let oid = item.subjectID, oid > 0, let source = item.sourceID, source > 0 {
            let root = item.rootID.flatMap { $0 > 0 ? $0 : nil } ?? source
            reply = MessageReplyContext(subject: CommentSubject(type: Int(type), oid: oid), root: root, parent: source)
        } else {
            reply = nil
        }
        if let reply {
            thread = (reply.subject.type, reply.subject.oid, reply.root)
        } else if item.type == "reply", let link = item.nativeURI.flatMap(URLComponents.init(string:)),
                  link.host == "video", let oid = Int64(link.path.dropFirst()),
                  let root = link.queryItems?.first(where: { $0.name == "comment_root_id" })?.value.flatMap(Int64.init) {
            // 赞评论的通知没有评论区坐标，只能从视频的跳转链接里读。
            thread = (1, oid, root)
        } else {
            thread = nil
        }
    }

    private static func image(_ value: String?) -> URL? {
        guard var text = value, !text.isEmpty else { return nil }
        if text.hasPrefix("//") { text = "https:" + text }
        return URL(string: text.replacingOccurrences(of: "http://", with: "https://"))
    }
}

/// 消息中心的数据：三类各自分页，外加未读数。打开某一类时服务器会把它记为已读。
@MainActor
public final class MessageCenterModel: ObservableObject {
    public struct Feed: Equatable, Sendable {
        public var entries: [MessageEntry] = []
        public var isLoading = false
        /// 第一页取回来过。
        public var isLoaded = false
        public var isEnd = false
        public var error: String?
        var cursor: MessageCursor?
    }

    public static let shared = MessageCenterModel()

    @Published public var kind: MessageKind = .reply
    @Published public private(set) var feeds: [MessageKind: Feed] = [:]
    @Published public private(set) var unread: [MessageKind: Int] = [:]
    public var unreadTotal: Int { unread.values.reduce(0, +) }

    private var owner: Int64?
    private var emotes = MessageEmotes()
    private var generation = 0

    public func feed(_ kind: MessageKind) -> Feed { feeds[kind] ?? Feed() }

    /// 登录、退出、换账号时清空。
    public func setUser(_ mid: Int64?) {
        guard mid != owner else { return }
        owner = mid
        generation += 1
        emotes = MessageEmotes()
        feeds = [:]
        unread = [:]
    }

    public func refreshUnread() async {
        guard owner != nil else { return }
        let generation = generation
        guard let response = try? await APIClient.shared.send(MessageUnreadEndpoint()),
              response.code == 0, let data = response.data, generation == self.generation else { return }
        unread = Dictionary(uniqueKeysWithValues: MessageKind.allCases.map { ($0, data.count($0)) })
    }

    /// 进页面 / 切换类别：没取过、或有新的未读时取第一页。
    public func loadIfNeeded(_ kind: MessageKind) async {
        if !feed(kind).isLoaded || (unread[kind] ?? 0) > 0 { await reload(kind) }
    }

    public func reload(_ kind: MessageKind) async { await load(kind, more: false) }

    public func loadMore(_ kind: MessageKind) async {
        let feed = feed(kind)
        guard feed.isLoaded, !feed.isEnd, feed.error == nil else { return }
        await load(kind, more: true)
    }

    private func load(_ kind: MessageKind, more: Bool) async {
        var feed = feed(kind)
        guard owner != nil, !feed.isLoading else { return }
        feed.isLoading = true
        feed.error = nil
        feeds[kind] = feed
        let generation = generation
        do {
            let page = try await Self.page(kind, cursor: more ? feed.cursor : nil)
            guard generation == self.generation else { return }
            var seen = Set(more ? feed.entries.map(\.id) : [])
            var new = page.items.compactMap(\.value).compactMap { MessageEntry($0, kind: kind) }.filter { seen.insert($0.id).inserted }
            // 表情在显示之前补好，行高一次就对。
            new = await emotes.fill(new)
            guard generation == self.generation else { return }
            feed.entries = more ? feed.entries + new : new
            feed.cursor = page.cursor
            feed.isEnd = page.cursor?.isEnd ?? true
            feed.isLoaded = true
            unread[kind] = 0
        } catch {
            guard generation == self.generation else { return }
            feed.error = error.localizedDescription
        }
        feed.isLoading = false
        feeds[kind] = feed
    }

    private static func page(_ kind: MessageKind, cursor: MessageCursor?) async throws -> MessageFeedPayload {
        func checked<P>(_ response: BiliEnvelope<P>) throws -> P {
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            return data
        }
        if kind == .like {
            return try checked(try await APIClient.shared.send(
                MessageFeedEndpoint<MessageLikePayload>(kind: kind, cursor: cursor))).total
        }
        return try checked(try await APIClient.shared.send(MessageFeedEndpoint<MessageFeedPayload>(kind: kind, cursor: cursor)))
    }

    /// 回复一条消息：发到对应评论区。这是真实的评论。
    public func send(_ content: ComposedContent, images: [ComposerImage] = [], to context: MessageReplyContext) async throws {
        let message = content.text.isEmpty && !images.isEmpty ? "分享图片" : content.text
        guard !message.isEmpty else { throw APIError.server(code: -1, message: "评论内容不能为空") }
        let csrf = try await AuthService.shared.authenticatedCSRFToken()
        let pictures = try await ComposeService.upload(images, csrf: csrf)
        let response = try await APIClient.shared.send(AddCommentEndpoint(
            subject: context.subject, message: message, root: context.root, parent: context.parent,
            atNameToMid: content.mentions, pictures: pictures, csrf: csrf))
        guard response.code == 0 else { throw APIError.server(code: response.code, message: response.message) }
    }
}

/// 消息里的表情：先查账号自己的表情包（一次取回，够用绝大多数），查不到的再去那条评论所在的楼里找。
@MainActor
private final class MessageEmotes {
    private var known: [String: Comment.Content.Emote] = [:]
    private var loadedPanel = false

    func fill(_ entries: [MessageEntry]) async -> [MessageEntry] {
        let wanted = entries.map { Self.placeholders(in: $0.content + " " + $0.quote) }
        guard wanted.contains(where: { !$0.isEmpty }) else { return entries }
        await loadPanel()
        var result = entries
        for index in result.indices {
            if !wanted[index].isSubset(of: known.keys), let thread = result[index].thread {
                await loadThread(thread)
            }
            result[index].emotes = known.filter { wanted[index].contains($0.key) }
        }
        return result
    }

    private func loadPanel() async {
        guard !loadedPanel,
              let response = try? await APIClient.shared.send(EmotePanelEndpoint(business: "reply")),
              response.code == 0, let packages = response.data?.packages else { return }
        loadedPanel = true
        for package in packages where !package.isTextOnly {
            for emote in package.emotes where !emote.url.isEmpty {
                known[emote.text] = .init(url: emote.url, size: package.isLarge ? 2 : 1)
            }
        }
    }

    private func loadThread(_ thread: (type: Int, oid: Int64, root: Int64)) async {
        guard let response = try? await APIClient.shared.send(CommentRepliesEndpoint(
                  subject: CommentSubject(type: thread.type, oid: thread.oid), root: thread.root, page: 1)),
              response.code == 0, let data = response.data else { return }
        for comment in [data.root].compactMap({ $0 }) + data.replies {
            known.merge(comment.content.emotes) { old, _ in old }
        }
    }

    private static func placeholders(in text: String) -> Set<String> {
        var found = Set<String>(), rest = text[...]
        while let open = rest.firstIndex(of: "["), let close = rest[open...].firstIndex(of: "]") {
            found.insert(String(rest[open...close]))
            rest = rest[rest.index(after: close)...]
        }
        return found
    }
}
