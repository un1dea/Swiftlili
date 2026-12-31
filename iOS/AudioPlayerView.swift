import SwiftUI
import UIKit

/// 听视频（纯音频）模式的播放界面：整块播放区就是一台石墨色金属唱机的面板。黑胶唱片放在上面，唱臂随播放进度从外圈走向内圈，
/// 暂停时抬回臂架；下面是金属推子和琴键式按键。拟物只用在外观上，手势、热区、旁白仍按系统习惯。
///
/// 和看视频的区别（都是有意的）：
/// - 没有清晰度 / 弹幕 / 倍速 / 画中画 / 全屏：音频里这些没有意义。
/// - 没有任何画面手势，控制层常驻。
struct AudioStage: View {
    @ObservedObject var playback: PlaybackState
    let coverURL: URL?
    let isFullscreen: Bool
    /// 状态栏（灵动岛）那一条的高度：背景向上顶满到屏幕顶部，内容仍在它下面。
    var topInset: CGFloat = 0
    var hidesLeading = false
    let onLeading: () -> Void
    let onToggleAudio: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let safe = isFullscreen ? Self.safeInsets : .zero
            ZStack {
                background.frame(width: geo.size.width, height: geo.size.height)
                VStack(spacing: 0) {
                    topBar.frame(height: 44)
                    Turntable(playback: playback, coverURL: coverURL)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                    VStack(spacing: 6) {
                        AudioScrubber(playback: playback)
                            .padding(.horizontal, 24)
                        transport
                    }
                    .frame(maxWidth: 560)
                    .padding(.bottom, 10)
                }
                .padding(.top, topInset + safe.top)
                .padding(.bottom, safe.bottom)
                .padding(.leading, safe.left)
                .padding(.trailing, safe.right)
            }
        }
        .foregroundStyle(.white)
    }

    private static var safeInsets: UIEdgeInsets {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow?.safeAreaInsets ?? .zero
    }

    // MARK: 背景

    /// 唱机面板铺满整个播放区：转盘、推子、按键都长在这一块金属上，只用一种材质、一个光源（左上）。
    private var background: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.17), Color(white: 0.10), Color(white: 0.07)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            // 拉丝纹
            Canvas { context, size in
                var y: CGFloat = 0
                var i = 0
                while y < size.height {
                    context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 0.5)),
                                 with: .color(.white.opacity((i * 29) % 7 < 3 ? 0.025 : 0.01)))
                    y += 2
                    i += 1
                }
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack(spacing: 8) {
            Button(action: onLeading) {
                Image(systemName: isFullscreen ? "chevron.down" : "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 40, height: 34)
            }
            .buttonStyle(MetalKeyStyle())
            .accessibilityLabel(isFullscreen ? "退出全屏" : "返回")
            .opacity(hidesLeading ? 0 : 1)
            .disabled(hidesLeading)
            .accessibilityHidden(hidesLeading)
            Spacer(minLength: 0)
            // 写明去向：单一个耳机图标看不出「点了会回到看视频」。
            Button(action: onToggleAudio) {
                Label("看视频", systemImage: "play.rectangle")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 12)
                    .frame(height: 34)
            }
            .buttonStyle(MetalKeyStyle())
            .accessibilityLabel("切回看视频")
            SleepTimerMenu { active in
                Image(systemName: active ? "moon.zzz.fill" : "moon.zzz")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(active ? Color("AccentColor") : .white)
                    .frame(width: 40, height: 34)
                    .background(MetalKey(down: false))
                    .padding(.bottom, 4)
                    .frame(minHeight: 44)
            }
            AirPlayButton()
                .frame(width: 40, height: 34)
                .background(MetalKey(down: false))
                .padding(.bottom, 4)
                .frame(minHeight: 44)
        }
        .padding(.horizontal, 12)
    }

    // MARK: 传输按钮

    private var transport: some View {
        HStack(spacing: 12) {
            transportKey("gobackward.15", label: "后退 15 秒", width: 76, haptic: .medium) { playback.skip(-15) }
            // 播放键像卡座琴键：播放中保持按下。缓冲时键帽上换成转圈，键本身不消失。
            transportKey(playback.isPlaying ? "pause.fill" : "play.fill", label: playback.isPlaying ? "暂停" : "播放",
                         width: 112, latched: playback.isPlaying, busy: playback.isBuffering, haptic: .rigid) { playback.togglePlay() }
            transportKey("goforward.15", label: "快进 15 秒", width: 76, haptic: .medium) { playback.skip(15) }
        }
    }

    private func transportKey(_ symbol: String, label: String, width: CGFloat, latched: Bool = false, busy: Bool = false,
                              haptic: UIImpactFeedbackGenerator.FeedbackStyle, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: haptic).impactOccurred()
            action()
        } label: {
            ZStack {
                if busy {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: symbol).font(.system(size: 24, weight: .semibold))
                }
            }
            .frame(width: width, height: 52)
        }
        .buttonStyle(MetalKeyStyle(latched: latched))
        .accessibilityLabel(label)
    }
}

