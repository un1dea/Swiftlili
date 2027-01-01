import AppKit
import SwiftliliKit

enum DanmakuKind { case scroll, top, bottom }

/// 占着一行的一条弹幕。
@MainActor protocol DanmakuSlot {
    var kind: DanmakuKind { get }
    var track: Int { get }
    /// 出场的视频时间。
    var start: Double { get }
    var duration: Double { get }
    var width: CGFloat { get }
}

/// 弹幕在一种画面里的字号、分行和位置（左上角为原点）。全屏的行数比窗口里多。
@MainActor struct DanmakuLayout {
    static let scrollDuration = 11.0
    static let fixedDuration = 4.0

    let size: CGSize
    let fontSize: CGFloat
    let areaFraction: Double

    init(size: CGSize, fullscreen: Bool, scale: Double, areaFraction: Double) {
        self.size = size
        self.areaFraction = areaFraction
        fontSize = (fullscreen ? 28 : 20) * CGFloat(scale)
    }

    var lineHeight: CGFloat { fontSize + 15 }
    var trackCount: Int { max(1, Int(size.height * CGFloat(areaFraction) / lineHeight)) }

    func y(_ kind: DanmakuKind, _ track: Int) -> CGFloat {
        kind == .bottom ? size.height - 4 - lineHeight * CGFloat(track + 1) - size.height * 0.06
                        : 4 + CGFloat(track) * lineHeight
    }

    func x(_ kind: DanmakuKind, width: CGFloat, elapsed: Double, duration: Double) -> CGFloat {
        kind == .scroll ? size.width - CGFloat(elapsed) * (size.width + width) / CGFloat(duration) : (size.width - width) / 2
    }

    func isFree<Slot: DanmakuSlot>(_ track: Int, kind: DanmakuKind, width: CGFloat, at time: Double, duration: Double,
                                   among slots: [Slot]) -> Bool {
        let y = y(kind, track)
        return slots.allSatisfy { old in
            // 按实际高度判断是否同一行：显示区域开大时底部弹幕也会和滚动弹幕碰到。
            guard abs(self.y(old.kind, old.track) - y) < lineHeight - 1 else { return true }
            if kind == .scroll, old.kind == .scroll { return clear(old: old, new: width, at: time) }
            let begin = max(time, old.start), end = min(time + duration, old.start + old.duration)
            var t = begin
            while t < end {
                let a = x(kind, width: width, elapsed: t - time, duration: duration)
                let b = x(old.kind, width: old.width, elapsed: t - old.start, duration: old.duration)
                if a < b + old.width + 8, b < a + width + 8 { return false }
                t += 0.25
            }
            return true
        }
    }

    /// 新弹幕在 `time` 从右缘出发，既不会一出生就叠上旧的，也不会中途追尾。
    private func clear<Slot: DanmakuSlot>(old: Slot, new width: CGFloat, at time: Double) -> Bool {
        let w = size.width
        let oldSpeed = (w + old.width) / CGFloat(old.duration)
        let newSpeed = (w + width) / CGFloat(Self.scrollDuration)
        let oldTail = w - CGFloat(time - old.start) * oldSpeed + old.width
        if oldTail < -1 { return true }
        if oldTail > w - 14 { return false }
        let exitTime = old.start + Double((w + old.width) / oldSpeed)
        return w - CGFloat(exitTime - time) * newSpeed >= 0
    }
}

/// 进出全屏时带着弹幕一起飞，放在全屏过渡窗口里：每条一个图层，行不变，各自从原来的位置和字号变到新的。
/// 进全屏后底部多出来的行先空着，由之后的新弹幕填；退出时窗口里没有的那几行途中淡出。
///
/// 新建的画布照同一份安排（`arrivals`）摆放，所以过渡窗口撤掉时每条弹幕都已经在它该在的地方。
/// 弹幕在屏幕上走过的比例由视频时间决定，和画面大小无关。
/// 和画布一样，不碰图层的 `speed` / `timeOffset` / `beginTime`。
@MainActor
final class DanmakuFlight {
    struct Arrival: DanmakuSlot {
        let message: DanmakuMessage
        let own: Bool
        let kind: DanmakuKind
        let start: Double
        let duration: Double
        let track: Int
        /// 目标画面里的宽度。
        let width: CGFloat
    }

    struct Passenger {
        let layer: CALayer
        let kind: DanmakuKind
        /// 起飞时已经走了多久；还没出场的是负数。
        let elapsed: Double
        let duration: Double
        let track: Int
        let size: CGSize
        let targetSize: CGSize
        /// 目标画面里晚出发多久（往右让开前一条）。
        let delay: Double
        /// 目标画面里没有它的位置，途中淡出。
        let fades: Bool
    }

    let container = CALayer()
    let toFullscreen: Bool
    /// 排落点时的视频时间；之后的弹幕由新画布自己发射。
    let time: Double
    let seekGeneration: Int
    let arrivals: [Arrival]
    /// 已经安排过的弹幕（包括排不下的），新画布不再重新发射。
    let handled: Set<UInt64>
    private let passengers: [Passenger]
    private let from: DanmakuLayout
    private let to: DanmakuLayout
    /// 视频速度；0 = 停着。
    private let rate: Double
    private let departure: CFTimeInterval

