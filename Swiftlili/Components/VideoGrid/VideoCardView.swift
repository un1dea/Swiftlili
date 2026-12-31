import AppKit
import SwiftliliKit

/// 视频卡片。**一个 NSView + 全部用 CALayer / CATextLayer**：没有子视图，
/// 滚动时 AppKit 要遍历的视图树（tracking area、布局）和要重绘的文字框都降到最少。
/// 悬停、封面渐显都是单个图层动画。
final class VideoCardView: NSView {
    private let imageContainer = CALayer()
    /// 封面和压在它上面的所有东西。悬停时只放大这一组，下面的文字不动。
    private let coverGroup = CALayer()
    private let imageLayer = CALayer()
    private let restShadow = CoverShadowLayer(radius: VideoGridMetrics.thumbnailRadius)
    private let edge = CALayer()
    private let badgeText = CATextLayer()
    private let titleLayer = CATextLayer()
    private let creatorLayer = CATextLayer()
    private let upMark = makeUPMarkLayer()
    private let statsLayer = CATextLayer()
    // 封面左下角：▶ 播放数 + 弹幕图标 弹幕数（和 iOS 一致）。只有第一个类用，行样式仍用 statsLayer。
    private let coverScrim = CoverScrimLayer(radius: VideoGridMetrics.thumbnailRadius)
    private let viewsIcon = CALayer(), danmakuIcon = CALayer()
    private let viewsText = CATextLayer(), danmakuText = CATextLayer()
    private var viewsString = "", danmakuString = ""
    private static let coverStatFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

    private let progressTrack = CALayer()
    private let progressFill = CALayer()
    private var watchedFraction: CGFloat?
    private var mergesDuration = false
    private let skeletonBars = (0..<3).map { _ in CALayer() }
    private var isSkeleton = false

    // 直播标记（封面左上角）：粉色「● 直播」；没开播时是灰色「未开播」。和 iOS 的直播卡保持一致。
    private let liveBackground = CoverTagLayer()
    private let liveDot = CALayer()
    private let liveText = CATextLayer()
    /// 推荐理由标签前面的图标。
    private let tagIcon = CALayer()
    private var tagKind: CoverTagKind?
    private static let tagIcons: [CoverTagKind: CGImage] = Dictionary(uniqueKeysWithValues: CoverTagKind.allCases.compactMap { kind in
        symbolImage(NSImage(named: kind.iconName), .white).map { (kind, $0) }
    })
    private var isLiveCard = false
    private var tagString = ""
    private var isLiveOffline = false
    private static let liveFont = NSFont.systemFont(ofSize: 11, weight: .bold)

    /// 「不感兴趣」的遮盖层，用到时才建。
    private var dislikeOverlay: DislikeOverlayLayer?
    private(set) var disliked: DislikeReason?
    /// 悬停预览，第一次悬停时才建。
    private var preview: CoverPreview?
    private(set) var videoID: String?
    private var imageTask: Task<Void, Never>?
    private var configuredAt: CFTimeInterval = 0
    private(set) var isHovered = false
    private var title = "", creator = "", stats = "", duration = ""

    static let titleFont = NSFont.systemFont(ofSize: 14, weight: .medium)
    private static let metaFont = NSFont.systemFont(ofSize: 12)
    private static let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // macOS 14 以前视图默认裁掉超出自己的内容：投影和放大后的封面会被切成直边。
        clipsToBounds = false
        layerContentsRedrawPolicy = .never

        coverGroup.actions = noImplicitActions
        layer?.addSublayer(coverGroup)
        coverGroup.addSublayer(restShadow)
        // 圆角落在图片自己身上，不让容器裁切：带子图层的裁切每帧都要离屏绘制。
        for l in [imageLayer, edge] { l.cornerRadius = VideoGridMetrics.thumbnailRadius; l.cornerCurve = .continuous }
        edge.borderWidth = 0.5
        edge.actions = noImplicitActions
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.masksToBounds = true
        imageContainer.addSublayer(imageLayer)
        progressTrack.backgroundColor = NSColor.white.withAlphaComponent(0.35).cgColor
        progressFill.backgroundColor = NSColor.controlAccentColor.cgColor
        progressTrack.isHidden = true; progressFill.isHidden = true
        imageContainer.addSublayer(progressTrack)
        imageContainer.addSublayer(progressFill)
        coverGroup.addSublayer(imageContainer)

