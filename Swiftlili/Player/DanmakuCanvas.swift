import AppKit
import IOSurface
import SwiftUI

/// 弹幕引擎。**滚动弹幕改为单图层绘制**：所有弹幕每帧画进同一块 IOSurface 缓冲，整个弹幕只占 1 个图层、没有任何 Core Animation 动画。
/// （原先每条弹幕一个图层 + 一个位移动画，全屏 + 拖进度条会让整机的窗口服务卡死；见项目记录。）
///
/// 两种形式：
/// - **正常弹幕**：滚动（右→左）+ 顶部 / 底部固定。每条弹幕是一个预渲染好的位图图层，
///   一个线性位移动画交给渲染服务器去跑；暂停 / 倍速只是改根图层的时间速率；
///   所有弹幕**同一速度（像素/秒）**，所以后面的永远追不上前面的，轨道不重叠。
/// - **简洁弹幕**：画面右侧的安静弹幕流 —— 只占约 30% 宽，最多 5 行小胶囊，
///   新的淡入、旧的淡出，不遮挡画面中心；弹幕高峰自动限流到可读的速度。
///
/// 时间基准是**视频时间**（不是墙钟）：这样暂停、倍速、跳转都自然正确 —— 根图层的 `speed` 等于倍速，
/// 暂停时为 0；跳转时清空后按视频时间把应该还在屏幕上的弹幕重新放回去。
@MainActor
final class DanmakuCanvasView: NSView {
    enum Style { case scrolling, simple }

    // MARK: 外部输入

    var style: Style = .scrolling { didSet { if style != oldValue { reset() } } }
    var messages: [DanmakuMessage] = [] { didSet { reset() } }
    var opacity: Double = 0.9 { didSet { layer?.opacity = Float(opacity) } }
    var area: Double = 0.75 { didSet { if area != oldValue { reset() } } }
    var fontScale: Double = 1 { didSet { if fontScale != oldValue { reset() } } }
    var speedScale: Double = 1 { didSet { if speedScale != oldValue { reset() } } }
    var isFullscreen = false { didSet { if isFullscreen != oldValue { reset() } } }

    /// 取视频时间 / 状态的回调（避免引擎依赖具体播放器类）。
    var currentTime: () -> Double = { 0 }
    var isPlaying: () -> Bool = { false }
    var playbackRate: () -> Double = { 1 }
    var seekGeneration: () -> Int = { 0 }

    // MARK: 内部状态

    private let root = CALayer()
    /// 滚动 / 固定弹幕的唯一图层，内容是 IOSurface 缓冲（三缓冲轮换）。
    private let canvasLayer = CALayer()
    private var surfaces: [IOSurface] = []
    private var surfaceIndex = 0
    private var surfacePixelSize = CGSize.zero
    private var canvasDirty = true
    private var refVideo = 0.0, refWall = 0.0, lastReported = -1.0
    private struct Sprite {
        let image: CGImage
        let size: CGSize
        let y: CGFloat
        let start: Double
        let travel: Double      // 0 = 固定弹幕
        let from: CGFloat
        let to: CGFloat
        let end: Double
    }
    private var sprites: [Sprite] = []
    private var timer: Timer?
    private var nextIndex = 0
    private var lastTime = 0.0
    private var lastSeek = -1
    private var lastPlaying = false
    private var lastRate = 1.0
    private var needsReset = true

    /// 一条正在显示的弹幕。
    private struct Live { let layer: CALayer; let endTime: Double }
    private var live: [Live] = []
    /// 简洁模式：从新到旧排列（下标 0 在最上面）。和 `live` 分开管理，淡出中的不会被重复处理。
    private var simpleItems: [Live] = []

    /// 所有弹幕共用一张轨道占用表：每条轨道"什么视频时间之后空闲"。
    /// 滚动弹幕 = 尾巴完全进入屏幕之后；顶部固定 = 从第 0 条往下找；底部固定 = 从最后一条往上找。
    private var laneFreeAt: [Double] = []
    /// 这条轨道上最后一条弹幕**完全离开屏幕**的视频时间（固定弹幕要等整条轨道空了才能放）。
    private var laneBusyUntil: [Double] = []

    private let fixedDuration = 4.0
    private var simpleTimes: [Double] = []     // 简洁模式：最近显示过的视频时间（限流用）

