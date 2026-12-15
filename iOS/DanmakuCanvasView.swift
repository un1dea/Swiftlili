import SwiftUI
import UIKit
import SwiftliliKit

/// iOS 版弹幕画布：滚动 / 顶部 / 底部弹幕。
///
/// 位置是**视频时间的函数**（不用 CAAnimation）：暂停就停、拖动进度就重排、倍速自然跟着变，
/// 不需要额外同步。每一帧由 `CADisplayLink` 按当前播放时间摆放图层。
@MainActor
final class DanmakuCanvasView: UIView {
    // MARK: 输入

    var messages: [DanmakuMessage] = [] {
        didSet {
            // 追加新分段：只重算发射下标；变短 / 换视频才重建。
            if messages.count >= oldValue.count, !needsReset { nextIndex = firstIndex(after: lastTime + 0.05) }
            else { needsReset = true }
        }
    }
    var currentTime: () -> Double = { 0 }
    var isPlaying: () -> Bool = { false }
    var isEnabled = true { didSet { if isEnabled != oldValue { needsReset = true; isHidden = !isEnabled } } }
    var displayOpacity: Double = 0.9 { didSet { alpha = CGFloat(displayOpacity) } }
    /// 显示区域：滚动弹幕占画面高度的比例（0.25 / 0.5 / 0.75 / 1）。
    var areaFraction: Double = 0.75 { didSet { if areaFraction != oldValue { needsReset = true } } }
    var fontScale: Double = 1 { didSet { if fontScale != oldValue { needsReset = true } } }

    // MARK: 内部状态

    private enum Kind { case scroll, top, bottom }

    private final class Item {
        let layer: CALayer
        let kind: Kind
        let start: Double           // 视频时间
        let width: CGFloat
        let track: Int
        let duration: Double        // 视频时间里的停留长度
        init(layer: CALayer, kind: Kind, start: Double, width: CGFloat, track: Int, duration: Double) {
            self.layer = layer; self.kind = kind; self.start = start; self.width = width; self.track = track; self.duration = duration
        }
    }

    private var items: [Item] = []
    private lazy var special = SpecialDanmakuLayer(host: layer)
    /// 高级弹幕（mode 7）：单独一层，每帧按视频时间算位置。
    var specialMessages: [DanmakuMessage] = [] { didSet { special.setMessages(specialMessages) } }
    private var displayLink: CADisplayLink?
    private var nextIndex = 0
    private var lastTime = 0.0
    private var needsReset = true
    private var lastSize: CGSize = .zero

