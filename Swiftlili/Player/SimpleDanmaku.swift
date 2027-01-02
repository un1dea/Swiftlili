import AppKit
import SwiftUI
import SwiftliliKit

/// 简洁弹幕：画面右侧的安静弹幕流 —— 只占约 30% 宽，铺满整个画面高度，不遮挡画面中心；
/// 新的从底部进来、把整列往上推，最旧的从顶部推出去。
/// 弹幕多时只挑一部分：均匀地每秒最多 3 条，其余舍弃；挤在上面的旧弹幕提前撤掉，留在画面上的始终跟得上视频。
///
/// 时间基准是视频时间：跳转 / 暂停 / 倍速都自然正确。滚动弹幕不在这里 —— 见 `DanmakuCanvas`。
@MainActor
final class SimpleDanmakuView: NSView {
    // MARK: 外部输入

    var messages: [DanmakuMessage] = [] {
        didSet {
            // 追加 / 插入（自己发的、新分段）：只重算发射下标，不清屏；清空或变短（换视频）才重建。
            if !messages.isEmpty, messages.count >= oldValue.count, !needsReset {
                var lo = 0, hi = messages.count
                while lo < hi { let mid = (lo + hi) / 2; if messages[mid].time <= lastTime + 0.05 { lo = mid + 1 } else { hi = mid } }
                nextIndex = lo
            } else { needsReset = true }
        }
    }
    var opacity: Double = 0.9 { didSet { layer?.opacity = Float(opacity) } }
    var fontScale: Double = 1 { didSet { if fontScale != oldValue { needsReset = true } } }
    var isFullscreen = false { didSet { if isFullscreen != oldValue { needsReset = true } } }
    /// 控制栏露出时要让开的高度；整列跟着平滑上移 / 落回。
    var bottomInset: CGFloat = 0 { didSet { if bottomInset != oldValue { layoutRows(animated: true) } } }
    private var baseline: CGFloat { bounds.height - max(12, bottomInset) }
    var currentTime: () -> Double = { 0 }
    private var lastOwnID: UInt64?
    var ownDanmaku: () -> DanmakuMessage? = { nil }
    var isPlaying: () -> Bool = { false }
    /// 倍速播放时按实际时间限流。
    var playbackRate: () -> Double = { 1 }
    var seekGeneration: () -> Int = { 0 }

    // MARK: 内部状态

    private struct Live { let layer: CALayer; let endTime: Double; var isOwn = false }
    private var items: [Live] = []             // 从新到旧（下标 0 在最下面）
    /// 没被推出去的弹幕最多留这么久，免得冷场时旧的一直挂着。到期的总是最上面那几条。
    private static let lifetime: Double = 12
    /// 弹幕多时，除了最新的这几条，其余超过 `crowdedLifetime` 秒就撤：叠满一整列的话，上面的会比画面晚将近十秒。
    private static let alwaysKept = 6
    private static let crowdedLifetime: Double = 4
    /// 限流：额度随时间恢复，攒满 3 条。零星的几条同时来都能显示，密集时是均匀的一条接一条。
    private static let maxPerSecond: Double = 3
    private var quota = maxPerSecond
    private var quotaTime = 0.0
    private var timer: Timer?
    private var nextIndex = 0
    private var lastTime = 0.0
    private var lastSeek = -1
    private var needsReset = true
    private var fontSize: CGFloat { (isFullscreen ? 26 : 19) * CGFloat(fontScale) }

