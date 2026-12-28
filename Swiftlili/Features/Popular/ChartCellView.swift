import AppKit
import SwiftliliKit

/// 榜单的单元格。和 `VideoCardView` 同一套做法：**一个 NSView + 全部用 CALayer / CATextLayer**，没有子视图，
/// 也不挂跟踪区（悬停、点击、菜单都在集合视图上统一处理），否则滚动时大半时间花在重建跟踪区上。
/// 压在封面上的东西都在 `coverGroup` 里，悬停时跟着封面一起放大。
final class ChartCellView: NSView {
    enum Look { case podiumFirst, podium, banner, feature, quote, row }

    private let background = CALayer()
    private let coverGroup = CALayer()
    private let restShadow = CoverShadowLayer(radius: 10)
    private let picture = CALayer()
    private let edge = CALayer()
    private let scrim = CoverScrimLayer(radius: 10)
    private let play = CALayer()
    /// 入站必刷的理由条。
    private let reason = CALayer()
    private let rankText = CATextLayer()
    private let trendText = CATextLayer()
    private let headline = CATextLayer()
    private let caption = CATextLayer()
    private let subtitle = CATextLayer()
    private let detail = CATextLayer()
    private let detail2 = CATextLayer()
    private var texts: [CATextLayer] { [rankText, trendText, headline, caption, subtitle, detail, detail2] }

    private var entry = ChartEntry.placeholder(0)
    private var look = Look.row
    private var thumbnail = CGSize(width: 96, height: 54)
    private var open: () -> Void = {}
    private var imageTask: Task<Void, Never>?
    private var imageURL: URL?
    private var luma: ImageLuma?
    private var hovered = false
    private var bars: [CALayer] = []

    override var isFlipped: Bool { true }

