import AVKit
import SwiftUI
import SwiftliliKit

/// 自绘的播放控制层：点画面显示 / 隐藏，播放中 3.5 秒后自动隐藏，暂停时常驻。
struct PlayerControlsView: View {
    @ObservedObject var playback: PlaybackState
    @ObservedObject var danmaku: DanmakuSession
    let isFullscreen: Bool
    /// 左上角按钮：内联时是"返回"，全屏时是"收起全屏"。
    let onLeading: () -> Void
    var topInset: CGFloat = 0
    /// 直播：没有进度条 / 快进后退 / 倍速 / 发弹幕，底栏显示「直播」标记和清晰度菜单。
    var isLive = false
    var qualityMenu: AnyView?
    /// 听视频（纯音频）开关；nil = 不显示（直播）。
    var isAudioOnly = false
    var onToggleAudio: (() -> Void)?

    var body: some View {
        ZStack {
            // 点画面：显示 / 隐藏控制层；横向拖动调进度，左半屏竖向拖动调亮度，右半屏竖向拖动调音量。
            PlayerGestureLayer(playback: playback, allowsSeek: !isLive)

            PlayerHUDView(playback: playback)

            // 控制层隐藏时的缓冲：单独显示在正中。控制层显示时，转圈就占用中间播放按钮的位置（见 `centerButtons`），
            // 两者永远不会同时出现、也不会叠在一起。
            if playback.isBuffering, !(playback.controlsVisible || playback.isScrubbing) {
                PlayerSpinner(size: 36)
                    .allowsHitTesting(false).transition(.opacity)
            }

            // 渐变压暗层必须铺满整个画面（含刘海 / 灵动岛两侧），不能跟着按钮一起避开安全区。
            LinearGradient(colors: [PlayerTheme.scrimTop, .clear, .clear, PlayerTheme.scrimBottom],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .opacity(playback.controlsVisible || playback.isScrubbing ? 1 : 0)
                .allowsHitTesting(false)

            VStack(spacing: 0) {
                topBar.foregroundStyle(.white)
                Spacer(minLength: 0)
                centerButtons
                Spacer(minLength: 0)
                bottomBar.foregroundStyle(.white)
            }
            .padding(.leading, isFullscreen ? safe.left : 0)
            .padding(.trailing, isFullscreen ? safe.right : 0)
            .padding(.top, isFullscreen ? safe.top : 0)
            .padding(.bottom, isFullscreen ? safe.bottom : 0)
            .opacity(playback.controlsVisible || playback.isScrubbing ? 1 : 0)
            .allowsHitTesting(playback.controlsVisible || playback.isScrubbing)
        }
        .animation(.easeInOut(duration: 0.2), value: playback.controlsVisible)
        .animation(.easeOut(duration: 0.2), value: playback.isBuffering)
    }

    /// 全屏时外层忽略了安全区（画面要铺满），控制按钮自己避开刘海 / 灵动岛 / Home 指示条。
    private var safe: UIEdgeInsets {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow?.safeAreaInsets ?? .zero
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack(spacing: 4) {
            roundButton(isFullscreen ? "chevron.down" : "chevron.left", label: isFullscreen ? "退出全屏" : "返回", action: onLeading)
            Spacer(minLength: 0)
            // 右上角一组：同一种玻璃按钮（34pt 外观 / 44pt 热区），视觉间距一致。
            HStack(spacing: 0) {
                if playback.isPiPSupported, !isAudioOnly {
                    Button { playback.togglePiP() } label: {
                        Image(systemName: playback.isPiPActive ? "pip.exit" : "pip.enter")
                            .font(.system(size: 15, weight: .semibold))
                            .modifier(PlayerGlassChip())
                    }
                    .buttonStyle(PlayerPressStyle())
                    .accessibilityLabel("画中画")
                }
                if let onToggleAudio {
                    // 带文字：单一个耳机图标看不出功能。位置和听视频页的「看视频」一致，来回切换手指不用移动。
                    Button(action: onToggleAudio) {
                        HStack(spacing: 5) {
                            Image(systemName: "headphones").font(.system(size: 14, weight: .semibold))
                            Text("听视频").font(.footnote.weight(.semibold)).lineLimit(1).fixedSize()
                        }
                        .padding(.horizontal, 12)
                        .modifier(PlayerGlassChip())
                    }
                    .buttonStyle(PlayerPressStyle())
                    .accessibilityLabel("听视频")
                }
                AirPlayButton().frame(width: 44, height: 44)
                    .background(Color.clear.frame(width: 34, height: 34).modifier(PlayerGlassChip()).allowsHitTesting(false))
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, topInset + 2)
    }

    // MARK: 中间

    private var centerButtons: some View {
        HStack(spacing: 28) {
            if !isLive { chipButton("gobackward.10", label: "后退 10 秒", size: 20, diameter: 48) { impact(.medium); playback.skip(-10) } }
            ZStack {
                // 转圈和播放键占同一个位置、瞬间互换（`.identity` 转场：不淡入淡出）。
                // 不能用 `.transaction { animation = nil }` 去关动画：它会连带关掉这个按钮自身的位移动画，
                // 全屏切换时播放键就会先于左右两个键跳到终点。
                if playback.isBuffering {
                    PlayerSpinner(size: 36).transition(.identity)
                } else {
                    chipButton(playback.isPlaying ? "pause.fill" : "play.fill",
                               label: playback.isPlaying ? "暂停" : "播放", size: 26, diameter: 64) { impact(.light); playback.togglePlay() }
                        .transition(.identity)
                }
            }
            .frame(width: 64, height: 64)
            if !isLive { chipButton("goforward.10", label: "快进 10 秒", size: 20, diameter: 48) { impact(.medium); playback.skip(10) } }
        }
        // 拖动进度（手势或进度条）时，中间按钮整体隐藏，只留拖动状态指示。
        .opacity(playback.isScrubbing ? 0 : 1)
        .allowsHitTesting(!playback.isScrubbing)
        .animation(.easeOut(duration: 0.15), value: playback.isScrubbing)
    }

    private func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }

    /// 浮层圆钮：深色玻璃 + 白色图标（规范见 `PlayerTheme`）。
    private func chipButton(_ symbol: String, label: String, size: CGFloat, diameter: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: diameter, height: diameter)
                .playerChip(Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PlayerPressStyle())
        .accessibilityLabel(label)
    }