    private static let imageCache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>(); c.countLimit = 500; return c
    }()

    // MARK: 生命周期

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.opacity = Float(opacity)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate(); timer = nil
        guard window != nil else { return }
        let t = Timer(timeInterval: 1.0 / 10.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    override func layout() {
        super.layout()
        if bounds.size != lastSize { lastSize = bounds.size; needsReset = true }
    }
    private var lastSize: CGSize = .zero

    // MARK: 每个 tick

    private func tick() {
        guard bounds.width > 10, bounds.height > 10 else { return }
        let now = currentTime()
        if let own = ownDanmaku(), own.id != lastOwnID {
            lastOwnID = own.id
            if abs(now - own.time) < 3 { spawn(own, now: now, own: true) }
        }
        let seek = seekGeneration()
        if seek != lastSeek { lastSeek = seek; needsReset = true }
        if now < lastTime - 0.3 || now > lastTime + 3 { needsReset = true }
        if needsReset { rebuild(at: now) }

        expire(at: now)
        guard isPlaying() else { lastTime = now; return }
        while nextIndex < messages.count, messages[nextIndex].time <= now + 0.05 {
            let m = messages[nextIndex]
            nextIndex += 1
            guard m.time >= lastTime - 0.1 else { continue }
            spawn(m, now: now)
        }
        lastTime = now
    }

    private func rebuild(at now: Double) {
        needsReset = false
        items.forEach { $0.layer.removeFromSuperlayer() }
        items.removeAll()
        quota = Self.maxPerSecond
        quotaTime = -.infinity
        var lo = 0, hi = messages.count
        while lo < hi { let mid = (lo + hi) / 2; if messages[mid].time <= now { lo = mid + 1 } else { hi = mid } }
        nextIndex = lo
        var start = lo
        while start > 0, messages[start - 1].time > now - Self.lifetime { start -= 1 }
        for i in start..<lo { spawn(messages[i], now: now, animated: false) }
        expire(at: now, animated: false)
        lastTime = now
    }

    private func expire(at now: Double, animated: Bool = true) {
        var kept: [Live] = []
        for (i, item) in items.enumerated() {
            let endTime = i < Self.alwaysKept ? item.endTime : item.endTime - Self.lifetime + Self.crowdedLifetime
            if now < endTime { kept.append(item) }
            else if animated { fade(item.layer, remove: true) }
            else { item.layer.removeFromSuperlayer() }
        }
        if kept.count != items.count { items = kept }
    }

    // MARK: 生成与排布

    /// `own`：自己发的弹幕，不受限流约束，白色描边。
    private func spawn(_ m: DanmakuMessage, now: Double, own: Bool = false, animated: Bool = true) {
        if !own {
            guard m.mode >= 1, m.mode <= 6 else { return }
            quota = min(Self.maxPerSecond, quota + max(0, m.time - quotaTime) * Self.maxPerSecond / max(playbackRate(), 0.1))
            quotaTime = m.time
            guard quota >= 1 else { return }
            quota -= 1
        }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let textSize = max(13, fontSize * 0.72), maxWidth = floor(bounds.width * 0.3)
        guard let image = Self.render(m.text, emotes: m.emotes, color: m.color, fontSize: textSize, maxWidth: maxWidth, scale: scale, own: own) else { return }
        let size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        let layer = CALayer()
        layer.contents = image
        layer.contentsScale = scale
        layer.bounds = CGRect(origin: .zero, size: size)
        layer.anchorPoint = CGPoint(x: 1, y: 0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // 先放在最终位置下面一行，和整列用同样的动画一起上移。
        layer.position = CGPoint(x: bounds.width - 12, y: baseline + Self.spacing)
        self.layer?.addSublayer(layer)
        CATransaction.commit()
        // 表情图还没下载到：位置先空着，到了换一张同样大小的图。
        let missing = m.emotes.values.filter { DanmakuEmotes.image($0) == nil }
        if !missing.isEmpty, m.text.contains("[") {
            Task { [weak layer] in
                await DanmakuEmotes.load(Array(missing))
                guard let layer, layer.superlayer != nil else { return }
                layer.contents = Self.render(m.text, emotes: m.emotes, color: m.color, fontSize: textSize, maxWidth: maxWidth, scale: scale, own: own)
            }
        }
        items.insert(Live(layer: layer, endTime: (own ? now : min(now, m.time)) + Self.lifetime, isOwn: own), at: 0)
        layoutRows(animated: animated)
        if animated {
            let appear = CABasicAnimation(keyPath: "opacity")
            appear.fromValue = 0
            appear.duration = Self.moveDuration
            layer.add(appear, forKey: "appear")
        }
    }

    private static let spacing: CGFloat = 6
    private static let moveDuration = 0.25

    /// 从底部往上排；顶到画面上沿放不下的推出去。
    private func layoutRows(animated: Bool) {
        var bottom = baseline
        var kept = items.count
        for (i, item) in items.enumerated() {
            let y = bottom - item.layer.bounds.height
            move(item.layer, to: y, animated: animated)
            bottom = y - Self.spacing
            if y < 12, i < kept { kept = i }
        }
        for item in items[kept...] {
            if animated { fade(item.layer, remove: true) } else { item.layer.removeFromSuperlayer() }
        }
        items.removeSubrange(kept...)
    }

    private func move(_ layer: CALayer, to y: CGFloat, animated: Bool) {
        let from = (layer.presentation() ?? layer).position
        let to = CGPoint(x: layer.position.x, y: y)
        guard to != layer.position else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.position = to
        if animated {
            let slide = CABasicAnimation(keyPath: "position")
            slide.fromValue = NSValue(point: from)
            slide.toValue = NSValue(point: to)
            slide.duration = Self.moveDuration
            slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(slide, forKey: "slide")
        }
        CATransaction.commit()
    }

    private func fade(_ layer: CALayer, remove: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        CATransaction.setCompletionBlock { if remove { layer.removeFromSuperlayer() } }
        layer.opacity = 0
        CATransaction.commit()
    }

    // MARK: 渲染（胶囊底的位图，按 文字+颜色+字号+限宽 缓存；超长的文字末尾用省略号）

    private static func render(_ text: String, emotes: [String: URL], color: UInt32, fontSize: CGFloat, maxWidth: CGFloat, scale: CGFloat, own: Bool = false) -> CGImage? {
        let runs = DanmakuRun.split(text, emotes: emotes)
        let urls = runs.compactMap { if case .emote(let url) = $0 { return url } else { return nil } }
        let loaded = urls.filter { DanmakuEmotes.image($0) != nil }.count
        let key = "\(own)|\(text)|\(color)|\(Int(fontSize * 10))|\(Int(maxWidth))|\(Int(scale))|\(urls.count).\(loaded)" as NSString
        if let cached = imageCache.object(forKey: key) { return cached }
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let fill = NSColor(red: CGFloat((color >> 16) & 255) / 255, green: CGFloat((color >> 8) & 255) / 255,
                           blue: CGFloat(color & 255) / 255, alpha: 1)
        var textSize = (text as NSString).size(withAttributes: [.font: font])
        // 表情作为附件排进文字里，超长时和文字一起截断。
        let side = floor(textSize.height)
        let styled = NSMutableAttributedString()
        for run in runs {
            switch run {
            case .text(let piece): styled.append(NSAttributedString(string: piece))
            case .emote(let url):
                let attachment = NSTextAttachment()
                attachment.image = DanmakuEmotes.image(url).map { NSImage(cgImage: $0, size: NSSize(width: side, height: side)) }
                    ?? NSImage(size: NSSize(width: side, height: side))
                attachment.bounds = NSRect(x: 0, y: font.descender, width: side, height: side)
                styled.append(NSAttributedString(attachment: attachment))
            }
        }
        styled.addAttributes([.font: font, .foregroundColor: fill], range: NSRange(location: 0, length: styled.length))
        if !urls.isEmpty { textSize.width = styled.size().width }
        let padX: CGFloat = 10, padY: CGFloat = 5
        let w = min(ceil(textSize.width) + padX * 2, maxWidth), h = ceil(textSize.height) + padY * 2
        let pw = Int(ceil(w * scale)), ph = Int(ceil(h * scale))
        guard pw > 0, ph > 0, pw < 8000,
              let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        defer { NSGraphicsContext.current = previous }
        NSColor.black.withAlphaComponent(0.42).setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: w, height: h), xRadius: h / 2, yRadius: h / 2).fill()
        if own {
            NSColor.white.setStroke()
            let ring = NSBezierPath(roundedRect: NSRect(x: 1, y: 1, width: w - 2, height: h - 2), xRadius: (h - 2) / 2, yRadius: (h - 2) / 2)
            ring.lineWidth = 1.5; ring.stroke()
        }
        let truncating = NSMutableParagraphStyle()
        truncating.lineBreakMode = .byTruncatingTail
        styled.addAttribute(.paragraphStyle, value: truncating, range: NSRange(location: 0, length: styled.length))
        styled.draw(in: CGRect(x: padX, y: padY, width: w - padX * 2, height: ceil(textSize.height)))
        guard let image = ctx.makeImage() else { return nil }
        imageCache.setObject(image, forKey: key)
        return image
    }
}

