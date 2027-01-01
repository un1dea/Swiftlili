import CoreAudio
import SwiftUI
import SwiftliliKit

enum VideoHostRole: Int {
    case detail
    case fullscreen
    case mini
}

/// 起播前的底图：封面放大后模糊。
struct PlayerCoverBackdrop: View {
    let url: URL?
    @State private var loaded: NSImage?

    /// 列表页解码过的那张（各列表用的尺寸不同），在内存里就同步取到，不等异步加载。
    private var image: NSImage? {
        guard let url else { return nil }
        for size in [720, 480, 320, 960] {
            if let cached = ImageRepository.shared.cachedImage(for: url, maximumPixelSize: size) { return cached }
        }
        return loaded
    }

    var body: some View {
        Color.black
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                        .blur(radius: 30, opaque: true)
                        .overlay(Color.black.opacity(0.3))
                        .transition(.opacity)
                }
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: url) {
                loaded = nil
                guard let url, image == nil else { return }
                let result = try? await ImageRepository.shared.image(for: url, maximumPixelSize: 720)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) { loaded = result }
            }
    }
}

/// 加载提示：深色圆盘，白色圆环沿着盘边转，网速写在盘里。
/// - **首次加载**（还没起播）：立刻出现，画面整体轻微压暗；
/// - **播放中**（跳转、断流）：不压暗画面，而且**拖慢了才出现**（0.3 秒后淡入）——
///   大多数跳转瞬间就落地，不该为它闪一下。网速再晚一点，确实要等了才说。
struct PlayerLoadingOverlay: View {
    let message: String
    /// 已经起播过：这是跳转或断流，而不是首次加载。
    var isSeek = false
    /// 直播分片由 AVPlayer 直连 CDN、不经过本机桥，量不到，就不显示。
    var showsSpeed = true

    var body: some View {
        ZStack {
            // 播放中没有压暗层；用透明层撑满，否则在 .bottom 对齐的父 ZStack 里会沉到底部。
            if isSeek { Color.clear } else { Color.black.opacity(0.22) }
            LoadingDisc(diameter: showsSpeed ? 60 : 44, speedDelay: showsSpeed ? (isSeek ? 1 : 0.6) : nil)
                .modifier(AppearsAfter(seconds: isSeek ? 0.3 : 0))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(message)
        }
        .contentShape(Rectangle())
    }
}

/// 它不是按钮，所以不用玻璃；固定深色，画面再亮也看得清白色圆环和数字。
private struct LoadingDisc: View {
    let diameter: CGFloat
    /// 过多久显示网速；nil = 不显示。
    var speedDelay: Double?

    var body: some View {
        Circle().fill(Color.black.opacity(0.56))
            .overlay {
                if let speedDelay { NetworkSpeedText().modifier(AppearsAfter(seconds: speedDelay)) }
            }
            .overlay { LoadingRing(diameter: diameter - 6) }
            .frame(width: diameter, height: diameter)
    }
}

/// 等一会儿再淡入；没等到就消失的，从头到尾不露面。
private struct AppearsAfter: ViewModifier {
    let seconds: Double
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .opacity(visible ? 1 : 0)
            .task {
                if seconds > 0 { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) { visible = true }
            }
    }
}

/// 实时下载速度，数字和单位分两行：每 0.5 秒取一次本机桥的累计字节数，按最近约 1 秒的增量算。
private struct NetworkSpeedText: View {
    @State private var samples: [(time: Date, bytes: Int64)] = []
    private let timer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: -1) {
            Text(value).font(.system(size: 14, weight: .semibold).monospacedDigit())
            Text(unit).font(.system(size: 10, weight: .medium)).opacity(0.8)
        }
        .foregroundStyle(.white)
        .fixedSize()
        .onAppear { sample(Date()) }
        .onReceive(timer) { sample($0) }
    }

    private func sample(_ now: Date) {
        samples.append((now, LocalHLSBridge.receivedBytes))
        if samples.count > 3 { samples.removeFirst() }
    }

    private var rate: Double {
        guard let first = samples.first, let last = samples.last,
              last.time.timeIntervalSince(first.time) > 0.2 else { return 0 }
        return Double(last.bytes - first.bytes) / last.time.timeIntervalSince(first.time)
    }
    /// 1000 KB 起就进位，数字最多三位，放得进圆盘。
    private var isMega: Bool { rate >= 1000 * 1024 }
    private var unit: String { isMega ? "MB/s" : "KB/s" }
    private var value: String {
        let number = rate / (isMega ? 1_048_576 : 1024)
        return String(format: isMega && number < 9.95 ? "%.1f" : "%.0f", number)
    }
}

