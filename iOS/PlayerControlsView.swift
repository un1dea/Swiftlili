import AVKit
import SwiftUI
import SwiftliliKit

/// 自绘的播放控制层：点画面显示 / 隐藏，播放中 3.5 秒后自动隐藏，暂停时常驻。
extension PlayerControlsView {
    /// iPhone Duo：画面顶到屏幕上沿 / 右沿时，顶栏让开圆角和摄像头。
    @MainActor
    func withSideStatusInsets(fullscreen: Bool) -> PlayerControlsView {
        var view = self
        view.topBarTrailing = SafeInsets.playerTopBarTrailing(fullscreen: fullscreen)
        if !fullscreen, SafeInsets.hasSideStatusBar { view.topInset = 8 }
        return view
    }
}

extension PlayerControlsView {
    /// 页面已经用系统工具栏提供返回时，画面里不再放第二个。
    /// 控制面板形态（Duo 笔记本姿态）：控件常驻，另有版式（`PlayerControlsPanel.swift`）。
    func asPanel(title: String, subtitle: String) -> PlayerControlsView {
        var view = self
        view.isPanel = true
        view.panelTitle = title
        view.panelSubtitle = subtitle
        return view
    }

    func hidingBackButton(_ hidden: Bool) -> PlayerControlsView {
        var view = self
        view.hidesLeading = hidden
        return view
    }
}

struct PlayerControlsView: View {
    @ObservedObject var playback: PlaybackState
    @ObservedObject var danmaku: DanmakuSession
    let isFullscreen: Bool
    /// 左上角按钮：内联时是"返回"，全屏时是"收起全屏"。
    let onLeading: () -> Void
    var topInset: CGFloat = 0
    var hidesLeading = false
    var isPanel = false
    var panelTitle = ""
    var panelSubtitle = ""
    private var shown: Bool { isPanel || playback.controlsVisible || playback.isScrubbing }
    /// 画面伸到侧边状态栏 / 摄像头下面时（iPhone Duo），顶栏按钮向内让开这么多。
    var topBarTrailing: CGFloat = 0
    /// 直播：没有进度条 / 快进后退 / 倍速 / 发弹幕，底栏显示「直播」标记和清晰度菜单。
    var isLive = false
    /// 直播间的发弹幕入口（点播直接用 `playback.isComposing`，会暂停；直播不暂停）。
    var onCompose: (() -> Void)?
    var qualityMenu: AnyView?
    /// 听视频（纯音频）开关；nil = 不显示（直播）。
    var isAudioOnly = false
    var onToggleAudio: (() -> Void)?
    @State private var topBarHeight: CGFloat = 0
    @State private var bottomBarHeight: CGFloat = 0
    /// 底栏宽度：传统版按它决定时间和发送框放不放得进按钮行。
    @State var bottomBarWidth: CGFloat = 0
    @AppStorage(PlayerControlStyle.key) private var style = PlayerControlStyle.glass
    /// 传统版只换排版。笔记本姿态的控制面板不压在画面上，保持原样。
    var isClassic: Bool { style == .classic && !isPanel }

