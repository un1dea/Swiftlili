import Foundation
import Combine

/// 正文里样式一致的一段文字。
public struct ArticleSpan: Equatable, Sendable {
    public var text: String
    public var bold = false
    public var italic = false
    public var strikethrough = false
    public var underline = false
    /// 比正文大几号（负数是小字）。
    public var sizeStep = 0
    public var link: URL?
    /// 表情图片；`text` 是它的 `[名字]`。
    public var emote: URL?
}

public enum ArticleBlock: Equatable, Sendable {
    public enum TextStyle: Equatable, Sendable { case body, quote, heading(Int) }
    case text([ArticleSpan], style: TextStyle, centered: Bool)
    case listItem(marker: String, depth: Int, spans: [ArticleSpan])
    case image(url: URL, width: Double, height: Double)
    case divider
    case code(String)
    case card(title: String, subtitle: String, cover: URL?, link: URL?)
}

public struct Article: Sendable {
    public struct Author: Equatable, Sendable {
        public let mid: Int64
        public let name: String
        public let face: URL?
    }
    public let title: String
    public let author: Author?
    public let published: String
    public let blocks: [ArticleBlock]
    public let likeCount: Int
    public let commentCount: Int
    public let subject: CommentSubject?
}

/// 读一篇专栏（也用来看消息里指向的动态）。
@MainActor
public final class ArticleModel: ObservableObject {
    public let ref: ArticleRef
    @Published public private(set) var article: Article?
    @Published public private(set) var errorMessage: String?
    /// 这个编号其实是一条视频动态：界面应当直接打开视频。
    @Published public private(set) var redirectBVID: String?
    private var isLoading = false

    public init(ref: ArticleRef) { self.ref = ref }

