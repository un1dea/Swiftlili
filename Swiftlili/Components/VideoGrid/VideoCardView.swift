import AppKit
import SwiftliliKit

/// 视频卡片。**一个 NSView + 全部用 CALayer / CATextLayer**：没有子视图，
/// 滚动时 AppKit 要遍历的视图树（tracking area、布局）和要重绘的文字框都降到最少。
/// 悬停、封面渐显都是单个图层动画。
final class VideoCardView: NSView {
    private let imageContainer = CALayer()
    /// 悬停时封面下方的投影（单独一层：封面自己是 masksToBounds，阴影会被裁掉；整张卡片加阴影又会连文字一起投影）。
    private let hoverShadow = CALayer()
    private let imageLayer = CALayer()
    private let badgeBackground = CALayer()
    private let badgeText = CATextLayer()
    private let titleLayer = CATextLayer()
    private let creatorLayer = CATextLayer()
    private let upMark = makeUPMarkLayer()
    private let statsLayer = CATextLayer()
    // 封面左下角：▶ 播放数 + 弹幕图标 弹幕数（和 iOS 一致）。只有第一个类用，行样式仍用 statsLayer。
    private let coverScrim = CAGradientLayer()
    private let viewsIcon = CALayer(), danmakuIcon = CALayer()
    /// 仅「历史记录」卡片（有观看进度）：数据行垫一枚深色胶囊，和时长胶囊同款，浅色封面上白字才看得清。普通卡片不加。
    private let statsBackground = CALayer()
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

        hoverShadow.shadowColor = NSColor.black.cgColor
        hoverShadow.shadowOpacity = 0
        hoverShadow.shadowRadius = 18
        hoverShadow.shadowOffset = CGSize(width: 0, height: 10)
        hoverShadow.actions = noImplicitActions
        layer?.addSublayer(hoverShadow)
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

