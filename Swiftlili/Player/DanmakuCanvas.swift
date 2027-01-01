import AppKit
import SwiftUI
import SwiftliliKit

/// Mac 自写弹幕引擎（默认），做法与 iOS 的 `DanmakuCanvasView` 一致：每条弹幕一个图层；播放中滚动弹幕交给
/// Core Animation，定时器只负责发射、回收和按视频时间对齐。三类弹幕按实际所在行互相避让。
///
/// 主线程只量文字宽度、排位置；有空位的弹幕才在后台画成位图，画好再放进图层。进出全屏字号会变，
/// 屏幕上的弹幕要全部重画，放在主线程会让画面停住。
///
/// 全屏安全上的约束（旧自绘引擎曾让整机卡死，原因未确认，改这里时不要破坏）：
/// - **不改任何图层的 `speed` / `timeOffset` / `beginTime`**：暂停、变速都是逐条移除或重加动画；
/// - 进出全屏整个视图重建（见 `DanmakuOverlay` 的 `.id`），尺寸连续变化时先清空，稳定后再摆放。
@MainActor
final class DanmakuCanvasView: NSView {
    private typealias Kind = DanmakuKind

    @MainActor private final class Item: DanmakuSlot {
        let message: DanmakuMessage
        let own: Bool
        /// 被点中停住时的视频时间。
        var heldAt: Double?
        let layer: CALayer
        let kind: DanmakuKind
        var start: Double           // 视频时间；变速 / 暂停时按屏幕上的实际位置微调
        var size: CGSize
        var width: CGFloat { size.width }
        /// 现在该显示哪张位图；后台画完时已经换了别的就丢弃。
        var bitmapKey: NSString
        let track: Int
        let duration: Double
        var anchor: (host: CFTimeInterval, elapsed: Double, rate: Double)?
        init(message: DanmakuMessage, own: Bool, layer: CALayer, kind: Kind, start: Double, bitmap: Bitmap, track: Int, duration: Double) {
            self.message = message; self.own = own; self.layer = layer; self.kind = kind; self.start = start
            self.size = bitmap.size; self.bitmapKey = bitmap.key
            self.track = track; self.duration = duration
        }
    }

    weak var controller: PlaybackController?
    var fontScale = 1.0 { didSet { if fontScale != oldValue { needsReset = true } } }
    var areaFraction = 0.72 { didSet { if areaFraction != oldValue { needsReset = true } } }
    var isFullscreen = false
    var opacity: Float = 1 { didSet { if opacity != oldValue { items.forEach { $0.layer.opacity = opacity } } } }

    private var source: [DanmakuMessage] = []
    /// 实际摆放用的列表 = 传进来的弹幕 + 本机记录的自己的弹幕。
    private var messages: [DanmakuMessage] = []
    private var items: [Item] = []
    private var timer: Timer?
    private var nextIndex = 0
    private var lastTime = 0.0
    private var needsReset = true
    private var lastSeek = -1
    private var lastOwnID: UInt64?
    private var pendingOwn: DanmakuMessage?
    private var lastSize = CGSize.zero
    private var sizeChangedAt: CFTimeInterval = 0

