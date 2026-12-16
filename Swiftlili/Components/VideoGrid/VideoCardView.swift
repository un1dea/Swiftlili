import AppKit
import SwiftliliKit

/// 视频卡片。**一个 NSView + 全部用 CALayer / CATextLayer**：没有子视图，
/// 滚动时 AppKit 要遍历的视图树（tracking area、布局）和要重绘的文字框都降到最少。
/// 悬停、封面渐显都是单个图层动画。
final class VideoCardView: NSView {
    private let imageContainer = CALayer()
    private let imageLayer = CALayer()
    private let badgeBackground = CALayer()
    private let badgeText = CATextLayer()
    private let titleLayer = CATextLayer()
    private let creatorLayer = CATextLayer()
    private let statsLayer = CATextLayer()

    private let progressTrack = CALayer()
    private let progressFill = CALayer()
    private var watchedFraction: CGFloat?
    private let skeletonBars = (0..<3).map { _ in CALayer() }
    private var isSkeleton = false

    // 直播标记（封面左上角）：粉色「● 直播」；没开播时是灰色「未开播」。和 iOS 的直播卡保持一致。
    private let liveBackground = CALayer()
    private let liveDot = CALayer()
    private let liveText = CATextLayer()
    private var isLiveCard = false
    private var isLiveOffline = false
    private static let liveFont = NSFont.systemFont(ofSize: 11, weight: .bold)

    private(set) var videoID: String?
    private var imageTask: Task<Void, Never>?
    private var configuredAt: CFTimeInterval = 0
    private(set) var isHovered = false
    private var title = "", creator = "", stats = "", duration = ""
    private var titleLines: CGFloat = 2
    private var measuredWidth: CGFloat = -1

    private static let titleFont = NSFont.systemFont(ofSize: 14, weight: .medium)
    private static let metaFont = NSFont.systemFont(ofSize: 12)
    private static let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never

        imageContainer.masksToBounds = true
        imageContainer.cornerRadius = VideoGridMetrics.thumbnailRadius
        imageContainer.cornerCurve = .continuous
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.masksToBounds = true
        imageContainer.addSublayer(imageLayer)
        progressTrack.backgroundColor = NSColor.white.withAlphaComponent(0.35).cgColor
        progressFill.backgroundColor = NSColor.controlAccentColor.cgColor
        progressTrack.isHidden = true; progressFill.isHidden = true
        imageContainer.addSublayer(progressTrack)
        imageContainer.addSublayer(progressFill)
        layer?.addSublayer(imageContainer)

        badgeBackground.cornerRadius = 4
        badgeBackground.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        layer?.addSublayer(badgeBackground)
        configure(badgeText, font: Self.badgeFont, wrapped: false)
        badgeText.foregroundColor = NSColor.white.cgColor
        layer?.addSublayer(badgeText)

        configure(titleLayer, font: Self.titleFont, wrapped: true)
        configure(creatorLayer, font: Self.metaFont, wrapped: false)
        configure(statsLayer, font: Self.metaFont, wrapped: false)
        for l in [titleLayer, creatorLayer, statsLayer] { layer?.addSublayer(l) }
        for bar in skeletonBars { bar.cornerRadius = 5; bar.isHidden = true; layer?.addSublayer(bar) }
        liveBackground.cornerRadius = 10
        liveBackground.cornerCurve = .continuous
        liveDot.cornerRadius = 2.5
        liveDot.backgroundColor = NSColor.white.cgColor
        liveText.font = Self.liveFont
        liveText.fontSize = Self.liveFont.pointSize
        liveText.foregroundColor = NSColor.white.cgColor
        liveText.alignmentMode = .center
        for l in [liveBackground, liveDot, liveText] { l.isHidden = true; l.actions = noImplicitActions; layer?.addSublayer(l) }
        // 文字图层在提交事务时才真正绘制，此时 `setDisableActions` 已经不生效：复用卡片换内容会出现
        // 新旧文字交叉淡入的"重影"。显式关掉这些属性的隐式动画。
        for l in [badgeText, titleLayer, creatorLayer, statsLayer] { l.actions = noImplicitActions }
        for l in [badgeBackground] + skeletonBars { l.actions = noImplicitActions }
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func configure(_ layer: CATextLayer, font: NSFont, wrapped: Bool) {
        layer.font = font
        layer.fontSize = font.pointSize
        layer.isWrapped = wrapped
        layer.truncationMode = .end
        layer.alignmentMode = .left
        layer.allowsFontSubpixelQuantization = true
    }