    private static let scrollDuration = 8.0     // 一条滚动弹幕从右到左走完的视频秒数
    private static let fixedDuration = 4.0
    private static let imageCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>(); c.countLimit = 600; return c
    }()

    // MARK: 生命周期

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        backgroundColor = .clear
        alpha = CGFloat(displayOpacity)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        displayLink?.invalidate(); displayLink = nil
        guard window != nil else { return }
        let link = CADisplayLink(target: DisplayLinkProxy { [weak self] in self?.tick() }, selector: #selector(DisplayLinkProxy.fire))
        link.add(to: .main, forMode: .common)
        displayLink = link
        needsReset = true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastSize { lastSize = bounds.size; needsReset = true }
    }

    // MARK: 排版参数

    private var fontSize: CGFloat { max(12, min(26, bounds.height * 0.075)) * CGFloat(fontScale) }
    private var lineHeight: CGFloat { ceil(fontSize * 1.4) }
    private var scrollTrackCount: Int { max(1, Int(bounds.height * 0.82 * CGFloat(areaFraction) / lineHeight)) }
    private var fixedTrackCount: Int { max(1, Int(bounds.height * 0.25 / lineHeight)) }

    // MARK: 每一帧

    private func tick() {
        guard isEnabled, bounds.width > 10, bounds.height > 10 else { return }
        let now = currentTime()
        if now < lastTime - 0.3 || now > lastTime + 2.5 { needsReset = true }
        if needsReset { rebuild(at: now) }

        if isPlaying() {
            while nextIndex < messages.count, messages[nextIndex].time <= now + 0.03 {
                let m = messages[nextIndex]
                nextIndex += 1
                guard m.time >= lastTime - 0.1 else { continue }
                spawn(m, at: max(m.time, now - 0.3))
            }
        }
        lastTime = now
        place(at: now)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        special.update(at: now, bounds: bounds, fontScale: fontScale)
        CATransaction.commit()
    }

    private func rebuild(at now: Double) {
        needsReset = false
        special.clear()
        items.forEach { $0.layer.removeFromSuperlayer() }
        items.removeAll()
        nextIndex = firstIndex(after: now)
        // 把"此刻应该还在屏幕上"的弹幕按各自的发射时间补出来，位置由时间函数算出。
        var start = nextIndex
        while start > 0, messages[start - 1].time > now - Self.scrollDuration { start -= 1 }
        for i in start..<nextIndex { spawn(messages[i], at: messages[i].time) }
        lastTime = now
    }

    private func firstIndex(after time: Double) -> Int {
        var lo = 0, hi = messages.count
        while lo < hi { let mid = (lo + hi) / 2; if messages[mid].time <= time { lo = mid + 1 } else { hi = mid } }
        return lo
    }

    // MARK: 生成

    private func spawn(_ m: DanmakuMessage, at time: Double) {
        let kind: Kind
        if DanmakuMode.isTop(m.mode) { kind = .top }
        else if DanmakuMode.isBottom(m.mode) { kind = .bottom }
        else if DanmakuMode.isScroll(m.mode) { kind = .scroll }
        else { return }

        let image = Self.render(m.text, color: m.color, fontSize: fontSize, lineHeight: lineHeight)
        let size = image.size
        let duration = kind == .scroll ? Self.scrollDuration : Self.fixedDuration
        guard let track = freeTrack(kind: kind, width: size.width, at: time, duration: duration) else { return }

        let layer = CALayer()
        layer.contents = image.cgImage
        layer.contentsScale = image.scale
        layer.bounds = CGRect(origin: .zero, size: size)
        layer.anchorPoint = .zero
        self.layer.addSublayer(layer)
        items.append(Item(layer: layer, kind: kind, start: time, width: size.width, track: track, duration: duration))
    }

    private func trackY(_ kind: Kind, _ track: Int) -> CGFloat {
        switch kind {
        case .scroll, .top: return 4 + CGFloat(track) * lineHeight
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let w = bounds.width
        var alive: [Item] = []
        alive.reserveCapacity(items.count)
        for item in items {
            let elapsed = now - item.start
            if elapsed >= item.duration { item.layer.removeFromSuperlayer(); continue }
            alive.append(item)
            if elapsed < 0 { item.layer.isHidden = true; continue }
            item.layer.isHidden = false
            let y = trackY(item.kind, item.track)
            switch item.kind {
            case .scroll:
                let speed = (w + item.width) / CGFloat(item.duration)
                item.layer.position = CGPoint(x: w - CGFloat(elapsed) * speed, y: y)
            case .top, .bottom:
                item.layer.position = CGPoint(x: (w - item.width) / 2, y: y)
            }
        }
        items = alive
        CATransaction.commit()
    }

    // MARK: 渲染（描边文字位图，按 文字+颜色+字号 缓存）

    private static func render(_ text: String, color: UInt32, fontSize: CGFloat, lineHeight: CGFloat) -> UIImage {
        let scale = UIScreen.main.scale
        let key = "\(text)|\(color)|\(Int(fontSize * 10))|\(Int(scale))" as NSString
        if let cached = imageCache.object(forKey: key) { return cached }
        let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let fill = UIColor(red: CGFloat((color >> 16) & 255) / 255, green: CGFloat((color >> 8) & 255) / 255,
                           blue: CGFloat(color & 255) / 255, alpha: 1)
        let outline: [NSAttributedString.Key: Any] = [.font: font, .strokeColor: UIColor.black.withAlphaComponent(0.85), .strokeWidth: 5]
        let body: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fill]
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        let size = CGSize(width: ceil(textSize.width) + 4, height: lineHeight)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let origin = CGPoint(x: 2, y: (lineHeight - textSize.height) / 2)
            (text as NSString).draw(at: origin, withAttributes: outline)
            (text as NSString).draw(at: origin, withAttributes: body)
        }
        imageCache.setObject(image, forKey: key)
        return image
    }
}

/// `CADisplayLink` 会强引用 target；用一个小代理避免画布被它拖住。
@MainActor
private final class DisplayLinkProxy: NSObject {
    private let action: @MainActor () -> Void
    init(_ action: @escaping @MainActor () -> Void) { self.action = action }
    @objc func fire() { action() }
}
