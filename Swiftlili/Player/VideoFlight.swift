import AppKit
import Combine
import SwiftUI

/// 进出小窗时画面的衔接：同一块画布从原来的位置飞到新位置，途中继续播放。
///
/// 画布先原地放进窗口最上面的飞行层（盖过两侧栏，只在飞行期间存在），等目标位置排好版再出发，到了交给目标宿主。
/// 位移和缩放是 Core Animation 弹簧，由渲染进程驱动，切页时主线程忙也不掉帧；
/// 途中目标还在移动（右侧栏滑入滑出、窗口缩放）时跟着改终点。
@MainActor
final class VideoFlight {
    /// 飞行期间目标位置的控制条、弹幕先不显示，画面到了（`idle`）再淡入；
    /// 小窗的边框和标题在快到时（`arriving`）就淡入，落地时已经完全显示，画面不会跟着闪一下。
    enum Phase { case idle, flying, arriving }
    let phase = CurrentValueSubject<Phase, Never>(.idle)
    private let layerView = VideoFlightLayerView()

    private(set) weak var target: VideoHostView?
    private var carrier: NSView?
    private var surface: VideoSurface?
    private var timer: Timer?
    private var requestedAt: CFTimeInterval = 0
    private var departedAt: CFTimeInterval?
    /// 出发时的画面位置（飞行层坐标）与圆角。
    private var start: CGRect = .zero

    /// 画面比例（宽 / 高），用来只搬画面本身，不带黑边。
    private var aspect: CGFloat = 16 / 9
    private var completion: () -> Void = {}

    private static let duration: CFTimeInterval = 0.5
    private static let arrival: CFTimeInterval = 0.22
    private static let stiffness: CGFloat = 300

    /// 画面现在在哪里（飞行层坐标）。飞行途中取屏幕上的实际位置，中途折返时从那里接着飞。
    private func currentRect(of surface: VideoSurface, aspect: CGFloat) -> CGRect? {
        guard layerView.window != nil else { return nil }
        if let carrier, let layer = carrier.layer, let root = layerView.layer {
            guard departedAt != nil, let shown = layer.presentation() else { return carrier.frame }
            return (root.presentation() ?? root).convert(shown.bounds, from: shown)
        }
        guard let host = surface.superview, host.window === layerView.window, !host.bounds.isEmpty else { return nil }
        return Self.fit(aspect, in: layerView.convert(host.bounds, from: host))
    }

    /// 起飞。条件不满足（没有起点）时返回 false，由调用方直接挂载。
    func begin(_ surface: VideoSurface, to host: VideoHostView, aspect: CGFloat, completion: @escaping () -> Void) -> Bool {
        guard let content = surface.window?.contentView else { return false }
        attachLayer(to: content)
        guard let rect = currentRect(of: surface, aspect: aspect),
              rect.width > 1, rect.intersects(layerView.bounds) else {
            cancel()
            return false
        }
        cancel()
        attachLayer(to: content)
        let carrier = NSView(frame: rect)
        carrier.wantsLayer = true
        carrier.layer?.masksToBounds = true
        carrier.layer?.cornerRadius = 8
        surface.removeFromSuperview()
        surface.autoresizingMask = [.width, .height]
        surface.frame = carrier.bounds
        carrier.addSubview(surface)
        layerView.addSubview(carrier)

        self.carrier = carrier
        self.surface = surface
        self.aspect = aspect
        self.completion = completion
        target = host
        start = rect
        requestedAt = CACurrentMediaTime()
        departedAt = nil
        phase.send(.flying)
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // 这一轮界面更新结束后目标多半已经排好版，不用等定时器。
        DispatchQueue.main.async { [weak self] in self?.tick() }
        return true
    }

    /// 窗口的内容视图是分栏视图，它只排自己登记过的几栏，额外加的子视图不会变成新的一栏。
    private func attachLayer(to content: NSView) {
        guard layerView.superview !== content else { return }
        layerView.frame = content.bounds
        layerView.autoresizingMask = [.width, .height]
        content.addSubview(layerView, positioned: .above, relativeTo: nil)
    }