    private var fontSize: CGFloat { (isFullscreen ? 26 : 19) * CGFloat(fontScale) }
    private var laneHeight: CGFloat { ceil(fontSize * 1.5) }
    /// 滚动速度（点/视频秒）：以"穿过一个画面宽度"的基准时长算，标准 9 秒。
    private var pixelsPerSecond: CGFloat { max(bounds.width, 300) / CGFloat(9.0 / speedScale) }

    private static let imageCache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>(); c.countLimit = 1500; return c
    }()

    // MARK: 生命周期

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.opacity = Float(opacity)
        root.frame = bounds
        // 不要再翻转：本视图 `isFlipped == true`，它的图层坐标已经是 y 向下，轨道 0 就在画面顶部。
        layer?.addSublayer(root)
        canvasLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        canvasLayer.magnificationFilter = .nearest
        layer?.addSublayer(canvasLayer)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }       // 弹幕不拦截鼠标

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate(); timer = nil
        guard window != nil else { return }
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    override func layout() {
        super.layout()
        root.frame = bounds
        canvasLayer.frame = bounds
        if bounds.size != lastSize { lastSize = bounds.size; needsReset = true; lastChange = CACurrentMediaTime() }
    }
    private var lastSize: CGSize = .zero
    private var lastChange: CFTimeInterval = 0

    func reset() { needsReset = true }

    // MARK: 每个 tick（20Hz，只做轻量判断；动画本身由渲染服务器跑）

    private func tick() {
        guard bounds.width > 10, bounds.height > 10 else { return }
        let playing = isPlaying()
        let rate = max(0.1, playbackRate())
        let now = currentTime()

        // 跳转 / 数据变化 / 尺寸变化：清空后按视频时间重建。
        let seek = seekGeneration()
        if seek != lastSeek { lastSeek = seek; needsReset = true; lastChange = CACurrentMediaTime() }
        if !needsReset, now < lastTime - 0.3 || now > lastTime + max(2, rate * 1.5) { needsReset = true; lastChange = CACurrentMediaTime() }
        // 重建要等"安静"一会儿再做：连续点两下进度条只重建一次（之前每次跳转都立刻拆掉再新建上百个图层）。
        if needsReset, CACurrentMediaTime() - lastChange > 0.3 { rebuild(at: now) }
        if needsReset { return }     // 还在等安静期：先不补放、不推进

        // 暂停 / 倍速：改根图层的时间速率（暂停时冻结在当前位置）。
        if playing != lastPlaying || rate != lastRate {
            applyTiming(playing: playing, rate: rate)
            lastPlaying = playing; lastRate = rate
        }

        removeExpired(at: now)
        // 视频时间以约 10Hz 更新；两次更新之间按墙钟外推，弹幕才走得平滑。
        let wall = CACurrentMediaTime()
        if now != lastReported { lastReported = now; refVideo = now; refWall = wall }
        let t = playing ? min(refVideo + (wall - refWall) * rate, refVideo + 0.35) : refVideo
        if (style == .scrolling && playing) || canvasDirty { drawCanvas(at: t) }
        guard playing else { lastTime = now; return }

        // 生成这一段时间里到点的弹幕。
        while nextIndex < messages.count, messages[nextIndex].time <= now + 0.05 {
            let m = messages[nextIndex]
            nextIndex += 1
            guard m.time >= lastTime - 0.1 else { continue }
            spawn(m, now: now, lag: max(0, now - m.time))
        }
        lastTime = now
    }

    /// 暂停 / 恢复 / 改倍速。根图层的本地时间 = 视频时间轴上的"弹幕时间"：
    /// 暂停 = `speed 0` 并把 `timeOffset` 定在当前本地时间；恢复 = 从这个本地时间继续以新速率走。
    private func applyTiming(playing: Bool, rate: Double) {
        let local = localTime
        root.speed = 0
        root.timeOffset = local
        root.beginTime = 0
        guard playing else { return }
        root.timeOffset = 0
        root.speed = Float(rate)
        root.beginTime = root.convertTime(CACurrentMediaTime(), from: nil) - local
    }

    /// 根图层当前的本地时间（暂停时就是 `timeOffset`）。
    private var localTime: CFTimeInterval {
        root.speed == 0 ? root.timeOffset : root.convertTime(CACurrentMediaTime(), from: nil)
    }

    // MARK: 重建

    private func rebuild(at now: Double) {
        needsReset = false
        for l in live { l.layer.removeFromSuperlayer() }
        live.removeAll()
        sprites.removeAll()
        canvasDirty = true
        simpleItems.removeAll()
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        // 本地时间冻结在 0：之后加入的弹幕动画都以它为基准，随后 `applyTiming` 按播放状态让它走起来。
        root.speed = 0; root.timeOffset = 0; root.beginTime = 0
        lastPlaying = false; lastRate = 0          // 强制下一次 tick 重设时间速率

        let lanes = max(1, Int((bounds.height * CGFloat(area)) / laneHeight))
        FlightRecorder.log("弹幕重建 style=\(style) 弹幕数=\(messages.count) 画布=\(Int(bounds.width))x\(Int(bounds.height)) 轨道=\(lanes) now=\(Int(now))")
        laneFreeAt = Array(repeating: -1, count: lanes)
        laneBusyUntil = Array(repeating: -1, count: lanes)
        simpleTimes.removeAll()

        // 二分找到 now 的位置，再把最近一段（滚动弹幕穿过屏幕的时长）里的弹幕放回去。
        let window = Double(bounds.width + 400) / Double(pixelsPerSecond)
        var lo = 0, hi = messages.count
        while lo < hi { let mid = (lo + hi) / 2; if messages[mid].time <= now { lo = mid + 1 } else { hi = mid } }
        nextIndex = lo
        var start = lo
        while start > 0, messages[start - 1].time > now - (style == .simple ? 3 : window) { start -= 1 }
        for i in max(start, lo - 40)..<lo { spawn(messages[i], now: now, lag: max(0, now - messages[i].time)) }
        lastTime = now
    }

    // MARK: 生成

    private func spawn(_ m: DanmakuMessage, now: Double, lag: Double) {
        switch style {
        case .scrolling: spawnScrolling(m, now: now, lag: lag)
        case .simple: spawnSimple(m, now: now)
        }
    }

    private func spawnScrolling(_ m: DanmakuMessage, now: Double, lag: Double) {
        guard m.mode >= 1, m.mode <= 6 else { return }
        let image = Self.render(m.text, color: m.color, fontSize: fontSize, scale: backingScale)
        guard let image else { return }
        let size = CGSize(width: CGFloat(image.width) / backingScale, height: CGFloat(image.height) / backingScale)
        let v = pixelsPerSecond
        if m.mode == 4 || m.mode == 5 {                       // 底部 / 顶部：居中停留 4 秒
            let indices = m.mode == 5 ? Array(laneFreeAt.indices) : Array(laneFreeAt.indices.reversed())
            // 整条轨道都空了才放；拥挤时丢弃这条固定弹幕（不压在滚动文字上）。
            guard let lane = indices.first(where: { laneFreeAt[$0] <= m.time && laneBusyUntil[$0] <= m.time }) else { return }
            laneFreeAt[lane] = m.time + fixedDuration
            laneBusyUntil[lane] = m.time + fixedDuration
            let end = m.time + fixedDuration
            guard end > now else { return }
            let x = (bounds.width - size.width) / 2
            sprites.append(Sprite(image: image, size: size, y: CGFloat(lane) * laneHeight + 4, start: m.time, travel: 0, from: x, to: x, end: end))
            canvasDirty = true
            return
        }

        // 滚动：找一条"上一条已经完全进入屏幕"的轨道（同速度 → 不会追尾）。
        guard let lane = laneFreeAt.firstIndex(where: { $0 <= m.time }) else { return }
        laneFreeAt[lane] = m.time + Double(size.width / v) + 0.4
        laneBusyUntil[lane] = m.time + Double(bounds.width + size.width) / Double(v)
        let travel = Double(bounds.width + size.width) / Double(v)
        let end = m.time + travel
        guard end > now else { return }
        let reverse = m.mode == 6
        let from = reverse ? -size.width : bounds.width
        let to = reverse ? bounds.width : -size.width
        // 位置是视频时间的纯函数：x(t) = from + (to - from) * (t - start) / travel。补放、暂停、倍速、跳转都不需要特殊处理。
        sprites.append(Sprite(image: image, size: size, y: CGFloat(lane) * laneHeight + 4, start: m.time, travel: travel, from: from, to: to, end: end))
        canvasDirty = true
    }

    // MARK: 单图层绘制

    private func ensureSurfaces() -> Bool {
        let scale = backingScale
        let w = Int(bounds.width * scale), h = Int(bounds.height * scale)
        guard w > 0, h > 0, w < 8192, h < 8192 else { return false }
        if surfacePixelSize == CGSize(width: w, height: h), surfaces.count == 3 { return true }
        let props: [IOSurfacePropertyKey: Any] = [
            .width: w, .height: h, .bytesPerElement: 4,
            .pixelFormat: 0x42475241 as UInt32          // 'BGRA'
        ]
        let made = (0..<3).compactMap { _ in IOSurface(properties: props) }
        guard made.count == 3 else { return false }
        surfaces = made
        surfacePixelSize = CGSize(width: w, height: h)
        canvasLayer.contentsScale = scale
        return true
    }

    private func drawCanvas(at t: Double) {
        guard ensureSurfaces() else { return }
        surfaceIndex = (surfaceIndex + 1) % surfaces.count
        let surface = surfaces[surfaceIndex]
        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        let w = Int(surfacePixelSize.width), h = Int(surfacePixelSize.height)
        memset(surface.baseAddress, 0, surface.bytesPerRow * h)
        if let ctx = CGContext(data: surface.baseAddress, width: w, height: h, bitsPerComponent: 8,
                               bytesPerRow: surface.bytesPerRow,
                               space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            let scale = backingScale
            ctx.scaleBy(x: scale, y: scale)
            let height = bounds.height
            for sp in sprites {
                let x: CGFloat
                if sp.travel > 0 {
                    let progress = min(1, max(0, (t - sp.start) / sp.travel))
                    x = sp.from + (sp.to - sp.from) * CGFloat(progress)
                } else {
                    guard t >= sp.start, t <= sp.end else { continue }
                    x = sp.from
                }
                guard x < bounds.width, x + sp.size.width > 0 else { continue }
                ctx.draw(sp.image, in: CGRect(x: x, y: height - sp.y - sp.size.height, width: sp.size.width, height: sp.size.height))
            }
        }
        canvasLayer.contents = surface
        canvasDirty = false
    }

    private func spawnSimple(_ m: DanmakuMessage, now: Double) {
        guard m.mode >= 1, m.mode <= 6 else { return }
        // 限流：1 秒内最多出 3 条，否则读不过来。
        simpleTimes.removeAll { $0 < m.time - 1 }
        guard simpleTimes.count < 3 else { return }
        simpleTimes.append(m.time)
        let image = Self.render(m.text, color: m.color, fontSize: max(13, fontSize * 0.72), scale: backingScale, pill: true)
        guard let image else { return }
        let size = CGSize(width: CGFloat(image.width) / backingScale, height: CGFloat(image.height) / backingScale)
        let layer = CALayer()
        layer.contents = image
        layer.contentsScale = backingScale
        let maxW = bounds.width * 0.3
        let w = min(size.width, maxW)
        layer.bounds = CGRect(x: 0, y: 0, width: w, height: size.height)
        layer.contentsRect = CGRect(x: 0, y: 0, width: w / size.width, height: 1)     // 太长的文字只显示前面一段
        layer.anchorPoint = CGPoint(x: 1, y: 0)
        // 新的在最上面一行，旧的依次往下推；超过 5 行的最老一条淡出。
        layer.position = CGPoint(x: bounds.width - 12, y: 12)
        layer.opacity = 0
        root.addSublayer(layer)
        simpleItems.insert(Live(layer: layer, endTime: now + 5), at: 0)
        while simpleItems.count > 5 { fade(simpleItems.removeLast().layer, remove: true) }
        layoutSimple(step: size.height + 6)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        layer.opacity = 1
        CATransaction.commit()
    }

    /// 按顺序摆放简洁弹幕的各行（带位移动画）。
    private func layoutSimple(step: CGFloat) {
        for (i, item) in simpleItems.enumerated() { move(item.layer, toY: 12 + CGFloat(i) * step) }
    }

    private func move(_ layer: CALayer, toY y: CGFloat) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.22)
        layer.position = CGPoint(x: layer.position.x, y: y)
        CATransaction.commit()
    }

    private func fade(_ layer: CALayer, remove: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        CATransaction.setCompletionBlock { if remove { layer.removeFromSuperlayer() } }
        layer.opacity = 0
        CATransaction.commit()
    }

    private func add(_ layer: CALayer, endTime: Double) {
        root.addSublayer(layer)
        live.append(Live(layer: layer, endTime: endTime))
    }

    private func removeExpired(at now: Double) {
        if !sprites.isEmpty {
            let before = sprites.count
            sprites.removeAll { now >= $0.end + 0.2 }
            if sprites.count != before { canvasDirty = true }
        }
        if style == .simple, !simpleItems.isEmpty {
            let before = simpleItems.count
            for item in simpleItems where now >= item.endTime { fade(item.layer, remove: true) }
            simpleItems.removeAll { now >= $0.endTime }
            if simpleItems.count != before, let h = simpleItems.first?.layer.bounds.height { layoutSimple(step: h + 6) }
        }
        guard !live.isEmpty else { return }
        var keep: [Live] = []
        for item in live {
            if now >= item.endTime || item.layer.superlayer == nil {
                if style == .simple, item.layer.superlayer != nil { fade(item.layer, remove: true) }
                else { item.layer.removeFromSuperlayer() }
            } else { keep.append(item) }
        }
        live = keep
    }

    // MARK: 渲染（带描边的位图，按 文字+颜色+字号 缓存）

    private var backingScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    private static func render(_ text: String, color: UInt32, fontSize: CGFloat, scale: CGFloat, pill: Bool = false) -> CGImage? {
        let key = "\(text)|\(color)|\(Int(fontSize * 10))|\(Int(scale))|\(pill)" as NSString
        if let cached = imageCache.object(forKey: key) { return cached }
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let fill = NSColor(red: CGFloat((color >> 16) & 255) / 255, green: CGFloat((color >> 8) & 255) / 255,
                           blue: CGFloat(color & 255) / 255, alpha: 1)
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        let padX: CGFloat = pill ? 10 : 3, padY: CGFloat = pill ? 5 : 3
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
        if pill {
            NSColor.black.withAlphaComponent(0.42).setFill()
            NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: w, height: h), xRadius: h / 2, yRadius: h / 2).fill()
        }
        let origin = CGPoint(x: padX, y: padY)
        if !pill {   // 描边：保证在任何画面上都可读
            (text as NSString).draw(at: origin, withAttributes: [.font: font, .foregroundColor: fill,
                                                                 .strokeColor: NSColor.black.withAlphaComponent(0.85), .strokeWidth: 3.2])
        }
        (text as NSString).draw(at: origin, withAttributes: [.font: font, .foregroundColor: fill])
        guard let image = ctx.makeImage() else { return nil }
        imageCache.setObject(image, forKey: key)
        return image
    }
}