    public func load() async {
        guard !isLoading, article == nil else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let id = try await opusID()
            let response = try await APIClient.shared.send(OpusDetailEndpoint(id: id))
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            if let item = data.item { article = Self.article(item) }
            else { try await loadDynamic(id) }
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func opusID() async throws -> String {
        switch ref {
        case .opus(let id): return id
        case .cv(let id):
            let response = try await APIClient.shared.send(ArticleViewEndpoint(id: id))
            guard response.code == 0, let dyn = response.data?.dynID, !dyn.isEmpty, dyn != "0" else {
                throw APIError.server(code: response.code, message: response.code == 0 ? "这篇专栏无法在应用内查看" : response.message)
            }
            return dyn
        }
    }

    /// 转发、纯文字等动态没有图文详情，改用动态详情拼出来。
    private func loadDynamic(_ id: String) async throws {
        guard let numeric = Int64(id) else { throw APIError.invalidResponse }
        let response = try await APIClient.shared.send(DynamicItemEndpoint(id: String(numeric)))
        guard response.code == 0, let item = response.data?.item else {
            throw APIError.server(code: response.code, message: response.message)
        }
        let body = item.modules.moduleDynamic
        if item.type == "DYNAMIC_TYPE_AV", let bvid = body.major?.archive?.bvid {
            redirectBVID = bvid
            return
        }
        var blocks: [ArticleBlock] = []
        func append(_ body: DynamicItem.Modules.Body) {
            if let desc = body.desc, !desc.text.isEmpty {
                blocks.append(.text(Self.spans(desc), style: .body, centered: false))
            }
            if let archive = body.major?.archive {
                blocks.append(.card(title: archive.title, subtitle: "视频 · \(archive.durationText)", cover: Self.url(archive.cover),
                                    link: URL(string: "https://www.bilibili.com/video/\(archive.bvid)")))
            }
            for picture in body.major?.draw?.items ?? [] {
                if let url = Self.url(picture.src) { blocks.append(.image(url: url, width: 1, height: 1)) }
            }
        }
        append(body)
        if let original = item.orig {
            blocks.append(.divider)
            blocks.append(.text([ArticleSpan(text: "转发自 \(original.modules.moduleAuthor.name)", bold: true)], style: .quote, centered: false))
            append(original.modules.moduleDynamic)
        }
        let author = item.modules.moduleAuthor
        article = Article(title: "", author: .init(mid: author.mid, name: author.name, face: Self.url(author.face)),
                          published: author.pubTime, blocks: blocks, likeCount: item.likeCount,
                          commentCount: item.commentCount, subject: item.commentSubject)
    }

    /// 把带表情占位的正文拆开。
    private static func spans(_ desc: DynamicItem.Modules.Body.Description) -> [ArticleSpan] {
        EmotePiece.split(desc.text, emotes: desc.emotes).map { piece in
            switch piece {
            case .text(let text): ArticleSpan(text: text)
            case .emote(let text, let emote): ArticleSpan(text: text, emote: url(emote.url))
            }
        }
    }

    static func url(_ value: String?) -> URL? {
        guard var text = value, !text.isEmpty else { return nil }
        if text.hasPrefix("//") { text = "https:" + text }
        if text.hasPrefix("http://") { text = "https://" + text.dropFirst(7) }
        return URL(string: text)
    }

    static func article(_ item: OpusItem) -> Article {
        let modules = item.modules.compactMap(\.value)
        let author = modules.lazy.compactMap(\.author).first
        let stat = modules.lazy.compactMap(\.stat).first
        var blocks: [ArticleBlock] = []
        if let display = modules.lazy.compactMap(\.top).first?.display {
            if let video = display.video, let bvid = video.bvid {
                blocks.append(.card(title: video.title ?? "相关视频", subtitle: "视频", cover: url(video.cover),
                                    link: URL(string: "https://www.bilibili.com/video/\(bvid)")))
            }
            blocks += (display.album?.pics ?? []).compactMap(image)
        }
        for paragraph in modules.lazy.compactMap(\.content).flatMap({ $0.paragraphs ?? [] }).compactMap(\.value) {
            append(paragraph, to: &blocks)
        }
        // 段落里的空行只用来撑版面，连着的几个并成一个。
        var previousEmpty = true
        blocks = blocks.filter { block in
            var empty = false
            if case .text(let spans, _, _) = block { empty = spans.allSatisfy { $0.emote == nil && $0.text.allSatisfy(\.isWhitespace) } }
            defer { previousEmpty = empty }
            return !(empty && previousEmpty)
        }
        let basic = item.basic
        let subject: CommentSubject? = if let type = basic?.commentType, let id = basic?.commentID.flatMap(Int64.init) {
            CommentSubject(type: type, oid: id)
        } else { nil }
        let title = modules.lazy.compactMap(\.title).first?.text ?? ""
        return Article(title: title,
                       author: author.flatMap { a in a.mid.map { Article.Author(mid: $0, name: a.name ?? "", face: url(a.face)) } },
                       published: author?.pubTime ?? "", blocks: blocks,
                       likeCount: stat?.like?.count ?? 0, commentCount: stat?.comment?.count ?? 0, subject: subject)
    }

    private static func image(_ picture: OpusPicture) -> ArticleBlock? {
        url(picture.url).map { .image(url: $0, width: max(picture.width ?? 1, 1), height: max(picture.height ?? 1, 1)) }
    }

    private static func spans(_ nodes: [Lossy<OpusNode>]?) -> [ArticleSpan] {
        (nodes ?? []).compactMap(\.value).compactMap { node in
            if let word = node.word, let text = word.words, !text.isEmpty {
                var span = ArticleSpan(text: text)
                span.bold = word.style?.bold ?? false
                span.italic = word.style?.italic ?? false
                span.strikethrough = word.style?.strikethrough ?? false
                span.underline = word.style?.underline ?? false
                span.sizeStep = switch word.fontLevel ?? "" {
                case "small": -2
                case "large": 2
                case "xLarge": 4
                case "xxLarge": 6
                default: 0
                }
                return span
            }
            if let rich = node.rich, let text = rich.text, !text.isEmpty {
                if let emote = url(rich.emoji?.iconURL) { return ArticleSpan(text: text, emote: emote) }
                return ArticleSpan(text: text, link: url(rich.jumpURL))
            }
            if let latex = node.formula?.latex { return ArticleSpan(text: latex) }
            return nil
        }
    }

    private static func append(_ paragraph: OpusParagraph, to blocks: inout [ArticleBlock]) {
        let centered = paragraph.format?.align == 1
        switch paragraph.type {
        case 2: blocks += (paragraph.pic?.pics ?? []).compactMap(image)
        case 3: blocks.append(.divider)
        case 5:
            let ordered = paragraph.list?.style == 1
            for (index, item) in (paragraph.list?.items ?? []).enumerated() {
                blocks.append(.listItem(marker: ordered ? "\(item.order ?? index + 1)." : "•",
                                        depth: max((item.level ?? 1) - 1, 0), spans: spans(item.nodes)))
            }
        case 6:
            guard let body = paragraph.linkCard?.card?.body else { return }
            blocks.append(.card(title: body.title ?? body.text ?? body.head ?? "链接", subtitle: body.desc ?? "",
                                cover: url(body.cover), link: url(body.jumpURL)))
        case 7:
            if let code = paragraph.code?.content, !code.isEmpty { blocks.append(.code(code)) }
        case 8:
            blocks.append(.text(spans(paragraph.heading?.nodes), style: .heading(paragraph.heading?.level ?? 1), centered: centered))
        default:
            guard paragraph.text != nil else { return }
            blocks.append(.text(spans(paragraph.text?.nodes), style: paragraph.type == 4 ? .quote : .body, centered: centered))
        }
    }
}
