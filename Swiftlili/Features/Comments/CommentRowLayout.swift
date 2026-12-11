import AppKit

/// 一条根评论（连同它的楼中楼回复）的**输入**。排版只取决于它和行宽。
struct CommentRowInput {
    var root: Comment
    var replies: [Comment]
    /// "查看全部 N 条回复" / "加载更多回复"；没有更多回复时为 nil。
    var moreTitle: String?
    var isLoadingMore: Bool
    /// 正在执行点赞 / 删除的评论（暂时不可点）。
    var working: Set<Int64>
    /// 行内回复框开在这一行里（被回复的评论 rpid）；没有为 nil。
    var composerFor: Comment?
    /// 当前登录用户的 mid（用来判断能不能删除）。
    var userMID: String?
    var isLoadingNote: Bool

    /// 会影响渲染的全部输入，做成一个值，变了就重排 / 重画。
    var signature: Int {
        var h = Hasher()
        func add(_ c: Comment) { h.combine(c.rpid); h.combine(c.like); h.combine(c.action); h.combine(c.replyCount) }
        add(root); replies.forEach(add)
        h.combine(moreTitle); h.combine(isLoadingMore); h.combine(working)
        h.combine(composerFor?.rpid); h.combine(userMID); h.combine(isLoadingNote)
        return h.finalize()
    }
}

enum CommentHit {
    case user(String)
    case like(Comment)
    case reply(Comment)
    case delete(Comment)
    case picture(URL)
    case note(cvid: String, fallback: String)
    case more(Comment)
}

/// 颜色在**绘制时**才解析成具体值（深浅色模式切换后重画即可）。
enum CommentColor {
    case label, secondary, tertiary, accent
    case boxFill, cardFill, separator, imagePlaceholder

    var nsColor: NSColor {
        switch self {
        case .label: return .labelColor
        case .secondary: return .secondaryLabelColor
        case .tertiary: return .tertiaryLabelColor
        case .accent: return .controlAccentColor
        case .boxFill: return NSColor.labelColor.withAlphaComponent(0.055)
        case .cardFill: return NSColor.labelColor.withAlphaComponent(0.07)
        case .separator: return .separatorColor
        case .imagePlaceholder: return .quaternaryLabelColor
        }
    }
}

/// 排好版的一行：所有要画的东西和可点击区域都是坐标，画的时候不再做任何测量。
final class CommentRowLayout {
    struct TextItem { let string: NSAttributedString; let rect: CGRect }
    struct ImageItem { let url: URL; let rect: CGRect; let radius: CGFloat; let pixelSize: Int }
    struct FillItem { let rect: CGRect; let radius: CGFloat; let color: CommentColor }
    struct SymbolItem { let name: String; let rect: CGRect; let color: CommentColor }

    var width: CGFloat = 0
    var height: CGFloat = 0
    var texts: [TextItem] = []
    var images: [ImageItem] = []
    var fills: [FillItem] = []
    var symbols: [SymbolItem] = []
    var lines: [CGRect] = []
    var hits: [(rect: CGRect, hit: CommentHit)] = []
    var composerRect: CGRect?
    /// 评论文字（右键「复制评论」用），带它所在的区域。
    var messages: [(rect: CGRect, text: String)] = []
    /// 还没有图的行内表情。
    var attachments: [(attachment: NSTextAttachment, url: URL, points: CGFloat)] = []
    var avatar: ImageItem?

    // MARK: 渲染缓存（行回收复用后再滚回来，直接贴缓存的位图，不重画）

    /// 已取到的图片。跟排版结果绑在一起，行被回收后还在。
    var loadedImages: [URL: NSImage] = [:]
    /// 图片 / 表情到达时 +1，让缓存的位图作废。
    var version = 0
    /// 缓存的位图：键是 版本 + 缩放 + 深浅色。
    var bitmaps: [String: CGImage] = [:]

    // MARK: 常量

    static let inset: CGFloat = 14
    static let avatarSize: CGFloat = 32
    static let textX: CGFloat = inset + avatarSize + 10
    static let composerHeight: CGFloat = 118
    private static let regex = try? NSRegularExpression(pattern: "\\[[^\\[\\]]+\\]")

    // MARK: 构建

