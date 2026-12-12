import AppKit
import SwiftUI

/// 简洁弹幕：画面右侧的安静弹幕流 —— 只占约 30% 宽，最多 5 行小胶囊，新的淡入、旧的淡出，不遮挡画面中心；
/// 弹幕高峰自动限流到可读的速度（1 秒最多 3 条）。
///
/// 时间基准是视频时间：跳转 / 暂停 / 倍速都自然正确。滚动弹幕不在这里 —— 那部分用 DanmakuKit（见 `DanmakuKitOverlay`）。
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
    var currentTime: () -> Double = { 0 }
    private var lastOwnID: UInt64?
    var ownDanmaku: DanmakuMessage? {
        didSet {
            guard let own = ownDanmaku, own.id != lastOwnID else { return }
            lastOwnID = own.id
            guard abs(currentTime() - own.time) < 3 else { return }
            spawn(own, now: currentTime(), own: true)
        }
    }
    var isPlaying: () -> Bool = { false }
    var seekGeneration: () -> Int = { 0 }

    // MARK: 内部状态

    private struct Live { let layer: CALayer; let endTime: Double; var isOwn = false }
    private var items: [Live] = []             // 从新到旧（下标 0 在最上面）
    private var recentTimes: [Double] = []     // 限流用：最近显示过的视频时间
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
        recentTimes.removeAll()
        var lo = 0, hi = messages.count
        while lo < hi { let mid = (lo + hi) / 2; if messages[mid].time <= now { lo = mid + 1 } else { hi = mid } }
        nextIndex = lo
        var start = lo
        while start > 0, messages[start - 1].time > now - 3 { start -= 1 }
        for i in start..<lo { spawn(messages[i], now: now) }
        lastTime = now
    }

    private func expire(at now: Double) {
        guard !items.isEmpty else { return }
        let before = items.count
        for item in items where now >= item.endTime { fade(item.layer, remove: true) }
        items.removeAll { now >= $0.endTime }
        if items.count != before, let h = items.first?.layer.bounds.height { layoutRows(step: h + 6) }
    }

    // MARK: 生成与排布

    /// `own`：自己发的弹幕，不受限流 / 上限约束，白色描边，停留更久。
    private func spawn(_ m: DanmakuMessage, now: Double, own: Bool = false) {
        if !own {
            guard m.mode >= 1, m.mode <= 6 else { return }
            recentTimes.removeAll { $0 < m.time - 1 }
            guard recentTimes.count < 3 else { return }
            recentTimes.append(m.time)
        }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        guard let image = Self.render(m.text, color: m.color, fontSize: max(13, fontSize * 0.72), scale: scale, own: own) else { return }
        let size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        let layer = CALayer()
        layer.contents = image
        layer.contentsScale = scale
        let w = min(size.width, bounds.width * 0.3)
        layer.bounds = CGRect(x: 0, y: 0, width: w, height: size.height)
        layer.contentsRect = CGRect(x: 0, y: 0, width: w / size.width, height: 1)     // 太长的文字只显示前面一段
        layer.anchorPoint = CGPoint(x: 1, y: 0)
        layer.position = CGPoint(x: bounds.width - 12, y: 12)
        layer.opacity = 0
        self.layer?.addSublayer(layer)
        items.insert(Live(layer: layer, endTime: now + (own ? 7 : 5), isOwn: own), at: 0)
        while items.count > 5, let i = items.lastIndex(where: { !$0.isOwn }) { fade(items.remove(at: i).layer, remove: true) }
        layoutRows(step: size.height + 6)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        layer.opacity = 1
        CATransaction.commit()
    }

    private func layoutRows(step: CGFloat) {
        for (i, item) in items.enumerated() {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.22)
            item.layer.position = CGPoint(x: item.layer.position.x, y: 12 + CGFloat(i) * step)
            CATransaction.commit()
        }
    }

    private func fade(_ layer: CALayer, remove: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        CATransaction.setCompletionBlock { if remove { layer.removeFromSuperlayer() } }
        layer.opacity = 0
        CATransaction.commit()
    }

    // MARK: 渲染（胶囊底的位图，按 文字+颜色+字号 缓存）

    private static func render(_ text: String, color: UInt32, fontSize: CGFloat, scale: CGFloat, own: Bool = false) -> CGImage? {
        let key = "\(own)|\(text)|\(color)|\(Int(fontSize * 10))|\(Int(scale))" as NSString
        if let cached = imageCache.object(forKey: key) { return cached }
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let fill = NSColor(red: CGFloat((color >> 16) & 255) / 255, green: CGFloat((color >> 8) & 255) / 255,
                           blue: CGFloat(color & 255) / 255, alpha: 1)
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        let padX: CGFloat = 10, padY: CGFloat = 5
        let w = ceil(textSize.width) + padX * 2, h = ceil(textSize.height) + padY * 2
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
        (text as NSString).draw(at: CGPoint(x: padX, y: padY), withAttributes: [.font: font, .foregroundColor: fill])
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

    func makeNSView(context: Context) -> SimpleDanmakuView {
        let view = SimpleDanmakuView(frame: .zero)
        configure(view)
        return view
    }

    func updateNSView(_ view: SimpleDanmakuView, context: Context) { configure(view) }

    private func configure(_ view: SimpleDanmakuView) {
        view.currentTime = { [weak controller] in controller?.timeSeconds ?? 0 }
        view.isPlaying = { [weak controller] in controller?.isPlaying ?? false }
        view.seekGeneration = { [weak controller] in controller?.playbackSeekGeneration ?? 0 }
        view.opacity = settings.danmakuOpacity
        view.fontScale = settings.danmakuFontScale
        view.ownDanmaku = controller.ownDanmaku
        view.isFullscreen = controller.isVideoFullscreen
        if view.messages.count != messages.count || view.messages.first?.id != messages.first?.id
            || view.messages.last?.id != messages.last?.id { view.messages = messages }
    }
}
