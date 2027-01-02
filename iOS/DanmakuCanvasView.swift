import SwiftUI
import UIKit
import SwiftliliKit

/// iOS 版弹幕画布：滚动 / 顶部 / 底部弹幕。
///
/// 位置是**视频时间的函数**。播放中滚动弹幕交给 Core Animation（渲染进程逐帧移动，主线程忙也不掉帧）；
/// `CADisplayLink` 只负责发射、回收，以及在暂停 / 缓冲 / 跳转 / 变速时按视频时间重新对齐。
@MainActor
final class DanmakuCanvasView: UIView {
    // MARK: 输入

    var cid: Int64?
    /// 实际摆放用的列表 = 传进来的弹幕 + 本机记录的自己的弹幕。
    private var shown: [DanmakuMessage] = []
    var messages: [DanmakuMessage] = [] {
        didSet {
            shown = DanmakuMarks.merged(messages, cid: cid)
            // 追加新分段：只重算发射下标；变短 / 换视频才重建。
            if messages.count >= oldValue.count, !needsReset { nextIndex = firstIndex(after: lastTime + 0.05) }
            else { needsReset = true }
        }
    }
    var currentTime: () -> Double = { 0 }
    var isPlaying: () -> Bool = { false }
    var playbackRate: () -> Double = { 1 }
    var isEnabled = true { didSet { if isEnabled != oldValue { needsReset = true; isHidden = !isEnabled } } }
    /// 透明度设在每条弹幕自己的图层上，不设在画布上：那样画面每变一次，整屏弹幕都要先离屏合成一遍。
    var displayOpacity: Double = 0.9 { didSet { if displayOpacity != oldValue { applyOpacity() } } }
    /// 显示区域：滚动弹幕占画面高度的比例（0.25 / 0.5 / 0.75 / 1）。
    var areaFraction: Double = 0.75 { didSet { if areaFraction != oldValue { needsReset = true } } }
    var fontScale: Double = 1 { didSet { if fontScale != oldValue { needsReset = true } } }

    // MARK: 内部状态

    private enum Kind { case scroll, top, bottom }

    @MainActor private final class Item {
        let message: DanmakuMessage
        let own: Bool
        /// 被点中停住时的视频时间。
        var heldAt: Double?
        let layer: CALayer
        let kind: Kind
        var start: Double           // 视频时间；变速 / 暂停时按屏幕上的实际位置微调
        var width: CGFloat
        /// 现在该显示哪张位图；后台画完时已经换了别的就丢弃。
        var bitmapKey: NSString
        let track: Int
        let duration: Double        // 视频时间里的停留长度
        /// 正在跑的滚动动画是从哪一刻、哪个进度、什么倍速开始的；nil = 没有动画。
        var anchor: (host: CFTimeInterval, elapsed: Double, rate: Double)?
        init(message: DanmakuMessage, own: Bool, layer: CALayer, kind: Kind, start: Double, bitmap: Bitmap, track: Int, duration: Double) {
            self.message = message; self.own = own; self.layer = layer; self.kind = kind; self.start = start; self.width = bitmap.size.width; self.bitmapKey = bitmap.key; self.track = track; self.duration = duration
        }
    }

    private var items: [Item] = []
    private lazy var special = SpecialDanmakuStage(host: layer, contentsScale: UIScreen.main.scale)
    /// 高级弹幕（mode 7）：单独一层，每帧按视频时间算位置。
    var specialMessages: [DanmakuMessage] = [] { didSet { special.setMessages(specialMessages) } }
    private var displayLink: CADisplayLink?
    private var nextIndex = 0
    /// 点赞状态已经查到哪一段（视频时间起点）。
    private var likeSyncedFrom = -1e9
    private var lastTime = 0.0
    private var needsReset = true
    private var lastSize: CGSize = .zero

