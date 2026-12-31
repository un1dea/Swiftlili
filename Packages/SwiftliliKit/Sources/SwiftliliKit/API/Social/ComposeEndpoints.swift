import Foundation

// 发动态、评论用到的接口。参数结构对照网页端（t.bilibili.com 与评论组件）的脚本。

// MARK: - 表情

/// 当前账号可用的表情包。`business` 是 "reply"（评论）或 "dynamic"（动态）。
public struct EmotePanelEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<EmotePanelPayload>
    public let business: String
    public let host = "api.bilibili.com"
    public let path = "/x/emote/user/panel/web"
    public var queryItems: [URLQueryItem] { [.init(name: "business", value: business)] }
    public init(business: String) { self.business = business }
}

public struct EmotePackage: Decodable, Sendable, Identifiable {
    public struct Emote: Decodable, Sendable, Identifiable {
        public let id: Int
        /// 正文里的写法：`[doge]`；颜文字就是它本身。
        public let text: String
        public let url: String
        /// 直播大表情：点了就单独发出去，这是发送用的标识。
        public var unique: String?
        /// 没解锁时的说明（如「舰长」）。
        public var lock: String?
        init(id: Int, text: String, url: String, unique: String?, lock: String?) {
            self.id = id; self.text = text; self.url = url; self.unique = unique; self.lock = lock
        }
        private enum CodingKeys: String, CodingKey { case id, text, url }
        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? values.decode(Int.self, forKey: .id)) ?? 0
            text = (try? values.decode(String.self, forKey: .text)) ?? ""
            url = (try? values.decode(String.self, forKey: .url)) ?? ""
        }
    }

    public let id: Int
    public let name: String
    public let iconURL: String
    /// 4 是颜文字：没有图，直接插入文字。
    public let type: Int
    public let emotes: [Emote]
    public var isTextOnly: Bool { type == 4 }
    /// 大表情包（`meta.size` 2）：面板里画得大一些。
    public let isLarge: Bool
    /// 扁长的图（直播的通用表情），格子画成横的。
    public var isWide = false

    init(id: Int, name: String, iconURL: String, emotes: [Emote], isLarge: Bool, isWide: Bool) {
        self.id = id; self.name = name; self.iconURL = iconURL; self.type = 1
        self.emotes = emotes; self.isLarge = isLarge; self.isWide = isWide
    }

    private enum CodingKeys: String, CodingKey { case id, name = "text", iconURL = "url", type, emotes = "emote", meta }
    private struct Meta: Decodable { let size: Int? }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(Int.self, forKey: .id)
        name = (try? values.decode(String.self, forKey: .name)) ?? ""
        iconURL = (try? values.decode(String.self, forKey: .iconURL)) ?? ""
        type = (try? values.decode(Int.self, forKey: .type)) ?? 1
        emotes = ((try? values.decode([Emote].self, forKey: .emotes)) ?? []).filter { !$0.text.isEmpty }
        isLarge = (try? values.decode(Meta.self, forKey: .meta))?.size == 2
    }
}

public struct EmotePanelPayload: Decodable, Sendable {
    public let packages: [EmotePackage]
}

// MARK: - @ 人

/// @ 人的候选：关键词为空时是「我的关注」，否则再带上其他人。
public struct MentionSearchEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<MentionSearchPayload>
    public let keyword: String
    public let host = "api.bilibili.com"
    public let path = "/x/polymer/web-dynamic/v1/mention/search"
    public var queryItems: [URLQueryItem] { [.init(name: "keyword", value: keyword)] }
    public init(keyword: String) { self.keyword = keyword }
}

public struct MentionUser: Decodable, Sendable, Identifiable {
    public let id: Int64
    public let name: String
    public let face: String
    public let fans: Int

    private enum CodingKeys: String, CodingKey { case uid, name, face, fans }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? values.decode(Int64.self, forKey: .uid))
            ?? Int64((try? values.decode(String.self, forKey: .uid)) ?? "") ?? 0
        name = (try? values.decode(String.self, forKey: .name)) ?? ""
        face = (try? values.decode(String.self, forKey: .face)) ?? ""
        fans = (try? values.decode(Int.self, forKey: .fans)) ?? 0
    }
}

public struct MentionSearchPayload: Decodable, Sendable {
    public struct Group: Decodable, Sendable {
        public let items: [MentionUser]?
    }
    public let groups: [Group]?
}

// MARK: - 图片上传

public struct UploadedImage: Sendable {
    public let url: String
    public let width: Int
    public let height: Int
    /// 单位 KB。
    public let size: Double

    public init(url: String, width: Int, height: Int, size: Double) {
        self.url = url; self.width = width; self.height = height; self.size = size
    }

    var json: [String: Any] { ["img_src": url, "img_width": width, "img_height": height, "img_size": size] }
}

public struct UploadImagePayload: Decodable, Sendable {
    public let image_url: String
    public let image_width: Int
    public let image_height: Int
    public let img_size: Double?
}

/// 动态和评论的配图都传到这里。
public struct UploadImageEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<UploadImagePayload>
    public let data: Data
    public let fileName: String
    public let mimeType: String
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/dynamic/feed/draw/upload_bfs"
    public let method: HTTPMethod = .post
    public var multipart: MultipartForm? {
        MultipartForm(fields: [("biz", "new_dyn"), ("category", "daily"), ("csrf", csrf)],
                      fileField: "file_up", fileName: fileName, mimeType: mimeType, fileData: data)
    }
}

// MARK: - 发动态

public struct PublishedDynamicPayload: Decodable, Sendable {
    public let dyn_id_str: String?
}

public struct CreateDynamicEndpoint: BiliEndpoint {
    public typealias Response = BiliEnvelope<PublishedDynamicPayload>
    public let content: ComposedContent
    public let images: [UploadedImage]
    public let uploadID: String
    public let csrf: String
    public let host = "api.bilibili.com"
    public let path = "/x/dynamic/feed/create/dyn"
    public let method: HTTPMethod = .post
    public var queryItems: [URLQueryItem] {
        [.init(name: "csrf", value: csrf), .init(name: "platform", value: "web")]
    }

    public var jsonBody: String? {
        var nodes = content.nodes
        // 只发图时网页端也会补这句正文。
        if nodes.isEmpty, !images.isEmpty { nodes = [.text("分享图片")] }
        var request: [String: Any] = [
            "content": ["contents": nodes.map(\.json)],
            "scene": images.isEmpty ? 1 : 2,
            "upload_id": uploadID,
            "meta": ["app_meta": ["from": "create.dynamic.web", "mobi_app": "web"]]
        ]
        if !images.isEmpty { request["pics"] = images.map(\.json) }
        guard let data = try? JSONSerialization.data(withJSONObject: ["dyn_req": request]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