    // MARK: 底栏

    @ViewBuilder private var bottomBar: some View {
        if isLive { liveBottomBar } else { vodBottomBar }
    }

    private var liveBottomBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(Color("AccentColor")).frame(width: 8, height: 8)
                Text("直播").font(.footnote.weight(.semibold))
            }
            .padding(.horizontal, 12)
            .modifier(PlayerGlassChip())
            barGroup { DanmakuControls(danmaku: danmaku) }
            Spacer(minLength: 0)
            barGroup {
                if let qualityMenu { qualityMenu }
                fullscreenButton
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }

    /// 点播底栏：一行两枚玻璃胶囊（左弹幕、右画面），下面是时间和进度条。
    private var vodBottomBar: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                barGroup { DanmakuControls(danmaku: danmaku) { playback.isComposing = true } }
                Spacer(minLength: 0)
                barGroup {
                    if let qualityMenu { qualityMenu }
                    rateMenu
                    fullscreenButton
                }
            }
            .padding(.horizontal, 10)
            // 拖动时这两行让位给预览卡（只隐藏、不移除，进度条位置不动）。
            .opacity(playback.isScrubbing ? 0 : 1)
            // 时间是只读信息，不占按钮行：贴在进度条左上方。
            Text("\(timeText(playback.isScrubbing ? playback.scrubTime : playback.currentTime)) / \(timeText(playback.duration))")
                .font(.caption.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 2)
                // 进度条热区上下有留白，往下收一点让文字靠近轨道。
                .padding(.bottom, -8)
                .allowsHitTesting(false)
                .opacity(playback.isScrubbing ? 0 : 1)
            Scrubber(playback: playback)
                .overlay(alignment: .top) { SeekPreviewCard(playback: playback, maxWidth: isFullscreen ? 224 : 152) }
                .padding(.horizontal, 16)
        }
        .padding(.bottom, 2)
    }

    /// 相关操作合在一枚玻璃胶囊里（外观 34pt，热区 44pt）。
    private func barGroup<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 0) { content() }
            .padding(.horizontal, 4)
            .frame(height: 44)
            .background(
                Color.black.opacity(0.28)
                    .clipShape(Capsule())
                    .modifier(FloatingGlassCapsule(clear: true))
                    .frame(height: 34)
                    .allowsHitTesting(false)
            )
    }

    private var rateMenu: some View {
        Menu {
            Picker("倍速", selection: Binding(get: { playback.rate }, set: { playback.setRate($0) })) {
                ForEach(PlaybackState.rates, id: \.self) { Text(rateText($0)).tag($0) }
            }
        } label: {
            Group {
                if playback.rate == 1 {
                    Image(systemName: "speedometer").font(.system(size: 16, weight: .semibold))
                } else {
                    Text(rateText(playback.rate)).font(.footnote.weight(.bold).monospacedDigit())
                }
            }
            .frame(width: 42, height: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("倍速")
    }

    private var fullscreenButton: some View {
        barButton(isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                  label: isFullscreen ? "退出全屏" : "全屏") { playback.isFullscreen.toggle() }
    }

    /// 胶囊组里的图标按钮：等宽热区、16pt 半粗图标。
    private func barButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 42, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    // MARK: 零件

    private func roundButton(_ symbol: String, label: String, size: CGFloat = 17, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    private func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }

    private func rateText(_ rate: Float) -> String {
        String(format: "%g×", rate)
    }
}

/// 拖动进度时跟着手指走的缩略图卡：和其它控件同一种玻璃包边。时间看中间的提示，这里只放画面。
private struct SeekPreviewCard: View {
    @ObservedObject var playback: PlaybackState
    @ObservedObject private var preview = SeekPreviewStore.shared
    let maxWidth: CGFloat

    var body: some View {
        GeometryReader { geo in
            if playback.isScrubbing, let image = preview.image(at: playback.scrubTime) {
                let height = maxWidth * CGFloat(image.height) / CGFloat(max(image.width, 1))
                let x = geo.size.width * CGFloat(min(max(playback.scrubTime / max(playback.duration, 0.001), 0), 1))
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: maxWidth, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(4)
                    .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .modifier(ClearGlassRounded(cornerRadius: 14))
                    .offset(x: min(max(x - (maxWidth + 8) / 2, 0), max(geo.size.width - maxWidth - 8, 0)),
                            y: -height - 8)
            }
        }
        .allowsHitTesting(false)
    }
}

/// 进度条：轨道 + 已播放 + 缓冲无关的简洁样式；整条 44pt 高的热区，按住拖动。
private struct Scrubber: View {
    @ObservedObject var playback: PlaybackState
    @State private var haptics = ScrubHaptics()

    var body: some View {
        GeometryReader { geo in
            let duration = max(playback.duration, 0.001)
            let value = playback.isScrubbing ? playback.scrubTime : playback.currentTime
            let fraction = CGFloat(min(max(value / duration, 0), 1))
            // 和系统播放器一样：平时是一条圆头粗轨道、没有滑块，按住时整条变粗。
            let height: CGFloat = playback.isScrubbing ? 11 : 5
            ZStack(alignment: .leading) {
                Rectangle().fill(PlayerTheme.track)
                Rectangle().fill(Color.white.opacity(0.35))
                    .frame(width: geo.size.width * CGFloat(min(max(playback.bufferedTime / duration, 0), 1)))
                Rectangle().fill(Color("AccentColor")).frame(width: geo.size.width * fraction)
            }
            .frame(height: height)
            .clipShape(Capsule())
            .frame(height: 32)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if !playback.isScrubbing { playback.beginScrub(); haptics.begin(at: playback.currentTime) }
                        playback.scrub(to: Double(drag.location.x / max(geo.size.width, 1)) * duration)
                        haptics.move(to: playback.scrubTime, duration: playback.duration)
                        playback.hud = PlayerHUD(kind: .seek(current: playback.scrubTime, total: playback.duration,
                                                             delta: playback.scrubTime - playback.currentTime))
                    }
                    .onEnded { _ in playback.endScrub(); haptics.end(); playback.dismissHUD(after: 0.5) }
            )
            .animation(.easeOut(duration: 0.12), value: playback.isScrubbing)
        }
        .frame(height: 32)
        .accessibilityElement()
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(Int(playback.currentTime)) 秒，共 \(Int(playback.duration)) 秒")
        .accessibilityAdjustableAction { direction in
            playback.skip(direction == .increment ? 10 : -10)
        }
    }
}

/// 系统的 AirPlay 路由按钮。
/// 播放器右上角的玻璃按钮外观：单个图标是圆，带文字是胶囊；热区至少 44pt。
struct PlayerGlassChip: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(minWidth: 34, minHeight: 34, maxHeight: 34)
            // 亮画面上也要看得清：玻璃下面垫一层淡黑。
            .background(Color.black.opacity(0.28), in: Capsule())
            .modifier(FloatingGlassCapsule(interactive: true, clear: true))
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = .white
        view.prioritizesVideoDevices = true
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
