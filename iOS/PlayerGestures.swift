import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

/// 手势产生的临时提示（进度 / 亮度 / 音量），显示在画面中上方。
struct PlayerHUD: Equatable {
    enum Kind: Equatable { case seek(current: Double, total: Double, delta: Double), brightness(Double), volume(Double), boost, skip(Int) }
    var kind: Kind
}

/// 系统音量（`MPVolumeView` 里的滑块是唯一能设置系统音量的公开途径）。
@MainActor
enum SystemVolume {
    private static let volumeView: MPVolumeView = {
        let view = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 10, height: 10))
        view.alpha = 0.01
        return view
    }()

    private static var slider: UISlider? {
        if volumeView.superview == nil {
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow?.addSubview(volumeView)
        }
        return volumeView.subviews.compactMap { $0 as? UISlider }.first
    }

    static var current: Double { Double(AVAudioSession.sharedInstance().outputVolume) }

    private static var releaseTask: Task<Void, Never>?

    static func set(_ value: Double) {
        slider?.value = Float(min(max(value, 0), 1))
        // 屏幕上只要还挂着 MPVolumeView，系统就不再弹自己的音量条（按物理键没反应）。
        // 所以只在调音量的这一小会儿挂着，停手 1 秒后立刻摘掉。
        releaseTask?.cancel()
        releaseTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            release()
        }
    }

    static func release() {
        releaseTask?.cancel(); releaseTask = nil
        volumeView.removeFromSuperview()
    }
}

/// 拖动进度 / 音量 / 亮度时的触感：开始一下、每跨过一个刻度「嗒」一下、拖到头 / 尾再重一下、松手一下。
@MainActor
final class ScrubHaptics {
    private let tick = UISelectionFeedbackGenerator()
    private let edge = UIImpactFeedbackGenerator(style: .rigid)
    private let soft = UIImpactFeedbackGenerator(style: .soft)
    /// 每多少秒（音量 / 亮度：多少比例）一个刻度。
    private let step: Double
    private var lastBucket = 0
    private var atEdge = false

    init(step: Double = 5) { self.step = step }

    func begin(at time: Double) {
        lastBucket = Int((time / step).rounded(.down)); atEdge = false
        tick.prepare(); edge.prepare()
        soft.impactOccurred(intensity: 0.6)
    }

    func move(to time: Double, duration: Double) {
        let hitEdge = time <= 0.01 || (duration > 0 && time >= duration - 0.01)
        if hitEdge {
            if !atEdge { atEdge = true; edge.impactOccurred() }
            return
        }
        atEdge = false
        let bucket = Int((time / step).rounded(.down))
        if bucket != lastBucket { lastBucket = bucket; tick.selectionChanged(); tick.prepare() }
    }

    func end() { soft.impactOccurred(intensity: 0.8) }
}

/// 播放器上的手势层。
/// - 轻点：显示 / 隐藏控制层
/// - 横向拖动：跟手调整进度（松手跳转，拖动中进度条和中央提示同步显示目标时间）
/// - 左半屏上下拖动：屏幕亮度；右半屏上下拖动：系统音量
struct PlayerGestureLayer: View {
    @ObservedObject var playback: PlaybackState
    var allowsSeek = true
    private enum Axis { case seek, brightness, volume }
    /// 状态条淡入需要的时间。
    private static let hudLeadIn: TimeInterval = 0.22

    @State private var axis: Axis?
    @State private var baseValue: Double = 0
    @State private var baseTime: Double = 0
    /// 方向锁定那一刻的位移：之后的调节量从这里起算。否则起手的 2pt 判定距离会被一次性算进去，第一下就跳一大截。
    @State private var anchor: CGSize = .zero
    /// 亮度 / 音量：状态条出现之前（这个时刻之前）的手指移动一律不算，以状态条出现的那一刻为起点。
    @State private var armAt = Date.distantPast
    @State private var scrubHaptics = ScrubHaptics()
    @State private var levelHaptics = ScrubHaptics(step: 1.0 / 16)