    var summary: String { "\(passengers.count) 条，淡出 \(passengers.filter(\.fades).count) 条，\(from.trackCount) → \(to.trackCount) 行" }

    /// `departure` 是 `time` 对应的时刻。
    init(passengers: [Passenger], arrivals: [Arrival], handled: Set<UInt64>, from: DanmakuLayout, to: DanmakuLayout,
         toFullscreen: Bool, time: Double, departure: CFTimeInterval, seekGeneration: Int, rate: Double) {
        self.passengers = passengers; self.arrivals = arrivals; self.handled = handled
        self.from = from; self.to = to; self.toFullscreen = toFullscreen
        self.time = time; self.departure = departure; self.seekGeneration = seekGeneration; self.rate = rate
        container.isGeometryFlipped = true
        container.masksToBounds = true
        for passenger in passengers {
            let layer = passenger.layer
            layer.anchorPoint = .zero
            layer.bounds = CGRect(origin: .zero, size: passenger.size)
            place(passenger, in: from, width: passenger.size.width, elapsed: passenger.elapsed, at: departure)
            container.addSublayer(layer)
        }
    }

    /// 摆在某个画面里该在的位置，并按原速接着飘。`host` 是 `elapsed` 对应的时刻：不写明的话，
    /// 动画从窗口真正上屏才开始走，会比原来的弹幕慢几十毫秒，叠在一起有重影。
    private func place(_ passenger: Passenger, in layout: DanmakuLayout, width: CGFloat, elapsed: Double, at host: CFTimeInterval) {
        let layer = passenger.layer
        let x = layout.x(passenger.kind, width: width, elapsed: elapsed, duration: passenger.duration)
        layer.position = CGPoint(x: x, y: layout.y(passenger.kind, passenger.track))
        guard passenger.kind == .scroll, rate > 0, elapsed < passenger.duration else { return }
        let move = animation("position.x", from: x, to: -width, duration: (passenger.duration - elapsed) / rate,
                             timing: CAMediaTimingFunction(name: .linear))
        move.beginTime = layer.convertTime(host, from: nil)
        move.fillMode = .both
        move.isRemovedOnCompletion = false
        layer.add(move, forKey: "scroll")
    }

    /// 和画面同一条曲线飞到目标画面。`frame` 是目标画面在过渡窗口里的位置。
    func fly(to frame: CGRect, duration: CFTimeInterval, delay: CFTimeInterval, timing: CAMediaTimingFunction) {
        let now = CACurrentMediaTime()
        func run(_ layer: CALayer, _ keyPath: String, from: Any, to: Any, additive: Bool = false) {
            let move = animation(keyPath, from: from, to: to, duration: duration, timing: timing)
            move.isAdditive = additive
            // 生效前停在起点，不然会闪一下终点的画面。
            move.fillMode = .backwards
            if delay > 0 { move.beginTime = layer.convertTime(now, from: nil) + delay }
            layer.add(move, forKey: "fly." + keyPath)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let oldPosition = container.position, oldBounds = container.bounds
        container.frame = frame
        run(container, "position", from: NSValue(point: oldPosition), to: NSValue(point: container.position))
        run(container, "bounds", from: NSValue(rect: oldBounds), to: NSValue(rect: container.bounds))
        // 滚动直接换成目标画面里的，起点和终点之差用一段叠加的动画走完，两者互不影响。
        for passenger in passengers {
            let layer = passenger.layer, size = passenger.size, target = passenger.targetSize
            let elapsed = passenger.elapsed + (now - departure) * rate
            let old = CGPoint(x: from.x(passenger.kind, width: size.width, elapsed: elapsed, duration: passenger.duration),
                              y: from.y(passenger.kind, passenger.track))
            let new = CGPoint(x: to.x(passenger.kind, width: target.width, elapsed: elapsed - passenger.delay, duration: passenger.duration),
                              y: to.y(passenger.kind, passenger.track))
            layer.bounds = CGRect(origin: .zero, size: target)
            layer.removeAnimation(forKey: "scroll")
            place(passenger, in: to, width: target.width, elapsed: elapsed - passenger.delay, at: now)
            // 叠加的要排在滚动后面才加得上。
            run(layer, "position.x", from: old.x - new.x, to: 0, additive: true)
            run(layer, "position.y", from: old.y - new.y, to: 0, additive: true)
            run(layer, "transform.scale.x", from: size.width / target.width, to: 1)
            run(layer, "transform.scale.y", from: size.height / target.height, to: 1)
            if passenger.fades {
                let opacity = layer.opacity
                layer.opacity = 0
                run(layer, "opacity", from: opacity, to: 0)
            }
        }
        CATransaction.commit()
    }

    func remove() {
        // 动画都设了停在终点不移除，图层连同动画一起放掉。
        container.removeFromSuperlayer()
    }

    private func animation(_ keyPath: String, from: Any, to: Any, duration: CFTimeInterval, timing: CAMediaTimingFunction) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = timing
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        return animation
    }
}