    private static let scrollDuration = 8.0     // 一条滚动弹幕从右到左走完的视频秒数
    private static let fixedDuration = 4.0
    private static let imageCache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>(); c.countLimit = 600; return c
    }()
    /// 画弹幕位图的后台队列。主线程只量文字、排位置：弹幕多的视频大半排不下，不用画；
    /// 旋转、进出全屏时整屏要重画，放在主线程会卡住动画。
    private let drawQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = max(2, ProcessInfo.processInfo.activeProcessorCount / 3)
        return queue
    }()

    private func applyOpacity() {
        let opacity = Float(displayOpacity)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        items.forEach { $0.layer.opacity = opacity }
        bubble?.opacity = opacity
        CATransaction.commit()
        // 高级弹幕常常叠着拼图案，必须整层一起变淡；没有高级弹幕时这一层是空的，不占开销。
        special.opacity = opacity
    }

    // MARK: 生命周期

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        backgroundColor = .clear
        #if os(iOS)
        Self.instances.add(self)
        #endif
        applyOpacity()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        displayLink?.invalidate(); displayLink = nil
        guard window != nil else { return }
        let link = CADisplayLink(target: DisplayLinkProxy { [weak self] in self?.tick() }, selector: #selector(DisplayLinkProxy.fire))
        // 高刷屏按 120 帧摆放弹幕；系统在低电量模式 / 发热时仍会自行降档。
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
        needsReset = true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastSize { lastSize = bounds.size; needsReset = true }
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        if safeTop() != topReserve { needsReset = true }
    }

    // MARK: 排版参数

    /// 顶部让出的高度：竖着全屏时画布顶到屏幕上沿，弹幕从灵动岛 / 刘海下面开始排。
    private var topReserve: CGFloat = 0
    /// 画布压在顶部安全区里的那一段；内联播放时画布本来就在安全区下面，算出来是 0。
    private func safeTop() -> CGFloat {
        guard let window, bounds.height > bounds.width else { return 0 }
        var top = window.safeAreaInsets.top
        #if os(iOS)
        top = max(top, StatusBarStyleCenter.shared.reservedTop)
        #endif
        return max(0, top - convert(bounds, to: window).minY)
    }
    private var fontSize: CGFloat { max(12, min(26, bounds.height * 0.075)) * CGFloat(fontScale) }
    private var lineHeight: CGFloat { ceil(fontSize * 1.4) }
    private var scrollTrackCount: Int { max(1, Int((bounds.height - topReserve) * 0.82 * CGFloat(areaFraction) / lineHeight)) }
    private var fixedTrackCount: Int { max(1, Int(bounds.height * 0.25 / lineHeight)) }

    // MARK: 每一帧

    private func tick() {
        guard isEnabled, bounds.width > 10, bounds.height > 10 else { return }
        let now = currentTime()
        if now < lastTime - 0.3 || now > lastTime + 2.5 { needsReset = true }
        if needsReset { rebuild(at: now) }

        if isPlaying() {
            while nextIndex < shown.count, shown[nextIndex].time <= now + 0.03 {
                let m = shown[nextIndex]
                nextIndex += 1
                guard m.time >= lastTime - 0.1 else { continue }
                spawn(m, at: max(m.time, now - 0.3))
            }
        }
        lastTime = now
        place(at: now)
        #if os(iOS)
        syncLikes(at: now)
        #endif
        special.update(at: now, bounds: bounds)
    }

    #if os(iOS)
    /// 提前查接下来 30 秒弹幕的点赞状态，屏幕上的查到后原地重画。
    private func syncLikes(at now: Double) {
        guard let cid, now < likeSyncedFrom || now > likeSyncedFrom + 20 else { return }
        let ids = shown[firstIndex(after: now - Self.scrollDuration)..<firstIndex(after: now + 30)].map(\.id)
        guard !shown.isEmpty else { return }
        likeSyncedFrom = now                  // 这一段没有弹幕也记下，免得每帧重找
        guard !ids.isEmpty else { return }
        Task { [weak self] in
            let changed = await DanmakuMarks.sync(ids: ids, cid: cid)
            guard let self, !changed.isEmpty else { return }
            self.items.filter { changed.contains($0.message.id) }.forEach(self.redraw)
        }
    }
    #endif

    private func rebuild(at now: Double) {
        needsReset = false
        topReserve = safeTop()
        likeSyncedFrom = -1e9
        shown = DanmakuMarks.merged(messages, cid: cid)
        closeBubble()
        special.clear()
        drawQueue.cancelAllOperations()
        items.forEach { $0.layer.removeFromSuperlayer() }
        items.removeAll()
        nextIndex = firstIndex(after: now)
        // 把"此刻应该还在屏幕上"的弹幕按各自的发射时间补出来，位置由时间函数算出。
        var start = nextIndex
        while start > 0, shown[start - 1].time > now - Self.scrollDuration { start -= 1 }
        for i in start..<nextIndex { spawn(shown[i], at: shown[i].time) }
        lastTime = now
    }

    private func firstIndex(after time: Double) -> Int {
        var lo = 0, hi = shown.count
        while lo < hi { let mid = (lo + hi) / 2; if shown[mid].time <= time { lo = mid + 1 } else { hi = mid } }
        return lo
    }

    // MARK: 生成

    /// 刚发出的弹幕：发送完成时视频时间已经越过它的时间点，按时间轮询不会再放它，这里直接放上屏幕。
    func showNow(_ m: DanmakuMessage) {
        guard isEnabled, bounds.width > 0 else { return }
        // 滚动弹幕往前拨 1 秒：暂停着发送时也能立刻看到，不会停在画面右边外面。
        spawn(m, at: currentTime() - (DanmakuMode.isScroll(m.mode) ? 1 : 0))
    }

    private func spawn(_ m: DanmakuMessage, at time: Double) {
        let kind: Kind
        if DanmakuMode.isTop(m.mode) { kind = .top }
        else if DanmakuMode.isBottom(m.mode) { kind = .bottom }
        else if DanmakuMode.isScroll(m.mode) { kind = .scroll }
        else { return }

        let own = m.isOwn || DanmakuMarks.isOwn(m, cid: cid)
        if own, items.contains(where: { $0.message.id == m.id }) { return }
        let bitmap = self.bitmap(for: m, own: own)
        let size = bitmap.size
        let duration = kind == .scroll ? Self.scrollDuration : Self.fixedDuration
        var free = freeTrack(kind: kind, width: size.width, at: time, duration: duration)
        // 自己发的弹幕轨道满了也要显示：放到弹幕最少的一行。
        if free == nil, own {
            free = (0..<(kind == .scroll ? scrollTrackCount : fixedTrackCount)).min { a, b in
                items.filter { $0.track == a }.count < items.filter { $0.track == b }.count
            }
        }
        guard let track = free else { return }

        let layer = CALayer()
        layer.contentsScale = bitmap.scale
        layer.bounds = CGRect(origin: .zero, size: size)
        layer.anchorPoint = .zero
        layer.opacity = Float(displayOpacity)
        self.layer.addSublayer(layer)
        let item = Item(message: m, own: own, layer: layer, kind: kind, start: time, bitmap: bitmap, track: track, duration: duration)
        items.append(item)
        draw(bitmap, for: item)
        // 表情图还没下载到：位置先空着，到了换一张同样大小的图。
        let missing = m.emotes.values.filter { m.text.contains("[") && DanmakuEmotes.image($0) == nil }
        if !missing.isEmpty {
            Task { [weak self, weak item] in
                await DanmakuEmotes.load(Array(missing))
                guard let self, let item, item.layer.superlayer != nil else { return }
                let bitmap = self.bitmap(for: m, own: own)
                item.bitmapKey = bitmap.key
                self.draw(bitmap, for: item)
            }
        }
    }

    /// 缓存里有就当场换上，没有就在后台画。画好前图层是空的，但位置和动画照常走，画好后直接出现在该在的地方。
    private func draw(_ bitmap: Bitmap, for item: Item) {
        if let cached = Self.imageCache.object(forKey: bitmap.key) { show(cached, on: item); return }
        drawQueue.addOperation { [weak self, weak item] in
            guard let image = autoreleasepool(invoking: { bitmap.render() }) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    Self.imageCache.setObject(image, forKey: bitmap.key)
                    guard let self, let item, item.bitmapKey == bitmap.key else { return }
                    self.show(image, on: item)
                }
            }
        }
    }

    private func show(_ image: CGImage, on item: Item) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        item.layer.contents = image
        CATransaction.commit()
    }

    private func trackY(_ kind: Kind, _ track: Int) -> CGFloat {
        switch kind {
        case .scroll, .top: return topReserve + 4 + CGFloat(track) * lineHeight
        case .bottom: return bounds.height - 4 - lineHeight * CGFloat(track + 1) - bounds.height * 0.06
        }
    }

    /// 找一条不会和已有弹幕相撞的轨道；找不到就丢掉这条（高峰期限流，不堆叠）。
    /// 滚动与顶部 / 底部弹幕共用同一批行，所以三类弹幕之间也要互相避让。
    private func freeTrack(kind: Kind, width: CGFloat, at time: Double, duration: Double) -> Int? {
        let count = kind == .scroll ? scrollTrackCount : fixedTrackCount
        for track in 0..<count {
            let candidates = items.filter { $0.track == track && ($0.kind == .bottom) == (kind == .bottom) }
            if candidates.allSatisfy({ !conflicts(newKind: kind, width: width, start: time, duration: duration, with: $0) }) {
                return track
            }
        }
        return nil
    }

    private func conflicts(newKind: Kind, width: CGFloat, start: Double, duration: Double, with old: Item) -> Bool {
        switch (newKind, old.kind) {
        case (.scroll, .scroll):
            return !clear(old: old, new: width, at: start)
        case (.top, _), (.bottom, _), (_, .top), (_, .bottom):
            // 至少一方是固定弹幕：在两者同时存在的时间段里取样，看水平范围是否相交。
            let end = min(start + duration, old.start + old.duration)
            let begin = max(start, old.start)
            if begin >= end { return false }
            var t = begin
            while t <= end {
                let a = xRange(kind: newKind, width: width, start: start, duration: duration, at: t)
                let b = xRange(kind: old.kind, width: old.width, start: old.start, duration: old.duration, at: t)
                if a.lowerBound < b.upperBound + 8, b.lowerBound < a.upperBound + 8 { return true }
                t += 0.5
            }
            return false
        }
    }

    private func xRange(kind: Kind, width: CGFloat, start: Double, duration: Double, at t: Double) -> Range<CGFloat> {
        let w = bounds.width
        switch kind {
        case .scroll:
            let speed = (w + width) / CGFloat(duration)
            let x = w - CGFloat(t - start) * speed
            return x..<(x + width)
        case .top, .bottom:
            let x = (w - width) / 2
            return x..<(x + width)
        }
    }

    /// 新弹幕（宽 `width`，在 `time` 从右缘出发）与同轨道上的旧弹幕既不会一出生就叠上，也不会中途追尾。
    private func clear(old: Item, new width: CGFloat, at time: Double) -> Bool {
        let w = bounds.width
        let oldSpeed = (w + old.width) / CGFloat(old.duration)
        let newSpeed = (w + width) / CGFloat(Self.scrollDuration)
        let oldTail = w - CGFloat(time - old.start) * oldSpeed + old.width
        if oldTail < -1 { return true }                          // 旧的已经走出屏幕
        if oldTail > w - 14 { return false }                     // 旧的尾巴还没离开右缘
        // 旧的走出左缘的时刻，新的头部还没追上它（头部 x 仍 ≥ 0 即未追尾）。
        let exitTime = old.start + Double((w + old.width) / oldSpeed)
        let newHeadAtExit = w - CGFloat(exitTime - time) * newSpeed
        return newHeadAtExit >= 0
    }

    // MARK: 摆放

    private func place(at now: Double) {
        let playing = isPlaying()
        let rate = max(playbackRate(), 0.1)
        let host = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let w = bounds.width
        var alive: [Item] = []
        alive.reserveCapacity(items.count)
        for item in items {
            if item.heldAt != nil { alive.append(item); continue }
            var elapsed = now - item.start
            if elapsed >= item.duration { item.layer.removeFromSuperlayer(); continue }
            alive.append(item)
            if elapsed < 0 { item.layer.isHidden = true; continue }
            item.layer.isHidden = false
            let y = trackY(item.kind, item.track)
            switch item.kind {
            case .scroll:
                let speed = (w + item.width) / CGFloat(item.duration)
                // 动画还在且与视频时间对得上就不动它。
                if playing, let a = item.anchor, a.rate == rate, item.layer.animation(forKey: "scroll") != nil,
                   abs(a.elapsed + (host - a.host) * a.rate - elapsed) < 0.1 { continue }
                var x = w - CGFloat(elapsed) * speed
                // 正在飘的弹幕要改速度或停下时，从屏幕上现在的位置接着走；按视频时间重算会差几个像素，看起来是一跳。
                if item.anchor != nil, item.layer.animation(forKey: "scroll") != nil,
                   let shown = item.layer.presentation()?.position.x {
                    x = shown
                    elapsed = Double((w - x) / speed)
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
                move.toValue = -item.width
                move.duration = (item.duration - elapsed) / rate
                move.timingFunction = CAMediaTimingFunction(name: .linear)
                move.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
                item.layer.position = CGPoint(x: -item.width, y: y)
                item.layer.add(move, forKey: "scroll")
                item.anchor = (host, elapsed, rate)
            case .top, .bottom:
                item.layer.position = CGPoint(x: (w - item.width) / 2, y: y)
            }
        }
        items = alive
        CATransaction.commit()
    }

    // MARK: 气泡（点中弹幕：停住并弹出点赞 / 复制）

    private var held: Item?
    private var bubble: CALayer?
    private var likeWidth: CGFloat = 0
    private var likeCount: Int?
    private var bubbleToken = 0

    #if os(iOS)
    private static let instances = NSHashTable<DanmakuCanvasView>.weakObjects()

    /// 播放器单击先交给这里（`point` 是窗口坐标）；返回 true 表示点在弹幕或气泡上。
    static func handleTap(at point: CGPoint) -> Bool {
        instances.allObjects.contains { $0.window != nil && !$0.isHidden && $0.tap($0.convert(point, from: nil)) }
    }

    private func frame(of item: Item) -> CGRect {
        CGRect(origin: (item.layer.presentation() ?? item.layer).position, size: item.layer.bounds.size)
    }

    private func tap(_ p: CGPoint) -> Bool {
        if let held, let bubble, bubble.frame.insetBy(dx: -4, dy: -6).contains(p) {
            if p.x - bubble.frame.minX < likeWidth { toggleLike() }
            else { UIPasteboard.general.string = held.message.text; closeBubble() }
            return true
        }
        let wasOpen = held != nil
        closeBubble()
        guard bounds.contains(p),
              let item = items.last(where: { !$0.layer.isHidden && frame(of: $0).insetBy(dx: -4, dy: -2).contains(p) })
        else { return wasOpen }
        open(item)
        return true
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
        guard let cid, DanmakuMarks.isLikeable(item.message.id) else { return }
        Task { [weak self] in
            guard let stats = await DanmakuMarks.stats(id: item.message.id, cid: cid),
                  let self, self.held === item else { return }
            self.likeCount = stats.likes
            self.redraw(item)
            self.showBubble()
        }
    }

    private func scheduleClose() {
        bubbleToken += 1
        let token = bubbleToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.bubbleToken == token { self?.closeBubble() }
        }
    }

    private func toggleLike() {
        guard let item = held, let cid, DanmakuMarks.isLikeable(item.message.id) else { return }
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

    private func redraw(_ item: Item) {
        // 只有个别几条，直接画，免得先看到旧图被拉伸。
        let bitmap = bitmap(for: item.message, own: item.own)
        guard let image = Self.imageCache.object(forKey: bitmap.key) ?? bitmap.render() else { return }
        Self.imageCache.setObject(image, forKey: bitmap.key)
        item.width = bitmap.size.width
        item.bitmapKey = bitmap.key
        CATransaction.begin(); CATransaction.setDisableActions(true)
        item.layer.contents = image
        item.layer.bounds = CGRect(origin: .zero, size: bitmap.size)
        CATransaction.commit()
    }

    private func showBubble(failure: String? = nil) {
        guard let item = held else { return }
        let font = UIFont.systemFont(ofSize: 14, weight: .semibold)
        let liked = DanmakuMarks.isLiked(item.message.id)
        let likeable = cid != nil && DanmakuMarks.isLikeable(item.message.id)
        let title = failure ?? (!likeable ? "不可点赞" : (liked ? "已赞" : "点赞") + (likeCount.map { $0 > 0 ? " \($0)" : "" } ?? ""))
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
        let icon = UIImage(systemName: liked ? "hand.thumbsup.fill" : "hand.thumbsup",
                           withConfiguration: UIImage.SymbolConfiguration(font: font))?
            .withTintColor(liked ? UIColor(red: 251 / 255, green: 114 / 255, blue: 153 / 255, alpha: 1) : .white, renderingMode: .alwaysOriginal)
        let titleWidth = ceil((title as NSString).size(withAttributes: attributes).width)
        let copyWidth = ceil(("复制" as NSString).size(withAttributes: attributes).width)
        likeWidth = 14 + (icon?.size.width ?? 0) + 5 + titleWidth + 12
        let size = CGSize(width: likeWidth + 1 + 12 + copyWidth + 14, height: 36)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            UIColor.black.withAlphaComponent(0.92).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 18).fill()
            icon?.draw(at: CGPoint(x: 14, y: (36 - (icon?.size.height ?? 0)) / 2))
            let y = (36 - font.lineHeight) / 2
            (title as NSString).draw(at: CGPoint(x: likeWidth - 12 - titleWidth, y: y), withAttributes: attributes)
            UIColor.white.withAlphaComponent(0.25).setFill()
            UIRectFill(CGRect(x: likeWidth, y: 9, width: 1, height: 18))
            ("复制" as NSString).draw(at: CGPoint(x: likeWidth + 13, y: y), withAttributes: attributes)
        }
        let target = frame(of: item)
        var origin = CGPoint(x: min(max(8, target.midX - size.width / 2), bounds.width - size.width - 8), y: target.maxY + 4)
        if origin.y + size.height > bounds.height - 4 { origin.y = target.minY - size.height - 4 }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let bubbleLayer = bubble ?? CALayer()
        bubbleLayer.contents = image.cgImage
        bubbleLayer.contentsScale = image.scale
        bubbleLayer.frame = CGRect(origin: origin, size: size)
        bubbleLayer.zPosition = 10
        bubbleLayer.opacity = Float(displayOpacity)
        if bubble == nil { layer.addSublayer(bubbleLayer); bubble = bubbleLayer }
        CATransaction.commit()
    }
    #endif

    private func closeBubble() {
        bubbleToken += 1
        bubble?.removeFromSuperlayer(); bubble = nil
        guard let item = held else { return }
        held = nil
        guard let heldAt = item.heldAt else { return }
        item.heldAt = nil
        if item.kind == .scroll {
            // 从停住的位置接着走。
            let speed = (bounds.width + item.width) / CGFloat(item.duration)
            item.start = lastTime - Double((bounds.width - item.layer.position.x) / speed)
        } else {
            item.start += lastTime - heldAt
        }
    }

    // MARK: 文字位图（描边文字，按 文字+颜色+字号 缓存）

    /// 一条弹幕位图的内容和尺寸。尺寸在主线程量好用来排位置，`render` 可以在任意线程执行。
    private struct Bitmap: @unchecked Sendable {
        let key: NSString
        let scale: CGFloat
        let size: CGSize
        fileprivate let pieces: [(text: String?, image: CGImage?, width: CGFloat)]
        fileprivate let font: UIFont
        fileprivate let fill: UIColor
        fileprivate let textSize: CGSize
        fileprivate let flame: UIImage?
        fileprivate let thumb: UIImage?
        fileprivate let own: Bool

        private var pad: CGFloat { own ? 8 : 0 }

        init(key: NSString, text: String, runs: [(text: String?, image: CGImage?)], color: UInt32, fontSize: CGFloat, lineHeight: CGFloat,
             scale: CGFloat, hot: Bool, liked: Bool, own: Bool) {
            self.key = key; self.scale = scale; self.own = own
            let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
            self.font = font
            fill = UIColor(red: CGFloat((color >> 16) & 255) / 255, green: CGFloat((color >> 8) & 255) / 255,
                           blue: CGFloat(color & 255) / 255, alpha: 1)
            func width(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }
            var textSize = (text as NSString).size(withAttributes: [.font: font])
            // 有表情时按段量宽度；表情占一个和文字等高的方格。没有表情时整条就是一段，不用再量一遍。
            let side = floor(textSize.height)
            let single = runs.count == 1 && runs[0].text != nil ? ceil(textSize.width) : nil
            pieces = runs.map { ($0.text, $0.image, single ?? $0.text.map(width) ?? side + 2) }
            if single == nil { textSize.width = pieces.reduce(0) { $0 + $1.width } }
            self.textSize = textSize
            // 高赞弹幕：文字前加一个带描边的火焰图标（点赞手势容易被看成“我赞过”）。
            flame = hot ? UIImage(systemName: "flame.fill",
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: fontSize * 0.8, weight: .semibold)) : nil
            // 我点过赞：文字后面加一个粉色点赞手势（和前面的高赞火焰可以同时出现）。
            thumb = liked ? UIImage(systemName: "hand.thumbsup.fill",
                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: fontSize * 0.75, weight: .semibold)) : nil
            let icons = [flame, thumb].compactMap { $0 }.reduce(0) { $0 + ceil($1.size.width) + 5 }
            size = CGSize(width: ceil(textSize.width) + 4 + icons + (own ? 16 : 0), height: lineHeight)
        }

        func render() -> CGImage? {
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            let lineHeight = size.height, side = floor(textSize.height)
            let lead = flame.map { ceil($0.size.width) + 5 } ?? 0
            let outline: [NSAttributedString.Key: Any] = [.font: font, .strokeColor: UIColor.black.withAlphaComponent(0.85), .strokeWidth: 5]
            let body: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fill]
            return UIGraphicsImageRenderer(size: size, format: format).image { _ in
                if own {
                    // 自己发的：半透明黑底 + 白色圆角描边。
                    let path = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1),
                                            cornerRadius: size.height / 2)
                    UIColor.black.withAlphaComponent(0.45).setFill(); path.fill()
                    UIColor.white.setStroke(); path.lineWidth = 1.5; path.stroke()
                }
                if let flame {
                    let at = CGPoint(x: 2 + pad, y: (lineHeight - flame.size.height) / 2)
                    let edge = flame.withTintColor(UIColor.black.withAlphaComponent(0.85), renderingMode: .alwaysOriginal)
                    for (dx, dy) in [(-1, -1), (-1, 0), (-1, 1), (0, -1), (0, 1), (1, -1), (1, 0), (1, 1)] {
                        edge.draw(at: CGPoint(x: at.x + CGFloat(dx), y: at.y + CGFloat(dy)))
                    }
                    flame.withTintColor(UIColor(red: 1, green: 149 / 255, blue: 0, alpha: 1), renderingMode: .alwaysOriginal).draw(at: at)
                }
                if let thumb {
                    thumb.withTintColor(UIColor(red: 251 / 255, green: 114 / 255, blue: 153 / 255, alpha: 1), renderingMode: .alwaysOriginal)
                        .draw(at: CGPoint(x: 2 + pad + lead + ceil(textSize.width) + 5, y: (lineHeight - thumb.size.height) / 2))
                }
                var x = 2 + pad + lead
                for piece in pieces {
                    if let text = piece.text as NSString? {
                        let at = CGPoint(x: x, y: (lineHeight - textSize.height) / 2)
                        text.draw(at: at, withAttributes: outline)
                        text.draw(at: at, withAttributes: body)
                    } else if let image = piece.image {
                        UIImage(cgImage: image).draw(in: CGRect(x: x + 1, y: (lineHeight - side) / 2, width: side, height: side))
                    }
                    x += piece.width
                }
            }.cgImage
        }
    }

    /// 量过尺寸的弹幕；刷屏的多是同样的文字。
    private static var measured: [NSString: Bitmap] = [:]

    private func bitmap(for m: DanmakuMessage, own: Bool) -> Bitmap {
        let fontSize = fontSize, lineHeight = lineHeight, scale = UIScreen.main.scale, liked = DanmakuMarks.isLiked(m.id)
        var emotes = 0, loaded = 0
        let runs: [(text: String?, image: CGImage?)] = DanmakuRun.split(m.text, emotes: m.emotes).map {
            switch $0 {
            case .text(let text): return (text, nil)
            case .emote(let url):
                let image = DanmakuEmotes.image(url)
                emotes += 1
                if image != nil { loaded += 1 }
                return (nil, image)
            }
        }
        let key = "\(m.text)|\(m.color)|\(Int(fontSize * 10))|\(Int(scale))|\(m.isHighLiked)|\(liked)|\(own)|\(emotes).\(loaded)" as NSString
        if let known = Self.measured[key] { return known }
        let bitmap = Bitmap(key: key, text: m.text, runs: runs, color: m.color, fontSize: fontSize, lineHeight: lineHeight,
                            scale: scale, hot: m.isHighLiked, liked: liked, own: own)
        if Self.measured.count > 1500 { Self.measured.removeAll() }
        Self.measured[key] = bitmap
        return bitmap
    }
}

/// `CADisplayLink` 会强引用 target；用一个小代理避免画布被它拖住。
@MainActor
private final class DisplayLinkProxy: NSObject {
    private let action: @MainActor () -> Void
    init(_ action: @escaping @MainActor () -> Void) { self.action = action }
    @objc func fire() { action() }
}
