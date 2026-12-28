import AppKit
import SwiftliliKit

/// 一条根评论（连同它的楼中楼回复）的**输入**。排版只取决于它和行宽。
struct CommentRowInput {
    var root: Comment
    var replies: [Comment]
    /// "查看全部 N 条回复" / "加载更多回复"；没有更多回复时为 nil。
    var moreTitle: String?
    var isLoadingMore: Bool
    /// 正在执行点赞 / 删除的评论（暂时不可点）。
    var working: Set<Int64>
    var isPinned = false
    /// 视频 / 动态作者的 mid，用来标「UP 主」。
    var ownerMID: String?
    /// 当前登录用户的 mid（用来判断能不能删除）。
    var userMID: String?
    var isLoadingNote: Bool

    /// 会影响渲染的全部输入，做成一个值，变了就重排 / 重画。
    var signature: Int {
        var h = Hasher()
        func add(_ c: Comment) { h.combine(c.rpid); h.combine(c.like); h.combine(c.action); h.combine(c.replyCount) }
        add(root); replies.forEach(add)
        h.combine(moreTitle); h.combine(isLoadingMore); h.combine(working)
        h.combine(isPinned); h.combine(ownerMID); h.combine(userMID); h.combine(isLoadingNote)
        return h.finalize()
    }
}

enum CommentHit {
    case user(String)
    case like(Comment)
    case reply(Comment)
    case delete(Comment)
    /// 点击配图：这条评论的全部图片 + 点的是第几张（浏览层里可以左右切换）。
    case picture(urls: [URL], index: Int)
    case note(cvid: String, fallback: String)
    case more(Comment)
}

/// 颜色在**绘制时**才解析成具体值（深浅色模式切换后重画即可）。
enum CommentColor {
    case label, secondary, tertiary, accent
    case tagFill, cardFill, threadLine, imagePlaceholder, skeleton

    var nsColor: NSColor {
        switch self {
        case .label: return .labelColor
        case .secondary: return .secondaryLabelColor
        case .tertiary: return .tertiaryLabelColor
        case .accent: return .controlAccentColor
        case .tagFill: return NSColor.controlAccentColor.withAlphaComponent(0.14)
        case .cardFill: return NSColor.labelColor.withAlphaComponent(0.07)
        case .threadLine: return NSColor.labelColor.withAlphaComponent(0.12)
        case .imagePlaceholder: return .quaternaryLabelColor
        case .skeleton: return NSColor.labelColor.withAlphaComponent(0.09)
        }
    }
}