    static func make(_ input: CommentRowInput, width: CGFloat) -> CommentRowLayout {
        let l = CommentRowLayout()
        l.width = width
        let textW = max(width - textX - inset, 60)

        if let url = secureURL(input.root.member.avatar) {
            l.avatar = ImageItem(url: url, rect: CGRect(x: inset, y: 14, width: avatarSize, height: avatarSize),
                                 radius: avatarSize / 2, pixelSize: Int(avatarSize * 3))
            if let mid = Int64(input.root.member.mid), mid > 0 {
                l.hits.append((l.avatar!.rect, .user(input.root.member.mid)))
            }
        }

        var y: CGFloat = 14
        l.block(input.root, input: input, isReply: false, x: textX, w: textW, y: &y)
        y += 10

        if !input.replies.isEmpty {
            let boxTop = y
            let pad: CGFloat = 10
            y += 4
            for (i, reply) in input.replies.enumerated() {
                l.block(reply, input: input, isReply: true, x: textX + pad, w: textW - pad * 2, y: &y)
                if i < input.replies.count - 1 {
                    y += 6
                    l.lines.append(CGRect(x: textX + pad, y: y, width: textW - pad * 2, height: 1))
                    y += 7
                }
            }
            y += 6
            l.fills.append(FillItem(rect: CGRect(x: textX, y: boxTop, width: textW, height: y - boxTop), radius: 10, color: .boxFill))
            y += 6
        }

        if let title = input.moreTitle {
            let text = input.isLoadingMore ? "正在加载…" : "\(title) ›"
            let s = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: CommentColor.accent.nsColor])
            let rect = CGRect(x: textX, y: y, width: textW, height: 18)
            l.texts.append(TextItem(string: s, rect: rect))
            if !input.isLoadingMore { l.hits.append((rect, .more(input.root))) }
            y += 22
        }

        if input.composerFor != nil {
            y += 4
            l.composerRect = CGRect(x: textX, y: y, width: textW, height: composerHeight)
            y += composerHeight + 4
        }

        y += 10
        l.height = ceil(y)
        l.lines.append(CGRect(x: inset, y: l.height - 1, width: width - inset * 2, height: 1))
        return l
    }

    // MARK: 一条评论（根或回复）

    private func block(_ c: Comment, input: CommentRowInput, isReply: Bool, x: CGFloat, w: CGFloat, y: inout CGFloat) {
        // 昵称
        let nameFont = NSFont.systemFont(ofSize: isReply ? 12 : 12.5, weight: .medium)
        let name = NSAttributedString(string: c.member.uname, attributes: [.font: nameFont, .foregroundColor: CommentColor.secondary.nsColor])
        let nameRect = CGRect(x: x, y: y, width: w, height: 16)
        texts.append(TextItem(string: name, rect: nameRect))
        if isReply, let mid = Int64(c.member.mid), mid > 0 {
            let nameW = min(ceil(name.size().width), w)
            hits.append((CGRect(x: x, y: y, width: nameW, height: 16), .user(c.member.mid)))
        }
        y += 20

        // 正文
        if !c.content.message.isEmpty {
            let font = NSFont.systemFont(ofSize: isReply ? 13 : 14)
            let attr = Self.messageString(c, font: font, into: &attachments)
            let h = Self.measure(attr, width: w)
            let rect = CGRect(x: x, y: y, width: w, height: h)
            texts.append(TextItem(string: attr, rect: rect))
            messages.append((rect, c.content.message))
            y += h + 6
        }

        // 图片
        let urls = c.content.pictures.compactMap { p -> (Comment.Content.Picture, URL)? in
            Self.secureURL(p.source).map { (p, $0) }
        }
        if !urls.isEmpty {
            let aw = min(320, w)
            if urls.count == 1, let (p, url) = urls.first {
                let h: CGFloat = (p.width > 0 && p.height > 0) ? min(220, max(120, aw * CGFloat(p.height) / CGFloat(p.width))) : 180
                let rect = CGRect(x: x, y: y, width: aw, height: h)
                images.append(ImageItem(url: url, rect: rect, radius: 8, pixelSize: Int(max(aw, h) * 2)))
                hits.append((rect, .picture(url)))
                y += h + 6
            } else {
                let gap: CGFloat = 6
                let cols = max(1, min(3, Int((aw + gap) / 96)))
                let cw = floor((aw - CGFloat(cols - 1) * gap) / CGFloat(cols)), ch = cw * 0.78
                for (i, (_, url)) in urls.enumerated() {
                    let r = CGRect(x: x + CGFloat(i % cols) * (cw + gap), y: y + CGFloat(i / cols) * (ch + gap), width: cw, height: ch)
                    images.append(ImageItem(url: url, rect: r, radius: 8, pixelSize: Int(cw * 2)))
                    hits.append((r, .picture(url)))
                }
                let rows = (urls.count + cols - 1) / cols
                y += CGFloat(rows) * ch + CGFloat(rows - 1) * gap + 6
            }
        }

        // 视频笔记
        if let cvid = c.noteCVID, cvid != "0", !cvid.isEmpty {
            let rect = CGRect(x: x, y: y, width: min(w, 280), height: 44)
            fills.append(FillItem(rect: rect, radius: 9, color: .cardFill))
            symbols.append(SymbolItem(name: "note.text", rect: CGRect(x: rect.minX + 10, y: rect.minY + 13, width: 18, height: 18), color: .accent))
            let title = NSAttributedString(string: input.isLoadingNote ? "正在打开笔记…" : "视频笔记", attributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold), .foregroundColor: CommentColor.label.nsColor])
            let sub = NSAttributedString(string: "点击查看完整笔记", attributes: [
                .font: NSFont.systemFont(ofSize: 10.5), .foregroundColor: CommentColor.secondary.nsColor])
            texts.append(TextItem(string: title, rect: CGRect(x: rect.minX + 36, y: rect.minY + 6, width: rect.width - 46, height: 16)))
            texts.append(TextItem(string: sub, rect: CGRect(x: rect.minX + 36, y: rect.minY + 23, width: rect.width - 46, height: 14)))
            if !input.isLoadingNote { hits.append((rect, .note(cvid: cvid, fallback: c.content.message))) }
            y += 52
        }

        // 时间 · 回复 · 点赞 · 删除
        var cx = x
        let metaFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        func put(_ text: String, color: CommentColor, hit: CommentHit?) {
            let s = NSAttributedString(string: text, attributes: [.font: metaFont, .foregroundColor: color.nsColor])
            let tw = ceil(s.size().width)
            let rect = CGRect(x: cx, y: y, width: tw, height: 18)
            texts.append(TextItem(string: s, rect: rect))
            if let hit { hits.append((rect.insetBy(dx: -4, dy: -3), hit)) }
            cx += tw + 16
        }
        let time = Self.timeText(c)
        if !time.isEmpty { put(time, color: .secondary, hit: nil) }
        let busy = input.working.contains(c.rpid)
        put("回复", color: .secondary, hit: busy ? nil : .reply(c))
        // 点赞：图标 + 数字
        let liked = c.action == 1
        let likeColor: CommentColor = liked ? .accent : .secondary
        let count = c.like > 0 ? Formatters.count(c.like) : ""
        let countAttr = NSAttributedString(string: count, attributes: [.font: metaFont, .foregroundColor: likeColor.nsColor])
        let cw = count.isEmpty ? 0 : ceil(countAttr.size().width)
        let likeRect = CGRect(x: cx, y: y, width: 14 + (count.isEmpty ? 0 : 4 + cw), height: 18)
        symbols.append(SymbolItem(name: liked ? "hand.thumbsup.fill" : "hand.thumbsup",
                                  rect: CGRect(x: cx, y: y + 2, width: 14, height: 14), color: likeColor))
        if !count.isEmpty { texts.append(TextItem(string: countAttr, rect: CGRect(x: cx + 18, y: y, width: cw, height: 18))) }
        if !busy { hits.append((likeRect.insetBy(dx: -4, dy: -3), .like(c))) }
        cx += likeRect.width + 16
        if let mid = input.userMID, c.member.mid == mid { put("删除", color: .secondary, hit: busy ? nil : .delete(c)) }
        y += 18
    }

    // MARK: 工具

    static func measure(_ s: NSAttributedString, width: CGFloat) -> CGFloat {
        ceil(s.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                            options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    }

    /// 正文：`[表情名]` 换成行内图片附件（图取到之前留出同样大小的空位，不会因为图片加载而重排）。
    private static func messageString(_ c: Comment, font: NSFont,
                                      into attachments: inout [(attachment: NSTextAttachment, url: URL, points: CGFloat)]) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 3
        para.lineBreakMode = .byWordWrapping
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: CommentColor.label.nsColor, .paragraphStyle: para]
        let message = c.content.message
        let emotes = c.content.emotes
        guard !emotes.isEmpty, let regex = regex else { return NSAttributedString(string: message, attributes: base) }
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
            let attachment = NSTextAttachment()
            attachment.bounds = CGRect(x: 0, y: -font.pointSize * 0.28, width: points, height: points)
            result.append(NSAttributedString(attachment: attachment))
            attachments.append((attachment, url, points))
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            result.append(NSAttributedString(string: ns.substring(from: cursor), attributes: base))
        }
        result.addAttributes(base, range: NSRange(location: 0, length: result.length))
        return result
    }

    static func secureURL(_ value: String) -> URL? {
        guard !value.isEmpty else { return nil }
        let n = value.hasPrefix("//") ? "https:\(value)" : value.replacingOccurrences(of: "http://", with: "https://")
        return URL(string: n)
    }

    static func timeText(_ c: Comment) -> String {
        if let v = c.replyControl?.timeDescription, !v.isEmpty { return v }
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
