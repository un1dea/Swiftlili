import SwiftliliKit
import UIKit

/// 标签切换器和 iPad 标签栏共用的滑块：把 `LiquidThumb`（和 Mac 端同一套手感）画到几个胶囊视图上。
/// 跟手时由 `CADisplayLink` 逐帧推进，停稳就撤；松手、点击后的滑行整段先算好交给渲染进程，换页占住主线程也不掉帧。
@MainActor
final class LiquidPill: NSObject {
    /// 不声明的话，ProMotion 屏上也只按 60 帧走。
    private static let frameRate = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)

    private let views: [UIView]
    /// 滑块能待的范围，沿移动方向。
    var track: ClosedRange<CGFloat> = 0...0
    /// 浮起时每边多出的量；`give` 是冲过两头时最多再越出多少。
    var rise: CGFloat = 0
    var give: CGFloat = 0
    /// 上下移动。
    var vertical = false

    /// 滑块要去的位置。内部一律按左右移动算，竖排时进出各转置一次。
    private var goal = CGRect.zero
    private var raised = false
    private var liquid = LiquidThumb(at: .zero)
    private var flight: (path: [LiquidThumb], began: CFTimeInterval)?
    private var ticker: CADisplayLink?
    private var samples: [(at: CGFloat, time: CFTimeInterval)] = []

    init(_ views: [UIView]) { self.views = views }

    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }
    private func turn(_ r: CGRect) -> CGRect { vertical ? CGRect(x: r.minY, y: r.minX, width: r.height, height: r.width) : r }

    private func shape(_ thumb: LiquidThumb) -> CGRect {
        turn(thumb.shape(rest: goal, track: track, rise: reduceMotion ? 0 : rise, give: give))
    }

    private var current: LiquidThumb {
        guard let flight else { return liquid }
        let index = Int((CACurrentMediaTime() - flight.began) / CFTimeInterval(LiquidThumb.step))
        return flight.path[min(max(index, 0), flight.path.count - 1)]
    }

    /// 屏幕上此刻的形状和中心（沿移动方向）。
    var shown: CGRect { shape(current) }
    var center: CGFloat { current.midX }

    // MARK: 动作

    /// 直接停在 `rect`。
    func place(at rect: CGRect) {
        land()
        stop()
        goal = turn(rect)
        liquid = LiquidThumb(at: goal)
        render()
    }

    /// 尺寸变了：停着就直接挪，飞着就带着现在的速度改飞新位置。
    func resettle(at rect: CGRect) {
        guard flight != nil, !current.isResting(at: goal, held: false) else { return place(at: rect) }
        land()
        liquid.shift(from: goal, to: turn(rect))
        fly(to: rect)
    }

    /// 被牵着去 `rect`。`raised`：手指按着滑块（滑页带动时不浮起）。
    func follow(_ rect: CGRect, raised: Bool) {
        guard !reduceMotion, views.first?.window != nil else { return place(at: rect) }
        land()
        goal = turn(rect)
        self.raised = raised
        guard ticker == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = Self.frameRate
        link.add(to: .main, forMode: .common)
        ticker = link
    }

    /// 从现在的位置和速度滑到 `rect`。
    func fly(to rect: CGRect) {
        let target = turn(rect)
        if flight != nil, target == goal { return }
        land()
        stop()
        guard !reduceMotion, views.first?.window != nil else { return place(at: rect) }
        goal = target
        let path = liquid.flight(to: target), start = CACurrentMediaTime()
        let shapes = path.map(shape)
        liquid = LiquidThumb(at: target)
        render()
        flight = (path, start)
        for layer in views.map(\.layer) {
            func keyframes(_ keyPath: String, _ value: (CGRect) -> Any) {
                let animation = CAKeyframeAnimation(keyPath: keyPath)
                animation.values = shapes.map(value)
                animation.duration = CFTimeInterval(shapes.count - 1) * CFTimeInterval(LiquidThumb.step)
                animation.beginTime = layer.convertTime(start, from: nil)
                animation.fillMode = .backwards
                animation.preferredFrameRateRange = Self.frameRate
                layer.add(animation, forKey: keyPath)
            }
            keyframes("position") { NSValue(cgPoint: CGPoint(x: $0.midX, y: $0.midY)) }
            keyframes("bounds") { NSValue(cgRect: CGRect(origin: .zero, size: $0.size)) }
            keyframes("cornerRadius") { min($0.width, $0.height) / 2 }
        }
    }

    // MARK: 手指速度

    func beginFinger(at position: CGFloat) { samples = [(position, CACurrentMediaTime())] }

    func moveFinger(to position: CGFloat) {
        samples.append((position, CACurrentMediaTime()))
        if samples.count > 12 { samples.removeFirst() }
    }

    /// 松手时按惯性还会多走的距离。
    var carry: CGFloat {
        let now = CACurrentMediaTime()
        guard let last = samples.last, let first = samples.first(where: { now - $0.time < 0.1 }), last.time - first.time > 0.005 else { return 0 }
        return (last.at - first.at) / CGFloat(now - first.time) * 0.08
    }

    // MARK: 内部

    private func land() {
        guard flight != nil else { return }
        liquid = current
        flight = nil
        for view in views { view.layer.removeAllAnimations() }
        render()
    }

    private func stop() {
        ticker?.invalidate()
        ticker = nil
        raised = false
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard views.first?.window != nil else { return stop() }
        liquid.advance(to: goal, held: true, raised: raised, by: CGFloat(max(link.targetTimestamp - link.timestamp, 0)))
        if liquid.isResting(at: goal, held: raised) {
            ticker?.invalidate()
            ticker = nil
        }
        render()
    }

    private func render() {
        let shape = shape(liquid)
        for view in views {
            view.bounds = CGRect(origin: .zero, size: shape.size)
            view.center = CGPoint(x: shape.midX, y: shape.midY)
            view.layer.cornerRadius = min(shape.width, shape.height) / 2
        }
    }
}