/// 白色圆环，尾巴渐隐。转动交给 Core Animation，不占主线程。
private struct LoadingRing: View {
    let diameter: CGFloat

    var body: some View {
        Layer().frame(width: diameter, height: diameter)
    }

    private struct Layer: NSViewRepresentable {
        func makeNSView(context: Context) -> RingView { RingView() }
        func updateNSView(_ nsView: RingView, context: Context) {}
    }

    final class RingView: NSView {
        private let track = CAShapeLayer()
        /// 锥形渐变，用圆环描边做遮罩。
        private let tail = CAGradientLayer()
        private let tailMask = CAShapeLayer()

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            for shape in [track, tailMask] {
                shape.fillColor = nil
                shape.strokeColor = NSColor.white.cgColor
                shape.lineCap = .round
            }
            track.opacity = 0.2
            tailMask.strokeEnd = 0.72
            tail.type = .conic
            tail.startPoint = CGPoint(x: 0.5, y: 0.5)
            tail.endPoint = CGPoint(x: 1, y: 0.5)
            // 圆头比弧线多伸出一截，白色要多留一段，再硬切到透明。
            tail.colors = [0, 0.5, 1, 1, 0, 0].map { NSColor.white.withAlphaComponent($0).cgColor }
            tail.locations = [0, 0.36, 0.72, 0.82, 0.82, 1]
            tail.mask = tailMask
            layer?.addSublayer(track)
            layer?.addSublayer(tail)
        }
        required init?(coder: NSCoder) { fatalError() }

        /// 翻转坐标：角度增大的方向就是顺时针，弧线、渐变、转动方向一致。
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            let width = 2.5
            let path = CGPath(ellipseIn: bounds.insetBy(dx: width / 2, dy: width / 2), transform: nil)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            tail.frame = bounds
            for shape in [track, tailMask] { shape.frame = bounds; shape.path = path; shape.lineWidth = width }
            CATransaction.commit()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = 2 * Double.pi
            spin.duration = 0.9
            spin.repeatCount = .infinity
            spin.isRemovedOnCompletion = false
            tail.add(spin, forKey: "spin")
        }
    }
}

/// 承载画面画布的 AppKit 宿主视图。
///
/// 与 VLC 时代的区别只有一个：VLC 是内部持有一块**持久**的 GL 画布、反复挪窝；
/// 画布由控制器持有（`PlaybackController.videoSurface`），
/// 宿主只负责把它贴到页面预留的矩形上，并转发滚轮事件。
///
/// 之所以保留"宿主 + 挂载"这套结构而不是直接放视图：页面滚动时画布要一直贴在
/// 预留矩形上，而 SwiftUI 的 `NSViewRepresentable` 在滚动中会被重建 —
/// 由控制器统一持有画布、按 generation 判归属，才不会出现"滚动时画面漂移"。
final class VideoHostView: NSView {
    private weak var videoSurface: VideoSurface?
    private var mouseTrackingArea: NSTrackingArea?
    var mouseMovedHandler: (() -> Void)?

    func install(_ surface: VideoSurface) {
        videoSurface = surface
        wantsLayer = true
        // 画布绝不能画出预留矩形之外（Monterey 上曾出现过溢出一条黑边）。
        layer?.masksToBounds = true
        addSubview(surface)
        surface.frame = bounds
        surface.autoresizingMask = [.width, .height]
    }

    override func layout() {
        super.layout()
        // 画布可能已经交给别的宿主或正在飞行。
        if let videoSurface, videoSurface.superview === self { videoSurface.frame = bounds }
    }