// MARK: - SwiftUI 包装

struct SimpleDanmaku: NSViewRepresentable {
    let messages: [DanmakuMessage]
    let controller: PlaybackController
    let settings: SettingsStore
    var bottomInset: CGFloat = 0

    func makeNSView(context: Context) -> SimpleDanmakuView {
        let view = SimpleDanmakuView(frame: .zero)
        configure(view)
        return view
    }

    func updateNSView(_ view: SimpleDanmakuView, context: Context) { configure(view) }

    private func configure(_ view: SimpleDanmakuView) {
        view.currentTime = { [weak controller] in controller?.danmakuTime ?? 0 }
        view.isPlaying = { [weak controller] in controller?.isPlaying ?? false }
        view.playbackRate = { [weak controller] in Double(controller?.speed ?? 1) }
        view.seekGeneration = { [weak controller] in controller?.playbackSeekGeneration ?? 0 }
        view.opacity = settings.danmakuOpacity
        view.fontScale = settings.danmakuFontScale
        view.ownDanmaku = { [weak controller] in controller?.ownDanmaku }
        view.isFullscreen = controller.isVideoFullscreen
        view.bottomInset = bottomInset
        if view.messages.count != messages.count || view.messages.first?.id != messages.first?.id
            || view.messages.last?.id != messages.last?.id { view.messages = messages }
    }
}