// MARK: - 材质

private enum Metal {
    /// 键帽、推子帽：和面板同色系的阳极氧化铝。
    static let cap = LinearGradient(colors: [Color(white: 0.31), Color(white: 0.19)], startPoint: .top, endPoint: .bottom)
    /// 唱臂、转盘边：同一块铝的抛光面，亮度压低，不从面板上跳出来。
    static let polished = LinearGradient(colors: [Color(white: 0.72), Color(white: 0.34), Color(white: 0.56)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// 键帽本体：顶面高光 + 下方一圈凹槽阴影。
private struct MetalKey: View {
    let down: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        shape.fill(Metal.cap)
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(down ? 0.08 : 0.24), .white.opacity(0.04)],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .brightness(down ? -0.05 : 0)
            .shadow(color: .black.opacity(0.7), radius: down ? 1 : 3, y: down ? 1 : 3)
    }
}

/// 金属键：按下（或锁定）时下沉。
private struct MetalKeyStyle: ButtonStyle {
    var latched = false

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed || latched
        configuration.label
            .foregroundStyle(.white.opacity(0.92))
            .background(MetalKey(down: down))
            .offset(y: configuration.isPressed ? 2 : (latched ? 1 : 0))
            .padding(.bottom, 4)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.09), value: down)
    }
}

// MARK: - 唱机

/// 铝质转盘 + 黑胶 + 唱臂，直接装在面板上。所有尺寸都按唱片直径推算，整机随可用空间缩放。
private struct Turntable: View {
    @ObservedObject var playback: PlaybackState
    let coverURL: URL?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            // 横向要放下唱片 + 右侧唱臂（约 1.2 个直径），纵向是唱片 + 边距。
            let d = max(100, min((geo.size.width - 28) / 1.22, geo.size.height - 22))
            let deck = CGSize(width: min(geo.size.width, d * 1.38), height: d + 22)
            let center = CGPoint(x: deck.width / 2 - d * 0.09, y: deck.height / 2)
            let pivot = CGPoint(x: center.x + d * 0.62, y: center.y - d * 0.36)
            ZStack {
                platter(d).position(center)
                Vinyl(coverURL: coverURL, diameter: d * 0.96,
                      isSpinning: playback.isPlaying && !playback.isScrubbing && !reduceMotion)
                    .position(center)
                Tonearm(length: d * 0.70, diameter: d, angle: armAngle(d: d, center: center, pivot: pivot), pivot: pivot)
                    .animation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.86), value: onRecord)
                // 电源指示灯
                Circle()
                    .fill(playback.isPlaying ? Color("AccentColor") : Color(white: 0.25))
                    .frame(width: 8, height: 8)
                    .shadow(color: playback.isPlaying ? Color("AccentColor") : .clear, radius: 5)
                    .position(x: deck.width - 16, y: deck.height - 16)
            }
            .frame(width: deck.width, height: deck.height)
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .accessibilityHidden(true)
    }

    private var onRecord: Bool { playback.isPlaying || playback.isScrubbing || playback.isBuffering }

    /// 唱臂角度（0° 朝右，顺时针）。停放时竖直向下；播放时针尖落在纹路上，半径随进度从外圈收到内圈。
    private func armAngle(d: CGFloat, center: CGPoint, pivot: CGPoint) -> Double {
        guard onRecord else { return 90 }
        let time = playback.isScrubbing ? playback.scrubTime : playback.currentTime
        let progress = min(max(time / max(playback.duration, 0.001), 0), 1)
        let radius = d * (0.455 - 0.135 * CGFloat(progress))
        let length = d * 0.70
        let dx = center.x - pivot.x, dy = center.y - pivot.y
        let dist = (dx * dx + dy * dy).squareRoot()
        let cosine = (length * length + dist * dist - radius * radius) / (2 * length * dist)
        return Double(atan2(dy, dx) - acos(min(max(cosine, -1), 1))) * 180 / .pi
    }

    private func platter(_ d: CGFloat) -> some View {
        Circle()
            .fill(Metal.polished)
            .frame(width: d * 1.02, height: d * 1.02)
            .shadow(color: .black.opacity(0.6), radius: 7, y: 4)
    }
}