    /// 圆角。`allCorners == false`（Mini Player）只圆上面两角；直播间的播放区四角都圆。
    func setCornerRadius(_ radius: CGFloat, allCorners: Bool = false) {
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.maskedCorners = allCorners
            ? [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            : [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        layer?.masksToBounds = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let mouseTrackingArea { removeTrackingArea(mouseTrackingArea) }
        let trackingArea = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(trackingArea)
        mouseTrackingArea = trackingArea
    }

    override func mouseMoved(with event: NSEvent) {
        mouseMovedHandler?()
        super.mouseMoved(with: event)
    }

}

struct PlayerView: NSViewRepresentable {
    let controller: PlaybackController
    let role: VideoHostRole
    var onMouseMoved: () -> Void = {}

    final class Coordinator {
        var generation = 0
        var isMounted = true
        var reclaimScheduled = false
        weak var controller: PlaybackController?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Mini Player 上两角圆；视频页 / 直播间的播放区（非全屏）四角圆；全屏是直角。
    private func applyCorners(to host: VideoHostView) {
        if role == .mini {
            host.setCornerRadius(8)
        } else if role == .detail {
            host.setCornerRadius(PlaybackController.playerCornerRadius, allCorners: true)
        } else {
            host.setCornerRadius(0)
        }
    }

    func makeNSView(context: Context) -> NSView {
        let host = VideoHostView(frame: .zero)
        host.mouseMovedHandler = onMouseMoved
        applyCorners(to: host)
        context.coordinator.controller = controller
        context.coordinator.generation = controller.mountVideoSurface(in: host, role: role)
        return host
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let host = nsView as? VideoHostView {
            host.mouseMovedHandler = onMouseMoved
                applyCorners(to: host)
                if context.coordinator.generation == 0 {
                context.coordinator.generation = controller.mountVideoSurface(in: host, role: role)
            } else if controller.shouldActivateVideoHost(role: role),
                      !controller.ownsVideoHost(host, generation: context.coordinator.generation),
                      !context.coordinator.reclaimScheduled {
                context.coordinator.reclaimScheduled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak host, weak coordinator = context.coordinator] in
                    guard let coordinator else { return }
                    coordinator.reclaimScheduled = false
                    guard let host, coordinator.isMounted,
                          host.window != nil, host.superview != nil,
                          controller.shouldActivateVideoHost(role: role) else { return }
                    coordinator.generation = controller.mountVideoSurface(in: host, role: role)
                }
            }
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.isMounted = false
        if let host = nsView as? VideoHostView {
            // 先等这一轮 SwiftUI 更新结束，新页面的宿主那时才已进窗口。
            DispatchQueue.main.async { [weak controller = coordinator.controller] in controller?.releaseVideoHost(host) }
        }
    }
}


/// 控件栏里的进度行：已播时间 + 进度条 + 总时长。
///
/// **只有它观察播放进度（`clock`）**，进度每 0.1 秒变一次，重算的就是这一小行，
/// 而不是整条控件栏（音量、清晰度、弹幕、倍速、全屏……）。

/// "快进中"徽标。
///
/// 单独做成一个视图是为了**观察** `PlayerKeyMonitor`：视频页只读它的静态常量
/// 不会触发重建，徽标就会一直停在初始状态。
struct PlayerSpeedBoostBadge: View {
    @ObservedObject var keyMonitor: PlayerKeyMonitor

    var body: some View {
        if keyMonitor.isArrowBoosting {
            HStack(spacing: 6) {
                Image(systemName: "forward.fill")
                Text("\(PlaybackController.rateLabel(PlayerKeyMonitor.boostRate)) 快进中")
            }
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .glassSurface(.panel, in: .capsule)
            .padding(.top, 18)
            .allowsHitTesting(false)
        }
    }
}

/// 一集播完后的画面提示。
///
/// 存在理由有两个，缺一不可：
/// 1. **用户开了「播完暂停」时**，必须有东西说明"是播完了"而不是"卡住了" ——
///    旧实现播完什么都不发生，画面上只剩黑屏和停在末尾的进度条。
/// 2. **有下一集时**给一个明确入口。自动连播没开的用户不必回上面翻列表。
struct PlaybackEndedOverlay: View {
    @ObservedObject var controller: PlaybackController

    private var hasNext: Bool { !controller.nextEpisodeTitle.isEmpty }

    var body: some View {
        if controller.hasReachedEnd, !controller.isLoadingVideo {
            ZStack {
                // 压暗画面，但不拦截点击：底部的控制栏照常可用。
                LinearGradient(colors: [.black.opacity(0.35), .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)

                VStack(spacing: 22) {
                    if hasNext {
                        VStack(spacing: 5) {
                            Text("接下来播放")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.62))
                            Text(controller.nextEpisodeTitle)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 460)
                        }
                    }

                    HStack(spacing: 16) {
                        VStack(spacing: 8) {
                            Button {
                                controller.seek(to: 0)
                                controller.togglePlayback()
                            } label: {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 22, weight: .medium))
                                    .frame(width: 56, height: 56)
                                    .glassSurface(.control, in: .circle, interactive: true)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .pointerCursor()
                            .help("重新播放")
                            Text("重新播放")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(hasNext ? 0.7 : 0.9))
                        }

                        if hasNext {
                            VStack(spacing: 8) {
                                Button { controller.requestNextEpisode() } label: {
                                    Image(systemName: "forward.end.fill")
                                        .font(.system(size: 22, weight: .medium))
                                        .foregroundStyle(.white)
                                        .frame(width: 56, height: 56)
                                        .background(Circle().fill(Color.glassHighlight))
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .pointerCursor()
                                .help("播放下一集")
                                Text("下一集")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                        }
                    }
                }
                .environment(\.colorScheme, .dark)
                .padding(.bottom, 56)          // 视觉中心稍微上移，给底部控制栏让位
            }
            .transition(.opacity)
        }
    }
}


