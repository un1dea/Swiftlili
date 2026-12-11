import AppKit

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

    private(set) var videoID: String?
    private var imageTask: Task<Void, Never>?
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

    func configure(with video: Video) {
        videoID = video.id
        title = video.title; creator = video.creator
        stats = [video.views, video.published].filter { !$0.isEmpty }.joined(separator: " · "); duration = video.duration
        measuredWidth = -1
        setImage(nil, animated: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        titleLayer.string = title; creatorLayer.string = creator
        statsLayer.string = stats; badgeText.string = duration
        badgeText.isHidden = duration.isEmpty; badgeBackground.isHidden = duration.isEmpty
        CATransaction.commit()
        needsLayout = true

        imageTask?.cancel()
        guard let url = video.thumbnailURL else { return }
        let id = video.id
        imageTask = Task { [weak self] in
            // 取到封面时已不是同一张卡片（被复用了）就丢掉。
            guard let image = try? await ImageRepository.shared.image(for: url, maximumPixelSize: 720),
                  !Task.isCancelled, let self, self.videoID == id,
                  let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            self.setImage(cg, animated: true)
        }
    }

    func recycle() {
        imageTask?.cancel()
        imageTask = nil
        videoID = nil
        setHovered(false, animated: false)
        setImage(nil, animated: false)
    }

    private func setImage(_ image: CGImage?, animated: Bool) {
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
        for l in [badgeText, titleLayer, creatorLayer, statsLayer] { l.contentsScale = scale }
        imageContainer.frame = CGRect(x: 0, y: 0, width: width, height: thumbHeight)
        imageLayer.bounds = CGRect(x: 0, y: 0, width: width, height: thumbHeight)
        imageLayer.position = CGPoint(x: width / 2, y: thumbHeight / 2)

        if !duration.isEmpty {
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
    override func accessibilityLabel() -> String? { "\(title)，\(creator)，\(stats)，时长 \(duration)" }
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
    func setCellHovered(_ hovered: Bool)
}

extension VideoGridItem: VideoCellItem {
    func configureCell(_ video: Video) { card.configure(with: video) }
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
            layer?.addSublayer(l)
        }
        badgeText.foregroundColor = NSColor.white.cgColor
        updateColors()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func configure(with video: Video) {
        videoID = video.id
        title = video.title; creator = video.creator
        stats = [video.views, video.published].filter { !$0.isEmpty }.joined(separator: " · ")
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
    func setCellHovered(_ hovered: Bool) { row.setHovered(hovered) }
}