    var body: some View {
        ZStack {
            // 点画面：显示 / 隐藏控制层；横向拖动调进度，左半屏竖向拖动调亮度，右半屏竖向拖动调音量。
            PlayerGestureLayer(playback: playback, allowsSeek: !isLive)

            PlayerHUDView(playback: playback)

            if isPanel {
                panelBody
            } else {
                // 控制层隐藏时的缓冲：单独显示在正中。控制层显示时，转圈就占用中间播放按钮的位置（见 `centerButtons`），
                // 两者永远不会同时出现、也不会叠在一起。
                if playback.isBuffering, !shown || isClassic {
                    PlayerSpinner(size: 40)
                        .overlay(alignment: .bottom) { if !isLive { NetworkSpeedText().offset(y: 24) } }
                        .allowsHitTesting(false).transition(.opacity)
                }

                // 渐变压暗层必须铺满整个画面（含刘海 / 灵动岛两侧），不能跟着按钮一起避开安全区。
                LinearGradient(colors: [PlayerTheme.scrimTop, .clear, .clear, PlayerTheme.scrimBottom],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                    .opacity(shown ? 1 : 0)
                    .allowsHitTesting(false)

                VStack(spacing: 0) {
                    topBar.foregroundStyle(.white)
                        // 摄像头在角上时：顶栏与摄像头同一条水平中线（距屏幕边 48pt），两端按钮也距屏幕边 48pt；
                        // 左端是摄像头时，返回按钮排在它右侧。顶部右端没有遮挡，不需要让整段安全区。
                        .padding(.leading, topLead)
                        .padding(.trailing, topTrail)
                        .padding(.top, isFullscreen ? (cornerCamera ? 24 : SafeInsets.top) : 0)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { topBarHeight = $0 }
                    Spacer(minLength: 0)
                    // 底栏铺满整个宽度；只有摄像头落在右下角的那个横屏方向，右端才让开它。
                    bottomBar.foregroundStyle(.white)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomBarHeight = $0 }
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { bottomBarWidth = $0 }
                        .padding(.leading, bottomLead)
                        .padding(.trailing, bottomTrail)
                        .padding(.bottom, isFullscreen ? safe.bottom : 0)
                }
                .opacity(shown ? 1 : 0)
                .allowsHitTesting(shown)

                // 快退 / 播放 / 快进单独一层：全屏时对准画面正中，不受不对称的安全区和上下两栏高度影响；
                // 内联画面矮，仍放在顶栏和底栏之间。
                // 内联时也对准画面正中：底栏（时间 + 进度条 + 按钮行）比顶栏高得多，按「顶栏和底栏之间」居中，
                // 三键会明显偏上。按钮只有 44pt 高，画面中线到底栏的时间文字之间放得下。
                // 传统版的播放键在左下角；快进快退用双击和横滑。
                if !isClassic {
                centerButtons
                    // Duo 合上非全屏：右侧被系统按钮占着，三键在剩下的左侧区域里居中。
                    .padding(.trailing, hidesLeading ? topBarTrailing : 0)
                    // 内联画面矮：有章节时信息行会伸到中间，三键上移让开章节名。
                    .offset(y: !isFullscreen && !playback.chapters.isEmpty ? -16 : 0)
                    .opacity(shown ? 1 : 0)
                    .allowsHitTesting(shown)
                }
            }
        }
        .environment(\.isClassicControls, isClassic)
        .onAppear { StatusBarStyleCenter.shared.setControlsShown(shown) }
        .onChange(of: shown) { StatusBarStyleCenter.shared.setControlsShown($0) }
        // 换成听视频后控件常驻，状态栏也一直在。
        .onDisappear { StatusBarStyleCenter.shared.setControlsShown(true) }
        .animation(.easeInOut(duration: 0.2), value: playback.controlsVisible)
        .animation(.easeOut(duration: 0.2), value: playback.isBuffering)
    }

    // 顶栏 / 底栏两端让开的安全区（全屏时）。
    private var topLead: CGFloat { isFullscreen ? (cornerCamera ? max(safe.left, 20) : safe.left) : 0 }
    private var topTrail: CGFloat { isFullscreen ? (cornerCamera ? 20 : safe.right) : topBarTrailing }
    private var bottomLead: CGFloat { isFullscreen && !cornerCamera ? safe.left : 0 }
    private var bottomTrail: CGFloat { isFullscreen ? safe.right : 0 }

    /// 全屏时外层忽略了安全区（画面要铺满），控制按钮自己避开刘海 / 灵动岛 / Home 指示条。
    private var safe: UIEdgeInsets {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow?.safeAreaInsets ?? .zero
    }