/// 音量：喇叭按钮（点一下静音 / 取消静音）+ 悬停时在按钮**上方**弹出的竖向音量条。
/// 竖向浮层不占控制栏的横向空间（窗口窄时横向展开会把整排控件挤乱）；
/// 鼠标移上去就能直接拖，移开稍等一下自动收起；拖动期间保持展开、控制栏不会自动隐藏。
struct VolumeControl: View {
    @ObservedObject var controller: PlaybackController
    var onPresentationChanged: (Bool) -> Void = { _ in }
    @State private var isHovering = false
    @State private var isDragging = false
    @State private var hideWork: DispatchWorkItem?

    private var expanded: Bool { isHovering || isDragging }
    private var level: Double { controller.isMuted ? 0 : Double(controller.volume) / 100 }
    private let trackHeight: CGFloat = 96

    var body: some View {
        Button { controller.toggleMute() } label: {
            Image(systemName: volumeSymbol)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(controller.isMuted ? "取消静音" : "静音")
        .accessibilityLabel(controller.isMuted ? "取消静音" : "静音")
        .padding(2).playerChip(.circle)
        .onHover { setHover($0) }
        // 浮层的底边落在按钮上沿之上 8pt；overlay 不参与布局，不会改变控制栏的尺寸。
        .overlay(alignment: .bottom) {
            if expanded {
                slider
                    .frame(width: 28, height: trackHeight)
                    .padding(.vertical, 10)
                    .playerChip(.capsule, floating: true)
                    .onHover { setHover($0) }
                    .background(bridge)
                    .fixedSize()
                    .offset(y: -(36 + 8))
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottom)))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: expanded)
        .onChange(of: expanded) { onPresentationChanged($0) }
        .onDisappear { onPresentationChanged(false) }
    }

    /// 浮层与按钮之间的缝隙也算悬停区。
    private var bridge: some View {
        Color.clear.frame(width: 32, height: 14).offset(y: trackHeight / 2 + 17).onHover { setHover($0) }
    }

    private func setHover(_ inside: Bool) {
        hideWork?.cancel()
        if inside {
            isHovering = true
        } else {
            let work = DispatchWorkItem { isHovering = false }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }
    }

    private var slider: some View {
        GeometryReader { proxy in
            let h = max(proxy.size.height, 1)
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.glassFill).frame(width: 4)
                Capsule().fill(Color.glassPrimary).frame(width: 4, height: max(0, h * level))
                Circle().fill(Color.white).frame(width: 12, height: 12)
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .offset(y: -min(max(h * level - 6, 0), h - 12))
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isDragging = true
                        controller.setVolume(Int((min(1, max(0, 1 - value.location.y / h)) * 100).rounded()))
                    }
                    .onEnded { _ in isDragging = false }
            )
            .accessibilityElement()
            .accessibilityLabel("音量")
            .accessibilityValue("\(controller.volume)%")
            .accessibilityAdjustableAction { direction in
                controller.changeVolume(by: direction == .increment ? 5 : -5)
            }
        }
        .help("音量 \(controller.volume)%")
    }

    private var volumeSymbol: String {
        if controller.isMuted || controller.volume == 0 { return "speaker.slash.fill" }
        if controller.volume < 34 { return "speaker.wave.1.fill" }
        if controller.volume < 67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }
}

struct MontereyCompactPlayerMenu: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 13.0, *) {
            content
        } else {
            // SwiftUI 3's borderless Menu accepts the HStack's flexible
            // proposal and stretches its label/indicator across the row.
            // Use the label's intrinsic width on Monterey only.
            content
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
        }
    }
}

private struct AdaptivePlayerSliderTint: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.tint(.primary)
        } else {
            content.tint(AppTheme.accent)
        }
    }
}


/// The floating video surface and its chrome.
///
/// `Equatable` on purpose. This view is rebuilt by `RootView`'s
/// `overlayPreferenceValue` closure, which re-runs on *every* scroll frame
/// because the page republishes the player's rect as it moves. Without a
/// meaningful `==`, SwiftUI re-evaluates this body 60+ times a second while you
/// scroll, and each pass calls `updateNSView` on three representables (the VLC
/// surface, the danmaku view and the wheel forwarder).
///
/// It used to carry an `onMiniTap` closure, which made equality impossible -
/// a closure never compares equal. The Mini Player now opens the video through
/// the environment instead, so the stored properties are all comparable.

