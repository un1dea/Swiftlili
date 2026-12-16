import SwiftUI
import UIKit

/// 听视频（纯音频）模式的播放界面：一个方形舞台，中间是一张会转的黑胶唱片，唱片中心贴着视频封面。
///
/// 和看视频的区别（都是有意的）：
/// - 没有清晰度 / 弹幕 / 倍速 / 画中画 / 全屏：音频里这些没有意义。
/// - 没有任何画面手势（横滑调进度、竖滑调亮度 / 音量、点按显隐控制层）：进度只能拖进度条本身，
///   控制层常驻，不自动隐藏。
/// - 进度条换成适合音频的样式：左右各一个时间（已播 / 剩余），拖动时圆点放大、已播时间变粉。
struct AudioStage: View {
    @ObservedObject var playback: PlaybackState
    let coverURL: URL?
    let isFullscreen: Bool
    /// 状态栏（灵动岛）那一条的高度：背景向上顶满到屏幕顶部，内容仍在它下面。
    var topInset: CGFloat = 0
    let onLeading: () -> Void
    let onToggleAudio: () -> Void

    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let topBarHeight: CGFloat = 44
    private static let controlsHeight: CGFloat = 124

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height - topInset
            let safe = isFullscreen ? Self.safeInsets : .zero
            let availH = h - Self.topBarHeight - Self.controlsHeight - 8 - safe.top - safe.bottom
            let diameter = max(120, min(w * 0.8, availH))
            // 用「叠放 + 对齐」而不是 VStack：唱片居中，顶栏贴上、控制区贴下（唱片只按两者之间的空间取直径）。
            ZStack(alignment: .bottom) {
                background.frame(width: geo.size.width, height: geo.size.height)
                ZStack {
                    Vinyl(coverURL: coverURL, diameter: diameter, isSpinning: playback.isPlaying && !playback.isScrubbing)
                        .scaleEffect(appeared || reduceMotion ? 1 : 0.72)
                        .opacity(appeared || reduceMotion ? 1 : 0)
                        .offset(y: (Self.topBarHeight - Self.controlsHeight) / 2)
                }
                .frame(width: w, height: h)
                .overlay(alignment: .top) { topBar.frame(height: Self.topBarHeight) }
                .overlay(alignment: .bottom) { controls.frame(height: Self.controlsHeight) }
                .padding(.top, safe.top)
                .padding(.bottom, safe.bottom)
                .padding(.leading, safe.left)
                .padding(.trailing, safe.right)
            }
        }
        .foregroundStyle(.white)
        .onAppear {
            guard !appeared else { return }
            withAnimation(.spring(response: 0.6, dampingFraction: 0.82).delay(0.08)) { appeared = true }
        }
    }

    private static var safeInsets: UIEdgeInsets {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow?.safeAreaInsets ?? .zero
    }

    // MARK: 背景

    /// 封面放大后重度模糊 + 压暗，给唱片一个有颜色的舞台；亮封面也不会让白色控件失去对比度。
    private var background: some View {
        ZStack {
            Color.black
            CachedImage(url: coverURL, placeholder: .black)
                .scaleEffect(1.4)
                .blur(radius: 46)
                .opacity(0.6)
            LinearGradient(colors: [.black.opacity(0.35), .black.opacity(0.1), .black.opacity(0.55)],
                           startPoint: .top, endPoint: .bottom)
        }
        .clipped()
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack(spacing: 4) {
            iconButton(system: isFullscreen ? "chevron.down" : "chevron.left", label: isFullscreen ? "退出全屏" : "返回", action: onLeading)
            Spacer(minLength: 0)
            Button(action: onToggleAudio) {
                Image("IconHeadphonesFill").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 22, height: 22)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("切回看视频")
            AirPlayButton().frame(width: 44, height: 44)
        }
        .padding(.horizontal, 6)
    }

    private func iconButton(system: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    // MARK: 控制区：进度条 + 传输按钮

    private var controls: some View {
        VStack(spacing: 6) {
            AudioScrubber(playback: playback)
                .padding(.horizontal, 24)
            HStack(spacing: 36) {
                transportButton("gobackward.15", label: "后退 15 秒", size: 24, diameter: 52) { playback.skip(-15) }
                ZStack {
                    if playback.isBuffering {
                        PlayerSpinner(size: 34).transition(.identity)
                    } else {
                        transportButton(playback.isPlaying ? "pause.fill" : "play.fill",
                                        label: playback.isPlaying ? "暂停" : "播放", size: 30, diameter: 64) { playback.togglePlay() }
                            .transition(.identity)
                    }
                }
                .frame(width: 64, height: 64)
                transportButton("goforward.15", label: "快进 15 秒", size: 24, diameter: 52) { playback.skip(15) }
            }
        }
        .padding(.bottom, 6)
    }

    private func transportButton(_ symbol: String, label: String, size: CGFloat, diameter: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: diameter, height: diameter)
                .contentShape(Circle())
        }
        .buttonStyle(PlayerPressStyle())
        .accessibilityLabel(label)
    }
}

// MARK: - 黑胶唱片

/// 黑胶唱片：黑色盘面 + 细密纹路 + 中心封面标签 + 中心孔。盘面（含封面）匀速自转，高光静止不动
/// （真实唱片的反光不会跟着转），暂停时停在当前角度、再播放从该角度接着转。
private struct Vinyl: View {
    let coverURL: URL?
    let diameter: CGFloat
    let isSpinning: Bool