    // MARK: Configure

    /// 翻页占位：灰色封面 + 三条灰条，轻轻呼吸（开了"减少动态效果"就不动）。
    func configureSkeleton() {
        imageTask?.cancel(); imageTask = nil
        videoID = nil
        isSkeleton = true
        title = ""; creator = ""; stats = ""; duration = ""
        setImage(nil, animated: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        titleLayer.string = nil; creatorLayer.string = nil; statsLayer.string = nil
        badgeText.isHidden = true; badgeBackground.isHidden = true
        isLiveCard = false
        watchedFraction = nil
        progressTrack.isHidden = true; progressFill.isHidden = true
        for l in [liveBackground, liveDot, liveText] { l.isHidden = true }
        for bar in skeletonBars { bar.isHidden = false }
        CATransaction.commit()
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1; pulse.toValue = 0.45
        pulse.duration = 0.8; pulse.autoreverses = true; pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            ([imageContainer] + skeletonBars).forEach { $0.add(pulse, forKey: "pulse") }
        }
        updateColors()
        needsLayout = true
    }

    private func endSkeleton() {
        guard isSkeleton else { return }
        isSkeleton = false
        for bar in skeletonBars { bar.isHidden = true }
        ([imageContainer] + skeletonBars).forEach { $0.removeAnimation(forKey: "pulse") }
    }

    func configure(with video: Video) {
        endSkeleton()
        videoID = video.id
        title = video.title; creator = video.creator
        stats = video.statsLine; duration = video.duration
        measuredWidth = -1
        configuredAt = CACurrentMediaTime()
        // 封面已在内存缓存里：和标题同一帧直接换上，不经过「空白 → 淡入」，
        // 否则切换列表时每张卡片都会闪一下灰底再淡入（旧封面还会叠在上面）。
        let cached = video.thumbnailURL.flatMap { ImageRepository.shared.cachedImage(for: $0, maximumPixelSize: 720) }
        setImage(cached?.cgImage(forProposedRect: nil, context: nil, hints: nil), animated: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        titleLayer.string = title; creatorLayer.string = creator
        statsLayer.string = stats; badgeText.string = duration
        isLiveCard = video.isLive
        watchedFraction = video.watchedFraction.map { CGFloat($0) }
        progressTrack.isHidden = watchedFraction == nil; progressFill.isHidden = watchedFraction == nil
        isLiveOffline = video.isLive && video.liveOffline
        let showsDuration = !duration.isEmpty && !isLiveCard      // 直播没有时长
        badgeText.isHidden = !showsDuration; badgeBackground.isHidden = !showsDuration
        liveText.string = isLiveOffline ? "未开播" : "直播"
        liveBackground.isHidden = !isLiveCard; liveText.isHidden = !isLiveCard
        liveDot.isHidden = !isLiveCard || isLiveOffline
        liveBackground.backgroundColor = (isLiveOffline ? NSColor.systemGray : NSColor.controlAccentColor).cgColor
        CATransaction.commit()
        needsLayout = true

        imageTask?.cancel()
        guard let url = video.thumbnailURL, cached == nil else { return }
        let id = video.id
        imageTask = Task { [weak self] in
            // 取到封面时已不是同一张卡片（被复用了）就丢掉。
            guard let image = try? await ImageRepository.shared.image(for: url, maximumPixelSize: 720),
                  !Task.isCancelled, let self, self.videoID == id,
                  let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            // 命中内存缓存时封面几乎立刻就到：这时候**不能**做淡入。
            // CATransition 取的是“上一次已渲染的画面”，而此刻上一张卡片的旧封面还在屏上
            // （刚设的 nil 还没来得及提交渲染），淡入就会变成「旧封面 → 新封面」的叠影。
            // 只有真的等了网络（空白已经渲染出来）才淡入。
            let waited = CACurrentMediaTime() - self.configuredAt
            self.setImage(cg, animated: waited > 0.06)
        }
    }

    func recycle() {
        endSkeleton()
        imageTask?.cancel()
        imageTask = nil
        videoID = nil
        setHovered(false, animated: false)
        setImage(nil, animated: false)
    }

    private func setImage(_ image: CGImage?, animated: Bool) {
        imageLayer.removeAnimation(forKey: "fade")
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.18
            imageLayer.add(fade, forKey: "fade")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = image
        CATransaction.commit()
    }

    // MARK: Hover

    func setHovered(_ hovered: Bool, animated: Bool = true) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        let scale: CGFloat = hovered ? 1.05 : 1
        let transform = CATransform3DMakeScale(scale, scale, 1)
        if animated {
            let animation = CABasicAnimation(keyPath: "transform")
            animation.fromValue = imageLayer.presentation()?.transform ?? imageLayer.transform
            animation.toValue = transform
            animation.duration = 0.22
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            imageLayer.add(animation, forKey: "hover")
        }
        imageLayer.transform = transform
        updateTitleColor()
    }