struct PlayerStage: View, Equatable {
    @ObservedObject var controller: PlaybackController
    let isMini: Bool
    @EnvironmentObject private var appState: AppState
    @State private var controlsVisible = true
    /// 小窗：鼠标在画面上，显示播放 / 暂停。
    #if DEBUG
    /// `-debugMiniHover YES`：当作鼠标一直停在小窗上，后台截图用。
    @State private var isHoveringMini = UserDefaults.standard.bool(forKey: "debugMiniHover")
    #else
    @State private var isHoveringMini = false
    #endif
    @State private var hideControlsTask: Task<Void, Never>?
    @State private var controlsInteractionActive = false
    /// 当前是否处于"长按加速"状态。
    ///
    /// 这是给**兜底复位**用的：按住期间倍速已经被改掉了，万一某个场景
    /// （播完、换集、页面消失）把鼠标事件链打断，得有人把倍速还回去。
    @State private var speedBoostArmed = false
    /// 长按开始时控制栏是显示着的：按住期间只把它变透明，不从视图树里拿掉。
    /// macOS 12 上拿掉它会打断正在进行的按压，倍速跟着立刻恢复。
    @State private var keepsControlsMounted = false
    /// 进入加速档之前的倍速，松手要还回去。
    @State private var speedBoostRestoreRate: Float = 1

    /// `nonisolated` because `View` is main-actor isolated in Swift 6 while
    /// `Equatable.==` is not, so an isolated witness would cross actors. That
    /// also fixes what may be compared: only `let` properties of `Sendable`
    /// type. `controller` is deliberately left out - there is a single shared
    /// `PlaybackController`, and observing it is `@ObservedObject`'s job, not
    /// this comparison's.
    nonisolated static func == (lhs: PlayerStage, rhs: PlayerStage) -> Bool {
        lhs.isMini == rhs.isMini
    }