    var body: some View {
        GeometryReader { geo in
            Color.clear
                .contentShape(Rectangle())
                // 双击：左 1/3 快退 10 秒，右 1/3 快进 10 秒，中间暂停 / 播放。双击放在单击前面：双击时不会先触发单击的显隐。
                .gesture(SpatialTapGesture(count: 2).onEnded { doubleTap(at: $0.location.x, width: geo.size.width) })
                .onTapGesture { playback.toggleControls() }
                .background(PlayerTouchRecognizers(
                    onBoost: { if allowsSeek { playback.setBoost($0) } },
                    onPinch: { playback.isFullscreen = $0 }))
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .local)
                        .onChanged { value in change(value, in: geo.size) }
                        .onEnded { _ in end() }
                )
        }
    }

    private func doubleTap(at x: CGFloat, width: CGFloat) {
        let zone = x / max(width, 1)
        if zone < 1.0 / 3, allowsSeek {
            skip(-10)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } else if zone > 2.0 / 3, allowsSeek {
            skip(10)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } else {
            // 中间：直接让中央的播放 / 暂停键反映状态（控制层会显示出来），不再叠第二个图标。
            playback.togglePlay()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        playback.dismissHUD(after: 0.6)
    }

    /// 快进 / 快退：先收起控制层，再在对应一侧显示提示，避免和中央的快进快退键重叠。
    private func skip(_ seconds: Int) {
        playback.skip(Double(seconds))
        if playback.controlsVisible { playback.toggleControls() }
        playback.hud = PlayerHUD(kind: .skip(seconds))
    }

    private func change(_ value: DragGesture.Value, in size: CGSize) {
        let rawDX = value.translation.width, rawDY = value.translation.height
        // 长按 2 倍速期间：手指可以随便动，但不触发进度 / 亮度 / 音量。
        if playback.isBoosting { return }
        if axis == nil {
            let dx = rawDX, dy = rawDY
            // 起手方向定性：偏横向 → 进度；偏竖向 → 看起点在左半还是右半。屏幕最左 24pt 留给系统的边缘返回手势。
            guard value.startLocation.x > 24 else { return }
            if abs(dx) > abs(dy) * 1.2 {
                guard allowsSeek else { return }
                axis = .seek
                baseTime = playback.currentTime
                playback.beginScrub()
                scrubHaptics.begin(at: baseTime)
            } else if abs(dy) > abs(dx) * 1.2 {
                if value.startLocation.x < size.width / 2 {
                    axis = .brightness
                    baseValue = Double(UIScreen.main.brightness)
                    armAt = Date().addingTimeInterval(Self.hudLeadIn)
                    levelHaptics.begin(at: baseValue)
                } else {
                    axis = .volume
                    baseValue = SystemVolume.current
                    armAt = Date().addingTimeInterval(Self.hudLeadIn)
                    levelHaptics.begin(at: baseValue)
                }
            } else { return }
            anchor = CGSize(width: rawDX, height: rawDY)
        }
        // 状态条还在出现的过程中：只显示当前值，手指走多远都不算，并且不断把起点挪到当前位置。
        if (axis == .brightness || axis == .volume), Date() < armAt {
            anchor = CGSize(width: rawDX, height: rawDY)
            playback.hud = PlayerHUD(kind: axis == .brightness ? .brightness(baseValue) : .volume(baseValue))
            return
        }
        let dx = rawDX - anchor.width, dy = rawDY - anchor.height
        switch axis {
        case .seek:
            // 横跨整个画面 = 最多 4 分钟（短视频按整段时长），跟手 1:1。
            let span = max(60, min(playback.duration, 240))
            let target = min(max(0, baseTime + Double(dx / max(size.width, 1)) * span), max(playback.duration, 0))
            playback.scrub(to: target)
            scrubHaptics.move(to: target, duration: playback.duration)
            playback.hud = PlayerHUD(kind: .seek(current: target, total: playback.duration, delta: target - baseTime))
        case .brightness:
            let v = min(max(baseValue - Double(dy / max(size.height, 1)) * 1.4, 0), 1)
            UIScreen.main.brightness = CGFloat(v)
            levelHaptics.move(to: v, duration: 1)
            playback.hud = PlayerHUD(kind: .brightness(v))
        case .volume:
            let v = min(max(baseValue - Double(dy / max(size.height, 1)) * 1.4, 0), 1)
            SystemVolume.set(v)
            levelHaptics.move(to: v, duration: 1)
            playback.hud = PlayerHUD(kind: .volume(v))
        case nil: break
        }
    }

    private func end() {
        if axis == .seek { playback.endScrub(); scrubHaptics.end() }
        axis = nil
        playback.dismissHUD(after: 0.7)
    }
}

