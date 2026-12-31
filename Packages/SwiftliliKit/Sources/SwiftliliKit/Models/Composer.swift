import Combine
import Foundation
import ImageIO

/// 发动态、评论、转发共用的编辑内容与提交。界面在两端各自的 `RichComposer`。
public enum ComposerKind: Sendable {
    case comment, dynamic, repost

    public var characterLimit: Int { self == .comment ? 1000 : 2000 }
    public var allowsImages: Bool { self != .repost }
    /// 表情面板的业务名。
    public var emoteBusiness: String { self == .comment ? "reply" : "dynamic" }
}

/// 动态正文的一段。
public enum ComposerNode: Equatable, Sendable {
    case text(String)
    case mention(String, Int64)
    case emote(String)

    var json: [String: Any] {
        switch self {
        case .text(let raw): ["raw_text": raw, "type": 1, "biz_id": ""]
        case .mention(let raw, let uid): ["raw_text": raw, "type": 2, "biz_id": String(uid)]
        case .emote(let raw): ["raw_text": raw, "type": 9, "biz_id": ""]
        }
    }
}

public struct ComposedContent: Equatable, Sendable {
    /// 去掉首尾空白的正文。
    public let text: String
    /// 正文里仍然写着「@名字」的那些人。
    public let mentions: [String: Int64]
    /// 从表情面板插入过的写法，发动态时单独成段。
    public let emotes: Set<String>

    public init(text: String, mentions: [String: Int64] = [:], emotes: Set<String> = []) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.text = text
        self.mentions = mentions.filter { Self.ranges(of: "@" + $0.key, in: text).isEmpty == false }
        self.emotes = emotes
    }

    /// 「@名字」后面必须是空白或结尾：改过名字（多打了字）就不算 @ 到人。
    private static func ranges(of token: String, in text: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        var start = text.startIndex
        while let range = text.range(of: token, range: start..<text.endIndex) {
            if range.upperBound == text.endIndex || text[range.upperBound].isWhitespace { found.append(range) }
            start = range.upperBound
        }
        return found
    }

    public var nodes: [ComposerNode] { Self.nodes(text, mentions: mentions, emotes: emotes) }

    /// 把正文按 @ 和表情切开（不做裁剪，输入框还原内容时也用它）。
    static func nodes(_ text: String, mentions: [String: Int64], emotes: Set<String>) -> [ComposerNode] {
        var marks: [(Range<String.Index>, ComposerNode)] = []
        // 长名字优先：「@小明」不能抢走「@小明同学」。
        for (name, uid) in mentions.sorted(by: { $0.key.count > $1.key.count }) {
            for range in Self.ranges(of: "@" + name, in: text) where !marks.contains(where: { $0.0.overlaps(range) }) {
                // 名字后面的那个空格归在这一段里，和网页端一致。
                let end = range.upperBound < text.endIndex && text[range.upperBound] == " "
                    ? text.index(after: range.upperBound) : range.upperBound
                marks.append((range.lowerBound..<end, .mention("@" + name + " ", uid)))
            }
        }
        for emote in emotes where emote.hasPrefix("[") {
            var start = text.startIndex
            while let range = text.range(of: emote, range: start..<text.endIndex) {
                if !marks.contains(where: { $0.0.overlaps(range) }) { marks.append((range, .emote(emote))) }
                start = range.upperBound
            }
        }
        var result: [ComposerNode] = []
        var cursor = text.startIndex
        for (range, node) in marks.sorted(by: { $0.0.lowerBound < $1.0.lowerBound }) {
            if cursor < range.lowerBound { result.append(.text(String(text[cursor..<range.lowerBound]))) }
            result.append(node)
            cursor = range.upperBound
        }
        if cursor < text.endIndex { result.append(.text(String(text[cursor...]))) }
        return result
    }
}

/// 待发的一张图：已经转成可上传的格式。
public struct ComposerImage: Identifiable, Sendable {
    public let id = UUID()
    public let data: Data
    public let mimeType: String
    public let thumbnail: CGImage
    public let width: Int
    public let height: Int

    var fileName: String { "image." + (mimeType == "image/png" ? "png" : mimeType == "image/gif" ? "gif" : "jpg") }

    private static let maxBytes = 15 * 1024 * 1024