    private var stageClipShape: PlayerStageShape {
        if isMini { return PlayerStageShape(topRadius: 8, bottomRadius: 0) }
        if !controller.isVideoFullscreen {
            let r = PlaybackController.playerCornerRadius
            return PlayerStageShape(topRadius: r, bottomRadius: r)
        }
        return PlayerStageShape(topRadius: 0, bottomRadius: 0)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            // 进出小窗的画面飞到之前不露黑底，视频页只留一块浅色占位。
            if !isMini, !controller.isVideoFullscreen { AppTheme.hover }
            Color.black.modifier(RevealsAfterFlight(role: isMini ? .mini : .detail))
            PlayerView(
                controller: controller,
                role: isMini ? .mini : (controller.isVideoFullscreen ? .fullscreen : .detail),
                onMouseMoved: revealControls
            )
            // 起播前用模糊封面代替纯黑画面。
            if !controller.isLive, !controller.hasStartedPlayback {
                PlayerCoverBackdrop(url: controller.loadingCover)
                    .transition(.opacity)
            }
            // 手势层放在**最上层**：它自己按 `isPointInteractive` 把控件栏那块
            // 让出去，所以控件依旧可点，而画面上的单击/双击/按住都由它统一判定。
            //
            // 为什么不用 SwiftUI 手势见 `PlayerHoldGesture.swift`：那两种手势在真机上
            // 都出现过"松开回调丢失"，后果是倍速卡在加速档下不来
            // （用户实测："一直快进、跳跃"）。
            if !isMini {
                GeometryReader { proxy in
                    PlayerHoldGestureOverlay(
                        isEnabled: true,
                        onTap: {
                            controller.togglePlayback()
                            revealControls()
                        },
                        onDoubleTap: { controller.toggleFullScreen() },
                        onPinch: { controller.pinchFullScreen(opening: $0) },
                        onHoldBegan: {},
                        onHoldRecognized: {
                            guard !controller.isLive, !speedBoostArmed else { return }
                            speedBoostArmed = true
                            keepsControlsMounted = controlsVisible
                            // 长按进入倍速就收起控制栏（并取消待执行的自动隐藏），
                            // 否则它稍后自己消失时会把倍速一起带掉。
                            hideControlsImmediately()
                            speedBoostRestoreRate = controller.speed
                            controller.setRate(PlaybackController.boostRate)
                        },
                        onHoldEnded: {
                            guard speedBoostArmed else { return }
                            speedBoostArmed = false
                            keepsControlsMounted = false
                            controller.setRate(speedBoostRestoreRate)
                        },
                        isPointInteractive: { point in
                            // 控件栏那一整条（含进度条、清晰度、弹幕、倍速、全屏）
                            // 必须让出去，否则那些控件会全部点不到。
                            let controlsHeight = PlayerControls.reservedHeight
                            // 菜单 / 音量浮层展开时（`controlsInteractionActive`）整块让出：浮层向上伸出控件栏，
                            // 手势层若还盖着，浮层上半截就点不到、悬停也没有，点一下还会误触暂停。
                            if controlsInteractionActive { return false }
                            return point.y < proxy.size.height - controlsHeight
                        }
                    )
                }
                // 徽标只在**自己触发**的加速期间显示：用户本来就把倍速设在
                // 2x/3x 时，不该一直挂着"快进中"。
                .overlay(alignment: .top) {
                    if speedBoostArmed {
                        HStack(spacing: 6) {
                            Image(systemName: "forward.fill")
                            Text("\(PlaybackController.rateLabel(controller.speed)) 快进中")
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .glassSurface(.panel, in: .capsule)
                        .padding(.top, 18)
                        .allowsHitTesting(false)
                    }
                }
                .onReceive(controller.$hasReachedEnd) { reachedEnd in
                    // 兜底：这一集播完时绝不允许加速档残留。
                    if reachedEnd { releaseSpeedBoost() }
                }
                .onDisappear { releaseSpeedBoost() }
            }
            if isMini {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { openPlayingVideo() }
                // 断流时也显示；鼠标移上来就让位给播放键。
                if controller.showsBlockingLoadingOverlay || (controller.isLoadingVideo && !isHoveringMini) {
                    LoadingDisc(diameter: 44)
                        .modifier(AppearsAfter(seconds: controller.hasStartedPlayback ? 0.3 : 0))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                        .accessibilityLabel("正在加载视频")
                } else if !(controller.isLive && controller.hasReachedEnd) {
                    miniPlayButton
                }
                VStack {
                    HStack {
                        Spacer()
                        Button { controller.close() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 15, weight: .bold))
                                .frame(width: 28, height: 28)
                                .glassSurface(.control, in: .circle, interactive: true)
                        }
                        .buttonStyle(.plain).padding(8).help("关闭 Mini Player")
                        .modifier(RevealsAfterFlight(role: .mini))
                    }
                    Spacer()
                }
            } else {
                Group {
                // 诊断：全屏时不放弹幕图层（怀疑它与全屏死机有关）。
                if controller.hasStartedPlayback, !(controller.isVideoFullscreen && !PlaybackController.showsDanmakuInFullscreen) {
                    DanmakuOverlay(messages: controller.danmakuMessages, controller: controller,
                                   filterCache: controller.danmakuFilterCache, bottomInset: controlsVisible ? PlayerControls.reservedHeight : 0)
                        .opacity(controller.isLoadingVideo ? 0 : 1)
                }
                if controller.hasStartedPlayback, !controller.isLive {
                    CommandDanmakuOverlay(controller: controller,
                                          bottomInset: controlsVisible ? PlayerControls.reservedHeight : 0)
                }
                if controlsVisible || keepsControlsMounted {
                    PlayerControls(
                        controller: controller,
                        onInteractionChanged: setControlsInteractionActive
                    )
                        // 只在"从未起播"时才把控件压掉。
                        //
                        // 旧实现是 `isLoadingVideo ? 0 : 1` + 禁止命中，而
                        // isLoadingVideo 在拖进度条期间也为真，于是**整条控件栏
                        // （进度条本身、清晰度、弹幕、倍速）会消失且点不到**，
                        // 暂停状态下还要等满 5 秒兜底超时才恢复。
                        // 视频已经在跑时，加载只是"本次 seek 还没落地"，
                        // 不该把控件藏起来。
                        .opacity(!controlsVisible || controller.showsBlockingLoadingOverlay ? 0 : 1)
                        .allowsHitTesting(controlsVisible && !controller.showsBlockingLoadingOverlay)
                        .accessibilityHidden(!controlsVisible)
                }
                if controller.isLoadingVideo {
                    // Keep VLC, danmaku and controls in a stable ZStack. On
                    // SwiftUI 3 replacing this subtree with a scaled transition
                    // can briefly place the black AppKit surface at (0, 0).
                    PlayerLoadingOverlay(message: controller.videoLoadingMessage, isSeek: controller.hasStartedPlayback, showsSpeed: !controller.isLive)
                        .transition(.opacity)
                        // 初始加载时遮罩吃掉点击没问题；seek 期间必须放行，
                        // 否则下层控件照样点不到。
                        .allowsHitTesting(controller.showsBlockingLoadingOverlay)
                }
                if controller.isLive {
                    LiveEndedOverlay(controller: controller)
                } else {
                    PlaybackEndedOverlay(controller: controller)
                    UpNextPromptView(controller: controller)
                }
                // 音量提示：位置、底色、字重都跟上面的"快进中"徽标一致，
                // 同样不拦截点击。
                VStack {
                    if controller.showsVolumeHUD {
                        PlayerVolumeHUD(volume: controller.volume, isMuted: controller.isMuted)
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 18)
                .animation(.easeOut(duration: 0.18), value: controller.showsVolumeHUD)
                .allowsHitTesting(false)
                }
                .modifier(RevealsAfterFlight(role: .detail))
            }
        }
        .clipShape(stageClipShape)
        .onHover { inside in
            if isMini {
                isHoveringMini = inside
            } else if inside {
                revealControls()
            } else {
                scheduleControlsHide()
            }
        }
        .onDisappear { hideControlsTask?.cancel() }
        .onReceive(controller.$wantsDanmakuComposer) { wants in
            if wants { revealControls() }
        }
        .onExitCommand {
            if controller.isVideoFullscreen { controller.toggleFullScreen() }
        }
    }

    /// 无条件把倍速还回去，并清掉加速状态。
    ///
    /// 兜底路径专用：它不依赖任何"松手"回调，所以即使手势层那次事件丢了，
    /// 倍速也不会卡在加速档。
    private func releaseSpeedBoost() {
        guard speedBoostArmed else { return }
        speedBoostArmed = false
        keepsControlsMounted = false
        PlaybackTrace.log("hold -> 兜底复位倍速到 \(speedBoostRestoreRate)")
        controller.setRate(speedBoostRestoreRate)
    }

    /// 小窗中间的播放 / 暂停：悬停时淡入，播完了是重新播放。
    private var miniPlayButton: some View {
        let title = controller.hasReachedEnd ? "重新播放" : controller.isPlaying ? "暂停" : "播放"
        let symbol = controller.hasReachedEnd ? "arrow.counterclockwise" : controller.isPlaying ? "pause.fill" : "play.fill"
        return Button {
            if controller.hasReachedEnd { controller.seek(to: 0) }
            controller.togglePlayback()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 44, height: 44)
                .glassSurface(.control, in: .circle, interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .opacity(isHoveringMini ? 1 : 0)
        .allowsHitTesting(isHoveringMini)
        .animation(.easeOut(duration: 0.15), value: isHoveringMini)
        .modifier(RevealsAfterFlight(role: .mini))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func openPlayingVideo() {
        guard isMini, let bvid = controller.bvid else { return }
        // 直播的 bvid 是 "live:房间号"，要回直播间，不能当视频打开（会报“请求错误”）。
        if bvid.hasPrefix("live:"), let room = Int64(bvid.dropFirst(5)) { appState.openLiveRoom(room) }
        else { appState.openVideo(bvid, cover: controller.loadingCover) }
    }

    private func scheduleControlsHide() {
        hideControlsTask?.cancel()
        guard !controlsInteractionActive else { return }
        hideControlsTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, !controlsInteractionActive else { return }
            withAnimation(.easeOut(duration: 0.2)) { controlsVisible = false }
            // 全屏里控件收起时光标一起藏起来（鼠标一动就回来），和系统播放器一样。
            if controller.isVideoFullscreen && controller.isPlaying { NSCursor.setHiddenUntilMouseMoves(true) }
        }
    }

    private func setControlsInteractionActive(_ active: Bool) {
        controlsInteractionActive = active
        if active {
            hideControlsTask?.cancel()
        } else {
            scheduleControlsHide()
        }
    }

    private func revealControls() {
        guard !isMini, !speedBoostArmed else { return }
        hideControlsTask?.cancel()
        keepsControlsMounted = false
        if !controlsVisible {
            withAnimation(.easeOut(duration: 0.15)) { controlsVisible = true }
        }
        scheduleControlsHide()
    }

    private func hideControlsImmediately() {
        guard !isMini else { return }
        hideControlsTask?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { controlsVisible = false }
    }
}