    /// 每秒转多少度（33⅓ 转 ≈ 200°/s 太快，这里取舒缓的 36°/s：10 秒一圈）。
    private static let degreesPerSecond = 36.0

    @State private var base = 0.0
    @State private var spinStart: Date?

    var body: some View {
        let label = diameter * 0.62
        ZStack {
            TimelineView(.animation(paused: spinStart == nil)) { context in
                let extra = spinStart.map { context.date.timeIntervalSince($0) * Self.degreesPerSecond } ?? 0
                disc(label: label)
                    .rotationEffect(.degrees(base + extra))
            }
            sheen
        }
        .frame(width: diameter, height: diameter)
        .shadow(color: .black.opacity(0.5), radius: diameter * 0.06, y: diameter * 0.03)
        .onAppear { if isSpinning { spinStart = Date() } }
        .onChange(of: isSpinning) { spinning in
            if spinning {
                spinStart = Date()
            } else if let start = spinStart {
                base = (base + Date().timeIntervalSince(start) * Self.degreesPerSecond).truncatingRemainder(dividingBy: 360)
                spinStart = nil
            }
        }
        .accessibilityHidden(true)
    }

    private func disc(label: CGFloat) -> some View {
        ZStack {
            Circle().fill(Color(white: 0.06))
            // 纹路：封面标签外缘到盘边之间的同心细圈，疏密略有变化。
            ForEach(0..<9, id: \.self) { i in
                let t = CGFloat(i) / 8
                let r = (label / 2 + 6) + (diameter / 2 - label / 2 - 12) * t
                Circle()
                    .strokeBorder(Color.white.opacity(i % 3 == 0 ? 0.07 : 0.035), lineWidth: 0.8)
                    .frame(width: r * 2, height: r * 2)
            }
            Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            CachedImage(url: coverURL, placeholder: Color(white: 0.18))
                .frame(width: label, height: label)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Color.black.opacity(0.55), lineWidth: 2))
            // 中心孔
            Circle().fill(Color(white: 0.04)).frame(width: diameter * 0.055, height: diameter * 0.055)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.8))
        }
    }

    /// 静止的锥形高光（两道对角的淡光带）。
    private var sheen: some View {
        Circle()
            .fill(AngularGradient(stops: [
                .init(color: .white.opacity(0), location: 0.00),
                .init(color: .white.opacity(0.14), location: 0.06),
                .init(color: .white.opacity(0), location: 0.14),
                .init(color: .white.opacity(0), location: 0.50),
                .init(color: .white.opacity(0.14), location: 0.56),
                .init(color: .white.opacity(0), location: 0.64),
                .init(color: .white.opacity(0), location: 1.00),
            ], center: .center, angle: .degrees(35)))
            .blendMode(.plusLighter)
            .allowsHitTesting(false)
    }
}

// MARK: - 音频进度条

/// 音频进度条：整条 32pt 高的热区；轨道 4pt，拖动时加粗到 8pt、圆点放大；
/// 下面左边是已播时间、右边是剩余时间（"-3:12"），拖动时已播时间变粉，剩余时间按目标位置实时变化。
private struct AudioScrubber: View {
    @ObservedObject var playback: PlaybackState

    var body: some View {
        let duration = max(playback.duration, 0.001)
        let value = playback.isScrubbing ? playback.scrubTime : playback.currentTime
        let fraction = CGFloat(min(max(value / duration, 0), 1))
        let dragging = playback.isScrubbing
        VStack(spacing: 2) {
            GeometryReader { geo in
                let trackH: CGFloat = dragging ? 8 : 4
                let knob: CGFloat = dragging ? 20 : 12
                ZStack(alignment: .leading) {
                    Capsule().fill(PlayerTheme.track).frame(height: trackH)
                    Capsule().fill(Color.white.opacity(0.35))
                        .frame(width: max(trackH, geo.size.width * CGFloat(min(max(playback.bufferedTime / duration, 0), 1))), height: trackH)
                    Capsule().fill(Color("AccentColor"))
                        .frame(width: max(trackH, geo.size.width * fraction), height: trackH)
                    Circle().fill(.white)
                        .frame(width: knob, height: knob)
                        .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                        .offset(x: min(max(geo.size.width * fraction - knob / 2, 0), geo.size.width - knob))
                }
                .frame(height: 32)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            if !playback.isScrubbing { playback.beginScrub() }
                            playback.scrub(to: Double(drag.location.x / max(geo.size.width, 1)) * duration)
                        }
                        .onEnded { _ in playback.endScrub() }
                )
                .animation(.spring(response: 0.25, dampingFraction: 0.8), value: dragging)
            }
            .frame(height: 32)
            HStack {
                Text(Self.timeText(value))
                    .foregroundStyle(dragging ? Color("AccentColor") : PlayerTheme.secondary)
                    .fontWeight(dragging ? .semibold : .regular)
                Spacer()
                Text("-" + Self.timeText(max(0, playback.duration - value)))
                    .foregroundStyle(PlayerTheme.secondary)
            }
            .font(.caption.monospacedDigit())
            .animation(.easeOut(duration: 0.15), value: dragging)
        }
        .accessibilityElement()
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(Int(playback.currentTime)) 秒，共 \(Int(playback.duration)) 秒")
        .accessibilityAdjustableAction { direction in
            playback.skip(direction == .increment ? 10 : -10)
        }
    }

    private static func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}