    /// PNG、GIF 原样上传；其它（照片、HEIC）按拍摄方向转正后重编码为 JPEG，不带拍摄地点等信息。
    public static func prepare(_ data: Data) -> ComposerImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              let thumbnail = downsample(source, maxPixel: 240) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? thumbnail.width
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? thumbnail.height
        if (type == "public.png" || type == "com.compuserve.gif"), data.count <= maxBytes {
            return ComposerImage(data: data, mimeType: type == "public.png" ? "image/png" : "image/gif",
                                 thumbnail: thumbnail, width: width, height: height)
        }
        guard let image = downsample(source, maxPixel: min(max(width, height), 8192)) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length <= maxBytes else { return nil }
        return ComposerImage(data: output as Data, mimeType: "image/jpeg", thumbnail: thumbnail,
                             width: image.width, height: image.height)
    }

    private static func downsample(_ source: CGImageSource, maxPixel: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ] as CFDictionary)
    }
}

@MainActor
public final class ComposerModel: ObservableObject {
    public static let maxImages = 9

    @Published public var text = ""
    @Published public private(set) var images: [ComposerImage] = []
    @Published public var isSubmitting = false
    /// 插入过的 @ 和图片表情，输入框靠它们把正文还原成带图的样子。
    public private(set) var mentions: [String: Int64] = [:]
    public private(set) var emoteURLs: [String: String] = [:]

    public init() {}

    public var content: ComposedContent { ComposedContent(text: text, mentions: mentions, emotes: Set(emoteURLs.keys)) }
    public var isEmpty: Bool { images.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    public func canSubmit(_ kind: ComposerKind) -> Bool {
        !isSubmitting && text.count <= kind.characterLimit && (kind == .repost || !isEmpty)
    }

    public func noteMention(_ user: MentionUser) { mentions[user.name] = user.id }
    public func noteEmote(_ text: String, url: String) { emoteURLs[text] = url }

    /// 返回要告诉用户的问题（超过张数、读不出来）。
    public func addImages(_ sources: [Data]) async -> String? {
        var problem: String?
        for data in sources {
            guard images.count < Self.maxImages else { return "最多添加 \(Self.maxImages) 张图片" }
            if let image = await Task.detached(priority: .userInitiated, operation: { ComposerImage.prepare(data) }).value {
                if images.count < Self.maxImages { images.append(image) }
            } else {
                problem = "有图片无法读取或超过大小限制"
            }
        }
        return problem
    }

    public func removeImage(_ id: ComposerImage.ID) { images.removeAll { $0.id == id } }

    public func reset() {
        text = ""; images = []; mentions = [:]; emoteURLs = [:]
    }
}

public enum ComposeService {
    public static func upload(_ images: [ComposerImage], csrf: String) async throws -> [UploadedImage] {
        var result: [UploadedImage] = []
        // 一张张传，顺序和选的一致。
        for image in images {
            let response = try await APIClient.shared.send(UploadImageEndpoint(
                data: image.data, fileName: image.fileName, mimeType: image.mimeType, csrf: csrf))
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: "图片上传失败：\(response.message)")
            }
            result.append(UploadedImage(url: data.image_url, width: data.image_width, height: data.image_height,
                                        size: data.img_size ?? Double(image.data.count) / 1024))
        }
        return result
    }

    /// 发一条动态。这是真实账号操作。
    public static func publishDynamic(_ content: ComposedContent, images: [ComposerImage]) async throws {
        let csrf = try await AuthService.shared.authenticatedCSRFToken()
        let uploaded = try await upload(images, csrf: csrf)
        let uid = HTTPCookieStorage.shared.cookies?.first { $0.name == "DedeUserID" }?.value ?? "0"
        let uploadID = "\(uid)_\(Int(Date().timeIntervalSince1970))_\(Int.random(in: 0..<10_000))"
        let response = try await APIClient.shared.send(CreateDynamicEndpoint(
            content: content, images: uploaded, uploadID: uploadID, csrf: csrf))
        guard response.code == 0 else {
            throw APIError.server(code: response.code,
                                  message: response.message.isEmpty ? "发布失败（\(response.code)）" : response.message)
        }
    }

    public static func emotePackages(business: String) async throws -> [EmotePackage] {
        let response = try await APIClient.shared.send(EmotePanelEndpoint(business: business))
        guard response.code == 0, let data = response.data else {
            throw APIError.server(code: response.code, message: response.message)
        }
        return data.packages.filter { !$0.emotes.isEmpty }
    }

    public static func mentions(_ keyword: String) async throws -> [MentionUser] {
        let response = try await APIClient.shared.send(MentionSearchEndpoint(keyword: keyword))
        guard response.code == 0, let data = response.data else {
            throw APIError.server(code: response.code, message: response.message)
        }
        var seen: Set<Int64> = []
        return (data.groups ?? []).flatMap { $0.items ?? [] }.filter { !$0.name.isEmpty && seen.insert($0.id).inserted }
    }
}