// MARK: - SwiftUI 包装

struct DanmakuCanvas: NSViewRepresentable {
    let messages: [DanmakuMessage]
    let style: DanmakuCanvasView.Style
    let controller: MPVPlaybackController
    let settings: SettingsStore

    func makeNSView(context: Context) -> DanmakuCanvasView {
        let view = DanmakuCanvasView(frame: .zero)
        configure(view)
        return view
    }

    func updateNSView(_ view: DanmakuCanvasView, context: Context) { configure(view) }

    private func configure(_ view: DanmakuCanvasView) {
        view.currentTime = { [weak controller] in controller?.timeSeconds ?? 0 }
        view.isPlaying = { [weak controller] in controller?.isPlaying ?? false }
        view.playbackRate = { [weak controller] in Double(controller?.speed ?? 1) }
        view.seekGeneration = { [weak controller] in controller?.playbackSeekGeneration ?? 0 }
        view.style = style
        view.opacity = settings.danmakuOpacity
        view.area = settings.danmakuArea
        view.fontScale = settings.danmakuFontScale
        view.speedScale = settings.danmakuSpeed
        view.isFullscreen = controller.isVideoFullscreen
        if view.messages.count != messages.count || view.messages.first?.id != messages.first?.id
            || view.messages.last?.id != messages.last?.id { view.messages = messages }
    }
}