        coverScrim.colors = [NSColor.clear.cgColor, NSColor.black.withAlphaComponent(0.45).cgColor]
        coverScrim.startPoint = CGPoint(x: 0.5, y: 0); coverScrim.endPoint = CGPoint(x: 0.5, y: 1)
        coverScrim.actions = noImplicitActions
        // 渐变必须垫在进度条下面：盖在上面会把粉色进度条压暗成一条深红 / 灰。
        imageContainer.insertSublayer(coverScrim, below: progressTrack)
        statsBackground.cornerCurve = .continuous
        statsBackground.backgroundColor = NSColor.black.withAlphaComponent(0.5).cgColor
        statsBackground.actions = noImplicitActions
        statsBackground.isHidden = true
        layer?.addSublayer(statsBackground)
        for icon in [viewsIcon, danmakuIcon] { icon.actions = noImplicitActions; icon.contentsGravity = .resizeAspect; layer?.addSublayer(icon) }
        for t in [viewsText, danmakuText] {
            configure(t, font: Self.coverStatFont, wrapped: false)
            t.foregroundColor = NSColor.white.cgColor; t.actions = noImplicitActions; layer?.addSublayer(t)
        }
        viewsIcon.contents = Self.symbolImage(NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil))
        danmakuIcon.contents = Self.symbolImage(NSImage(named: "IconDanmaku"))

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
        upMark.isHidden = true
        layer?.addSublayer(upMark)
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

    /// 白色模板图标 → CGImage（给 CALayer.contents 用）。
    private static func symbolImage(_ image: NSImage?) -> CGImage? {
        guard let image else { return nil }
        let size = NSSize(width: 24, height: 24)
        let out = NSImage(size: size, flipped: false) { rect in
            image.draw(in: rect)
            NSColor.white.set(); rect.fill(using: .sourceAtop)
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
        videoID = nil
        isSkeleton = true
        title = ""; creator = ""; stats = ""; duration = ""
        setImage(nil, animated: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        titleLayer.string = nil; creatorLayer.string = nil; statsLayer.string = nil; upMark.isHidden = true
        badgeText.isHidden = true; badgeBackground.isHidden = true
        for l in [coverScrim, statsBackground, viewsIcon, viewsText, danmakuIcon, danmakuText] { l.isHidden = true }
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
        creatorName = video.ownerID == nil ? "" : video.creator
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
        measuredWidth = -1
        configuredAt = CACurrentMediaTime()
        // 封面已在内存缓存里：和标题同一帧直接换上，不经过「空白 → 淡入」，
        // 否则切换列表时每张卡片都会闪一下灰底再淡入（旧封面还会叠在上面）。
        let cached = video.thumbnailURL.flatMap { ImageRepository.shared.cachedImage(for: $0, maximumPixelSize: 720) }
        setImage(cached?.cgImage(forProposedRect: nil, context: nil, hints: nil), animated: false)
        if cached == nil, video.thumbnailURL != nil { startCoverPulse() } else { stopCoverPulse() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        titleLayer.string = title; creatorLayer.string = creator
        upMark.isHidden = video.isLive || video.creator.isEmpty
        needsLayout = true
        statsLayer.string = video.isLive ? video.statsLine : nil; badgeText.string = duration
        creatorLayer.string = creator
        if mergesDuration {
            // 层次：看到的时间是主角，总时长退一档。
            let text = NSMutableAttributedString(string: viewsString, attributes: [.font: Self.coverStatFont, .foregroundColor: NSColor.white])
            let tail = (viewsString.hasPrefix("看到") ? " / " : " · ") + video.duration
            text.addAttribute(.foregroundColor, value: NSColor.white.withAlphaComponent(0.62), range: NSRange(location: (viewsString as NSString).length - (tail as NSString).length, length: (tail as NSString).length))
            viewsText.string = text
        } else { viewsText.string = viewsString }
        danmakuText.string = danmakuString
        isLiveCard = video.isLive
        let showsStats = !video.isLive
        coverScrim.isHidden = !showsStats
        viewsIcon.isHidden = !showsStats || viewsString.isEmpty; viewsText.isHidden = viewsIcon.isHidden
        danmakuIcon.isHidden = !showsStats || danmakuString.isEmpty; danmakuText.isHidden = danmakuIcon.isHidden
        watchedFraction = video.watchedFraction.map { CGFloat($0) }
        statsBackground.isHidden = !showsStats || watchedFraction == nil || (viewsIcon.isHidden && danmakuIcon.isHidden)
        progressTrack.isHidden = watchedFraction == nil; progressFill.isHidden = watchedFraction == nil
        isLiveOffline = video.isLive && video.liveOffline
        let showsDuration = !duration.isEmpty && !isLiveCard && !mergesDuration      // 直播没有时长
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
            let loaded = try? await ImageRepository.shared.image(for: url, maximumPixelSize: 720)
            if loaded == nil, !Task.isCancelled { await MainActor.run { [weak self] in if self?.videoID == id { self?.stopCoverPulse() } } }
            guard let image = loaded,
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
        setCreatorHovered(false)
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
        if image != nil { stopCoverPulse() }
        // 悬停时封面才加载好：这时再补上投影；换成没有图的状态则收掉。
        updateHoverShadow(animated: animated)
    }

    // MARK: Hover

    /// 整张卡片（封面 + 文字）一起放大并浮起，像 tvOS 的焦点效果：只是图层变换，不参与布局，所以不会挤到旁边的卡片；
    /// 悬停的那张抬到同级图层之上，放大后压在邻居上面。
    func setHovered(_ hovered: Bool, animated: Bool = true) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        let scale: CGFloat = hovered ? 1.045 : 1
        guard let layer else { return }
        // 缩放默认以图层的锚点为中心；AppKit 视图的锚点不一定在正中（你看到的就是往右下长）。
        // 补一段平移，让放大始终以卡片中心为准。
        let anchor = CGPoint(x: layer.anchorPoint.x * layer.bounds.width, y: layer.anchorPoint.y * layer.bounds.height)
        let center = CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)
        var transform = CATransform3DMakeTranslation((center.x - anchor.x) * (1 - scale), (center.y - anchor.y) * (1 - scale), 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        layer.zPosition = hovered ? 10 : 0
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animated, !reduce {
            let animation = CABasicAnimation(keyPath: "transform")
            animation.fromValue = layer.presentation()?.transform ?? layer.transform
            animation.toValue = transform
            animation.duration = 0.22
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(animation, forKey: "hover")
        }
        layer.transform = transform
        updateHoverShadow(animated: animated && !reduce)
        updateTitleColor()
    }

    /// 投影只在封面已经加载出来时才出现：封面还没出来 / 骨架屏时图层是半透明的，
    /// 下面的投影会从里面透出来，把占位变成一块发灰发黑的方块。
    private func updateHoverShadow(animated: Bool) {
        let target: Float = isHovered && imageLayer.contents != nil ? 0.35 : 0
        guard hoverShadow.shadowOpacity != target else { return }
        if animated {
            let shadow = CABasicAnimation(keyPath: "shadowOpacity")
            shadow.fromValue = hoverShadow.presentation()?.shadowOpacity ?? hoverShadow.shadowOpacity
            shadow.toValue = target
            shadow.duration = 0.22
            hoverShadow.add(shadow, forKey: "shadow")
        }
        hoverShadow.shadowOpacity = target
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
        for l in [badgeText, titleLayer, creatorLayer, statsLayer, liveText, viewsText, danmakuText] { l.contentsScale = scale }
        viewsIcon.contentsScale = scale; danmakuIcon.contentsScale = scale
        imageContainer.frame = CGRect(x: 0, y: 0, width: width, height: thumbHeight)
        hoverShadow.frame = imageContainer.frame
        // 不给图层填色（封面还没加载 / 骨架屏时是半透明的，会透出黑底），只用 shadowPath 画阴影。
        hoverShadow.shadowPath = CGPath(roundedRect: hoverShadow.bounds, cornerWidth: VideoGridMetrics.thumbnailRadius,
                                        cornerHeight: VideoGridMetrics.thumbnailRadius, transform: nil)
        imageLayer.bounds = CGRect(x: 0, y: 0, width: width, height: thumbHeight)
        imageLayer.position = CGPoint(x: width / 2, y: thumbHeight / 2)

        // 历史记录卡片（有观看进度）：内缩的圆头细条，数据行与时长各一枚胶囊，外缘对齐进度条两端，
        // 数据行距进度条与进度条距封面底边都是 barGap。普通卡片保持原样。
        let hasBar = watchedFraction != nil && !isLiveCard
        let barInset: CGFloat = 10, barH: CGFloat = 4, barGap: CGFloat = 8
        let barW = max(0, width - barInset * 2)
        let barY = thumbHeight - barGap - barH
        let rowCenter = barY - barGap - 11
        if hasBar {
            progressTrack.frame = CGRect(x: barInset, y: barY, width: barW, height: barH)
            progressFill.frame = CGRect(x: barInset, y: barY, width: watchedFraction.map { min(barW, max(barH, barW * $0)) } ?? 0, height: barH)
            progressTrack.cornerRadius = barH / 2; progressFill.cornerRadius = barH / 2
        } else {
            progressTrack.frame = CGRect(x: 0, y: thumbHeight - 3, width: width, height: 3)
            progressFill.frame = CGRect(x: 0, y: thumbHeight - 3, width: watchedFraction.map { min(width, max(3, width * $0)) } ?? 0, height: 3)
            progressTrack.cornerRadius = 0; progressFill.cornerRadius = 0
        }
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
            let bg = hasBar
                ? CGRect(x: width - barInset - (w + 10), y: rowCenter - (h + 4) / 2, width: w + 10, height: h + 4)
                : CGRect(x: width - w - 15, y: thumbHeight - h - 12, width: w + 10, height: h + 4)
            badgeBackground.frame = bg
            badgeText.frame = CGRect(x: bg.minX + 5, y: bg.minY + 2, width: w, height: h)
        }
        let scrimH: CGFloat = hasBar ? 62 : 34
        coverScrim.frame = CGRect(x: 0, y: thumbHeight - scrimH, width: width, height: scrimH)
        let pillPad: CGFloat = 9
        var sx: CGFloat = hasBar ? barInset + pillPad : 8
        let sy = hasBar ? rowCenter - 7.5 : thumbHeight - 20
        for (icon, text, str) in [(viewsIcon, viewsText, viewsString), (danmakuIcon, danmakuText, danmakuString)] where !str.isEmpty {
            icon.frame = CGRect(x: sx, y: sy + 2, width: 11, height: 11)
            let w = ceil((str as NSString).size(withAttributes: [.font: Self.coverStatFont]).width)
            text.frame = CGRect(x: sx + 15, y: sy, width: w + 2, height: 15)
            sx += 15 + w + 10
        }
        if hasBar {
            let pillH: CGFloat = 22
            statsBackground.cornerRadius = pillH / 2
            statsBackground.frame = CGRect(x: barInset, y: rowCenter - pillH / 2, width: max(0, sx - 10 - barInset + pillPad), height: pillH)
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
    private let upMark = makeUPMarkLayer()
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
        layer?.addSublayer(upMark)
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
        upMark.isHidden = video.isLive || creator.isEmpty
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
            cover.backgroundColor = NSColor.quaternaryLabelColor.cgColor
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
@MainActor let noImplicitActions: [String: CAAction] = [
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