    /// iPhone Duo 合上横屏：摄像头在屏幕一角，左右安全区不对称（直板 iPhone 横屏是对称的）。
    private var cornerCamera: Bool {
        guard UIDevice.current.userInterfaceIdiom == .phone, let size = DeviceLayout.window?.bounds.size else { return false }
        return size.width > size.height && size.height < 600 && safe.top < 1 && abs(safe.left - safe.right) > 1
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack(spacing: 4) {
            Button(action: onLeading) {
                Image(systemName: isFullscreen ? "chevron.down" : "chevron.left")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44)
                    .modifier(PlayerGlassChip())
            }
            .buttonStyle(PlayerPressStyle())
            .accessibilityLabel(isFullscreen ? "退出全屏" : "返回")
                .opacity(hidesLeading ? 0 : 1)
                .disabled(hidesLeading)
                .accessibilityHidden(hidesLeading)
            Spacer(minLength: 0)
            // 右上角一组：同一种玻璃按钮（34pt 外观 / 44pt 热区），视觉间距一致。
            HStack(spacing: 8) {
                if playback.isPiPSupported, !isAudioOnly {
                    Button { playback.togglePiP() } label: {
                        Image(systemName: playback.isPiPActive ? "pip.exit" : "pip.enter")
                            .font(.system(size: 20, weight: .semibold))
                            .modifier(PlayerGlassChip())
                    }
                    .buttonStyle(PlayerPressStyle())
                    .accessibilityLabel("画中画")
                }
                if let onToggleAudio {
                    // 带文字：单一个耳机图标看不出功能。位置和听视频页的「看视频」一致，来回切换手指不用移动。
                    Button(action: onToggleAudio) {
                        HStack(spacing: 5) {
                            Image(systemName: "headphones").font(.system(size: 17, weight: .semibold))
                            Text("听视频").font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize()
                        }
                        .padding(.horizontal, 12)
                        .modifier(PlayerGlassChip())
                    }
                    .buttonStyle(PlayerPressStyle())
                    .accessibilityLabel("听视频")
                }
                sleepTimerButton
                AirPlayButton().frame(width: 44, height: 44)
                    .background(Color.clear.frame(width: 44, height: 44).modifier(PlayerGlassChip()).allowsHitTesting(false))
            }
        }
        // 玻璃外观与热区同为 44pt：视觉边距 12，和底栏一致。
        .padding(.horizontal, 12)
        .padding(.top, topInset + 8)
    }

    /// 定时关闭。开着时图标换成主题色的月亮。
    var sleepTimerButton: some View {
        SleepTimerMenu(isLive: isLive, onOpen: { playback.holdControls() }) { active in
            Image(systemName: active ? "moon.zzz.fill" : "moon.zzz")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(active ? Color("AccentColor") : .white)
                .frame(width: 44)
                .modifier(PlayerGlassChip())
        }
    }

    // MARK: 中间

    private var centerButtons: some View {
        HStack(spacing: 28) {
            if !isLive { chipButton("gobackward.10", label: "后退 10 秒", size: 24, diameter: 52) { impact(.medium); playback.skip(-10) } }
            ZStack {
                // 转圈和播放键占同一个位置、瞬间互换（`.identity` 转场：不淡入淡出）。
                // 不能用 `.transaction { animation = nil }` 去关动画：它会连带关掉这个按钮自身的位移动画，
                // 全屏切换时播放键就会先于左右两个键跳到终点。
                if playback.isBuffering {
                    PlayerSpinner(size: 32)
                        .overlay(alignment: .bottom) { if !isLive { NetworkSpeedText().offset(y: 24) } }
                        .transition(.identity)
                } else {
                    chipButton(playback.isPlaying ? "pause.fill" : "play.fill",
                               label: playback.isPlaying ? "暂停" : "播放", size: 30, diameter: 64) { impact(.light); playback.togglePlay() }
                        .transition(.identity)
                }
            }
            .frame(width: 64, height: 64)
            if !isLive { chipButton("goforward.10", label: "快进 10 秒", size: 24, diameter: 52) { impact(.medium); playback.skip(10) } }
        }
        // 拖动进度（手势或进度条）时，中间按钮整体隐藏，只留拖动状态指示。
        .opacity(playback.isScrubbing ? 0 : 1)
        .allowsHitTesting(!playback.isScrubbing)
        .animation(.easeOut(duration: 0.15), value: playback.isScrubbing)
    }

    func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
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
        if isClassic { classicBottomBar } else if isLive { liveBottomBar } else { vodBottomBar }
    }

    /// 字幕菜单：只有这个视频有外挂字幕时才出现；默认关闭，有非 AI 的中文字幕时自动打开。
    @ViewBuilder var subtitleMenu: some View {
        if !isLive, !playback.subtitleOptions.isEmpty {
            Menu {
                Picker("字幕", selection: Binding(get: { playback.selectedSubtitle ?? -1 },
                                                  set: { playback.selectSubtitle($0 < 0 ? nil : $0) })) {
                    Text("关闭").tag(-1)
                    ForEach(playback.subtitleOptions, id: \.id) { Text($0.name).tag($0.id) }
                }
            } label: {
                Image(systemName: playback.selectedSubtitle == nil ? "captions.bubble" : "captions.bubble.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .padding(.horizontal, 6).frame(minWidth: 36, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("字幕")
        }
    }

    private var liveBottomBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(Color("AccentColor")).frame(width: 8, height: 8)
                Text("直播").font(.footnote.weight(.semibold))
            }
            .padding(.horizontal, 12)
            .modifier(PlayerGlassChip())
            barGroup { DanmakuControls(danmaku: danmaku, onCompose: onCompose) }
            Spacer(minLength: 0)
            if let qualityMenu { barSolo { qualityMenu } }
            barSolo(circle: true) { fullscreenButton }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
        .padding(.trailing, hidesLeading ? topBarTrailing : 0)
    }

    /// 点播底栏（自上而下）：时间 + 进度条，再下面一行按钮——左边弹幕胶囊，右边画质 / 字幕 / 倍速 / 全屏各是独立的玻璃按钮。
    /// 进度条在按钮上方：按钮行贴近拇指和 Home 指示条，进度条留在画面里便于拖动。
    private var vodBottomBar: some View {
        VStack(spacing: 0) {
            timeLine
            Scrubber(playback: playback)
                .overlay(alignment: .top) { SeekPreviewCard(playback: playback, maxWidth: isFullscreen ? 224 : 152) }
                .padding(.horizontal, 12)
            // 玻璃外观与热区同为 44pt，相邻按钮间距 8pt。
            HStack(alignment: .center, spacing: 8) {
                barGroup { DanmakuControls(danmaku: danmaku) { playback.isComposing = true } }
                Spacer(minLength: 0)
                if let qualityMenu { barSolo { qualityMenu } }
                if !playback.subtitleOptions.isEmpty { barSolo(circle: true) { subtitleMenu } }
                barSolo(circle: true) { rateMenu }
                barSolo(circle: true) { fullscreenButton }
            }
            .padding(.horizontal, 12)
            // 拖动时按钮行让位给预览卡（只隐藏、不移除，进度条位置不动）。
            .opacity(playback.isScrubbing ? 0 : 1)
        }
        // 按钮行不要贴着画面下沿：玻璃钮外观 34pt、热区 44pt，下面留出和左右边距（10pt）一致的空隙。
        .padding(.bottom, 8)
        // Duo 合上时画面顶到右沿，系统工具栏按钮浮在右下角，整个底栏（含进度条）向左让开。
        .padding(.trailing, hidesLeading ? topBarTrailing : 0)
    }

    /// 时间（有章节时接当前章节名）不占按钮行：贴在进度条左上方。
    var timeLine: some View {
        HStack(spacing: 6) {
            timeLabel
            if let current = playback.chapters.chapter(at: playback.currentTime) {
                Text("·").opacity(0.5).accessibilityHidden(true)
                chapterMenu(current)
            }
            Spacer(minLength: 0)
        }
        .font(.caption.weight(.semibold))
        .lineLimit(1)
        .frame(height: playback.chapters.isEmpty ? nil : 28)
        .padding(.horizontal, 12)
        .padding(.top, 2)
        // 进度条热区上下有留白，往下收一点让文字靠近轨道。
        .padding(.bottom, -8)
        .opacity(playback.isScrubbing ? 0 : 1)
    }

    var timeLabel: some View {
        Text("\(timeText(playback.isScrubbing ? playback.scrubTime : playback.currentTime)) / \(timeText(playback.duration))")
            .monospacedDigit()
            .allowsHitTesting(false)
    }

    /// 单个操作的独立玻璃按钮（外观 34pt，热区 44pt）：`circle` 是正圆（纯图标），否则是胶囊（带文字，如画质）。
    @ViewBuilder private func barSolo<Content: View>(circle: Bool = false, @ViewBuilder _ content: () -> Content) -> some View {
        if circle {
            content()
                .frame(width: 44, height: 44)
                .background(
                    Color.black.opacity(0.28)
                        .clipShape(Circle())
                        .modifier(FloatingGlassCircle(clear: true))
                        .frame(width: 44, height: 44)
                        .allowsHitTesting(false)
                )
        } else {
            HStack(spacing: 0) { content() }
                .padding(.horizontal, 4)
                .frame(height: 44)
                .background(
                    Color.black.opacity(0.28)
                        .clipShape(Capsule())
                        .modifier(FloatingGlassCapsule(clear: true))
                        .frame(height: 44)
                        .allowsHitTesting(false)
                )
        }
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
                    .frame(height: 44)
                    .allowsHitTesting(false)
            )
    }

    var rateMenu: some View {
        Menu {
            Picker("倍速", selection: Binding(get: { playback.rate }, set: { playback.setRate($0) })) {
                ForEach(PlaybackState.rates, id: \.self) { Text(rateText($0)).tag($0) }
            }
        } label: {
            Group {
                if playback.rate == 1 {
                    Image(systemName: "speedometer").font(.system(size: 20, weight: .semibold))
                } else {
                    Text(rateText(playback.rate)).font(.subheadline.weight(.bold).monospacedDigit())
                }
            }
            .frame(width: 42, height: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("倍速")
    }

    @ViewBuilder var fullscreenButton: some View {
        barButton(isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                  label: isFullscreen ? "退出全屏" : "全屏") { playback.isFullscreen.toggle() }
    }

    /// 胶囊组里的图标按钮：等宽热区、16pt 半粗图标。
    func barButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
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

    /// 当前章节名，点开选章节跳转。
    func chapterMenu(_ current: VideoChapter) -> some View {
        Menu {
            ForEach(playback.chapters) { chapter in
                Button {
                    playback.seek(to: chapter.start, precise: true)
                    playback.showControls()
                } label: {
                    let title = "\(chapter.title)　\(timeText(chapter.start))"
                    if chapter == current { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(current.title).lineLimit(1)
                Image(systemName: "chevron.right").font(.caption2.weight(.bold)).opacity(0.7)
            }
            .foregroundStyle(.white)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        // 章节是有先后的：菜单向上弹时也保持 1→N 从上往下。
        .menuOrder(.fixed)
        .simultaneousGesture(TapGesture().onEnded { playback.holdControls() })
        .accessibilityLabel("章节：\(current.title)")
    }

    func timeText(_ seconds: Double) -> String {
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
struct SeekPreviewCard: View {
    @ObservedObject var playback: PlaybackState
    @ObservedObject private var preview = SeekPreviewStore.shared
    let maxWidth: CGFloat

    var body: some View {
        GeometryReader { geo in
            if playback.isScrubbing, let chapter = playback.chapters.chapter(at: playback.scrubTime) {
                // 章节名在缩略图上方；没有缩略图时单独显示。
                let image = preview.image(at: playback.scrubTime)
                let cardHeight = image.map { maxWidth * CGFloat($0.height) / CGFloat(max($0.width, 1)) + 8 } ?? 0
                let width = max(maxWidth, 200)
                let x = geo.size.width * CGFloat(min(max(playback.scrubTime / max(playback.duration, 0.001), 0), 1))
                Text(chapter.title)
                    .font(.caption.weight(.semibold)).lineLimit(1)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.black.opacity(0.65), in: Capsule())
                    .frame(width: width, height: 26)
                    .offset(x: min(max(x - width / 2, 0), max(geo.size.width - width, 0)), y: -cardHeight - 30)
            }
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

/// 进度条轮廓：有章节时按章节切段、段间留 3pt 缝，没有时就是一整根胶囊。
private struct ChapterTrackShape: Shape {
    let starts: [Double]

    func path(in rect: CGRect) -> Path {
        let edges = (starts.isEmpty ? [0] : [0] + starts.dropFirst()) + [1]
        var path = Path()
        for i in 0..<(edges.count - 1) {
            let left = rect.width * CGFloat(min(1, max(0, edges[i]))) + (i == 0 ? 0 : 1.5)
            let right = rect.width * CGFloat(min(1, max(0, edges[i + 1]))) - (i == edges.count - 2 ? 0 : 1.5)
            guard right > left else { continue }
            path.addRoundedRect(in: CGRect(x: left, y: rect.minY, width: right - left, height: rect.height),
                                cornerSize: CGSize(width: min(rect.height / 2, (right - left) / 2), height: rect.height / 2))
        }
        return path
    }
}

/// 进度条：轨道 + 已播放 + 缓冲无关的简洁样式；整条 44pt 高的热区，按住拖动。
struct Scrubber: View {
    @ObservedObject var playback: PlaybackState
    @Environment(\.isClassicControls) private var isClassic
    @State private var haptics = ScrubHaptics()

    var body: some View {
        GeometryReader { geo in
            let duration = max(playback.duration, 0.001)
            let value = playback.isScrubbing ? playback.scrubTime : playback.currentTime
            let fraction = CGFloat(min(max(value / duration, 0), 1))
            // 和系统播放器一样：平时是一条圆头粗轨道、没有滑块，按住时整条变粗。传统版是细线加圆点。
            let height: CGFloat = isClassic ? (playback.isScrubbing ? 5 : 3) : (playback.isScrubbing ? 11 : 5)
            let knob: CGFloat = playback.isScrubbing ? 18 : 12
            ZStack(alignment: .leading) {
                Rectangle().fill(PlayerTheme.track)
                Rectangle().fill(Color.white.opacity(0.35))
                    .frame(width: geo.size.width * CGFloat(min(max(playback.bufferedTime / duration, 0), 1)))
                Rectangle().fill(Color("AccentColor")).frame(width: geo.size.width * fraction)
            }
            .frame(height: height)
            .clipShape(ChapterTrackShape(starts: playback.chapters.map { $0.start / duration }))
            .frame(height: 32)
            .overlay(alignment: .leading) {
                if isClassic {
                    Circle().fill(Color.white).frame(width: knob, height: knob)
                        .shadow(color: .black.opacity(0.35), radius: 2)
                        .offset(x: geo.size.width * fraction - knob / 2)
                }
            }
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
    @Environment(\.isClassicControls) private var isClassic

    func body(content: Content) -> some View {
        let sized = content.frame(minWidth: 44, minHeight: 44, maxHeight: 44)
        Group {
            if isClassic {
                sized.shadow(color: .black.opacity(0.4), radius: 2)
            } else {
                sized
                    // 亮画面上也要看得清：玻璃下面垫一层淡黑。
                    .background(Color.black.opacity(0.28), in: Capsule())
                    .modifier(FloatingGlassCapsule(interactive: true, clear: true))
            }
        }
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