        // 渐变必须垫在进度条下面：盖在上面会把粉色进度条压暗成一条深红 / 灰。
        imageContainer.insertSublayer(coverScrim, below: progressTrack)
        imageContainer.insertSublayer(edge, below: progressTrack)
        viewsIcon.contents = Self.whiteIcons.views; danmakuIcon.contents = Self.whiteIcons.danmaku
        for icon in [viewsIcon, danmakuIcon] { icon.actions = noImplicitActions; icon.contentsGravity = .resizeAspect; coverGroup.addSublayer(icon) }
        for t in [viewsText, danmakuText] {
            configure(t, font: Self.coverStatFont, wrapped: false)
            t.actions = noImplicitActions; coverGroup.addSublayer(t)
        }
        configure(badgeText, font: Self.badgeFont, wrapped: false)
        for t in [viewsText, danmakuText, badgeText] { t.foregroundColor = NSColor.white.cgColor }      // 直接写在封面的渐变上
        coverGroup.addSublayer(badgeText)

        configure(titleLayer, font: Self.titleFont, wrapped: true)
        configure(creatorLayer, font: Self.metaFont, wrapped: false)
        configure(statsLayer, font: Self.metaFont, wrapped: false)
        for l in [titleLayer, creatorLayer, statsLayer] { layer?.addSublayer(l) }
        upMark.isHidden = true
        layer?.addSublayer(upMark)
        for bar in skeletonBars { bar.cornerRadius = 5; bar.isHidden = true; layer?.addSublayer(bar) }
        liveDot.cornerRadius = 2.5
        liveDot.backgroundColor = NSColor.white.cgColor
        liveText.font = Self.liveFont
        liveText.fontSize = Self.liveFont.pointSize
        liveText.foregroundColor = NSColor.white.cgColor
        liveText.alignmentMode = .center
        tagIcon.contentsGravity = .resizeAspect
        for l in [liveBackground, liveDot, tagIcon, liveText] { l.isHidden = true; l.actions = noImplicitActions; coverGroup.addSublayer(l) }
        // 文字图层在提交事务时才真正绘制，此时 `setDisableActions` 已经不生效：复用卡片换内容会出现
        // 新旧文字交叉淡入的"重影"。显式关掉这些属性的隐式动画。
        for l in [badgeText, titleLayer, creatorLayer, statsLayer] { l.actions = noImplicitActions }
        for l in skeletonBars { l.actions = noImplicitActions }
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    private static let whiteIcons = icons(.white)
    private static func icons(_ color: NSColor) -> (views: CGImage?, danmaku: CGImage?) {
        (symbolImage(NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil), color),
         symbolImage(NSImage(named: "IconDanmaku"), color))
    }

    private func updateViewsText() {
        guard mergesDuration, let r = viewsString.range(of: viewsString.hasPrefix("看到") ? " / " : " · ", options: .backwards) else {
            viewsText.string = viewsString
            return
        }
        // 层次：看到的时间是主角，总时长退一档。
        let text = NSMutableAttributedString(string: viewsString, attributes: [.font: Self.coverStatFont, .foregroundColor: NSColor.white])
        text.addAttribute(.foregroundColor, value: NSColor.white.withAlphaComponent(0.78), range: NSRange(r.lowerBound..., in: viewsString))
        viewsText.string = text
    }

    /// 深色背景上看不见投影，也不必合成它；图没出来时占位是半透明的，会透出影子。
    private func updateRestShadow() {
        restShadow.isHidden = imageLayer.contents == nil || effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// 模板图标染色 → CGImage（给 CALayer.contents 用）。
    private static func symbolImage(_ image: NSImage?, _ color: NSColor) -> CGImage? {
        guard let image else { return nil }
        let size = NSSize(width: 24, height: 24)
        let out = NSImage(size: size, flipped: false) { rect in
            image.draw(in: rect)
            color.set(); rect.fill(using: .sourceAtop)
            return true
        }
        return out.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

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
        preview?.stop()
        videoID = nil
        isSkeleton = true
        setDisliked(nil, animated: false)
        title = ""; creator = ""; stats = ""; duration = ""; tagString = ""
        setImage(nil, animated: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        titleLayer.string = nil; creatorLayer.string = nil; statsLayer.string = nil; upMark.isHidden = true
        badgeText.isHidden = true
        for l in [coverScrim, viewsIcon, viewsText, danmakuIcon, danmakuText] { l.isHidden = true }
        isLiveCard = false
        watchedFraction = nil
        progressTrack.isHidden = true; progressFill.isHidden = true
        for l in [liveBackground, liveDot, tagIcon, liveText] { l.isHidden = true }
        tagKind = nil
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

    /// 封面还没出来时和骨架屏一样轻轻呼吸（开了「减少动态效果」就不动）。
    private func startCoverPulse() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, imageContainer.animation(forKey: "pulse") == nil else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1; pulse.toValue = 0.45
        pulse.duration = 0.8; pulse.autoreverses = true; pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        imageContainer.add(pulse, forKey: "pulse")
    }

    private func stopCoverPulse() {
        guard !isSkeleton else { return }
        imageContainer.removeAnimation(forKey: "pulse")
    }

    private func endSkeleton() {
        guard isSkeleton else { return }
        isSkeleton = false
        for bar in skeletonBars { bar.isHidden = true }
        ([imageContainer] + skeletonBars).forEach { $0.removeAnimation(forKey: "pulse") }
    }

    /// 点在「UP 主名字」那一段文字上（不含后面的发布时间）。point 是卡片自己的坐标。
    func isOverCreatorName(_ point: NSPoint) -> Bool {
        guard !isLiveCard, !creatorName.isEmpty else { return false }
        let f = creatorLayer.frame
        let w = min(f.width, ceil((creatorName as NSString).size(withAttributes: [.font: Self.metaFont]).width))
        let lead = upMark.isHidden ? 0 : f.minX - upMark.frame.minX
        return CGRect(x: f.minX - lead, y: f.minY - 2, width: w + lead, height: f.height + 4).contains(point)
    }
    private var creatorName = ""
    private(set) var isCreatorHovered = false

    /// 指针在 UP 主名字上：名字变强调色，标题不再高亮（点它是进主页，不是开视频）。
    func setCreatorHovered(_ on: Bool) {
        guard on != isCreatorHovered else { return }
        isCreatorHovered = on
        CATransaction.begin(); CATransaction.setDisableActions(true)
        updateColors()
        CATransaction.commit()
    }

    func configure(with video: Video) {
        endSkeleton()
        // 悬停着的卡片换了视频（静默刷新把别的挪到了指针下面）：预览跟着换；还是同一个就接着放。
        let replaced = videoID != video.id
        defer { if replaced { updatePreview() } }
        // 同一张卡片刚点了「不感兴趣」/ 撤销：淡入淡出过去。
        setDisliked(video.disliked, animated: !replaced)
        creatorName = video.ownerID == nil || video.disliked != nil ? "" : video.creator
        setCreatorHovered(false)
        videoID = video.id
        title = video.title; creator = video.creator
        stats = video.statsLine; duration = video.duration
        viewsString = video.views.replacingOccurrences(of: "播放", with: "")
        // 历史记录：看到的时间和总时长合成一项（「看到 02:15 / 04:52」「已看完 · 04:52」），不再另放一枚时长。
        mergesDuration = video.watchedFraction != nil && !video.isLive && !video.duration.isEmpty
        if mergesDuration { viewsString += (viewsString.hasPrefix("看到") ? " / " : " · ") + video.duration }
        danmakuString = video.danmaku.replacingOccurrences(of: "弹幕", with: "")
        // UP 主和发布时间合成一行；播放 / 弹幕数放到封面上。直播卡没有这些，保持原样。
        if !video.isLive { creator = [video.creator, video.published].filter { !$0.isEmpty }.joined(separator: " · ") }
        configuredAt = CACurrentMediaTime()
        // 封面已在内存缓存里：和标题同一帧直接换上，不经过「空白 → 淡入」，
        // 否则切换列表时每张卡片都会闪一下灰底再淡入（旧封面还会叠在上面）。
        let cached = video.thumbnailURL.flatMap { ImageRepository.shared.cachedImage(for: $0, maximumPixelSize: 720) }
        setImage(cached, animated: false)
        if cached == nil, video.thumbnailURL != nil { startCoverPulse() } else { stopCoverPulse() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        titleLayer.string = title; creatorLayer.string = creator
        upMark.isHidden = video.isLive || video.creator.isEmpty
        needsLayout = true
        statsLayer.string = video.isLive ? video.statsLine : nil; badgeText.string = duration
        creatorLayer.string = creator
        danmakuText.string = danmakuString
        isLiveCard = video.isLive
        let showsStats = !video.isLive
        coverScrim.isHidden = !showsStats
        viewsIcon.isHidden = !showsStats || viewsString.isEmpty; viewsText.isHidden = viewsIcon.isHidden
        danmakuIcon.isHidden = !showsStats || danmakuString.isEmpty; danmakuText.isHidden = danmakuIcon.isHidden
        watchedFraction = video.watchedFraction.map { CGFloat($0) }
        updateViewsText()
        progressTrack.isHidden = watchedFraction == nil; progressFill.isHidden = watchedFraction == nil
        isLiveOffline = video.isLive && video.liveOffline
        let showsDuration = !duration.isEmpty && !isLiveCard && !mergesDuration      // 直播没有时长
        badgeText.isHidden = !showsDuration
        // 左上角的标签：直播状态，或栏目给的推荐理由（按类型配色加图标）。
        tagString = isLiveCard ? (isLiveOffline ? "未开播" : "直播") : video.tag
        liveText.string = tagString
        liveBackground.isHidden = tagString.isEmpty; liveText.isHidden = tagString.isEmpty
        liveDot.isHidden = !isLiveCard || isLiveOffline
        let accent = isLiveCard && !isLiveOffline
        tagKind = isLiveCard ? nil : CoverTagKind(tagString)
        tagIcon.contents = tagKind.flatMap { Self.tagIcons[$0] }
        tagIcon.isHidden = tagKind == nil
        liveBackground.backgroundColor = (tagKind?.color ?? (accent ? CoverStyle.accentTag : NSColor(white: 0.32, alpha: 1))).cgColor
        CATransaction.commit()
        needsLayout = true

        imageTask?.cancel()
        guard let url = video.thumbnailURL, cached == nil else { return }
        let id = video.id
        imageTask = Task { [weak self] in
            // 取到封面时已不是同一张卡片（被复用了）就丢掉。
            let loaded = try? await ImageRepository.shared.image(for: url, maximumPixelSize: 720)
            if loaded == nil, !Task.isCancelled { await MainActor.run { [weak self] in if self?.videoID == id { self?.stopCoverPulse() } } }
            guard let image = loaded,
                  !Task.isCancelled, let self, self.videoID == id else { return }
            // 命中内存缓存时封面几乎立刻就到：这时候**不能**做淡入。
            // CATransition 取的是“上一次已渲染的画面”，而此刻上一张卡片的旧封面还在屏上
            // （刚设的 nil 还没来得及提交渲染），淡入就会变成「旧封面 → 新封面」的叠影。
            // 只有真的等了网络（空白已经渲染出来）才淡入。
            let waited = CACurrentMediaTime() - self.configuredAt
            self.setImage(image, animated: waited > 0.06)
        }
    }

    func recycle() {
        endSkeleton()
        imageTask?.cancel()
        imageTask = nil
        videoID = nil
        setHovered(false, animated: false)
        setCreatorHovered(false)
        setDisliked(nil, animated: false)
        setImage(nil, animated: false)
    }

    // MARK: 不感兴趣

    private func setDisliked(_ reason: DislikeReason?, animated: Bool) {
        guard reason != disliked else { return }
        disliked = reason
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.25
            layer?.add(fade, forKey: "dislike")
        }
        if let reason {
            setHovered(false, animated: false)
            let overlay = dislikeOverlay ?? DislikeOverlayLayer(radius: VideoGridMetrics.thumbnailRadius)
            if dislikeOverlay == nil { coverGroup.addSublayer(overlay); dislikeOverlay = overlay }
            overlay.reason = reason
            overlay.isHidden = false
            updateDislikeImage()
        } else {
            dislikeOverlay?.isHidden = true
        }
        for l in [titleLayer, creatorLayer, statsLayer, upMark] { l.opacity = reason == nil ? 1 : 0.35 }
        CATransaction.commit()
        needsLayout = true
    }

    private func updateDislikeImage() {
        guard disliked != nil, let videoID else { return }
        // 切换视频时 `videoID` 还没换过来的那一下由 `setImage` 补上。
        let cover = imageLayer.contents.map { $0 as! CGImage }
        dislikeOverlay?.setCover(cover, key: videoID)
    }

    /// 点（卡片自己的坐标）落在「撤销」按钮上。
    func isOverUndo(_ point: NSPoint) -> Bool {
        disliked != nil && (dislikeOverlay?.buttonFrame.insetBy(dx: -6, dy: -6).contains(point) ?? false)
    }

    private func setImage(_ image: NSImage?, animated: Bool) {
        imageLayer.removeAnimation(forKey: "fade")
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.18
            imageLayer.add(fade, forKey: "fade")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        CATransaction.commit()
        coverScrim.tint(image?.luma)
        updateDislikeImage()
        updateRestShadow()
        if image != nil { stopCoverPulse() }
        // 悬停时封面才加载好：这时再补上投影；换成没有图的状态则收掉。
    }

    // MARK: Hover

    /// 整张卡片（封面 + 文字）一起放大并浮起，像 tvOS 的焦点效果：只是图层变换，不参与布局，所以不会挤到旁边的卡片；
    /// 悬停的那张抬到同级图层之上，放大后压在邻居上面。
    func setHovered(_ hovered: Bool, animated: Bool = true) {
        let hovered = hovered && disliked == nil
        guard hovered != isHovered else { return }
        isHovered = hovered
        coverGroup.setCoverZoomed(hovered, animated: animated)
        updateTitleColor()
        updatePreview()
    }

    private func updatePreview() {
        guard isHovered, window != nil, !isLiveCard, !isSkeleton, let videoID, !videoID.hasPrefix(Video.collectionPrefix), SettingsStore.shared.coverPreview,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { preview?.stop(); return }
        let preview = self.preview ?? makePreview()
        preview.start(bvid: videoID)
    }

    private func makePreview() -> CoverPreview {
        let preview = CoverPreview(cornerRadius: VideoGridMetrics.thumbnailRadius)
        // 盖住封面图，仍垫在渐变、数据和进度条下面。
        imageContainer.insertSublayer(preview.layer, above: imageLayer)
        coverGroup.addSublayer(preview.progress)
        preview.layout(in: imageContainer.bounds)
        self.preview = preview
        return preview
    }

    /// 离开窗口（换页）时系统不一定补发鼠标离开。
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { preview?.stop() }
    }

    // MARK: Layout

    override var isFlipped: Bool { true }

    /// 只有高度变（同一排的标题行数变了）时也要重排文字。
    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { needsLayout = true }
        super.setFrameSize(newSize)
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let thumbHeight = ceil(width * 9 / 16)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2

        // 标题留几行由网格按整排决定（`VideoCardTextInfo.blockHeight`），卡片从自己拿到的高度得知，同一排的作者行因此水平。
        let twoLines = bounds.height - thumbHeight >= VideoGridMetrics.textBlockHeight
        let titleHeight = VideoGridMetrics.titleHeight(twoLines: twoLines)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [badgeText, titleLayer, creatorLayer, statsLayer, liveText, viewsText, danmakuText] { l.contentsScale = scale }
        viewsIcon.contentsScale = scale; danmakuIcon.contentsScale = scale; tagIcon.contentsScale = scale
        // 放大时不能设 frame，用 bounds + 中心点。
        coverGroup.bounds = CGRect(x: 0, y: 0, width: width, height: thumbHeight)
        coverGroup.position = CGPoint(x: width / 2, y: thumbHeight / 2)
        imageContainer.frame = coverGroup.bounds
        restShadow.place(under: imageContainer.frame)
        edge.frame = imageContainer.bounds
        imageLayer.bounds = CGRect(x: 0, y: 0, width: width, height: thumbHeight)
        imageLayer.position = CGPoint(x: width / 2, y: thumbHeight / 2)
        preview?.layout(in: imageContainer.bounds)
        dislikeOverlay?.layout(in: imageContainer.bounds, scale: scale)

        // 历史记录卡片（有观看进度）：内缩的圆头细条，数据行在它上面，和进度条左对齐。
        let hasBar = watchedFraction != nil && !isLiveCard
        let barInset = CoverStyle.inset, barH: CGFloat = 4, barGap: CGFloat = 8
        let barW = max(0, width - barInset * 2)
        let barY = thumbHeight - barGap - barH
        let rowY = hasBar ? barY - 20 : thumbHeight - 22      // 数据行：左边播放 / 弹幕数，右边时长
        if hasBar {
            progressTrack.frame = CGRect(x: barInset, y: barY, width: barW, height: barH)
            progressFill.frame = CGRect(x: barInset, y: barY, width: watchedFraction.map { min(barW, max(barH, barW * $0)) } ?? 0, height: barH)
            progressTrack.cornerRadius = barH / 2; progressFill.cornerRadius = barH / 2
        } else {
            progressTrack.frame = CGRect(x: 0, y: thumbHeight - 3, width: width, height: 3)
            progressFill.frame = CGRect(x: 0, y: thumbHeight - 3, width: watchedFraction.map { min(width, max(3, width * $0)) } ?? 0, height: 3)
            progressTrack.cornerRadius = 0; progressFill.cornerRadius = 0
        }
        if !tagString.isEmpty {
            // 「圆点 + 文字」作为一个整体在胶囊里水平居中：左右各留 9pt，圆点与文字间隔 5pt。
            let label = tagString
            let textW = ceil((label as NSString).size(withAttributes: [.font: Self.liveFont]).width)
            let showsDot = isLiveCard && !isLiveOffline
            // 文字前面的东西：直播的圆点，或推荐理由的图标。
            let dotW: CGFloat = showsDot ? 5 : tagKind != nil ? 11 : 0, gap: CGFloat = dotW > 0 ? 5 : 0
            let pad: CGFloat = 9
            let w = pad * 2 + dotW + gap + textW
            let origin = CGPoint(x: 8, y: 8)
            liveBackground.frame = CGRect(x: origin.x, y: origin.y, width: w, height: 20)
            liveDot.frame = CGRect(x: origin.x + pad, y: origin.y + 7.5, width: 5, height: 5)
            tagIcon.frame = CGRect(x: origin.x + pad, y: origin.y + 4.5, width: 11, height: 11)
            liveText.frame = CGRect(x: origin.x + pad + dotW + gap, y: origin.y + 3, width: textW, height: 15)
        }
        if !duration.isEmpty, !isLiveCard {
            let textSize = (duration as NSString).size(withAttributes: [.font: Self.badgeFont])
            let w = ceil(textSize.width), h = ceil(textSize.height)
            badgeText.frame = CGRect(x: width - CoverStyle.inset - w, y: rowY + (15 - h) / 2, width: w + 1, height: h)
        }
        let scrimH = CoverStyle.scrimHeight + (hasBar ? 24 : 0)
        coverScrim.frame = CGRect(x: 0, y: thumbHeight - scrimH, width: width, height: scrimH)
        var sx = CoverStyle.inset
        for (icon, text, str) in [(viewsIcon, viewsText, viewsString), (danmakuIcon, danmakuText, danmakuString)] where !str.isEmpty {
            icon.frame = CGRect(x: sx, y: rowY + 2, width: 11, height: 11)
            let w = ceil((str as NSString).size(withAttributes: [.font: Self.coverStatFont]).width)
            text.frame = CGRect(x: sx + 15, y: rowY, width: w + 2, height: 15)
            sx += 15 + w + 10
        }
        var y = thumbHeight + 10
        titleLayer.frame = CGRect(x: 0, y: y, width: width, height: titleHeight)
        y += titleHeight + 3
        let upInset: CGFloat = upMark.isHidden ? 0 : UPMark.size.width + 4
        upMark.frame = CGRect(origin: CGPoint(x: 0, y: y + 1.5), size: UPMark.size)
        creatorLayer.frame = CGRect(x: upInset, y: y, width: width - upInset, height: 16)
        y += 16
        statsLayer.frame = CGRect(x: 0, y: y, width: width, height: 16)
        if isSkeleton {
            // 与 `VideoGridSkeleton` 同一套位置。
            let lines: [(width: CGFloat, y: CGFloat, height: CGFloat)] = [(0.92, 12.5, 12), (0.62, 29.5, 12), (0.45, twoLines ? 50 : 32, 10)]
            skeletonBars[1].isHidden = !twoLines
            for (bar, line) in zip(skeletonBars, lines) {
                bar.frame = CGRect(x: 0, y: thumbHeight + line.y, width: floor(width * line.width), height: line.height)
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
        updateRestShadow()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            imageLayer.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            edge.borderColor = CoverStyle.edge.cgColor
            for bar in skeletonBars { bar.backgroundColor = NSColor.quaternaryLabelColor.cgColor }
            creatorLayer.foregroundColor = (isCreatorHovered ? NSColor.controlAccentColor : NSColor.secondaryLabelColor).cgColor
            upMark.strokeColor = creatorLayer.foregroundColor
            statsLayer.foregroundColor = NSColor.secondaryLabelColor.cgColor
            updateTitleColor()
        }
    }

    private func updateTitleColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            titleLayer.foregroundColor = (isHovered && !isCreatorHovered ? NSColor.controlAccentColor : NSColor.labelColor).cgColor
        }
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? {
        if let disliked { return "\(title)，\(disliked.notice)" }
        return isLiveCard ? "\(isLiveOffline ? "未开播" : "直播")，\(title)，\(creator)，\(stats)" : "\(title)，\(creator)，\(stats)，时长 \(duration)"
    }
}

