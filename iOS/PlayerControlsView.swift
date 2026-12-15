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

    var body: some View {
        ZStack {
            // 点画面：显示 / 隐藏控制层；横向拖动调进度，左半屏竖向拖动调亮度，右半屏竖向拖动调音量。
            PlayerGestureLayer(playback: playback, allowsSeek: !isLive)

            PlayerHUDView(playback: playback)

            // 控制层隐藏时的缓冲：单独显示在正中。控制层显示时，转圈就占用中间播放按钮的位置（见 `centerButtons`），
            // 两者永远不会同时出现、也不会叠在一起。
            if playback.isBuffering, !(playback.controlsVisible || playback.isScrubbing) {
                GlassLoadingView().environment(\.colorScheme, playback.backdropIsLight ? .light : .dark)
                    .allowsHitTesting(false).transition(.opacity)
            }

            // 渐变压暗层必须铺满整个画面（含刘海 / 灵动岛两侧），不能跟着按钮一起避开安全区。
            LinearGradient(colors: [.black.opacity(0.55), .clear, .clear, .black.opacity(0.6)],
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
            DanmakuMenu(danmaku: danmaku)
            if playback.isPiPSupported {
                roundButton(playback.isPiPActive ? "pip.exit" : "pip.enter", label: "画中画") { playback.togglePiP() }
            }
            AirPlayButton().frame(width: 44, height: 44)
        }
        .padding(.horizontal, 6)
        .padding(.top, topInset + 2)
    }

    // MARK: 中间

    private var centerButtons: some View {
        HStack(spacing: 28) {
            if !isLive { glassButton("gobackward.10", label: "后退 10 秒", size: 22, diameter: 54) { playback.skip(-10) } }
            ZStack {
                if playback.isBuffering {
                    GlassLoadingView()
                } else {
                    glassButton(playback.isPlaying ? "pause.fill" : "play.fill",
                                label: playback.isPlaying ? "暂停" : "播放", size: 28, diameter: 68) { playback.togglePlay() }
                }
            }
            .frame(width: 68, height: 68)
            // 转圈和播放按钮占同一个位置、瞬间互换：不做交叉淡入，任何一帧里都只有其中一个。
            .transaction { $0.animation = nil }
            if !isLive { glassButton("goforward.10", label: "快进 10 秒", size: 22, diameter: 54) { playback.skip(10) } }
        }
        // 玻璃和图标按画面亮度切换：亮画面 → 浅色玻璃 + 深色图标；暗画面 → 深色玻璃 + 白色图标。
        .environment(\.colorScheme, playback.backdropIsLight ? .light : .dark)
        // 拖动进度（手势或进度条）时，中间按钮整体隐藏，只留拖动状态指示。
        .opacity(playback.isScrubbing ? 0 : 1)
        .allowsHitTesting(!playback.isScrubbing)
        .animation(.easeOut(duration: 0.15), value: playback.isScrubbing)
    }

    /// 玻璃圆钮：液态玻璃 / 毛玻璃底 + 白色图标。
    private func glassButton(_ symbol: String, label: String, size: CGFloat, diameter: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .glassForeground()
                .frame(width: diameter, height: diameter)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(FloatingGlassCircle(clear: true))
        .accessibilityLabel(label)
    }

    // MARK: 底栏

    @ViewBuilder private var bottomBar: some View {
        if isLive { liveBottomBar } else { vodBottomBar }
    }

    private var liveBottomBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Circle().fill(Color("AccentColor")).frame(width: 8, height: 8)
                Text("直播").font(.footnote.weight(.semibold))
            }
            .padding(.leading, 6)
            Spacer(minLength: 0)
            if let qualityMenu { qualityMenu }
            roundButton(isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", label: isFullscreen ? "退出全屏" : "全屏") {
                playback.isFullscreen.toggle()
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    private var vodBottomBar: some View {
        HStack(spacing: 10) {
            Text(timeText(playback.isScrubbing ? playback.scrubTime : playback.currentTime))
                .font(.caption.monospacedDigit())
            Scrubber(playback: playback)
            Text(timeText(playback.duration)).font(.caption.monospacedDigit())
            Button { playback.isComposing = true } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("发弹幕")
            Menu {
                Picker("倍速", selection: Binding(get: { playback.rate }, set: { playback.setRate($0) })) {
                    ForEach(PlaybackState.rates, id: \.self) { Text(rateText($0)).tag($0) }
                }
            } label: {
                Text(rateText(playback.rate)).font(.footnote.weight(.semibold).monospacedDigit())
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("倍速")
            roundButton(isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", label: isFullscreen ? "退出全屏" : "全屏") {
                playback.isFullscreen.toggle()
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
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
        rate == 1 ? "倍速" : String(format: "%g×", rate)
    }
}

/// 进度条：轨道 + 已播放 + 缓冲无关的简洁样式；整条 44pt 高的热区，按住拖动。
private struct Scrubber: View {
    @ObservedObject var playback: PlaybackState

    var body: some View {
        GeometryReader { geo in
            let duration = max(playback.duration, 0.001)
            let value = playback.isScrubbing ? playback.scrubTime : playback.currentTime
            let fraction = CGFloat(min(max(value / duration, 0), 1))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3)).frame(height: 4)
                Capsule().fill(Color("AccentColor")).frame(width: max(4, geo.size.width * fraction), height: 4)
                Circle().fill(.white)
                    .frame(width: playback.isScrubbing ? 18 : 12, height: playback.isScrubbing ? 18 : 12)
                    .shadow(radius: 2)
                    .offset(x: geo.size.width * fraction - (playback.isScrubbing ? 9 : 6))
            }
            .frame(height: 44)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if !playback.isScrubbing { playback.beginScrub() }
                        playback.scrub(to: Double(drag.location.x / max(geo.size.width, 1)) * duration)
                        playback.hud = PlayerHUD(kind: .seek(current: playback.scrubTime, total: playback.duration,
                                                             delta: playback.scrubTime - playback.currentTime))
                    }
                    .onEnded { _ in playback.endScrub(); playback.dismissHUD(after: 0.5) }
            )
            .animation(.easeOut(duration: 0.12), value: playback.isScrubbing)
        }
        .frame(height: 44)
        .accessibilityElement()
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(Int(playback.currentTime)) 秒，共 \(Int(playback.duration)) 秒")
        .accessibilityAdjustableAction { direction in
            playback.skip(direction == .increment ? 10 : -10)
        }
    }
}

/// 系统的 AirPlay 路由按钮。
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