/// 排好版的一行：所有要画的东西和可点击区域都是坐标，画的时候不再做任何测量。
/// 评论里的行内表情：记住自己的图片地址，图片取回后按地址回填到排版用的那份文本里。
final class EmoteAttachment: NSTextAttachment {
    let url: URL
    var isLoaded = false
    init(url: URL) {
        self.url = url
        super.init(data: nil, ofType: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class CommentRowLayout {
    /// 一段文字。普通文字直接画；正文（可能带行内大小表情）用 TextKit 排版，量和画用同一个 `NSLayoutManager`。
    struct TextItem {
        let string: NSAttributedString
        let rect: CGRect
        var box: TextBox? = nil
        init(string: NSAttributedString, rect: CGRect, box: TextBox? = nil) { self.string = string; self.rect = rect; self.box = box }
    }

    /// TextKit 排版结果。高度取 `usedRect`（包含行内图片撑高的行），绘制时同一个排版再画一次，保证不被裁。
    final class TextBox {
        let storage: NSTextStorage
        let manager = NSLayoutManager()
        let container: NSTextContainer
        let height: CGFloat

        init(_ string: NSAttributedString, width: CGFloat) {
            storage = NSTextStorage(attributedString: string)
            container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            manager.ensureLayout(for: container)
            height = ceil(manager.usedRect(for: container).height)
        }

        /// 已取回的表情图（按地址）。表情不交给 TextKit 画：它在新系统里对行内附件的绘制不可靠，
        /// 所以文字里只占位（透明图撑出位置），图自己按排版出的位置画。
        var emoteImages: [URL: NSImage] = [:]

        func apply(image: NSImage, for url: URL) { emoteImages[url] = image }

        func draw(at origin: CGPoint) {
            let range = manager.glyphRange(for: container)
            manager.drawBackground(forGlyphRange: range, at: origin)
            manager.drawGlyphs(forGlyphRange: range, at: origin)
            guard !emoteImages.isEmpty else { return }
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, charRange, _ in
                guard let attachment = value as? EmoteAttachment, let image = emoteImages[attachment.url] else { return }
                let glyph = manager.glyphIndexForCharacter(at: charRange.location)
                let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let location = manager.location(forGlyphAt: glyph)          // 相对行片段左上角，y 是基线
                let size = attachment.bounds.size
                let rect = CGRect(x: origin.x + line.minX + location.x,
                                  // 附件字形的 `location.y` 已经含了 `bounds` 的下沉量，这里只减高度，再减一次表情就偏低。
                                  y: origin.y + line.minY + location.y - size.height,
                                  width: size.width, height: size.height)
                image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
    }
    struct ImageItem { let url: URL; let rect: CGRect; let radius: CGFloat; let pixelSize: Int }
    struct FillItem { let rect: CGRect; let radius: CGFloat; let color: CommentColor }
    /// `isAsset`：自绘的模板图；否则是系统符号。
    struct SymbolItem { let name: String; let rect: CGRect; let color: CommentColor; var isAsset = false }

    var width: CGFloat = 0
    var height: CGFloat = 0
    var texts: [TextItem] = []
    var images: [ImageItem] = []
    var fills: [FillItem] = []
    var symbols: [SymbolItem] = []
    var hits: [(rect: CGRect, hit: CommentHit)] = []
    /// 每条评论（含回复）占的区域，点「回复」后滚到它露出来。
    var blocks: [Int64: CGRect] = [:]
    /// 评论文字（右键「复制评论」用），带它所在的区域。
    var messages: [(rect: CGRect, text: String)] = []
    /// 还没有图的行内表情。
    var attachments: [(attachment: NSTextAttachment, url: URL, points: CGFloat)] = []
    var avatar: ImageItem?

    // MARK: 渲染缓存（行回收复用后再滚回来，直接贴缓存的位图，不重画）

    /// 已取到的图片。跟排版结果绑在一起，行被回收后还在。
    var loadedImages: [URL: NSImage] = [:]
    /// 下载失败的图（评论里的配图）：画「加载失败，点击重试」，点一下重新加载。
    var failedImages: Set<URL> = []
    /// 图片 / 表情到达时 +1，让缓存的位图作废。
    var version = 0
    /// 缓存的位图：键是 版本 + 缩放 + 深浅色。
    var bitmaps: [String: CGImage] = [:]

    /// 滚远了的行放掉位图和图片，再滚回来时从图片缓存重画。
    func releaseImages() {
        bitmaps.removeAll()
        loadedImages.removeAll()
    }

    // MARK: 常量

    static let inset: CGFloat = 14
    static let avatarSize: CGFloat = 30
    static let replyAvatarSize: CGFloat = 16
    /// 两条评论之间的留白，上下各一半。
    static let rowGap: CGFloat = 22
    /// 回复左侧竖线的宽度 + 与文字的间距。
    private static let threadIndent: CGFloat = 12
    static let textX: CGFloat = inset + avatarSize + 10
    private static let regex = try? NSRegularExpression(pattern: "\\[[^\\[\\]]+\\]")
    private static let replyPrefix = try? NSRegularExpression(pattern: "^回复 @[^:：]+[:：]")

    // MARK: 构建

    static func make(_ input: CommentRowInput, width: CGFloat) -> CommentRowLayout {
        let l = CommentRowLayout()
        l.width = width
        let textW = max(width - textX - inset, 60)
        var y = rowGap / 2

        l.block(input.root, input: input, isReply: false, x: textX, w: textW, y: &y,
                avatarRect: CGRect(x: inset, y: y, width: avatarSize, height: avatarSize))

        let isLoading = input.isLoadingMore && input.moreTitle != nil
        if !input.replies.isEmpty || input.moreTitle != nil {
            y += 8
            // 回复不套底框：左边一条细竖线，把宽度留给文字。只有「查看全部」时不画线。
            let threadTop = y
            let isThreaded = !input.replies.isEmpty || isLoading
            let x = isThreaded ? textX + threadIndent : textX
            let w = max(width - x - inset, 48)
            for (i, reply) in input.replies.enumerated() {
                if i > 0 { y += 8 }
                l.block(reply, input: input, isReply: true, x: x, w: w, y: &y,
                        avatarRect: CGRect(x: x, y: y, width: replyAvatarSize, height: replyAvatarSize))
            }
            if !input.replies.isEmpty, input.moreTitle != nil { y += 8 }
            if isLoading {
                // 回复加载中：用骨架占位（小头像 + 昵称 + 一行正文）。
                let rows = input.replies.isEmpty ? 2 : 1
                for i in 0..<rows {
                    if i > 0 { y += 12 }
                    l.fills.append(FillItem(rect: CGRect(x: x, y: y, width: replyAvatarSize, height: replyAvatarSize),
                                            radius: replyAvatarSize / 2, color: .skeleton))
                    l.fills.append(FillItem(rect: CGRect(x: x + replyAvatarSize + 5, y: y + 4, width: min(80, w - 21), height: 8), radius: 4, color: .skeleton))
                    l.fills.append(FillItem(rect: CGRect(x: x, y: y + 24, width: w * (i == 0 ? 0.85 : 0.6), height: 8), radius: 4, color: .skeleton))
                    y += 36
                }
            } else if let title = input.moreTitle {
                let s = NSAttributedString(string: title, attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: CommentColor.accent.nsColor])
                let titleW = ceil(s.size().width)
                l.texts.append(TextItem(string: s, rect: CGRect(x: x, y: y, width: titleW + 2, height: 16)))
                l.symbols.append(SymbolItem(name: "chevron.down", rect: CGRect(x: x + titleW + 4, y: y + 4, width: 9, height: 9), color: .accent))
                l.hits.append((CGRect(x: x, y: y, width: titleW + 14, height: 16).insetBy(dx: -6, dy: -6), .more(input.root)))
                y += 20
            }
            if isThreaded {
                l.fills.append(FillItem(rect: CGRect(x: textX, y: threadTop, width: 2, height: y - threadTop - 2), radius: 1, color: .threadLine))
            }
        }

        y += rowGap / 2 - 4
        l.height = ceil(y)
        return l
    }

    // MARK: 一条评论（根或回复）

    private func block(_ c: Comment, input: CommentRowInput, isReply: Bool, x: CGFloat, w: CGFloat, y: inout CGFloat, avatarRect: CGRect) {
        if let url = Self.secureURL(c.member.avatar) {
            let item = ImageItem(url: url, rect: avatarRect, radius: avatarRect.width / 2, pixelSize: Int(avatarRect.width * 3))
            if isReply { images.append(item) } else { avatar = item }
            if let mid = Int64(c.member.mid), mid > 0 { hits.append((avatarRect, .user(c.member.mid))) }
        }

        // 昵称是灰色小字，让正文最突出；回复的头像缩小放在昵称前面。后面跟「置顶」「UP 主」标记。
        let top = y
        let nameX = isReply ? x + avatarRect.width + 5 : x
        var tags: [String] = []
        if !isReply, input.isPinned { tags.append("置顶") }
        if let owner = input.ownerMID, c.member.mid == owner { tags.append("UP 主") }
        let tagTexts = tags.map { NSAttributedString(string: $0, attributes: [
            .font: NSFont.systemFont(ofSize: 9.5, weight: .semibold), .foregroundColor: CommentColor.accent.nsColor]) }
        let tagWidths = tagTexts.map { ceil($0.size().width) + 10 }
        let tagsW = tagWidths.reduce(0) { $0 + $1 + 5 }
        let clip = NSMutableParagraphStyle()
        clip.lineBreakMode = .byTruncatingTail
        let name = NSAttributedString(string: c.member.uname, attributes: [
            .font: NSFont.systemFont(ofSize: isReply ? 11.5 : 12, weight: .medium),
            .foregroundColor: CommentColor.secondary.nsColor, .paragraphStyle: clip])
        let nameW = max(min(ceil(name.size().width) + 1, x + w - nameX - tagsW), 24)
        let nameRect = CGRect(x: nameX, y: y, width: nameW, height: 16)
        texts.append(TextItem(string: name, rect: nameRect))
        if let mid = Int64(c.member.mid), mid > 0 { hits.append((nameRect.insetBy(dx: -4, dy: -4), .user(c.member.mid))) }
        var tagX = nameRect.maxX + 5
        for (text, width) in zip(tagTexts, tagWidths) {
            let rect = CGRect(x: tagX, y: y + 0.5, width: width, height: 15)
            fills.append(FillItem(rect: rect, radius: 7.5, color: .tagFill))
            let h = ceil(text.size().height)
            texts.append(TextItem(string: text, rect: CGRect(x: rect.minX + 5, y: rect.midY - h / 2, width: width - 8, height: h)))
            tagX += width + 5
        }
        y += 20

        // 正文
        if !c.content.message.isEmpty {
            let font = NSFont.systemFont(ofSize: isReply ? 12.5 : 13)
            let attr = Self.messageString(c, font: font, isReply: isReply, into: &attachments)
            // 正文用 TextKit 排版：带大表情的行比普通行高得多，`boundingRect` 估不准，画的时候就会被裁。
            let box = TextBox(attr, width: w)
            let h = box.height
            let rect = CGRect(x: x, y: y, width: w, height: h)
            texts.append(TextItem(string: attr, rect: rect, box: box))
            messages.append((rect, c.content.message))
            y += h + 3
        }

        // 图片
        let urls = c.content.pictures.compactMap { p -> (Comment.Content.Picture, URL)? in
            Self.secureURL(p.source).map { (p, $0) }
        }
        if !urls.isEmpty {
            y += 4
            let aw = min(300, w)
            if urls.count == 1, let (p, url) = urls.first {
                let h: CGFloat = (p.width > 0 && p.height > 0) ? min(200, max(110, aw * CGFloat(p.height) / CGFloat(p.width))) : 170
                let rect = CGRect(x: x, y: y, width: aw, height: h)
                images.append(ImageItem(url: url, rect: rect, radius: 8, pixelSize: Int(max(aw, h) * 2)))
                hits.append((rect, .picture(urls: [url], index: 0)))
                y += h + 8
            } else {
                let gap: CGFloat = 4
                let cols = max(1, min(3, Int((aw + gap) / 90)))
                let cw = floor((aw - CGFloat(cols - 1) * gap) / CGFloat(cols)), ch = cw
                for (i, (_, url)) in urls.enumerated() {
                    let r = CGRect(x: x + CGFloat(i % cols) * (cw + gap), y: y + CGFloat(i / cols) * (ch + gap), width: cw, height: ch)
                    images.append(ImageItem(url: url, rect: r, radius: 6, pixelSize: Int(cw * 2)))
                    hits.append((r, .picture(urls: urls.map(\.1), index: i)))
                }
                let rows = (urls.count + cols - 1) / cols
                y += CGFloat(rows) * ch + CGFloat(rows - 1) * gap + 8
            }
        }

        // 视频笔记
        if let cvid = c.noteCVID, cvid != "0", !cvid.isEmpty {
            let rect = CGRect(x: x, y: y, width: min(w, 280), height: 44)
            fills.append(FillItem(rect: rect, radius: 9, color: .cardFill))
            symbols.append(SymbolItem(name: "note.text", rect: CGRect(x: rect.minX + 11, y: rect.minY + 13, width: 18, height: 18), color: .accent))
            let title = NSAttributedString(string: input.isLoadingNote ? "正在打开笔记…" : "视频笔记", attributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold), .foregroundColor: CommentColor.label.nsColor])
            let sub = NSAttributedString(string: "点击查看完整笔记", attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: CommentColor.secondary.nsColor])
            texts.append(TextItem(string: title, rect: CGRect(x: rect.minX + 38, y: rect.minY + 6, width: rect.width - 48, height: 16)))
            texts.append(TextItem(string: sub, rect: CGRect(x: rect.minX + 38, y: rect.minY + 23, width: rect.width - 48, height: 14)))
            if !input.isLoadingNote { hits.append((rect, .note(cvid: cvid, fallback: c.content.message))) }
            y += 52
        }

        // 操作行高 22pt：时间 · 回复 · 删除，点赞靠右对齐、数字上下成一列。点击区域比文字大。
        let metaFont = NSFont.systemFont(ofSize: isReply ? 11 : 11.5)
        let lineH = ceil(metaFont.ascender - metaFont.descender + metaFont.leading)
        let centerY = y + 11
        let busy = input.working.contains(c.rpid)
        var cx = x
        func put(_ text: String, hit: CommentHit?) {
            let s = NSAttributedString(string: text, attributes: [.font: metaFont, .foregroundColor: CommentColor.secondary.nsColor])
            let tw = ceil(s.size().width)
            texts.append(TextItem(string: s, rect: CGRect(x: cx, y: centerY - lineH / 2, width: tw + 1, height: lineH)))
            if let hit { hits.append((CGRect(x: cx, y: y, width: tw, height: 22).insetBy(dx: -7, dy: -3), hit)) }
            cx += tw + 14
        }
        let time = Self.timeText(c)
        if !time.isEmpty { put(time, hit: nil) }
        put("回复", hit: busy ? nil : .reply(c))
        if let mid = input.userMID, c.member.mid == mid { put("删除", hit: busy ? nil : .delete(c)) }

        let liked = c.action == 1
        let likeColor: CommentColor = liked ? .accent : .secondary
        var likeX = x + w
        if c.like > 0 {
            let count = NSAttributedString(string: Formatters.count(c.like), attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: metaFont.pointSize, weight: .regular), .foregroundColor: likeColor.nsColor])
            let cw = ceil(count.size().width)
            likeX -= cw
            texts.append(TextItem(string: count, rect: CGRect(x: likeX, y: centerY - lineH / 2, width: cw + 1, height: lineH)))
            likeX -= 4
        }
        likeX -= 14
        symbols.append(SymbolItem(name: liked ? "IconActionLikeFill" : "IconActionLike",
                                  rect: CGRect(x: likeX, y: centerY - 7.5, width: 14, height: 14), color: likeColor, isAsset: true))
        if !busy { hits.append((CGRect(x: likeX, y: y, width: x + w - likeX, height: 22).insetBy(dx: -8, dy: -3), .like(c))) }
        y += 22
        blocks[c.rpid] = CGRect(x: avatarRect.minX, y: top, width: x + w - avatarRect.minX, height: y - top)
    }

    // MARK: 工具

    static func measure(_ s: NSAttributedString, width: CGFloat) -> CGFloat {
        ceil(s.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                            options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    }

    /// 正文：`[表情名]` 换成行内图片附件（图取到之前留出同样大小的空位，不会因为图片加载而重排）。
    private static func messageString(_ c: Comment, font: NSFont, isReply: Bool,
                                      into attachments: inout [(attachment: NSTextAttachment, url: URL, points: CGFloat)]) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.lineSpacing = isReply ? 2.5 : 3
        para.lineBreakMode = .byWordWrapping
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: CommentColor.label.nsColor, .paragraphStyle: para]
        let message = c.content.message
        let emotes = c.content.emotes
        func finish(_ attr: NSMutableAttributedString) -> NSAttributedString {
            // 楼中楼里的 "回复 @某人：" 前缀：@ 用强调色，一眼看出在回复谁。
            if isReply, let prefix = replyPrefix,
               let m = prefix.firstMatch(in: attr.string, range: NSRange(location: 0, length: min(attr.length, 60))) {
                let r = NSRange(location: m.range.location + 3, length: max(m.range.length - 4, 0))
                if r.length > 0 { attr.addAttribute(.foregroundColor, value: CommentColor.accent.nsColor, range: r) }
            }
            return attr
        }
        guard !emotes.isEmpty, let regex = regex else { return finish(NSMutableAttributedString(string: message, attributes: base)) }
        let ns = message as NSString
        let result = NSMutableAttributedString()
        var cursor = 0
        for match in regex.matches(in: message, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: match.range)
            guard let emote = emotes[name], let url = secureURL(emote.url) else { continue }
            if match.range.location > cursor {
                result.append(NSAttributedString(string: ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)), attributes: base))
            }
            let points = font.pointSize * (emote.size >= 2 ? 2.4 : 1.45)
            let attachment = EmoteAttachment(url: url)
            // 垂直居中于中文字形的视觉中心（基线以上约 0.36 个字号），而不是贴着基线。
            attachment.bounds = CGRect(x: 0, y: font.pointSize * 0.36 - points / 2, width: points, height: points)
            // 先放一张同样大小的透明占位图：没有 image 的附件在新系统的 TextKit 1 里只占 1pt 宽，
            // 图片取回前后排版不一致，表情位置会被挤没。
            let placeholder = NSImage(size: NSSize(width: points, height: points))
            attachment.image = placeholder
            result.append(NSAttributedString(attachment: attachment))
            attachments.append((attachment, url, points))
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            result.append(NSAttributedString(string: ns.substring(from: cursor), attributes: base))
        }
        result.addAttributes(base, range: NSRange(location: 0, length: result.length))
        return finish(result)
    }

    static func secureURL(_ value: String) -> URL? {
        guard !value.isEmpty else { return nil }
        let n = value.hasPrefix("//") ? "https:\(value)" : value.replacingOccurrences(of: "http://", with: "https://")
        return URL(string: n)
    }

    static func timeText(_ c: Comment) -> String {
        if let v = c.replyControl?.timeDescription, !v.isEmpty { return v.hasSuffix("发布") ? String(v.dropLast(2)) : v }
        guard c.ctime > 0 else { return "" }
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(c.ctime)))
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()
}
