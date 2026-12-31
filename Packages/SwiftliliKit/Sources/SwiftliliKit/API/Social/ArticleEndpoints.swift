import Foundation

/// 一篇专栏 / 图文。`opus` 是新版图文（也是动态）的编号，`cv` 是旧的专栏号。
public enum ArticleRef: Hashable, Sendable {
    case opus(String)
    case cv(Int64)

    public var webURL: URL {
        switch self {
        case .opus(let id): URL(string: "https://www.bilibili.com/opus/\(id)")!
        case .cv(let id): URL(string: "https://www.bilibili.com/read/cv\(id)")!
        }
    }
}

struct ArticleViewEndpoint: BiliEndpoint {
    struct Payload: Decodable, Sendable {
        let dynID: String?
        enum CodingKeys: String, CodingKey { case dynID = "dyn_id_str" }
    }
    typealias Response = BiliEnvelope<Payload>
    let id: Int64
    let host = "api.bilibili.com"
    let path = "/x/article/view"
    var queryItems: [URLQueryItem] { [.init(name: "id", value: String(id))] }
}

struct OpusDetailEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<OpusPayload>
    let id: String
    let host = "api.bilibili.com"
    let path = "/x/polymer/web-dynamic/v1/opus/detail"
    var queryItems: [URLQueryItem] {
        [.init(name: "id", value: id), .init(name: "features", value: "onlyfansVote,htmlNewStyle")]
    }
}

/// 动态详情，结构和动态列表里的条目一样。
struct DynamicItemEndpoint: BiliEndpoint {
    typealias Response = BiliEnvelope<DynamicDetailPayload>
    let id: String
    let host = "api.bilibili.com"
    let path = "/x/polymer/web-dynamic/v1/detail"
    var queryItems: [URLQueryItem] { [.init(name: "id", value: id), .init(name: "features", value: "itemOpusStyle")] }
}

// MARK: - 接口的原始结构（字段全部按可缺失处理）

struct OpusPayload: Decodable, Sendable {
    let item: OpusItem?
}

struct OpusItem: Decodable, Sendable {
    struct Basic: Decodable, Sendable {
        let title: String?
        let commentType: Int?
        let commentID: String?
        enum CodingKeys: String, CodingKey { case title; case commentType = "comment_type", commentID = "comment_id_str" }
    }
    let basic: Basic?
    let modules: [Lossy<OpusModule>]
}

struct OpusModule: Decodable, Sendable {
    struct Title: Decodable, Sendable { let text: String? }
    struct Author: Decodable, Sendable {
        let mid: Int64?
        let name, face: String?
        let pubTime: String?
        enum CodingKeys: String, CodingKey { case mid, name, face; case pubTime = "pub_time" }
    }
    struct Content: Decodable, Sendable { let paragraphs: [Lossy<OpusParagraph>]? }
    struct Count: Decodable, Sendable { let count: Int? }
    struct Stat: Decodable, Sendable { let comment, like: Count? }
    struct Top: Decodable, Sendable {
        struct Display: Decodable, Sendable {
            struct Video: Decodable, Sendable { let cover, bvid, title: String? }
            struct Album: Decodable, Sendable { let pics: [OpusPicture]? }
            let video: Video?
            let album: Album?
        }
        let display: Display?
    }
    let title: Title?
    let author: Author?
    let content: Content?
    let stat: Stat?
    let top: Top?
    enum CodingKeys: String, CodingKey {
        case title = "module_title", author = "module_author", content = "module_content"
        case stat = "module_stat", top = "module_top"
    }
}

struct OpusPicture: Decodable, Sendable {
    let url: String?
    let width, height: Double?
}

struct OpusNode: Decodable, Sendable {
    struct Word: Decodable, Sendable {
        struct Style: Decodable, Sendable {
            let bold, italic, strikethrough, underline: Bool?
        }
        let words: String?
        let style: Style?
        let fontLevel: String?
        enum CodingKeys: String, CodingKey { case words, style; case fontLevel = "font_level" }
    }
    struct Rich: Decodable, Sendable {
        struct Emoji: Decodable, Sendable {
            let iconURL: String?
            enum CodingKeys: String, CodingKey { case iconURL = "icon_url" }
        }
        let text, type: String?
        let jumpURL: String?
        let emoji: Emoji?
        enum CodingKeys: String, CodingKey { case text, type, emoji; case jumpURL = "jump_url" }
    }
    struct Formula: Decodable, Sendable {
        let latex: String?
        enum CodingKeys: String, CodingKey { case latex = "latex_content" }
    }
    let word: Word?
    let rich: Rich?
    let formula: Formula?
}

struct OpusParagraph: Decodable, Sendable {
    struct Format: Decodable, Sendable { let align: Int? }
    struct Text: Decodable, Sendable { let nodes: [Lossy<OpusNode>]? }
    struct Pictures: Decodable, Sendable { let pics: [OpusPicture]? }
    struct Line: Decodable, Sendable { let pic: OpusPicture? }
    struct List: Decodable, Sendable {
        struct Item: Decodable, Sendable {
            let level, order: Int?
            let nodes: [Lossy<OpusNode>]?
        }
        let style: Int?
        let theme: String?
        let items: [Item]?
    }
    struct Code: Decodable, Sendable { let lang, content: String? }
    struct Heading: Decodable, Sendable {
        let level: Int?
        let nodes: [Lossy<OpusNode>]?
    }
    struct LinkCard: Decodable, Sendable {
        /// 卡片按类型放在不同的键下（`ugc`、`common`、`opus`、`live`……），字段大同小异。
        struct Card: Decodable, Sendable {
            struct Body: Decodable, Sendable {
                let title, text, cover, desc, head: String?
                let jumpURL: String?
                enum CodingKeys: String, CodingKey {
                    case title, text, cover, head = "head_text", desc = "desc_second"
                    case jumpURL = "jump_url"
                }
                init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    title = try? c.decode(String.self, forKey: .title)
                    text = try? c.decode(String.self, forKey: .text)
                    cover = try? c.decode(String.self, forKey: .cover)
                    desc = try? c.decode(String.self, forKey: .desc)
                    head = try? c.decode(String.self, forKey: .head)
                    jumpURL = try? c.decode(String.self, forKey: .jumpURL)
                }
            }
            let body: Body?
            private struct Key: CodingKey {
                var stringValue: String; var intValue: Int? { nil }
                init(stringValue: String) { self.stringValue = stringValue }
                init?(intValue: Int) { nil }
            }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: Key.self)
                body = c.allKeys.lazy.compactMap { try? c.decode(Body.self, forKey: $0) }
                    .first { $0.title != nil || $0.text != nil || $0.head != nil }
            }
        }
        let card: Card?
    }
    let type: Int
    let format: Format?
    let text: Text?
    let pic: Pictures?
    let line: Line?
    let list: List?
    let code: Code?
    let heading: Heading?
    let linkCard: LinkCard?
    enum CodingKeys: String, CodingKey {
        case type = "para_type", format, text, pic, line, list, code, heading, linkCard = "link_card"
    }
}
