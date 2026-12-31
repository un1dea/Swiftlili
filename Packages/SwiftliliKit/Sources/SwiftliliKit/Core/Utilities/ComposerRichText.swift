#if canImport(AppKit)
import AppKit
public typealias ComposerFont = NSFont
public typealias ComposerPlatformImage = NSImage
private typealias PlatformColor = NSColor
#else
import UIKit
public typealias ComposerFont = UIFont
public typealias ComposerPlatformImage = UIImage
private typealias PlatformColor = UIColor
#endif

/// 输入框里的一个表情或 @：占一个字符，所以光标进不到中间，删一次就整个删掉。
public final class ComposerToken: NSTextAttachment {
    /// 它代表的正文：`[doge]`、`@名字 `。
    public private(set) var raw = ""
    fileprivate var imageURL: URL?

    fileprivate convenience init(raw: String) {
        self.init(data: nil, ofType: nil)
        self.raw = raw
    }
}

/// 输入框的富文本和纯文本正文之间的转换，macOS、iOS 共用。
@MainActor
public enum ComposerRichText {
    /// 两端各自的图片缓存。表情面板里看得到的图已经在里面，插进输入框当场就有，不用再下载一遍。
    public static var cachedImage: (URL) -> ComposerPlatformImage? = { _ in nil }
    public static var loadImage: (URL) async -> ComposerPlatformImage? = { _ in nil }

    /// 按已经插入过的表情和 @ 把正文还原成带图的富文本。
    public static func attributed(_ text: String, mentions: [String: Int64], emoteURLs: [String: String],
                                  font: ComposerFont, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for node in ComposedContent.nodes(text, mentions: mentions, emotes: Set(emoteURLs.keys)) {
            switch node {
            case .text(let raw): result.append(NSAttributedString(string: raw, attributes: attributes))
            case .mention(let raw, _): result.append(mention(raw, font: font, attributes: attributes))
            case .emote(let raw):
                result.append(emote(raw, url: emoteURLs[raw] ?? "", font: font, attributes: attributes))
            }
        }
        return result
    }

    /// 选中部分对应的正文。
    public static func plain(_ text: NSAttributedString, range: NSRange? = nil) -> String {
        let range = range ?? NSRange(location: 0, length: text.length)
        var result = ""
        text.enumerateAttribute(.attachment, in: range) { value, part, _ in
            if let token = value as? ComposerToken { result += String(repeating: token.raw, count: part.length) }
            else { result += (text.string as NSString).substring(with: part) }
        }
        return result
    }

    private static func string(_ token: ComposerToken, _ attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let result = NSMutableAttributedString(attachment: token)
        result.addAttributes(attributes, range: NSRange(location: 0, length: result.length))
        return result
    }

    private static func lineHeight(_ font: ComposerFont) -> CGFloat { ceil(font.ascender - font.descender) }

    /// 蓝色的「@名字」，左右各留一点空。
    public static func mention(_ raw: String, font: ComposerFont, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let name = raw.trimmingCharacters(in: .whitespaces) as NSString
        let color = PlatformColor(red: 0.07, green: 0.53, blue: 0.93, alpha: 1)
        let style: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let margin: CGFloat = 4
        let size = CGSize(width: ceil(name.size(withAttributes: style).width) + margin * 2, height: lineHeight(font))
        #if canImport(AppKit)
        let image = NSImage(size: size, flipped: true) { _ in
            name.draw(at: CGPoint(x: margin, y: 0), withAttributes: style)
            return true
        }
        #else
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            name.draw(at: CGPoint(x: margin, y: 0), withAttributes: style)
        }
        #endif
        let token = ComposerToken(raw: raw)
        token.image = image
        // 图的底边落在字体下沿，图里的字就和正文同一条基线。
        token.bounds = CGRect(x: 0, y: font.descender, width: size.width, height: size.height)
        return string(token, attributes)
    }

    /// 表情图。还没下载到时先按同样大小占位，之后由 `loadImages` 换上。
    public static func emote(_ raw: String, url: String, font: ComposerFont,
                             attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let token = ComposerToken(raw: raw)
        token.imageURL = URL(string: url.replacingOccurrences(of: "http://", with: "https://"))
        let side = ceil(lineHeight(font) * 1.2)
        token.bounds = CGRect(x: 0, y: font.descender - (side - lineHeight(font)) / 2, width: side, height: side)
        token.image = token.imageURL.flatMap(cachedImage) ?? blank(side)
        return string(token, attributes)
    }

    private static func blank(_ side: CGFloat) -> ComposerPlatformImage {
        #if canImport(AppKit)
        NSImage(size: CGSize(width: side, height: side), flipped: false) { _ in true }
        #else
        UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in }
        #endif
    }

    /// 把还在占位的表情换成图；插入或还原之后调用。
    public static func loadImages(in storage: NSTextStorage) {
        var pending: [(ComposerToken, URL)] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let token = value as? ComposerToken, let url = token.imageURL { pending.append((token, url)) }
        }
        for (token, url) in pending {
            if let cached = cachedImage(url) {
                guard token.image !== cached else { continue }
                token.image = cached
                redraw(token, in: storage)
                continue
            }
            Task {
                guard let image = await loadImage(url) else { return }
                token.image = image
                redraw(token, in: storage)
            }
        }
    }

    private static func redraw(_ token: ComposerToken, in storage: NSTextStorage) {
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard value as AnyObject === token else { return }
            storage.beginEditing()
            storage.edited(.editedAttributes, range: range, changeInLength: 0)
            storage.endEditing()
            stop.pointee = true
        }
    }
}
