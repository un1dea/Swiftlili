import AppKit
import SwiftUI
import SwiftliliKit

struct LiveChatRow: Identifiable, Equatable {
    let item: LiveChatModel.Item
    let giftIcon: URL?
    var id: Int { item.id }
}

/// 一条直播消息。排版一次算好（`LiveChatLayout`），内容在 `draw(_:)` 里一次画完，没有子视图。
final class LiveChatRowView: RowCellView, RowListCell {
    private var row: LiveChatRow?
    private var content: LiveChatLayout?
    private var tasks: [Task<Void, Never>] = []

    static func height(of item: LiveChatRow, width: CGFloat) -> CGFloat { LiveChatLayout(item, width: width).height }

    required init(frame: NSRect) {
        super.init(frame: frame)
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ item: LiveChatRow) {
        row = item
        content = nil
        setAccessibilityLabel(Self.spoken(item.item.kind))
        needsLayout = true
    }

    override func recycle() {
        super.recycle()
        tasks.forEach { $0.cancel() }
        tasks = []
        row = nil
        content = nil
    }

    override func layout() {
        super.layout()
        guard let row, bounds.width > 0, content?.width != bounds.width else { return }
        let layout = LiveChatLayout(row, width: bounds.width)
        content = layout
        needsDisplay = true
        load(layout)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private func load(_ layout: LiveChatLayout) {
        tasks.forEach { $0.cancel() }
        tasks = layout.images.compactMap { spec in
            if let hit = ImageRepository.shared.cachedImage(for: spec.url, maximumPixelSize: spec.pixels) {
                spec.apply(hit)
                return nil
            }
            return Task { [weak self] in
                guard let image = try? await ImageRepository.shared.image(for: spec.url, maximumPixelSize: spec.pixels),
                      !Task.isCancelled, let self, self.content === layout else { return }
                spec.apply(image)
                self.needsDisplay = true
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) { content?.draw() }

    private static func spoken(_ kind: LiveChatModel.Kind) -> String {
        switch kind {
        case .danmaku(let m): return "\(m.userName)：\(m.text)"
        case .gift(let g): return "\(g.userName) 送出 \(g.giftName) \(g.count) 个"
        case .superChat(let s): return "\(s.userName) 醒目留言 \(s.price) 元：\(s.text)"
        case .enter(let name): return "\(name) 进入直播间"
        case .follow(let name): return "\(name) 关注了主播"
        case .guardBuy(let name, let gift): return "\(name) 开通了\(gift)"
        case .system(let text): return text
        }
    }
}

/// 一条消息在给定宽度下的排版结果。颜色用动态色，绘制时才解析，深浅色切换后重画即可。
@MainActor
final class LiveChatLayout {
    /// 要异步取的一张图：画在 `rect` 里，或塞进文字里的表情。
    final class ImageSpec {
        let url: URL, pixels: Int, rect: NSRect, isCircle: Bool, radius: CGFloat
        private let attachment: NSTextAttachment?
        private(set) var image: NSImage?

        init(url: URL, pixels: Int, rect: NSRect = .zero, isCircle: Bool = false, radius: CGFloat = 0, attachment: NSTextAttachment? = nil) {
            self.url = url; self.pixels = pixels; self.rect = rect
            self.isCircle = isCircle; self.radius = radius; self.attachment = attachment
        }
        func apply(_ image: NSImage) {
            self.image = image
            attachment?.image = image
        }
    }

    let width: CGFloat
    private(set) var height: CGFloat = 0
    private(set) var images: [ImageSpec] = []
    private var steps: [() -> Void] = []

    private static let pink = NSColor(Color.biliPink)
    private static let blue = NSColor(srgbRed: 0.2, green: 0.45, blue: 0.9, alpha: 1)
    private static let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]

    init(_ row: LiveChatRow, width: CGFloat) {
        self.width = width
        switch row.item.kind {
        case .danmaku(let m): danmaku(m)
        case .gift(let g): gift(g, icon: row.giftIcon)
        case .superChat(let s): superChat(s)
        // 进场 / 关注是背景噪音：单行、更小、更淡。
        case .enter(let name):
            note("arrow.right.circle", "\(name) 进入直播间", .secondaryLabelColor.withAlphaComponent(0.42), .regular, padding: 2)
        case .follow(let name):
            note("heart.fill", "\(name) 关注了主播", Self.pink, .medium, padding: 3)
        case .guardBuy(let name, let gift): guardBuy("\(name) 开通了\(gift)")
        case .system(let text): system(text)
        }
    }

    func draw() { steps.forEach { $0() } }

    // MARK: 各类消息

    /// 第一行徽章 + 昵称，第二行内容。
    private func danmaku(_ m: LiveDanmakuMessage) {
        var x: CGFloat = 4
        var y: CGFloat = 5
        let level = m.userLevel > 0 ? string("UL\(m.userLevel)", 9.5, .bold, .secondaryLabelColor) : nil
        let levelWidth = level.map { ceil($0.size().width) + 10 } ?? 0
        if let medal = m.medal { x += self.medal(medal, x: x, y: y) + 5 }
        let name = string(m.userName, 11.5, .medium, .secondaryLabelColor, truncates: true)
        let nameWidth = min(ceil(name.size().width) + 1, max(width - 4 - x - (level == nil ? 0 : levelWidth + 5), 20))
        text(name, NSRect(x: x, y: y, width: nameWidth, height: 15))
        x += nameWidth + 5
        if let level {
            fill(NSRect(x: x, y: y, width: levelWidth, height: 15), radius: 4, [NSColor.labelColor.withAlphaComponent(0.055)])
            text(level, NSRect(x: x + 5, y: y + 1.5, width: levelWidth - 5, height: 12))
        }
        y += 18
        if m.stickerURL == nil || !m.text.isEmpty {
            y += flow(inline(m), x: 4, y: y, width: width - 8)
            if m.stickerURL != nil { y += 3 }
        }
        if let sticker = m.stickerURL {
            image(sticker, 240, NSRect(x: 4, y: y, width: 72, height: 72), radius: 8)
            y += 72
        }
        height = y + 5
    }

    private func gift(_ g: LiveGiftMessage, icon: URL?) {
        let card = NSRect(x: 0, y: 4, width: width, height: 46)
        fill(card, radius: 12, [Self.pink.withAlphaComponent(0.14), Self.pink.withAlphaComponent(0.05)], stroke: Self.pink.withAlphaComponent(0.2))
        let face = NSRect(x: 10, y: card.midY - 13, width: 26, height: 26)
        fill(face, radius: 13, [.quaternaryLabelColor])
        if let url = g.faceURL { image(url, 64, face, isCircle: true) }
        let count = string("×\(g.count)", 13, .bold, Self.pink, digits: true)
        var right = width - 10 - ceil(count.size().width)
        text(count, NSRect(x: right, y: card.midY - 8, width: width - 10 - right + 1, height: 17))
        if let icon {
            right -= 37
            image(icon, 96, NSRect(x: right, y: card.midY - 14, width: 28, height: 28))
        }
        let textWidth = max(right - 9 - 45, 20)
        text(string(g.userName, 12, .semibold, .labelColor, truncates: true), NSRect(x: 45, y: card.midY - 15, width: textWidth, height: 15))
        text(string("送出 \(g.giftName)", 11, .regular, .secondaryLabelColor, truncates: true), NSRect(x: 45, y: card.midY + 1, width: textWidth, height: 14))
        height = 54
    }

    private func superChat(_ s: LiveSuperChatMessage) {
        let body = string(s.text, 12.5, .regular, .white)
        let bodyHeight = measure(body, width - 24)
        let card = NSRect(x: 0, y: 5, width: width, height: bodyHeight + 39)
        fill(card, radius: 12, [NSColor(srgbRed: 0.22, green: 0.47, blue: 0.85, alpha: 1), NSColor(srgbRed: 0.27, green: 0.38, blue: 0.58, alpha: 1)], angle: 45)
        symbol("yensign.circle.fill", 12, .regular, .white, NSRect(x: 12, y: 14, width: 15, height: 15))
        let price = string("¥\(s.price)", 12, .bold, .white, digits: true)
        let priceWidth = ceil(price.size().width) + 1
        text(price, NSRect(x: width - 12 - priceWidth, y: 14, width: priceWidth, height: 15))
        let name = string(s.userName, 12, .semibold, .white, truncates: true)
        let medalWidth = s.medal.map { Self.medalWidth($0) + 6 } ?? 0
        let nameWidth = min(ceil(name.size().width) + 1, max(width - 12 - priceWidth - 10 - 33 - medalWidth, 20))
        text(name, NSRect(x: 33, y: 14, width: nameWidth, height: 15))
        if let medal = s.medal { _ = self.medal(medal, x: 33 + nameWidth + 6, y: 14) }
        text(body, NSRect(x: 12, y: 35, width: width - 24, height: bodyHeight))
        height = card.maxY + 5
    }

    private func note(_ icon: String, _ value: String, _ color: NSColor, _ weight: NSFont.Weight, padding: CGFloat) {
        symbol(icon, 9.5, .regular, color, NSRect(x: 4, y: padding + 1, width: 12, height: 12))
        text(string(value, 11, weight, color, truncates: true), NSRect(x: 21, y: padding, width: width - 25, height: 14))
        height = 14 + padding * 2
    }

    private func guardBuy(_ value: String) {
        let label = string(value, 12, .semibold, Self.blue)
        let textHeight = min(measure(label, width - 46), 30)
        let card = NSRect(x: 0, y: 4, width: width, height: textHeight + 16)
        fill(card, radius: 12, [Self.blue.withAlphaComponent(0.10)])
        symbol("shield.lefthalf.filled", 12, .semibold, Self.blue, NSRect(x: 12, y: card.midY - 8, width: 15, height: 16))
        text(label, NSRect(x: 34, y: 12, width: width - 46, height: textHeight))
        height = card.maxY + 4
    }

    private func system(_ value: String) {
        let label = string(value, 11, .medium, .secondaryLabelColor, truncates: true)
        let labelWidth = min(ceil(label.size().width) + 1, width - 24)
        let x = (width - labelWidth - 24) / 2
        fill(NSRect(x: x, y: 6, width: labelWidth + 24, height: 24), radius: 12, [NSColor.labelColor.withAlphaComponent(0.055)])
        text(label, NSRect(x: x + 12, y: 11, width: labelWidth, height: 14))
        height = 36
    }

    // MARK: 文字

    private func string(_ value: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor,
                        truncates: Bool = false, digits: Bool = false) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = truncates ? .byTruncatingTail : .byWordWrapping
        return NSAttributedString(string: value, attributes: [
            .font: digits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color, .paragraphStyle: paragraph
        ])
    }

    private static let placeholder = try? NSRegularExpression(pattern: "\\[[^\\[\\]]+\\]")

    /// 弹幕正文，里面的 `[表情]` 换成图片。图片没到之前位置先留好，到了只重画，行高不变。
    private func inline(_ m: LiveDanmakuMessage) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        let result = NSMutableAttributedString(string: m.text, attributes: [
            .font: NSFont.systemFont(ofSize: 13.5), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph
        ])
        guard !m.emotes.isEmpty, let regex = Self.placeholder else { return result }
        let source = m.text as NSString
        for match in regex.matches(in: m.text, range: NSRange(location: 0, length: source.length)).reversed() {
            guard let url = m.emotes[source.substring(with: match.range)] else { continue }
            let attachment = NSTextAttachment()
            attachment.image = NSImage(size: NSSize(width: 20, height: 20))
            attachment.bounds = NSRect(x: 0, y: -4, width: 20, height: 20)
            let piece = NSMutableAttributedString(attachment: attachment)
            piece.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: piece.length))
            result.replaceCharacters(in: match.range, with: piece)
            images.append(ImageSpec(url: url, pixels: 72, attachment: attachment))
        }
        return result
    }

    private func measure(_ value: NSAttributedString, _ width: CGFloat) -> CGFloat {
        ceil(value.boundingRect(with: NSSize(width: max(width, 20), height: .greatestFiniteMagnitude), options: Self.options).height)
    }

    private func flow(_ value: NSAttributedString, x: CGFloat, y: CGFloat, width: CGFloat) -> CGFloat {
        let height = measure(value, width)
        text(value, NSRect(x: x, y: y, width: width, height: height))
        return height
    }

    // MARK: 绘制步骤

    private func text(_ value: NSAttributedString, _ rect: NSRect) {
        steps.append { value.draw(with: rect, options: Self.options) }
    }

    private func fill(_ rect: NSRect, radius: CGFloat, _ colors: [NSColor], angle: CGFloat = 0, stroke: NSColor? = nil) {
        steps.append {
            let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            if colors.count > 1 { NSGradient(colors: colors)?.draw(in: path, angle: angle) } else { colors[0].setFill(); path.fill() }
            if let stroke {
                let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), xRadius: radius, yRadius: radius)
                border.lineWidth = 0.5
                stroke.setStroke()
                border.stroke()
            }
        }
    }

    private func image(_ url: URL, _ pixels: Int, _ rect: NSRect, isCircle: Bool = false, radius: CGFloat = 0) {
        let spec = ImageSpec(url: url, pixels: pixels, rect: rect, isCircle: isCircle, radius: radius)
        images.append(spec)
        steps.append {
            guard let image = spec.image, image.size.width > 0, image.size.height > 0 else { return }
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            let corner = isCircle ? rect.width / 2 : radius
            if corner > 0 { NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner).addClip() }
            // 头像铺满，其余等比放进框里、靠左。
            let ratios = (rect.width / image.size.width, rect.height / image.size.height)
            let scale = isCircle ? max(ratios.0, ratios.1) : min(ratios.0, ratios.1)
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            let x = isCircle ? rect.midX - size.width / 2 : rect.minX
            image.draw(in: NSRect(x: x, y: rect.midY - size.height / 2, width: size.width, height: size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    private func symbol(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor, _ rect: NSRect) {
        steps.append {
            let config = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
            guard let glyph = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
            // 整体染成一个颜色，镂空的部分（¥）保持镂空。
            let image = NSImage(size: glyph.size, flipped: false) { bounds in
                glyph.draw(in: bounds)
                color.set()
                bounds.fill(using: .sourceAtop)
                return true
            }
            let origin = NSPoint(x: rect.midX - image.size.width / 2, y: rect.midY - image.size.height / 2)
            image.draw(in: NSRect(origin: origin, size: image.size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    // MARK: 粉丝牌

    private static let medalFont: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9.5, weight: .bold)]
    private static func medalWidth(_ medal: LiveMedal) -> CGFloat {
        ceil((medal.name as NSString).size(withAttributes: medalFont).width) + 8
            + ceil(("\(medal.level)" as NSString).size(withAttributes: medalFont).width) + 6
    }

    /// 「牌子名 等级」，底色取自牌子的颜色。返回宽度。
    private func medal(_ medal: LiveMedal, x: CGFloat, y: CGFloat) -> CGFloat {
        let color = NSColor(srgbRed: CGFloat((medal.color >> 16) & 0xFF) / 255, green: CGFloat((medal.color >> 8) & 0xFF) / 255,
                            blue: CGFloat(medal.color & 0xFF) / 255, alpha: 1)
        let total = Self.medalWidth(medal)
        let levelWidth = ceil(("\(medal.level)" as NSString).size(withAttributes: Self.medalFont).width) + 6
        let rect = NSRect(x: x, y: y, width: total, height: 15)
        fill(rect, radius: 4, [color])
        steps.append {
            // 等级那一格是浅底，留出 1pt 牌子颜色的边。
            NSColor.white.withAlphaComponent(0.9).setFill()
            NSBezierPath(roundedRect: NSRect(x: rect.maxX - levelWidth, y: y + 1, width: levelWidth - 1, height: 13), xRadius: 3, yRadius: 3).fill()
        }
        text(string(medal.name, 9.5, .bold, .white), NSRect(x: x + 4, y: y + 1.5, width: total - levelWidth - 3, height: 12))
        text(string("\(medal.level)", 9.5, .bold, color), NSRect(x: rect.maxX - levelWidth + 3, y: y + 1.5, width: levelWidth, height: 12))
        return total
    }
}