/// 播放器舞台的裁切形状：Mini Player 上圆下直；视频页 / 直播间（非全屏）四角圆；全屏直角。
private struct PlayerStageShape: Shape {
    let topRadius: CGFloat
    let bottomRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let top = min(topRadius, rect.width / 2, rect.height / 2)
        let bottom = min(bottomRadius, rect.width / 2, rect.height / 2)
        // 用"切线圆弧"（addArc(tangent1End:tangent2End:radius:)）画圆角：
        // 它只看三个点，不受 SwiftUI 坐标系 y 轴朝下导致的 clockwise 方向反转的影响。
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + top, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - top, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
                    tangent2End: CGPoint(x: rect.maxX, y: rect.minY + top), radius: top)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - bottom))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
                    tangent2End: CGPoint(x: rect.maxX - bottom, y: rect.maxY), radius: bottom)
        path.addLine(to: CGPoint(x: rect.minX + bottom, y: rect.maxY))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
                    tangent2End: CGPoint(x: rect.minX, y: rect.maxY - bottom), radius: bottom)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + top))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY),
                    tangent2End: CGPoint(x: rect.minX + top, y: rect.minY), radius: top)
        path.closeSubpath()
        return path
    }
}




/// 键盘调音量时浮在画面顶部的小提示：喇叭图标 + 细进度条 + 百分比。
private struct PlayerVolumeHUD: View {
    let volume: Int
    let isMuted: Bool