    // MARK: Layout

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let width = bounds.width
        let thumbHeight = ceil(width * 9 / 16)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2

        // 标题实际占几行：只在宽度或文字变了才重新量。
        if width != measuredWidth {
            measuredWidth = width
            let rect = (title as NSString).boundingRect(
                with: NSSize(width: width, height: 100),
                options: [.usesLineFragmentOrigin], attributes: [.font: Self.titleFont])
            titleLines = rect.height > Self.titleFont.boundingRectForFont.height * 1.5 ? 2 : 1
        }
        let titleHeight: CGFloat = titleLines >= 2 ? 36 : 18

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [badgeText, titleLayer, creatorLayer, statsLayer, liveText] { l.contentsScale = scale }
        imageContainer.frame = CGRect(x: 0, y: 0, width: width, height: thumbHeight)
        imageLayer.bounds = CGRect(x: 0, y: 0, width: width, height: thumbHeight)
        imageLayer.position = CGPoint(x: width / 2, y: thumbHeight / 2)

        progressTrack.frame = CGRect(x: 0, y: thumbHeight - 3, width: width, height: 3)
        progressFill.frame = CGRect(x: 0, y: thumbHeight - 3, width: watchedFraction.map { min(width, max(3, width * $0)) } ?? 0, height: 3)
        if isLiveCard {
            // 「圆点 + 文字」作为一个整体在胶囊里水平居中：左右各留 9pt，圆点与文字间隔 5pt。
            let label = isLiveOffline ? "未开播" : "直播"
            let textW = ceil((label as NSString).size(withAttributes: [.font: Self.liveFont]).width)
            let dotW: CGFloat = isLiveOffline ? 0 : 5, gap: CGFloat = isLiveOffline ? 0 : 5
            let pad: CGFloat = 9
            let w = pad * 2 + dotW + gap + textW
            let origin = CGPoint(x: 8, y: 8)
            liveBackground.frame = CGRect(x: origin.x, y: origin.y, width: w, height: 20)
            liveDot.frame = CGRect(x: origin.x + pad, y: origin.y + 7.5, width: 5, height: 5)
            liveText.frame = CGRect(x: origin.x + pad + dotW + gap, y: origin.y + 3, width: textW, height: 15)
        }
        if !duration.isEmpty, !isLiveCard {
            let textSize = (duration as NSString).size(withAttributes: [.font: Self.badgeFont])
            let w = ceil(textSize.width), h = ceil(textSize.height)
            let bg = CGRect(x: width - w - 15, y: thumbHeight - h - 12, width: w + 10, height: h + 4)
            badgeBackground.frame = bg
            badgeText.frame = CGRect(x: bg.minX + 5, y: bg.minY + 2, width: w, height: h)
        }
        var y = thumbHeight + 10
        titleLayer.frame = CGRect(x: 0, y: y, width: width, height: titleHeight)
        y += titleHeight + 3
        creatorLayer.frame = CGRect(x: 0, y: y, width: width, height: 16)
        y += 16
        statsLayer.frame = CGRect(x: 0, y: y, width: width, height: 16)
        if isSkeleton {
            let widths: [CGFloat] = [0.92, 0.62, 0.45]
            var by = thumbHeight + 12
            for (bar, f) in zip(skeletonBars, widths) {
                bar.frame = CGRect(x: 0, y: by, width: floor(width * f), height: 13)
                by += 20
            }
        }
        CATransaction.commit()
    }

    // MARK: Appearance

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            imageContainer.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            for bar in skeletonBars { bar.backgroundColor = NSColor.quaternaryLabelColor.cgColor }
            creatorLayer.foregroundColor = NSColor.secondaryLabelColor.cgColor
            statsLayer.foregroundColor = NSColor.secondaryLabelColor.cgColor
            updateTitleColor()
        }
    }

    private func updateTitleColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            titleLayer.foregroundColor = (isHovered ? NSColor.controlAccentColor : NSColor.labelColor).cgColor
        }
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? {
        isLiveCard ? "\(isLiveOffline ? "未开播" : "直播")，\(title)，\(creator)，\(stats)" : "\(title)，\(creator)，\(stats)，时长 \(duration)"
    }
}

