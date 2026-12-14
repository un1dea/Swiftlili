import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

/// 手势产生的临时提示（进度 / 亮度 / 音量），显示在画面中上方。
struct PlayerHUD: Equatable {
    enum Kind: Equatable { case seek(current: Double, total: Double, delta: Double), brightness(Double), volume(Double) }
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

    static func set(_ value: Double) {
        slider?.value = Float(min(max(value, 0), 1))
    }
}

/// 播放器上的手势层。
/// - 轻点：显示 / 隐藏控制层
/// - 横向拖动：跟手调整进度（松手跳转，拖动中进度条和中央提示同步显示目标时间）
/// - 左半屏上下拖动：屏幕亮度；右半屏上下拖动：系统音量
struct PlayerGestureLayer: View {
    @ObservedObject var playback: PlaybackState
    var allowsSeek = true
    private enum Axis { case seek, brightness, volume }

    @State private var axis: Axis?
    @State private var baseValue: Double = 0
    @State private var baseTime: Double = 0

    var body: some View {
        GeometryReader { geo in
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { playback.toggleControls() }
                .gesture(
                    DragGesture(minimumDistance: 14, coordinateSpace: .local)
                        .onChanged { value in change(value, in: geo.size) }
                        .onEnded { _ in end() }
                )
        }
    }

    private func change(_ value: DragGesture.Value, in size: CGSize) {
        let dx = value.translation.width, dy = value.translation.height
        if axis == nil {
            // 起手方向定性：偏横向 → 进度；偏竖向 → 看起点在左半还是右半。屏幕最左 24pt 留给系统的边缘返回手势。
            guard value.startLocation.x > 24 else { return }
            if abs(dx) > abs(dy) * 1.2 {
                guard allowsSeek else { return }
                axis = .seek
                baseTime = playback.currentTime
                playback.beginScrub()
            } else if abs(dy) > abs(dx) * 1.2 {
                if value.startLocation.x < size.width / 2 {
                    axis = .brightness
                    baseValue = Double(UIScreen.main.brightness)
                } else {
                    axis = .volume
                    baseValue = SystemVolume.current
                }
            } else { return }
        }
        switch axis {
        case .seek:
            // 横跨整个画面 = 最多 4 分钟（短视频按整段时长），跟手 1:1。
            let span = max(60, min(playback.duration, 240))
            let target = min(max(0, baseTime + Double(dx / max(size.width, 1)) * span), max(playback.duration, 0))
            playback.scrub(to: target)
            playback.hud = PlayerHUD(kind: .seek(current: target, total: playback.duration, delta: target - baseTime))
        case .brightness:
            let v = min(max(baseValue - Double(dy / max(size.height, 1)) * 1.4, 0), 1)
            UIScreen.main.brightness = CGFloat(v)
            playback.hud = PlayerHUD(kind: .brightness(v))
        case .volume:
            let v = min(max(baseValue - Double(dy / max(size.height, 1)) * 1.4, 0), 1)
            SystemVolume.set(v)
            playback.hud = PlayerHUD(kind: .volume(v))
        case nil: break
        }
    }

    private func end() {
        if axis == .seek { playback.endScrub() }
        axis = nil
        playback.dismissHUD(after: 0.7)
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
                    VStack {
                        VStack(spacing: 2) {
                            Text("\(time(current)) / \(time(total))").font(.headline.monospacedDigit())
                            Text("\(delta >= 0 ? "+" : "-")\(Int(abs(delta))) 秒").font(.caption.monospacedDigit()).opacity(0.75)
                        }
                        .glassForeground()
                        .padding(.horizontal, 20).padding(.vertical, 12)
                        .modifier(FloatingGlassCapsule(clear: true))
                        .padding(.top, 54)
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
        .environment(\.colorScheme, playback.backdropIsLight ? .light : .dark)
        .allowsHitTesting(false)
    }

    /// 竖向条：上面是填充柱（高度 = 数值），下面是图标；贴在左 / 右边缘。
    private func verticalBar(symbol: String, value: Double, leading: Bool) -> some View {
        let height: CGFloat = 168, width: CGFloat = 52
        return HStack {
            if !leading { Spacer(minLength: 0) }
            VStack(spacing: 10) {
                ZStack(alignment: .bottom) {
                    Capsule().fill(Color.primary.opacity(0.18))
                    Capsule().fill(Color.primary.opacity(0.85))
                        .frame(height: max(6, (height - 66) * value))
                }
                .frame(width: 6, height: height - 66)
                Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).frame(width: 24, height: 24)
            }
            .glassForeground()
            .frame(width: width, height: height)
            .modifier(ClearGlassRounded(cornerRadius: width / 2))
            .padding(leading ? .leading : .trailing, 24)
            if leading { Spacer(minLength: 0) }
        }
        .transition(.scale(scale: 0.92).combined(with: .opacity))
    }

    private func time(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