    /// 立刻结束，画布留给调用方处理。
    func cancel() {
        timer?.invalidate()
        timer = nil
        carrier?.removeFromSuperview()
        carrier = nil
        layerView.removeFromSuperview()
        surface = nil
        target = nil
        departedAt = nil
        completion = {}
        if phase.value != .idle { phase.send(.idle) }
    }

    private func tick() {
        guard let carrier else { return }
        let now = CACurrentMediaTime()
        guard let target, target.window === layerView.window, target.bounds.width > 1 else {
            // 目标一直没出现就不等了。
            if now - requestedAt > 0.4 { land() }
            return
        }
        let goal = Self.fit(aspect, in: layerView.convert(target.bounds, from: target))
        if let departedAt {
            if now - departedAt >= Self.duration { land(); return }
            if phase.value == .flying, now - departedAt >= Self.arrival { phase.send(.arriving) }
            if carrier.frame != goal { place(carrier, at: goal) }
        } else {
            depart(carrier, to: goal)
            departedAt = now
        }
    }

    private func place(_ carrier: NSView, at rect: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        carrier.frame = rect
        CATransaction.commit()
    }

    /// 画布直接按终点大小摆好，再从起点的位置和大小变换过来：途中不重新排版，画面只由系统缩放。
    private func depart(_ carrier: NSView, to goal: CGRect) {
        place(carrier, at: goal)
        guard let layer = carrier.layer else { return }
        let scale = start.width / goal.width
        let anchor = layer.anchorPoint
        let dx = start.minX + anchor.x * start.width - goal.minX - anchor.x * goal.width
        // 飞行层是翻转坐标，图层的几何方向与它一致。
        let dy = start.minY + anchor.y * start.height - goal.minY - anchor.y * goal.height
        var from = CATransform3DMakeTranslation(dx, dy, 0)
        from = CATransform3DScale(from, scale, scale, 1)
        layer.add(Self.spring("transform", from: NSValue(caTransform3D: from), to: NSValue(caTransform3D: CATransform3DIdentity)), forKey: "flight")
        // 圆角会跟着缩放，起点按比例放大，看起来才一直是同样大小。
        let radius = target?.layer?.cornerRadius ?? 8
        layer.cornerRadius = radius
        layer.add(Self.spring("cornerRadius", from: 8 / max(scale, 0.01), to: radius), forKey: "radius")
    }

    /// 临界阻尼：快速出发、平稳停下，不回弹。
    private static func spring(_ keyPath: String, from: Any, to: Any) -> CASpringAnimation {
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.mass = 1
        animation.stiffness = stiffness
        animation.damping = 2 * stiffness.squareRoot()
        animation.duration = animation.settlingDuration
        animation.fromValue = from
        animation.toValue = to
        animation.fillMode = .both
        animation.isRemovedOnCompletion = false
        return animation
    }

    private func land() {
        let done = completion
        timer?.invalidate()
        timer = nil
        // 先把画布交给目标，再拆飞行层，中间不会空一帧。
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        done()
        cancel()
        CATransaction.commit()
    }

    private static func fit(_ aspect: CGFloat, in rect: CGRect) -> CGRect {
        guard rect.width > 0, rect.height > 0, aspect > 0 else { return rect }
        let size = rect.width / rect.height > aspect
            ? CGSize(width: rect.height * aspect, height: rect.height)
            : CGSize(width: rect.width, height: rect.width / aspect)
        return CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
    }
}

/// 窗口最上面的透明层，不接收点击。
final class VideoFlightLayerView: NSView {
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 画面飞到之前先藏着，到了再淡入。
struct RevealsAfterFlight: ViewModifier {
    /// 快到时就开始显示，不等落地。
    private let onArrival: Bool
    @State private var isWaiting: Bool

    init(role: VideoHostRole, onArrival: Bool = false) {
        self.onArrival = onArrival
        _isWaiting = State(initialValue: PlaybackController.shared.willFly(to: role))
    }

    func body(content: Content) -> some View {
        content
            .opacity(isWaiting ? 0 : 1)
            .allowsHitTesting(!isWaiting)
            .onReceive(PlaybackController.shared.flight.phase) { phase in
                guard isWaiting, phase == .idle || (onArrival && phase == .arriving) else { return }
                withAnimation(.easeOut(duration: 0.18)) { isWaiting = false }
            }
    }
}