final class VideoGridItem: NSCollectionViewItem {
    var card: VideoCardView { view as! VideoCardView }

    override func loadView() { view = VideoCardView() }

    override func prepareForReuse() {
        super.prepareForReuse()
        card.recycle()
    }
}


/// 卡片 / 行共用的"可悬停、可配置"接口，网格协调器只依赖它。
@MainActor
protocol VideoCellItem: AnyObject {
    func configureCell(_ video: Video)
    func configureSkeleton()
    func setCellHovered(_ hovered: Bool)
}

extension VideoGridItem: VideoCellItem {
    func configureCell(_ video: Video) { card.configure(with: video) }
    func configureSkeleton() { card.configureSkeleton() }
    func setCellHovered(_ hovered: Bool) { card.setHovered(hovered) }
}

/// 紧凑的横向行（相关推荐）：左边 16:9 封面，右边标题 / UP 主 / 播放与时间。
/// 同样是一个 NSView + 图层，整行悬停时底色轻微高亮。
final class VideoRowView: NSView {
    private let cover = CALayer()
    private let coverImage = CALayer()
    private let badgeBackground = CALayer()
    private let badgeText = CATextLayer()
    private let titleLayer = CATextLayer()
    private let creatorLayer = CATextLayer()
    private let statsLayer = CATextLayer()
    private let highlight = CALayer()

    private var videoID: String?
    private var imageTask: Task<Void, Never>?
    private var isHovered = false
    private var title = "", creator = "", stats = "", duration = ""