/// 「不感兴趣」生效后盖在封面上：模糊的封面 + 难过脸 + 说明 + 撤销。全是图层。
private final class DislikeOverlayLayer: CALayer {
    private let picture = CALayer(), shade = CALayer(), face = CALayer()
    private let message = CATextLayer(), button = CALayer(), buttonText = CATextLayer()
    var reason = DislikeReason.content { didSet { message.string = reason.notice } }
    var buttonFrame: CGRect { button.frame }

    nonisolated(unsafe) private static let messageFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    nonisolated(unsafe) private static let buttonFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let faceImage: CGImage? = {
        guard let image = NSImage(named: "IconFaceSad") else { return nil }
        return NSImage(size: NSSize(width: 72, height: 72), flipped: false) { rect in
            image.draw(in: rect)
            NSColor.white.set(); rect.fill(using: .sourceAtop)
            return true
        }.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }()
    nonisolated(unsafe) private static let blurCache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>(); c.countLimit = 60; return c
    }()

    init(radius: CGFloat) {
        super.init()
        cornerRadius = radius; cornerCurve = .continuous
        masksToBounds = true
        backgroundColor = NSColor(white: 0.25, alpha: 1).cgColor
        picture.contentsGravity = .resizeAspectFill
        shade.backgroundColor = NSColor.black.withAlphaComponent(0.5).cgColor
        face.contents = Self.faceImage
        face.contentsGravity = .resizeAspect
        button.backgroundColor = NSColor.white.withAlphaComponent(0.22).cgColor
        button.cornerRadius = 14
        for (text, font) in [(message, Self.messageFont), (buttonText, Self.buttonFont)] {
            text.font = font; text.fontSize = font.pointSize
            text.alignmentMode = .center; text.truncationMode = .end
            text.foregroundColor = NSColor.white.cgColor
        }
        buttonText.string = "撤销"
        for l in [picture, shade, face, message, button, buttonText] { l.actions = noImplicitActions; addSublayer(l) }
        actions = noImplicitActions
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    func setCover(_ cover: CGImage?, key: String) {
        guard let cover else { picture.contents = nil; return }
        let cacheKey = "\(key)|\(cover.width)" as NSString
        if let hit = Self.blurCache.object(forKey: cacheKey) { picture.contents = hit; return }
        let blurred = CoverBlur.blurred(cover)
        if let blurred { Self.blurCache.setObject(blurred, forKey: cacheKey) }
        picture.contents = blurred
    }

    func layout(in rect: CGRect, scale: CGFloat) {
        frame = rect
        picture.frame = bounds; shade.frame = bounds
        for l in [message, buttonText, face] { l.contentsScale = scale }
        // 图标、说明、按钮作为一组竖直居中。
        var y = floor((bounds.height - (34 + 8 + 17 + 12 + 28)) / 2)
        face.frame = CGRect(x: floor((bounds.width - 34) / 2), y: y, width: 34, height: 34)
        y += 34 + 8
        message.frame = CGRect(x: 8, y: y, width: max(0, bounds.width - 16), height: 17)
        y += 17 + 12
        button.frame = CGRect(x: floor((bounds.width - 72) / 2), y: y, width: 72, height: 28)
        buttonText.frame = CGRect(x: button.frame.minX, y: y + 6, width: 72, height: 16)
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
    private let scrim = CoverScrimLayer(radius: 7)
    private let edge = CALayer()
    private let badgeText = CATextLayer()
    private let titleLayer = CATextLayer()
    private let creatorLayer = CATextLayer()
    private let upMark = makeUPMarkLayer()
    private let statsLayer = CATextLayer()
    private let highlight = CALayer()

    private var videoID: String?
    private var imageTask: Task<Void, Never>?
    private var isHovered = false
    private var title = "", creator = "", stats = "", duration = ""

    private static let titleFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let metaFont = NSFont.systemFont(ofSize: 11.5)
    private static let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        highlight.cornerRadius = 8
        highlight.cornerCurve = .continuous
        layer?.addSublayer(highlight)
        for l in [coverImage, edge] { l.cornerRadius = 7; l.cornerCurve = .continuous }
        edge.borderWidth = 0.5
        coverImage.contentsGravity = .resizeAspectFill
        coverImage.masksToBounds = true
        for l in [coverImage, scrim, edge] { cover.addSublayer(l) }
        layer?.addSublayer(cover)
        badgeText.foregroundColor = NSColor.white.cgColor
        for (l, f, wrap) in [(badgeText, Self.badgeFont, false), (titleLayer, Self.titleFont, true),
                             (creatorLayer, Self.metaFont, false), (statsLayer, Self.metaFont, false)] {
            l.font = f; l.fontSize = f.pointSize; l.isWrapped = wrap; l.truncationMode = .end
            l.allowsFontSubpixelQuantization = true
            l.actions = noImplicitActions
            layer?.addSublayer(l)
        }
        layer?.addSublayer(upMark)
        highlight.actions = ["position": NSNull(), "bounds": NSNull()]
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
        upMark.isHidden = video.isLive || creator.isEmpty
        badgeText.string = duration
        badgeText.isHidden = duration.isEmpty; scrim.isHidden = duration.isEmpty
        updateColors()
        coverImage.contents = nil
        scrim.tint(nil)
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
            self.scrim.tint(image.luma)
            CATransaction.commit()
        }
    }

    func recycle() {
        imageTask?.cancel(); imageTask = nil; videoID = nil
        setHovered(false)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        coverImage.contents = nil
        scrim.tint(nil)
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
        coverImage.frame = cover.bounds; edge.frame = cover.bounds
        scrim.frame = CGRect(x: 0, y: coverH - 44, width: coverW, height: 44)
        if !duration.isEmpty {
            let size = (duration as NSString).size(withAttributes: [.font: Self.badgeFont])
            let w = ceil(size.width), h = ceil(size.height)
            badgeText.frame = CGRect(x: cover.frame.maxX - w - 7, y: cover.frame.maxY - 5 - h, width: w + 1, height: h)
        }
        let textX = pad + coverW + 10
        let textW = max(bounds.width - textX - pad, 20)
        titleLayer.frame = CGRect(x: textX, y: pad, width: textW, height: 34)
        let upInset: CGFloat = upMark.isHidden ? 0 : UPMark.size.width + 4
        upMark.frame = CGRect(origin: CGPoint(x: textX, y: pad + 39), size: UPMark.size)
        creatorLayer.frame = CGRect(x: textX + upInset, y: pad + 38, width: max(0, textW - upInset), height: 15)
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
            coverImage.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            edge.borderColor = CoverStyle.edge.cgColor
            titleLayer.foregroundColor = NSColor.labelColor.cgColor
            creatorLayer.foregroundColor = NSColor.secondaryLabelColor.cgColor
            upMark.strokeColor = creatorLayer.foregroundColor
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
nonisolated(unsafe) let noImplicitActions: [String: CAAction] = [
    "contents": NSNull(), "string": NSNull(), "position": NSNull(), "bounds": NSNull(),
    "frame": NSNull(), "hidden": NSNull(), "foregroundColor": NSNull(), "backgroundColor": NSNull(),
]

private func makeUPMarkLayer() -> CAShapeLayer {
    let l = CAShapeLayer()
    l.path = UPMark.path
    l.fillColor = nil
    l.lineWidth = UPMark.lineWidth
    l.lineCap = .round
    l.lineJoin = .round
    l.actions = ["hidden": NSNull(), "position": NSNull(), "bounds": NSNull(), "strokeColor": NSNull()]
    return l
}