    private static let scrollDuration = DanmakuLayout.scrollDuration
    private static let fixedDuration = DanmakuLayout.fixedDuration
    private static let imageCache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>(); c.countLimit = 600; return c
    }()
    /// 画弹幕位图的后台队列。留出一半核心给视频和全屏动画。
    private let drawQueue = makeDrawQueue()
    /// 全屏过渡用的：画布换掉时不能跟着取消。
    private static let flightQueue = makeDrawQueue()
    private static func makeDrawQueue() -> OperationQueue {
        let q = OperationQueue()
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
        return q
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // macOS 12 上兄弟视图增减（长按倍速的提示出现 / 消失）会让系统在同一个窗口里再调一次这里，
        // 当成新挂载清空重画的话，整屏弹幕会闪一下。
        if window != nil, window === mountedWindow, timer != nil { return }
        mountedWindow = window
        stop()
        guard window != nil else { return }
        controller?.danmakuCanvases.add(self)
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        // 点击气泡用事件监听处理：画布本身不接收点击，气泡以外的点击照常落到播放器上。
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self, event.window === self.window else { return false }
                return self.click(self.convert(event.locationInWindow, from: nil))
            }
            return consumed ? nil : event
        }
        needsReset = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsReset = true
    }

    override func layout() {
        super.layout()
        guard bounds.size != lastSize else { return }
        lastSize = bounds.size
        sizeChangedAt = CACurrentMediaTime()
        removeAll()
        needsReset = true
    }

    func stop() {
        controller?.danmakuCanvases.remove(self)
        timer?.invalidate(); timer = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        removeAll()
    }

    /// 只是追加（新分段、自己发的、直播）时保留屏幕上的弹幕；过滤条件变了或列表变短才重建。
    func setMessages(_ new: [DanmakuMessage], rebuild: Bool) {
        let append = !rebuild && !new.isEmpty && new.count >= source.count
        source = new
        messages = DanmakuMarks.merged(new, cid: controller?.cid)
        if append, !needsReset { nextIndex = firstIndex(after: lastTime + 0.05) }
        else { needsReset = true }
    }

    private var metrics: DanmakuLayout {
        DanmakuLayout(size: bounds.size, fullscreen: isFullscreen, scale: fontScale, areaFraction: areaFraction)
    }
    /// 已经摆好弹幕，没有等着重建的。
    var isSettled: Bool { window != nil && !needsReset }
    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    // MARK: 每个 tick

    /// 点赞状态已经查到哪一段（视频时间起点）。
    private var likeSyncedFrom = -1e9

    /// 提前查接下来 30 秒弹幕的点赞状态，屏幕上的查到后原地重画。
    private func syncLikes(at now: Double) {
        guard let cid = controller?.cid, now < likeSyncedFrom || now > likeSyncedFrom + 20 else { return }
        // 视频和弹幕刚加载时列表可能还是空的，有内容了才记下进度。
        let ids = messages.filter { $0.time > now - 12 && $0.time < now + 30 }.map(\.id)
        guard !messages.isEmpty else { return }
        likeSyncedFrom = now                  // 这一段没有弹幕也记下，免得每帧重找
        guard !ids.isEmpty else { return }
        Task { [weak self] in
            let changed = await DanmakuMarks.sync(ids: ids, cid: cid)
            guard let self, !changed.isEmpty else { return }
            self.items.filter { changed.contains($0.message.id) }.forEach(self.redraw)
        }
    }

    private func tick() {
        guard let controller, bounds.width > 10, bounds.height > 10,
              CACurrentMediaTime() - sizeChangedAt > 0.3 else { return }
        let now = controller.danmakuTime
        guard now.isFinite else { return }
        if controller.playbackSeekGeneration != lastSeek {
            lastSeek = controller.playbackSeekGeneration
            needsReset = true
        }
        if now < lastTime - 0.3 || now > lastTime + max(2, Double(controller.speed) * 1.5) { needsReset = true }
        if needsReset { rebuild(at: now) }
        syncLikes(at: now)

        let playing = controller.isDanmakuAdvancing
        if playing {
            while nextIndex < messages.count, messages[nextIndex].time <= now + 0.03 {
                let m = messages[nextIndex]
                nextIndex += 1
                // 起飞时还没出场、已经一起排好的。
                if let flight = controller.danmakuFlight, flight.toFullscreen == isFullscreen, flight.handled.contains(m.id) { continue }
                guard m.time >= lastTime - 0.1 else { continue }
                spawn(m, at: max(m.time, now - 0.3))
            }
        }
        // 自己发的：轨道满了也要显示。视图重建时不把很早以前发的再放一遍。
        if let own = controller.ownDanmaku, own.id != lastOwnID {
            lastOwnID = own.id
            if abs(now - own.time) < 3 { pendingOwn = own }
        }
        if let own = pendingOwn, playing {
            pendingOwn = nil
            spawn(own, at: now, isOwn: true)
        }
        lastTime = now
        place(at: now, playing: playing, rate: max(0.1, Double(controller.danmakuRate)))
    }

    private func removeAll() {
        closeBubble()
        drawQueue.cancelAllOperations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        items.forEach { $0.layer.removeAllAnimations(); $0.layer.removeFromSuperlayer() }
        CATransaction.commit()
        items.removeAll()
    }

    private func rebuild(at now: Double) {
        needsReset = false
        likeSyncedFrom = -1e9
        removeAll()
        messages = DanmakuMarks.merged(source, cid: controller?.cid)
        nextIndex = firstIndex(after: now)
        if let flight = controller?.danmakuFlight, flight.toFullscreen == isFullscreen,
           flight.seekGeneration == controller?.playbackSeekGeneration, now >= flight.time - 0.3, now < flight.time + 5 {
            land(flight, at: now)
            return
        }
        var start = nextIndex
        while start > 0, messages[start - 1].time > now - Self.scrollDuration { start -= 1 }
        for i in start..<nextIndex { spawn(messages[i], at: messages[i].time, now: now) }
        lastTime = now
    }

    /// 随全屏过渡飞来的弹幕按排好的行接着走，途中该出场的补上。
    private func land(_ flight: DanmakuFlight, at now: Double) {
        for arrival in flight.arrivals where now - arrival.start < arrival.duration {
            add(arrival.message, bitmap: bitmap(for: arrival.message, own: arrival.own), own: arrival.own, kind: arrival.kind,
                start: arrival.start, track: arrival.track, duration: arrival.duration)
        }
        for message in messages[min(firstIndex(after: flight.time), nextIndex)..<nextIndex] where !flight.handled.contains(message.id) {
            spawn(message, at: message.time, now: now)
        }
        if let own = controller?.ownDanmaku, flight.handled.contains(own.id) { lastOwnID = own.id }
        lastTime = now
    }

    private func firstIndex(after time: Double) -> Int {
        var lo = 0, hi = messages.count
        while lo < hi { let mid = (lo + hi) / 2; if messages[mid].time <= time { lo = mid + 1 } else { hi = mid } }
        return lo
    }

    // MARK: 生成与避让

    private static func kind(of m: DanmakuMessage) -> Kind? {
        if DanmakuMode.isTop(m.mode) { return .top }
        if DanmakuMode.isBottom(m.mode) { return .bottom }
        return DanmakuMode.isScroll(m.mode) ? .scroll : nil
    }

    private func spawn(_ m: DanmakuMessage, at time: Double, now: Double? = nil, isOwn: Bool = false) {
        guard let kind = Self.kind(of: m) else { return }
        let duration = kind == .scroll ? Self.scrollDuration : Self.fixedDuration
        if let now, now - time >= duration { return }      // 补画时已经该消失的不占轨道

        let isOwn = isOwn || m.isOwn || DanmakuMarks.isOwn(m, cid: controller?.cid)
        let bitmap = bitmap(for: m, own: isOwn)
        let size = bitmap.size
        let metrics = metrics
        var track = (0..<metrics.trackCount).first {
            metrics.isFree($0, kind: kind, width: size.width, at: time, duration: duration, among: items)
        }
        if track == nil, isOwn {
            track = (0..<metrics.trackCount).min { a, b in
                items.filter { $0.track == a }.count < items.filter { $0.track == b }.count
            }
        }
        guard let track else { return }
        add(m, bitmap: bitmap, own: isOwn, kind: kind, start: time, track: track, duration: duration)
    }

    private func add(_ m: DanmakuMessage, bitmap: Bitmap, own isOwn: Bool, kind: Kind, start time: Double, track: Int, duration: Double) {
        let layer = CALayer()
        layer.contentsScale = scale
        layer.anchorPoint = .zero
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.bounds = CGRect(origin: .zero, size: bitmap.size)
        layer.opacity = opacity
        layer.isHidden = true                               // 由 place 摆好位置后再显示
        self.layer?.addSublayer(layer)
        CATransaction.commit()
        let item = Item(message: m, own: isOwn, layer: layer, kind: kind, start: time, bitmap: bitmap, track: track, duration: duration)
        items.append(item)
        draw(bitmap, for: item)
        loadEmotes(for: item)
    }

    /// 表情图还没下载到：先按留空的位置画，到了换一张同样大小的图。
    private func loadEmotes(for item: Item) {
        let missing = item.message.emotes.values.filter { DanmakuEmotes.image($0) == nil }
        guard !missing.isEmpty, item.message.text.contains("[") else { return }
        Task { [weak self, weak item] in
            await DanmakuEmotes.load(Array(missing))
            guard let self, let item else { return }
            let bitmap = self.bitmap(for: item.message, own: item.own)
            item.bitmapKey = bitmap.key
            self.draw(bitmap, for: item)
        }
    }

    /// 位图画好前图层是透明的，但位置和动画照常走，画好后直接出现在该在的地方。
    private func draw(_ bitmap: Bitmap, for item: Item) {
        drawImage(bitmap, on: drawQueue) { [weak self, weak item] image in
            guard let self, let item, item.bitmapKey == bitmap.key else { return }
            self.show(image, on: item)
        }
    }

    /// 缓存里有就当场回调，没有就在后台画好再回调。
    private func drawImage(_ bitmap: Bitmap, on queue: OperationQueue = DanmakuCanvasView.flightQueue,
                           then use: @escaping @MainActor (CGImage) -> Void) {
        if let cached = Self.imageCache.object(forKey: bitmap.key) { use(cached); return }
        queue.addOperation {
            guard let image = autoreleasepool(invoking: { bitmap.render() }) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    Self.imageCache.setObject(image, forKey: bitmap.key)
                    CATransaction.begin(); CATransaction.setDisableActions(true)
                    use(image)
                    CATransaction.commit()
                }
            }
        }
    }

    private func show(_ image: CGImage, on item: Item) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        item.layer.contents = image
        CATransaction.commit()
    }

    // MARK: 摆放

    private func place(at now: Double, playing: Bool, rate: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let w = bounds.width, metrics = metrics
        let host = CACurrentMediaTime()
        var alive: [Item] = []
        alive.reserveCapacity(items.count)
        for item in items {
            if item.heldAt != nil { alive.append(item); continue }
            var elapsed = now - item.start
            if elapsed >= item.duration { item.layer.removeFromSuperlayer(); continue }
            alive.append(item)
            if elapsed < -0.05 { item.layer.isHidden = true; continue }
            item.layer.isHidden = false
            let y = metrics.y(item.kind, item.track)
            guard item.kind == .scroll else {
                item.layer.position = CGPoint(x: (w - item.size.width) / 2, y: y)
                continue
            }
            if playing, let a = item.anchor, a.rate == rate, item.layer.animation(forKey: "scroll") != nil,
               abs(a.elapsed + (host - a.host) * a.rate - elapsed) < 0.1 { continue }
            var x = w - CGFloat(elapsed) * (w + item.size.width) / CGFloat(item.duration)
            // 正在飘的弹幕要改速度或停下时，从屏幕上现在的位置接着走。按视频时间重算会差出几个像素到几十像素，看起来是一跳。
            if item.anchor != nil, item.layer.animation(forKey: "scroll") != nil,
               let shown = item.layer.presentation()?.position.x {
                x = shown
                elapsed = Double((w - x) / (w + item.size.width)) * item.duration
                item.start = now - elapsed
            }
            guard playing else {
                item.layer.removeAnimation(forKey: "scroll")
                item.anchor = nil
                item.layer.position = CGPoint(x: x, y: y)
                continue
            }
            let move = CABasicAnimation(keyPath: "position.x")
            move.fromValue = x
            move.toValue = -item.size.width
            move.duration = (item.duration - elapsed) / rate
            move.timingFunction = CAMediaTimingFunction(name: .linear)
            move.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            // 图层自己的位置停在起点，终点靠动画停住（到时间由下一次 tick 回收）。位置若直接设到画面左外，
            // 有一帧在动画生效前渲染就会整屏弹幕一起消失（macOS 12 松开长按倍速时闪一下）。
            move.fillMode = .both
            move.isRemovedOnCompletion = false
            item.layer.position = CGPoint(x: x, y: y)
            item.layer.add(move, forKey: "scroll")
            item.anchor = (host, elapsed, rate)
        }
        items = alive
        CATransaction.commit()
    }

    // MARK: 全屏过渡

    /// 把屏幕上的弹幕和过渡期间会出场的滚动弹幕交给过渡动画，目标画面是 `size`（见 `DanmakuFlight`）。
    /// 每条都留在自己那一行。原图层不动，照常随画布清掉。
    func makeFlight(toFullscreen: Bool, size: CGSize) -> DanmakuFlight? {
        guard let controller, bounds.width > 10, size.width > 10 else { return nil }
        settle(controller)
        closeBubble()
        let now = controller.danmakuTime, host = CACurrentMediaTime()
        let rate = controller.isDanmakuAdvancing ? max(0.1, Double(controller.danmakuRate)) : 0
        let from = metrics
        let to = DanmakuLayout(size: size, fullscreen: toFullscreen, scale: fontScale, areaFraction: areaFraction)
        var arrivals: [DanmakuFlight.Arrival] = [], passengers: [DanmakuFlight.Passenger] = []
        var handled: Set<UInt64> = []

        func board(_ message: DanmakuMessage, own: Bool, kind: Kind, start: Double, duration: Double, track: Int, size: CGSize, contents: Any?) {
            let target = bitmap(for: message, own: own, fontSize: to.fontSize)
            let layer = CALayer()
            layer.contentsScale = scale
            layer.opacity = opacity
            layer.contents = contents
            // 目标字号的图画好就换上，落地后新画布也用这张。
            drawImage(target) { layer.contents = $0 }
            // 窗口里的字相对画面更大，同一行原来挨着的会叠上：后一条往右让一点，让不开的和固定弹幕就淡出。
            var landing: Double? = track < to.trackCount ? start : nil
            if !toFullscreen, landing != nil {
                landing = stride(from: 0, through: kind == .scroll ? Self.maxYield : 0, by: 0.1).map { start + $0 }.first {
                    to.isFree(track, kind: kind, width: target.size.width, at: $0, duration: duration, among: arrivals)
                } ?? (own ? start : nil)
            }
            if let landing {
                arrivals.append(.init(message: message, own: own, kind: kind, start: landing, duration: duration, track: track, width: target.size.width))
            }
            passengers.append(.init(layer: layer, kind: kind, elapsed: now - start, duration: duration, track: track,
                                    size: size, targetSize: target.size, delay: (landing ?? start) - start, fades: landing == nil))
            handled.insert(message.id)
        }

        for item in items.sorted(by: { $0.start < $1.start }) where !item.layer.isHidden {
            var start = item.start
            if item.kind == .scroll {
                // 以屏幕上看到的位置为准。
                let x = (item.layer.presentation() ?? item.layer).position.x
                start = now - Double((bounds.width - x) / (bounds.width + item.width)) * item.duration
            }
            board(item.message, own: item.own, kind: item.kind, start: start, duration: item.duration, track: item.track,
                  size: item.size, contents: item.layer.contents)
        }
        if rate > 0 {
            // 和目标画面里的比，落地后才不会互相碰到。
            for message in messages[nextIndex...] {
                guard message.time < now + 1.5 * rate else { break }
                guard Self.kind(of: message) == .scroll, !handled.contains(message.id) else { continue }
                let own = message.isOwn || DanmakuMarks.isOwn(message, cid: controller.cid)
                let width = bitmap(for: message, own: own, fontSize: to.fontSize).size.width
                let track = (0..<to.trackCount).first {
                    to.isFree($0, kind: .scroll, width: width, at: message.time, duration: Self.scrollDuration, among: arrivals)
                }
                guard let track = track ?? (own ? 0 : nil) else { handled.insert(message.id); continue }
                board(message, own: own, kind: .scroll, start: message.time, duration: Self.scrollDuration, track: track,
                      size: bitmap(for: message, own: own).size, contents: nil)
            }
        }
        guard !passengers.isEmpty else { return nil }
        return DanmakuFlight(passengers: passengers, arrivals: arrivals, handled: handled, from: from, to: to,
                             toFullscreen: toFullscreen, time: now, departure: host,
                             seekGeneration: controller.playbackSeekGeneration, rate: rate)
    }

    /// 退出全屏时一条弹幕最多往右让几秒的路程。
    private static let maxYield = 2.0

    /// 还没摆好（刚进全屏就退出）时马上摆好，不等尺寸停稳：要拿它起飞。
    private func settle(_ controller: PlaybackController) {
        guard needsReset else { return }
        let now = controller.danmakuTime
        guard now.isFinite else { return }
        lastSeek = controller.playbackSeekGeneration
        rebuild(at: now)
        place(at: now, playing: controller.isDanmakuAdvancing, rate: max(0.1, Double(controller.danmakuRate)))
    }

    // MARK: 气泡（点击弹幕：停住并弹出点赞 / 复制）

    private var held: Item?
    private var bubble: CALayer?
    private var bubbleGlass: FloatingGlassView?
    private var likeWidth: CGFloat = 0
    private var likeCount: Int?
    private var clickMonitor: Any?
    private weak var mountedWindow: NSWindow?
    private var bubbleToken = 0

    private func frame(of item: Item) -> CGRect {
        CGRect(origin: (item.layer.presentation() ?? item.layer).position, size: item.size)
    }

    /// 返回 true 表示这次点击用在了弹幕或气泡上，不再传给播放器。
    private func click(_ p: CGPoint) -> Bool {
        if let held, let bubble, bubble.frame.contains(p) {
            if p.x - bubble.frame.minX < likeWidth {
                toggleLike()
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(held.message.text, forType: .string)
                closeBubble()
            }
            return true
        }
        let wasOpen = held != nil
        closeBubble()
        // 底部留给播放控件。
        guard bounds.contains(p), p.y < bounds.height - 90,
              let item = items.last(where: { !$0.layer.isHidden && frame(of: $0).insetBy(dx: -4, dy: -2).contains(p) })
        else { return wasOpen }
        open(item)
        return true
    }

    private func scheduleClose() {
        bubbleToken += 1
        let token = bubbleToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.bubbleToken == token { self?.closeBubble() }
        }
    }

    private func open(_ item: Item) {
        let position = frame(of: item).origin
        CATransaction.begin(); CATransaction.setDisableActions(true)
        item.layer.removeAnimation(forKey: "scroll")
        item.layer.position = position
        item.anchor = nil
        CATransaction.commit()
        item.heldAt = lastTime
        held = item
        likeCount = nil
        showBubble()
        scheduleClose()
        guard let cid = controller?.cid, DanmakuMarks.isLikeable(item.message.id) else { return }
        Task { [weak self] in
            guard let stats = await DanmakuMarks.stats(id: item.message.id, cid: cid),
                  let self, self.held === item else { return }
            self.likeCount = stats.likes
            self.redraw(item)
            self.showBubble()
        }
    }

    private func toggleLike() {
        guard let item = held, let cid = controller?.cid, DanmakuMarks.isLikeable(item.message.id) else { return }
        let on = !DanmakuMarks.isLiked(item.message.id)
        scheduleClose()
        Task { [weak self] in
            do {
                try await DanmakuMarks.like(on, id: item.message.id, cid: cid)
                let stats = await DanmakuMarks.stats(id: item.message.id, cid: cid)
                guard let self, self.held === item else { return }
                self.likeCount = stats?.likes
                self.redraw(item)
                self.showBubble()
            } catch {
                guard let self, self.held === item else { return }
                self.showBubble(failure: error.localizedDescription)
            }
        }
    }

    /// 点赞状态变了，原地换图。只有个别几条，直接画，免得先看到旧图被拉伸。
    private func redraw(_ item: Item) {
        let bitmap = bitmap(for: item.message, own: item.own)
        guard let image = Self.imageCache.object(forKey: bitmap.key) ?? bitmap.render() else { return }
        Self.imageCache.setObject(image, forKey: bitmap.key)
        item.size = bitmap.size
        item.bitmapKey = bitmap.key
        CATransaction.begin(); CATransaction.setDisableActions(true)
        item.layer.contents = image
        item.layer.bounds = CGRect(origin: .zero, size: item.size)
        CATransaction.commit()
    }

    private static func symbol(_ name: String, size: CGFloat, color: NSColor) -> NSImage? {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)) else { return nil }
        return NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    private func showBubble(failure: String? = nil) {
        guard let item = held else { return }
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let liked = DanmakuMarks.isLiked(item.message.id)
        let likeable = controller?.cid != nil && DanmakuMarks.isLikeable(item.message.id)
        let title = failure ?? (!likeable ? "不可点赞" : (liked ? "已赞" : "点赞") + (likeCount.map { $0 > 0 ? " \($0)" : "" } ?? ""))
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let ink: NSColor = isDark ? .white : NSColor(white: 0, alpha: 0.9)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
        let icon = Self.symbol(liked ? "hand.thumbsup.fill" : "hand.thumbsup", size: 13,
                               color: liked ? NSColor(red: 251 / 255, green: 114 / 255, blue: 153 / 255, alpha: 1) : ink)
        let titleSize = (title as NSString).size(withAttributes: attributes)
        let copyWidth = ceil(("复制" as NSString).size(withAttributes: attributes).width)
        likeWidth = 12 + (icon?.size.width ?? 0) + 5 + ceil(titleSize.width) + 10
        let size = CGSize(width: likeWidth + 1 + 10 + copyWidth + 12, height: 28)
        guard let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        if let icon { icon.draw(at: CGPoint(x: 12, y: (28 - icon.size.height) / 2), from: .zero, operation: .sourceOver, fraction: 1) }
        let y = (28 - titleSize.height) / 2
        (title as NSString).draw(at: CGPoint(x: likeWidth - 10 - ceil(titleSize.width), y: y), withAttributes: attributes)
        ink.withAlphaComponent(0.2).setFill()
        CGRect(x: likeWidth, y: 7, width: 1, height: 14).fill()
        ("复制" as NSString).draw(at: CGPoint(x: likeWidth + 11, y: y), withAttributes: attributes)
        NSGraphicsContext.restoreGraphicsState()
        let target = frame(of: item)
        var origin = CGPoint(x: min(max(8, target.midX - size.width / 2), bounds.width - size.width - 8), y: target.maxY + 2)
        if origin.y + size.height > bounds.height - 4 { origin.y = target.minY - size.height - 2 }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let glass = bubbleGlass ?? FloatingGlassView(cornerRadius: 14)
        glass.frame = CGRect(origin: origin, size: size)
        if bubbleGlass == nil { addSubview(glass); glass.layer?.zPosition = 9; bubbleGlass = glass }
        let bubbleLayer = bubble ?? CALayer()
        bubbleLayer.contents = ctx.makeImage()
        bubbleLayer.contentsScale = scale
        bubbleLayer.frame = CGRect(origin: origin, size: size)
        bubbleLayer.zPosition = 10
        if bubble == nil { layer?.addSublayer(bubbleLayer); bubble = bubbleLayer }
        CATransaction.commit()
    }

    private func closeBubble() {
        bubbleToken += 1
        bubble?.removeFromSuperlayer(); bubble = nil
        bubbleGlass?.removeFromSuperview(); bubbleGlass = nil
        guard let item = held else { return }
        held = nil
        guard let heldAt = item.heldAt else { return }
        item.heldAt = nil
        if item.kind == .scroll {
            let speed = (bounds.width + item.size.width) / CGFloat(item.duration)
            item.start = lastTime - Double((bounds.width - item.layer.position.x) / speed)
        } else {
            item.start += lastTime - heldAt
        }
    }

    // MARK: 文字位图（按 文字+颜色+字号 缓存）

    /// 一条弹幕位图的内容和尺寸。尺寸在主线程量好用来排位置，`render` 可以在任意线程执行。
    private struct Bitmap: @unchecked Sendable {
        let key: NSString
        let text: NSString
        let color: UInt32
        let font: NSFont
        let scale: CGFloat
        let own: Bool
        let flame: CGImage?
        let thumb: CGImage?
        let textWidth: CGFloat
        let size: CGSize
        /// 正文按段排：文字，或一个和文字等高的表情方格（图还没下载到时留空）。
        let pieces: [(text: String?, image: CGImage?, width: CGFloat)]

        init(key: NSString, text: NSString, pieces runs: [(text: String?, image: CGImage?)], color: UInt32, font: NSFont, scale: CGFloat, own: Bool, flame: CGImage?, thumb: CGImage?) {
            self.key = key; self.text = text; self.color = color; self.font = font; self.scale = scale
            self.own = own; self.flame = flame; self.thumb = thumb
            let measured = text.size(withAttributes: [.font: font])
            let side = floor(measured.height)
            let pieces = runs.map { run in
                (text: run.text, image: run.image,
                 // 没有表情时整条就是一段，不用再量一遍。
                 width: runs.count == 1 && run.text != nil ? ceil(measured.width) : run.text.map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) } ?? side + 2)
            }
            self.pieces = pieces
            textWidth = pieces.reduce(0) { $0 + $1.width }
            let icons = [flame, thumb].compactMap { $0 }.reduce(0) { $0 + CGFloat($1.width) / scale + 5 }
            size = CGSize(width: textWidth + (own ? 22 : 6) + icons, height: ceil(measured.height) + (own ? 10 : 6))
        }

        func render() -> CGImage? {
            DanmakuCanvasView.rasterize(size, scale: scale) { ctx in
                var origin = CGPoint(x: 3, y: 3)
                if own {
                    // 自己发的：半透明黑底 + 白色圆角描边。
                    let rect = CGRect(origin: .zero, size: size).insetBy(dx: 1.5, dy: 1.5)
                    let path = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
                    NSColor.black.withAlphaComponent(0.45).setFill(); path.fill()
                    NSColor.white.setStroke(); path.lineWidth = 1.5; path.stroke()
                    origin = CGPoint(x: 11, y: 5)
                }
                func place(_ icon: CGImage, x: CGFloat) -> CGFloat {
                    let s = CGSize(width: CGFloat(icon.width) / scale, height: CGFloat(icon.height) / scale)
                    ctx.draw(icon, in: CGRect(origin: CGPoint(x: x, y: (size.height - s.height) / 2), size: s))
                    return s.width + 5
                }
                if let flame { origin.x += place(flame, x: origin.x - 1) }
                let fill = NSColor(red: CGFloat((color >> 16) & 255) / 255, green: CGFloat((color >> 8) & 255) / 255,
                                   blue: CGFloat(color & 255) / 255, alpha: 1)
                var x = origin.x
                for piece in pieces {
                    if let run = piece.text as NSString? {
                        let at = CGPoint(x: x, y: origin.y)
                        run.draw(at: at, withAttributes: [.font: font, .strokeColor: NSColor.black, .strokeWidth: 3])
                        run.draw(at: at, withAttributes: [.font: font, .foregroundColor: fill])
                    } else if let image = piece.image {
                        ctx.draw(image, in: CGRect(x: x + 1, y: origin.y, width: piece.width - 2, height: piece.width - 2))
                    }
                    x += piece.width
                }
                if let thumb { _ = place(thumb, x: origin.x + textWidth + 5) }
            }
        }
    }

    private func bitmap(for m: DanmakuMessage, own: Bool, fontSize size: CGFloat? = nil) -> Bitmap {
        let fontSize = size ?? metrics.fontSize
        let liked = DanmakuMarks.isLiked(m.id)
        var emotes = 0, loaded = 0
        let pieces: [(text: String?, image: CGImage?)] = DanmakuRun.split(m.text, emotes: m.emotes).map {
            switch $0 {
            case .text(let run): return (run, nil)
            case .emote(let url):
                let image = DanmakuEmotes.image(url)
                emotes += 1
                if image != nil { loaded += 1 }
                return (nil, image)
            }
        }
        let key = "\(m.text)|\(m.color)|\(Int(fontSize * 10))|\(Int(scale))|\(own)|\(m.isHighLiked)|\(liked)|\(emotes).\(loaded)" as NSString
        if let known = Self.measured[key] { return known }
        let bitmap = Bitmap(key: key, text: m.text as NSString, pieces: pieces, color: m.color,
                      font: .systemFont(ofSize: fontSize, weight: .semibold), scale: scale, own: own,
                      flame: m.isHighLiked ? icon(.flame, fontSize) : nil, thumb: liked ? icon(.thumb, fontSize) : nil)
        if Self.measured.count > 1500 { Self.measured.removeAll() }
        Self.measured[key] = bitmap
        return bitmap
    }

    /// 量过尺寸的弹幕：全屏过渡排落点、新画布接手时都要同一批，量文字是其中最慢的一步。
    private static var measured: [NSString: Bitmap] = [:]

    private enum Icon: String { case flame, thumb }
    private static var icons: [String: CGImage] = [:]

    /// 图标在主线程画好一次，后台只贴图。
    private func icon(_ icon: Icon, _ fontSize: CGFloat) -> CGImage? {
        let key = "\(icon.rawValue)|\(Int(fontSize * 10))|\(Int(scale))"
        if let cached = Self.icons[key] { return cached }
        let image: CGImage?
        switch icon {
        case .flame:
            // 高赞弹幕：文字前加一个带描边的火焰图标（点赞手势容易被看成“我赞过”）。
            let point = fontSize * 0.8
            guard let edge = Self.symbol("flame.fill", size: point, color: .black),
                  let face = Self.symbol("flame.fill", size: point, color: NSColor(red: 1, green: 149 / 255, blue: 0, alpha: 1))
            else { return nil }
            image = Self.rasterize(CGSize(width: ceil(face.size.width) + 2, height: ceil(face.size.height) + 2), scale: scale) { _ in
                for (dx, dy) in [(-1, -1), (-1, 0), (-1, 1), (0, -1), (0, 1), (1, -1), (1, 0), (1, 1)] {
                    edge.draw(at: CGPoint(x: 1 + dx, y: 1 + dy), from: .zero, operation: .sourceOver, fraction: 0.85)
                }
                face.draw(at: CGPoint(x: 1, y: 1), from: .zero, operation: .sourceOver, fraction: 1)
            }
        case .thumb:
            // 我点过赞：文字后面加一个粉色点赞手势（和前面的高赞火焰可以同时出现）。
            guard let face = Self.symbol("hand.thumbsup.fill", size: fontSize * 0.75,
                                         color: NSColor(red: 251 / 255, green: 114 / 255, blue: 153 / 255, alpha: 1)) else { return nil }
            image = Self.rasterize(CGSize(width: ceil(face.size.width), height: ceil(face.size.height)), scale: scale) { _ in
                face.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
            }
        }
        Self.icons[key] = image
        return image
    }

    /// 像素格式用 Core Animation 的原生排列，提交图层时不用再转换。
    nonisolated private static func rasterize(_ size: CGSize, scale: CGFloat, _ draw: (CGContext) -> Void) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        draw(ctx)
        return ctx.makeImage()
    }
}