/// 长按 = 2 倍速（松手恢复）；二指张开 = 进全屏，二指收拢 = 退全屏。
/// 识别器挂在窗口上（只接收落在本视图范围内的触摸），与 SwiftUI 的轻点 / 拖动手势并存、互不抢占。
struct PlayerTouchRecognizers: UIViewRepresentable {
    var onBoost: (Bool) -> Void
    var onPinch: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) {
        context.coordinator.onBoost = onBoost
        context.coordinator.onPinch = onPinch
    }

    final class Anchor: UIView {
        weak var coordinator: Coordinator?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let coordinator else { return }
            if let window { coordinator.attach(to: window, anchor: self) } else { coordinator.detach() }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onBoost: (Bool) -> Void = { _ in }
        var onPinch: (Bool) -> Void = { _ in }
        private weak var anchor: UIView?
        private weak var host: UIView?
        private var recognizers: [UIGestureRecognizer] = []
        private var pinchHandled = false

        func attach(to window: UIView, anchor: UIView) {
            detach()
            self.anchor = anchor; host = window
            let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
            press.minimumPressDuration = 0.45
            press.allowableMovement = 12
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
            for r in [press, pinch] as [UIGestureRecognizer] {
                r.delegate = self
                r.cancelsTouchesInView = false
                r.delaysTouchesBegan = false
                r.delaysTouchesEnded = false
                window.addGestureRecognizer(r)
                recognizers.append(r)
            }
        }

        func detach() {
            for r in recognizers { host?.removeGestureRecognizer(r) }
            recognizers.removeAll()
        }

        @objc private func pressed(_ g: UILongPressGestureRecognizer) {
            switch g.state {
            case .began:
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                onBoost(true)
            case .ended, .cancelled, .failed: onBoost(false)
            default: break
            }
        }

        @objc private func pinched(_ g: UIPinchGestureRecognizer) {
            switch g.state {
            case .began: pinchHandled = false
            case .changed:
                guard !pinchHandled else { return }
                if g.scale > 1.18 { pinchHandled = true; UIImpactFeedbackGenerator(style: .light).impactOccurred(); onPinch(true) }
                else if g.scale < 0.82 { pinchHandled = true; UIImpactFeedbackGenerator(style: .light).impactOccurred(); onPinch(false) }
            default: break
            }
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let anchor, let window = anchor.window else { return false }
            // 播放器被别的内容盖住时（评论图片灯箱、弹层）不接收手势：否则在盖住的画面上双指放大也会触发全屏。
            var top = window.rootViewController
            while let next = top?.presentedViewController { top = next }
            if let top, top !== window.rootViewController, !anchor.isDescendant(of: top.view) { return false }
            return anchor.bounds.contains(touch.location(in: anchor))
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// 手势提示：最通透的玻璃。
/// - 进度：居中偏上的横向胶囊（目标时间 / 总时长 + 变化秒数）；
/// - 亮度：贴在画面**左侧**的竖向玻璃条（从下往上填充）；音量：贴在**右侧**，和手势所在的半屏对应。
struct PlayerHUDView: View {
    @ObservedObject var playback: PlaybackState

    var body: some View {
        ZStack {
            if let hud = playback.hud {
                switch hud.kind {
                case let .seek(current, total, delta):
                    // 小而不挡画面：一行、次级字号，贴近画面上沿。
                    VStack {
                        HStack(spacing: 6) {
                            Text("\(time(current)) / \(time(total))").font(.footnote.weight(.semibold).monospacedDigit())
                            Text("\(delta >= 0 ? "+" : "-")\(Int(abs(delta)))s").font(.caption2.monospacedDigit()).foregroundStyle(PlayerTheme.secondary)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .playerChip(Capsule())
                        .padding(.top, 14)
                        Spacer(minLength: 0)
                    }
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                case let .skip(seconds):
                    HStack {
                        if seconds > 0 { Spacer(minLength: 0) }
                        VStack(spacing: 4) {
                            Image(systemName: seconds > 0 ? "goforward.10" : "gobackward.10").font(.system(size: 24, weight: .semibold))
                            Text("\(abs(seconds)) 秒").font(.caption.weight(.semibold).monospacedDigit())
                        }
                        .foregroundStyle(.white)
                        .frame(width: 76, height: 76)
                        .playerChip(Circle())
                        .padding(seconds > 0 ? .trailing : .leading, 44 + SafeInsets.horizontal)
                        if seconds < 0 { Spacer(minLength: 0) }
                    }
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                case .boost:
                    VStack {
                        HStack(spacing: 6) {
                            Image(systemName: "forward.fill").font(.system(size: 11, weight: .bold))
                            Text("2 倍速").font(.footnote.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .playerChip(Capsule())
                        .padding(.top, 14)
                        Spacer(minLength: 0)
                    }
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                case let .brightness(value):
                    verticalBar(symbol: value < 0.05 ? "sun.min" : "sun.max.fill", value: value, leading: true)
                case let .volume(value):
                    verticalBar(symbol: value == 0 ? "speaker.slash.fill" : (value < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"),
                                value: value, leading: false)
                }
            }
        }
        .animation(.easeOut(duration: 0.18), value: playback.hud)
        .allowsHitTesting(false)
    }

    /// 竖向条：上面是填充柱（高度 = 数值），下面是图标；贴在左 / 右边缘。
    private func verticalBar(symbol: String, value: Double, leading: Bool) -> some View {
        let height: CGFloat = 128, width: CGFloat = 38
        return HStack {
            if !leading { Spacer(minLength: 0) }
            VStack(spacing: 8) {
                ZStack(alignment: .bottom) {
                    Capsule().fill(PlayerTheme.track)
                    Capsule().fill(Color.white)
                        .frame(height: max(6, (height - 54) * value))
                }
                .frame(width: 5, height: height - 54)
                Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).frame(width: 20, height: 20)
            }
            .foregroundStyle(.white)
            .frame(width: width, height: height)
            .playerChip(Capsule())
            .padding(leading ? .leading : .trailing, 40 + SafeInsets.horizontal)
            if leading { Spacer(minLength: 0) }
        }
        .transition(.scale(scale: 0.92).combined(with: .opacity))
    }

    private func time(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