    private static let titleFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let metaFont = NSFont.systemFont(ofSize: 11.5)
    private static let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        highlight.cornerRadius = 8
        highlight.cornerCurve = .continuous
        layer?.addSublayer(highlight)
        cover.masksToBounds = true
        cover.cornerRadius = 7
        cover.cornerCurve = .continuous
        coverImage.contentsGravity = .resizeAspectFill
        coverImage.masksToBounds = true
        cover.addSublayer(coverImage)
        layer?.addSublayer(cover)
        badgeBackground.cornerRadius = 3
        badgeBackground.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        layer?.addSublayer(badgeBackground)
        for (l, f, wrap) in [(badgeText, Self.badgeFont, false), (titleLayer, Self.titleFont, true),
                             (creatorLayer, Self.metaFont, false), (statsLayer, Self.metaFont, false)] {
            l.font = f; l.fontSize = f.pointSize; l.isWrapped = wrap; l.truncationMode = .end
            l.allowsFontSubpixelQuantization = true
            l.actions = noImplicitActions
            layer?.addSublayer(l)
        }
        highlight.actions = ["position": NSNull(), "bounds": NSNull()]
        badgeText.foregroundColor = NSColor.white.cgColor
        updateColors()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func configure(with video: Video) {
        videoID = video.id
        title = video.title; creator = video.creator
        stats = video.statsLine
        duration = video.duration
        CATransaction.begin(); CATransaction.setDisableActions(true)
        titleLayer.string = title; creatorLayer.string = creator; statsLayer.string = stats
        badgeText.string = duration
        badgeText.isHidden = duration.isEmpty; badgeBackground.isHidden = duration.isEmpty
        coverImage.contents = nil
        CATransaction.commit()
        needsLayout = true
        imageTask?.cancel()
        guard let url = video.thumbnailURL else { return }
        let id = video.id
        imageTask = Task { [weak self] in
            guard let image = try? await ImageRepository.shared.image(for: url, maximumPixelSize: 320),
                  !Task.isCancelled, let self, self.videoID == id,
                  let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            self.coverImage.contents = cg
            CATransaction.commit()
        }
    }

    func recycle() {
        imageTask?.cancel(); imageTask = nil; videoID = nil
        setHovered(false)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        coverImage.contents = nil
        CATransaction.commit()
    }

    func setHovered(_ hovered: Bool) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        updateColors()
    }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let pad: CGFloat = 8
        let coverW = VideoRowMetrics.coverWidth, coverH = ceil(coverW * 9 / 16)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for l in [badgeText, titleLayer, creatorLayer, statsLayer] { l.contentsScale = scale }
        highlight.frame = bounds
        cover.frame = CGRect(x: pad, y: pad, width: coverW, height: coverH)
        coverImage.frame = cover.bounds
        if !duration.isEmpty {
            let size = (duration as NSString).size(withAttributes: [.font: Self.badgeFont])
            let w = ceil(size.width), h = ceil(size.height)
            let bg = CGRect(x: cover.frame.maxX - w - 11, y: cover.frame.maxY - h - 8, width: w + 8, height: h + 3)
            badgeBackground.frame = bg
            badgeText.frame = CGRect(x: bg.minX + 4, y: bg.minY + 1.5, width: w, height: h)
        }
        let textX = pad + coverW + 10
        let textW = max(bounds.width - textX - pad, 20)
        titleLayer.frame = CGRect(x: textX, y: pad, width: textW, height: 34)
        creatorLayer.frame = CGRect(x: textX, y: pad + 38, width: textW, height: 15)
        statsLayer.frame = CGRect(x: textX, y: pad + 54, width: textW, height: 15)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance(); updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            highlight.backgroundColor = isHovered ? NSColor.labelColor.withAlphaComponent(0.07).cgColor : NSColor.clear.cgColor
            cover.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            titleLayer.foregroundColor = NSColor.labelColor.cgColor
            creatorLayer.foregroundColor = NSColor.secondaryLabelColor.cgColor
            statsLayer.foregroundColor = NSColor.secondaryLabelColor.cgColor
            CATransaction.commit()
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { "\(title)，\(creator)，\(stats)，时长 \(duration)" }
}

final class VideoRowItem: NSCollectionViewItem, VideoCellItem {
    var row: VideoRowView { view as! VideoRowView }
    override func loadView() { view = VideoRowView() }
    override func prepareForReuse() { super.prepareForReuse(); row.recycle() }
    func configureCell(_ video: Video) { row.configure(with: video) }
    func configureSkeleton() {}
    func setCellHovered(_ hovered: Bool) { row.setHovered(hovered) }
}


/// 关掉文字 / 背景图层的隐式动画（内容、位置、尺寸、显隐、颜色）。
@MainActor private let noImplicitActions: [String: CAAction] = [
    "contents": NSNull(), "string": NSNull(), "position": NSNull(), "bounds": NSNull(),
    "frame": NSNull(), "hidden": NSNull(), "foregroundColor": NSNull(), "backgroundColor": NSNull(),
]