/// 滚动 / 固定弹幕覆层（自写引擎）。
struct DanmakuCanvasOverlay: NSViewRepresentable {
    let messages: [DanmakuMessage]
    let controller: PlaybackController
    let isFullscreen: Bool
    let filter: DanmakuFilterSettings
    var fontScale: Double = 1
    var area: Double = 0.72
    var opacity: Double = 1

    final class Coordinator {
        var count = -1
        var firstID: UInt64?
        var lastID: UInt64?
        var filter = DanmakuFilterSettings()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> DanmakuCanvasView {
        let view = DanmakuCanvasView(frame: .zero)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: DanmakuCanvasView, context: Context) {
        view.controller = controller
        view.isFullscreen = isFullscreen
        view.fontScale = fontScale
        view.areaFraction = area
        view.opacity = Float(opacity)
        let c = context.coordinator
        guard c.count != messages.count || c.firstID != messages.first?.id
                || c.lastID != messages.last?.id || c.filter != filter else { return }
        view.setMessages(messages, rebuild: c.filter != filter)
        c.count = messages.count; c.firstID = messages.first?.id; c.lastID = messages.last?.id; c.filter = filter
    }

    static func dismantleNSView(_ view: DanmakuCanvasView, coordinator: Coordinator) {
        view.stop()
    }
}