    private static let playImage: CGImage? = {
        let symbol = NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 34, weight: .regular))
        guard let symbol else { return nil }
        let image = NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect)
            NSColor.white.set(); rect.fill(using: .sourceAtop)
            return true
        }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false
        layer?.masksToBounds = false
        for l in [picture, edge] { l.cornerCurve = .continuous }
        picture.masksToBounds = true
        picture.contentsGravity = .resizeAspectFill
        edge.borderWidth = 0.5
        background.cornerRadius = 12; background.cornerCurve = .continuous
        reason.cornerRadius = 6; reason.cornerCurve = .continuous
        play.contents = Self.playImage
        play.contentsGravity = .resizeAspect
        for l in [background, coverGroup, reason] { layer?.addSublayer(l) }
        for l in [restShadow, picture, scrim, edge, play] as [CALayer] { coverGroup.addSublayer(l) }
        for t in texts {
            t.truncationMode = .end
            t.allowsFontSubpixelQuantization = true
        }
        for l in [background, coverGroup, picture, edge, play, reason] + texts { l.actions = noImplicitActions }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// 名次、标题这些字是压在封面上还是在封面下面 / 旁边。
    private var isOverlay: Bool { look == .podium || look == .podiumFirst }

    func configure(_ entry: ChartEntry, look: Look, thumbnail: CGSize, open: @escaping () -> Void) {
        self.entry = entry
        self.look = look
        self.thumbnail = thumbnail
        self.open = open
        setHovered(false, animated: false)

        // 压在封面上的字放进封面组，跟着一起放大。
        let onCover: [CATextLayer] = isOverlay ? [rankText, headline, subtitle] : look == .feature ? [subtitle, detail] : []
        for t in texts {
            let parent = onCover.contains(t) ? coverGroup : layer
            if t.superlayer !== parent { t.removeFromSuperlayer(); parent?.addSublayer(t) }
        }
        setAccessibilityLabel([entry.rank > 0 ? "\(entry.rank)" : "", entry.headline, entry.caption, entry.subtitle, entry.detail, entry.detail2]
            .filter { !$0.isEmpty }.joined(separator: "，"))
        updateText()
        load(look == .row || look == .banner ? entry.thumbnail ?? entry.image : entry.image)
        needsLayout = true
    }

    // MARK: 文字

    private var trendString: String {
        switch entry.trend {
        case .up(let n): "▲\(n)"
        case .down(let n): "▼\(n)"
        case .new: "新"
        case .same: "—"
        case nil: ""
        }
    }

    private func font(of text: CATextLayer) -> NSFont {
        let top = entry.rank > 0 && entry.rank <= 3
        switch text {
        case rankText:
            let size: CGFloat = look == .podiumFirst ? 44 : look == .podium ? 28 : look == .banner ? 40 : top ? 20 : 15
            return .monospacedDigitSystemFont(ofSize: size, weight: .bold)
        case trendText: return .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        case headline:
            if look == .feature { return VideoCardView.titleFont }
            let size: CGFloat = switch look { case .podiumFirst: 20; case .podium: 13; case .banner: 22; case .quote: 16; default: 13.5 }
            return .systemFont(ofSize: size, weight: .semibold)
        case caption: return look == .feature ? .systemFont(ofSize: 11.5, weight: .semibold) : .systemFont(ofSize: 12.5)
        case subtitle: return .systemFont(ofSize: look == .banner ? 13 : 11.5)
        default: return .monospacedDigitSystemFont(ofSize: look == .banner ? 13 : 11.5, weight: .medium)
        }
    }

    private func color(of text: CATextLayer) -> NSColor {
        let top = entry.rank > 0 && entry.rank <= 3
        let onPicture = isOverlay || look == .banner
        let white = NSColor.white, soft = NSColor.white.withAlphaComponent(0.85)
        switch text {
        case rankText: return onPicture ? white : top ? CoverStyle.accentTag : .secondaryLabelColor
        case trendText:
            switch entry.trend {
            case .up, .new: return CoverStyle.accentTag
            default: return .tertiaryLabelColor
            }
        case headline: return hovered ? CoverStyle.accentTag : onPicture ? white : .labelColor
        case caption: return look == .feature ? CoverStyle.accentTag : .labelColor
        case subtitle: return onPicture || look == .feature ? soft : .secondaryLabelColor
        case detail: return look == .feature ? white : onPicture ? soft : .secondaryLabelColor
        default: return onPicture ? soft : .tertiaryLabelColor
        }
    }

    private func string(of text: CATextLayer) -> String {
        switch text {
        case rankText: look == .feature || look == .quote || entry.rank == 0 ? "" : "\(entry.rank)"
        case trendText: look == .row || look == .banner ? trendString : ""
        case headline: entry.headline
        case caption: look == .quote || look == .feature ? entry.caption : ""
        case subtitle: entry.subtitle
        case detail: entry.detail
        default: entry.detail2
        }
    }

    private func updateText() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for t in texts {
            let font = font(of: t)
            t.font = font
            t.fontSize = font.pointSize
            t.string = string(of: t)
            t.isWrapped = t === headline && (look == .quote || look == .feature)
            t.alignmentMode = t === trendText || t === rankText && look == .row ? .center
                : (t === detail || t === detail2) && (look == .row || look == .feature) ? .right : .left
        }
        CATransaction.commit()
        updateColors()
    }

    private func updateColors() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for t in texts { t.foregroundColor = color(of: t).cgColor }
            picture.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            edge.borderColor = CoverStyle.edge.cgColor
            reason.backgroundColor = CoverStyle.accentTag.withAlphaComponent(0.12).cgColor
            // 横幅的底取封面主色（压暗，白字读得清）。
            background.backgroundColor = look == .banner && !entry.isPlaceholder ? CoverStyle.tag(luma).cgColor : nil
            for bar in bars { bar.backgroundColor = NSColor.labelColor.withAlphaComponent(0.09).cgColor }
        }
        // 深色背景上看不见投影，也不必合成它。
        restShadow.isHidden = !isOverlay && look != .feature || picture.contents == nil
            || effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    // MARK: 悬停

    /// 和视频卡片一致：只放大封面这一组，标题变粉。
    func setHovered(_ on: Bool, animated: Bool = true) {
        guard on != hovered, !on || !entry.isPlaceholder else { return }
        hovered = on
        // 特大的那张按同样比例会压到旁边的图，和首页的大卡片一样收一档。
        coverGroup.setCoverZoomed(on, animated: animated, scale: look == .podiumFirst ? 1.03 : CoverStyle.hoverScale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance { headline.foregroundColor = color(of: headline).cgColor }
        CATransaction.commit()
    }

    // MARK: 布局

    private func width(of text: CATextLayer) -> CGFloat {
        let string = text.string as? String ?? ""
        return string.isEmpty ? 0 : ceil((string as NSString).size(withAttributes: [.font: font(of: text)]).width) + 2
    }

    private func lineHeight(_ text: CATextLayer) -> CGFloat {
        let font = font(of: text)
        return ceil(font.ascender - font.descender + font.leading) + 1
    }

    private func place(_ text: CATextLayer, x: CGFloat, y: CGFloat, width: CGFloat, lines: CGFloat = 1) {
        text.frame = CGRect(x: x, y: y, width: max(width, 0), height: lineHeight(text) * lines)
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for t in texts { t.contentsScale = scale }
        play.contentsScale = scale
        for t in texts { t.frame = .zero }
        reason.frame = .zero
        var frame = CGRect.zero
        switch look {
        case .podiumFirst, .podium:
            frame = bounds
            let pad: CGFloat = look == .podiumFirst ? 16 : 10
            place(rankText, x: pad, y: pad - 4, width: 80)
            place(subtitle, x: pad, y: h - pad - lineHeight(subtitle), width: w - pad * 2)
            place(headline, x: pad, y: subtitle.frame.minY - lineHeight(headline) - 4, width: w - pad * 2)
        case .banner:
            frame = CGRect(x: 16, y: 16, width: h - 32, height: h - 32)
            let x = frame.maxX + 20, width = w - x - 80
            place(rankText, x: x, y: 18, width: 70)
            place(trendText, x: x + self.width(of: rankText) + 6, y: 40, width: 40)
            place(headline, x: x, y: 74, width: width)
            place(subtitle, x: x, y: 108, width: width)
            place(detail, x: x, y: 132, width: width)
        case .feature:
            // 封面上左下是作者和年份、右下是时长；下面是理由条，再下面是标题。
            frame = CGRect(x: 0, y: 0, width: w, height: (w * 9 / 16).rounded(.up))
            let durationWidth = self.width(of: detail)
            place(detail, x: w - durationWidth - CoverStyle.inset, y: frame.maxY - 22, width: durationWidth)
            place(subtitle, x: CoverStyle.inset, y: frame.maxY - 22, width: w - durationWidth - CoverStyle.inset * 3)
            var y = frame.maxY + 8
            if !entry.caption.isEmpty {
                let width = min(self.width(of: caption), w - 16)
                reason.frame = CGRect(x: 0, y: y, width: width + 16, height: ChartMetrics.reasonHeight)
                place(caption, x: 8, y: y + (ChartMetrics.reasonHeight - lineHeight(caption)) / 2, width: width)
                y += ChartMetrics.reasonHeight + 7
            }
            place(headline, x: 0, y: y, width: w, lines: 2)
        case .quote:
            let height = h - 16
            frame = CGRect(x: 8, y: 8, width: (height * 16 / 9).rounded(), height: height)
            let x = frame.maxX + 14, width = w - x - 10
            let lines: CGFloat = self.width(of: headline) > width ? 2 : 1
            place(headline, x: x, y: 10, width: width, lines: lines)
            place(caption, x: x, y: h - 46, width: width)
            place(subtitle, x: x, y: h - 27, width: width)
        case .row:
            var x: CGFloat = 4
            if entry.rank > 0 {
                place(rankText, x: x, y: (h - lineHeight(rankText)) / 2, width: 36)
                x += 38
            }
            if entry.trend != nil {
                place(trendText, x: x - 2, y: (h - lineHeight(trendText)) / 2, width: 38)
                x += 40
            }
            frame = CGRect(x: x, y: (h - thumbnail.height) / 2, width: thumbnail.width, height: thumbnail.height)
            x = frame.maxX + 12
            let trailing = min(max(self.width(of: detail), self.width(of: detail2)) + 4, 120)
            let width = w - x - trailing - 20
            place(headline, x: x, y: h / 2 - 19, width: width)
            place(subtitle, x: x, y: h / 2 + 3, width: width)
            place(detail, x: w - trailing - 10, y: entry.detail2.isEmpty ? h / 2 - 8 : h / 2 - 17, width: trailing)
            place(detail2, x: w - trailing - 10, y: h / 2 + 3, width: trailing)
        }
        background.frame = bounds
        // 放大时不能设 frame，用 bounds + 中心点。
        coverGroup.bounds = CGRect(origin: .zero, size: frame.size)
        coverGroup.position = CGPoint(x: frame.midX, y: frame.midY)
        let radius: CGFloat = look == .row ? 6 : 10
        for l in [picture, edge] { l.cornerRadius = radius; l.frame = coverGroup.bounds }
        scrim.cornerRadius = radius
        scrim.frame = CGRect(x: 0, y: frame.height * 0.3, width: frame.width, height: frame.height * 0.7)
        scrim.isHidden = !isOverlay && look != .feature || entry.isPlaceholder
        restShadow.place(under: coverGroup.bounds)
        play.isHidden = look != .banner || entry.isPlaceholder
        play.frame = .zero
        // 横幅的播放标记在封面组外面的右侧，位置用本视图坐标换算。
        if look == .banner { play.frame = CGRect(x: w - 64 - frame.minX, y: (h - 40) / 2 - frame.minY, width: 40, height: 40) }
        updateBars()
    }

    /// 翻页占位：封面灰块加两条灰条。
    private func updateBars() {
        bars.forEach { $0.removeFromSuperlayer() }
        bars = []
        guard entry.isPlaceholder else { return }
        let x = coverGroup.frame.maxX + 12
        for (y, width) in [(bounds.height / 2 - 14, CGFloat(220)), (bounds.height / 2 + 6, CGFloat(140))] {
            let bar = CALayer()
            bar.actions = noImplicitActions
            bar.frame = CGRect(x: x, y: y, width: min(width, max(bounds.width - x - 20, 0)), height: 10)
            bar.cornerRadius = 5
            layer?.addSublayer(bar)
            bars.append(bar)
        }
        updateColors()
    }

    // MARK: 图片

    private func load(_ url: URL?) {
        guard url != imageURL || picture.contents == nil else { return updateColors() }
        imageTask?.cancel()
        imageURL = url
        show(nil)
        guard let url else { return }
        let size = look == .row || look == .banner ? 320 : look == .podiumFirst ? 960 : 720
        if let cached = ImageRepository.shared.cachedImage(for: url, maximumPixelSize: size) { show(cached); return }
        imageTask = Task { @MainActor [weak self] in
            let image = try? await ImageRepository.shared.image(for: url, maximumPixelSize: size)
            guard !Task.isCancelled, self?.imageURL == url else { return }
            self?.show(image)
        }
    }

    private func show(_ image: NSImage?) {
        luma = image?.luma
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        scrim.tint(luma)
        CATransaction.commit()
        updateColors()
    }

    override func accessibilityPerformPress() -> Bool { open(); return true }
}