    private var effectiveVolume: Int { isMuted ? 0 : volume }

    private var symbol: String {
        if effectiveVolume == 0 { return "speaker.slash.fill" }
        if effectiveVolume < 34 { return "speaker.wave.1.fill" }
        if effectiveVolume < 67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 16)
            Capsule()
                .fill(Color.glassFill)
                .frame(width: 84, height: 4)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(Color.glassPrimary)
                        .frame(width: 84 * CGFloat(effectiveVolume) / 100, height: 4)
                }
            Text("\(effectiveVolume)%")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .frame(minWidth: 34, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .glassSurface(.panel, in: .capsule)
        .animation(.easeOut(duration: 0.12), value: effectiveVolume)
    }
}


/// 直播断流 / 主播下播后的画面提示。点播的"播完"提示（下一集、重播）在直播里没有意义。
struct LiveEndedOverlay: View {
    @ObservedObject var controller: PlaybackController

    var body: some View {
        if controller.hasReachedEnd {
            ZStack {
                Color.black.opacity(0.62)
                VStack(spacing: 14) {
                    Image(systemName: "antenna.radiowaves.left.and.right.slash")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.white.opacity(0.85))
                    Text("直播已结束或连接中断")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                    Button {
                        controller.liveReconnectHandler?()
                    } label: {
                        Label("重新连接", systemImage: "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .frame(height: 34)
                            .background(Color.glassHighlight, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                }
            }
            .transition(.opacity)
        }
    }
}


/// 临近结尾的"接下来播放"：封面 + 标题 + 倒计时，立即播放 / 取消。取消后这一集播完就停，不再续播。
struct UpNextPromptView: View {
    @ObservedObject var controller: PlaybackController

    private var isShown: Bool { controller.upNext != nil && !controller.hasReachedEnd }

    var body: some View {
        // 动画必须挂在"始终存在"的容器上：挂在 `if` 里面的视图上，它出现 / 消失时没有可对比的旧值，转场不会播。
        ZStack {
            if let info = controller.upNext, !controller.hasReachedEnd {
                VStack {
                    Spacer(minLength: 0)
                    HStack {
                        Spacer(minLength: 0)
                        card(info)
                    }
                }
                .padding(.trailing, 18).padding(.bottom, 76)
                // 从右侧滑入并轻微放大、淡入；退场反向。倒计时数字变化不参与动画（只看 `isShown`）。
                .transition(.asymmetric(
                    insertion: .move(edge: .trailing).combined(with: .opacity).combined(with: .scale(scale: 0.94, anchor: .bottomTrailing)),
                    removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .bottomTrailing))))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.spring(response: 0.42, dampingFraction: 0.82), value: isShown)
    }

    private func card(_ info: UpNextInfo) -> some View {
        HStack(spacing: 12) {
            if let cover = info.cover {
                CachedAsyncImage(url: URL(string: cover.absoluteString + "@480w_270h_1c.webp"), maximumPixelSize: 240)
                    .frame(width: 112, height: 63)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("接下来播放 · \(info.seconds) 秒")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.glassSecondary)
                Text(info.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(2)
                    .frame(maxWidth: 220, alignment: .leading)
                HStack(spacing: 8) {
                    Button { controller.acceptUpNext() } label: {
                        Text("立即播放").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.glassOnHighlight)
                            .padding(.horizontal, 12).frame(height: 26)
                            .background(Capsule().fill(Color.glassHighlight))
                    }
                    Button { controller.cancelUpNext() } label: {
                        Text("取消").font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 12).frame(height: 26)
                            .glassSurface(.fill, in: .capsule)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .glassSurface(.panel, in: .rounded(16))
    }
}