/// 唱臂：底座固定，臂杆、唱头、配重绕支点一起转。
private struct Tonearm: View {
    let length: CGFloat
    let diameter: CGFloat
    let angle: Double
    let pivot: CGPoint

    var body: some View {
        let base = diameter * 0.17
        ZStack {
            Circle().fill(Metal.polished).frame(width: base, height: base)
                .shadow(color: .black.opacity(0.5), radius: 4, y: 3)
                .position(pivot)
            ZStack(alignment: .leading) {
                Capsule().fill(Metal.polished).frame(width: length, height: diameter * 0.022)
                // 配重（支点后方）
                RoundedRectangle(cornerRadius: 3).fill(Metal.polished)
                    .frame(width: diameter * 0.09, height: diameter * 0.085)
                    .offset(x: -diameter * 0.12)
                // 唱头
                RoundedRectangle(cornerRadius: 3).fill(Color(white: 0.12))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.white.opacity(0.35), lineWidth: 0.8))
                    .frame(width: diameter * 0.11, height: diameter * 0.062)
                    .offset(x: length - diameter * 0.085)
            }
            .frame(width: length, height: diameter * 0.09, alignment: .leading)
            .shadow(color: .black.opacity(0.45), radius: 3, x: 2, y: 4)
            .rotationEffect(.degrees(angle), anchor: .leading)
            .position(x: pivot.x + length / 2, y: pivot.y)
            Circle().fill(Color(white: 0.2)).frame(width: base * 0.38, height: base * 0.38)
                .overlay(Circle().strokeBorder(Metal.polished, lineWidth: 1.5))
                .position(pivot)
        }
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
        let label = diameter * 0.52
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

/// 音频进度条：整条 44pt 高的热区；凹槽里走一个金属推子，拖动时推子略微放大；
/// 下面左边是已播时间、右边是剩余时间（"-3:12"），拖动时已播时间提亮，剩余时间按目标位置实时变化。
private struct AudioScrubber: View {
    @ObservedObject var playback: PlaybackState
    @State private var haptics = ScrubHaptics()

    var body: some View {
        let duration = max(playback.duration, 0.001)
        let value = playback.isScrubbing ? playback.scrubTime : playback.currentTime
        let fraction = CGFloat(min(max(value / duration, 0), 1))
        let dragging = playback.isScrubbing
        VStack(spacing: 0) {
            GeometryReader { geo in
                let knobW: CGFloat = 26
                let travel = max(geo.size.width - knobW, 1)
                ZStack(alignment: .leading) {
                    // 凹槽
                    ZStack(alignment: .leading) {
                        Color.black.opacity(0.7)
                        Color.white.opacity(0.22)
                            .frame(width: geo.size.width * CGFloat(min(max(playback.bufferedTime / duration, 0), 1)))
                        Color("AccentColor").frame(width: knobW / 2 + travel * fraction)
                    }
                    .frame(height: 8)
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
                    // 推子帽：中间一道指示线
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Metal.cap)
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.white.opacity(0.28), lineWidth: 1))
                        .overlay(Capsule().fill(Color.white.opacity(0.9)).frame(width: 2.5, height: 14))
                        .frame(width: knobW, height: 26)
                        .shadow(color: .black.opacity(0.5), radius: 3, y: 3)
                        .scaleEffect(dragging ? 1.15 : 1)
                        .offset(x: travel * fraction)
                }
                .frame(height: 44)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            if !playback.isScrubbing { playback.beginScrub(); haptics.begin(at: playback.currentTime) }
                            playback.scrub(to: Double((drag.location.x - knobW / 2) / travel) * duration)
                            haptics.move(to: playback.scrubTime, duration: playback.duration)
                        }
                        .onEnded { _ in playback.endScrub(); haptics.end() }
                )
                .animation(.spring(response: 0.25, dampingFraction: 0.8), value: dragging)
            }
            .frame(height: 44)
            HStack {
                Text(Self.timeText(value))
                    .foregroundStyle(dragging ? Color.white : PlayerTheme.secondary)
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
