import AppKit

/// 看大图放大后的平移：范围内跟手，拖过边界有阻力，松手带着惯性滑行，越界后弹回来。
/// 鼠标拖动和触控板双指共用；动画自己逐帧算，所以中途随时能再抓住，不会跳。
@MainActor
final class LightboxPan: ObservableObject {
    /// 画面上的偏移（已经算过阻力）。
    @Published private(set) var offset: CGSize = .zero
    /// 图片边缘贴到窗口边缘时的偏移；比窗口小的方向是 0，只能停在正中。
    private(set) var limit: CGSize = .zero
    private var stage = CGSize(width: 1000, height: 700)

    /// 手指 / 鼠标累计到的位置（没算阻力）。非 nil 表示正拖着。
    private var raw: CGSize?
    private var velocity: CGSize = .zero
    private var samples: [(time: TimeInterval, delta: CGSize)] = []
    private var timer: Timer?
    private var lastTick: TimeInterval = 0

    // MARK: 范围

    /// 缩放或窗口大小变了：更新范围，停在外面的收回来。
    func setBounds(image: CGSize, stage: CGSize) {
        self.stage = stage
        limit = CGSize(width: max(0, (image.width - stage.width) / 2), height: max(0, (image.height - stage.height) / 2))
        guard raw == nil, timer == nil else { return }
        place(clamped(offset))
    }

    /// 双指缩放时窗口正中的那一点保持不动，同时不越界。
    func scale(by factor: CGFloat) {
        stop()
        place(clamped(CGSize(width: offset.width * factor, height: offset.height * factor)))
    }

    func reset() { stop(); limit = .zero; place(.zero) }

    // MARK: 拖动

    func drag(by delta: CGSize) {
        if raw == nil { begin() }
        let next = CGSize(width: (raw?.width ?? 0) + delta.width, height: (raw?.height ?? 0) + delta.height)
        raw = next
        samples.append((ProcessInfo.processInfo.systemUptime, delta))
        if samples.count > 12 { samples.removeFirst() }
        place(CGSize(width: Self.resisted(next.width, limit: limit.width, span: stage.width),
                     height: Self.resisted(next.height, limit: limit.height, span: stage.height)))
    }

    /// 抓住正在滑行 / 回弹的图片，从它此刻的位置接着拖。
    func begin() {
        stop()
        raw = CGSize(width: Self.unresisted(offset.width, limit: limit.width, span: stage.width),
                     height: Self.unresisted(offset.height, limit: limit.height, span: stage.height))
    }

    func release(animated: Bool) {
        guard raw != nil else { return }
        velocity = releaseVelocity()
        raw = nil
        samples = []
        guard animated else { place(clamped(offset)); return }
        lastTick = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// 普通鼠标滚轮没有「松手」，直接停在边界上。
    func nudge(by delta: CGSize) {
        stop()
        place(clamped(CGSize(width: offset.width + delta.width, height: offset.height + delta.height)))
    }

    private func stop() {
        timer?.invalidate(); timer = nil
        raw = nil
        samples = []
        velocity = .zero
    }

    /// 松手前 0.08 秒的平均速度；停住再松手就是 0。
    private func releaseVelocity() -> CGSize {
        let now = ProcessInfo.processInfo.systemUptime
        let recent = samples.filter { now - $0.time < 0.08 }
        guard recent.count > 1, let first = recent.first else { return .zero }
        let span = max(now - first.time, 0.016)
        let sum = recent.dropFirst().reduce(CGSize.zero) { CGSize(width: $0.width + $1.delta.width, height: $0.height + $1.delta.height) }
        func cap(_ v: CGFloat) -> CGFloat { min(max(v / span, -4000), 4000) }
        return CGSize(width: cap(sum.width), height: cap(sum.height))
    }

    // MARK: 惯性与回弹

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = min(now - lastTick, 1.0 / 30)
        lastTick = now
        let x = Self.advance(offset.width, velocity.width, limit: limit.width, dt: dt)
        let y = Self.advance(offset.height, velocity.height, limit: limit.height, dt: dt)
        velocity = CGSize(width: x.velocity, height: y.velocity)
        place(CGSize(width: x.position, height: y.position))
        if x.velocity == 0, y.velocity == 0 { stop() }
    }

    /// 范围内按摩擦减速；越界后是拉向边界的临界阻尼弹簧（用解析解，掉帧也不会抖）。
    private static func advance(_ position: CGFloat, _ velocity: CGFloat, limit: CGFloat, dt: CGFloat) -> (position: CGFloat, velocity: CGFloat) {
        let edge = min(max(position, -limit), limit)
        let past = position - edge
        if past == 0 {
            let v = velocity * exp(-4 * dt)
            return abs(v) < 8 ? (position, 0) : (position + v * dt, v)
        }
        let stiffness: CGFloat = 14, decay = exp(-stiffness * dt)
        let k = velocity + stiffness * past
        let next = (past + k * dt) * decay
        let v = (velocity - stiffness * k * dt) * decay
        if abs(next) < 0.3, abs(v) < 8 { return (edge, 0) }
        return (edge + next, v)
    }

    // MARK: 阻力

    /// 越界部分越拖越难（和系统滚动视图同一条曲线）。
    private static func resisted(_ value: CGFloat, limit: CGFloat, span: CGFloat) -> CGFloat {
        let edge = min(max(value, -limit), limit), past = abs(value - edge)
        guard past > 0 else { return value }
        return edge + (value < 0 ? -1 : 1) * span * (1 - 1 / (past * 0.55 / span + 1))
    }

    private static func unresisted(_ value: CGFloat, limit: CGFloat, span: CGFloat) -> CGFloat {
        let edge = min(max(value, -limit), limit), past = min(abs(value - edge), span * 0.95)
        guard past > 0 else { return value }
        return edge + (value < 0 ? -1 : 1) * span / 0.55 * (1 / (1 - past / span) - 1)
    }

    private func clamped(_ value: CGSize) -> CGSize {
        CGSize(width: min(max(value.width, -limit.width), limit.width), height: min(max(value.height, -limit.height), limit.height))
    }

    private func place(_ value: CGSize) { if value != offset { offset = value } }
}
