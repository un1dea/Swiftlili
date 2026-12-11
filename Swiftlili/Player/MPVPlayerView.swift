import CoreAudio
import SwiftUI

enum MPVVideoHostRole {
    case detail
    case fullscreen
    case mini
}

/// Geometry the page publishes to `RootView` so it can place the floating
/// AppKit/VLC surface.
///
/// `playerBounds` is the *only* description of where the video goes: it is the
/// rect the page reserved and painted black, and the surface is placed on it
/// verbatim. Resist adding a second rect that the player's origin or size is
/// derived from - two sources agree on modern SwiftUI and drift apart on
/// SwiftUI 3, and the drift is invisible until VLC draws a picture.
struct PlayerGeometryPreference {
    var playerBounds: CGRect?
    var viewportBounds: CGRect?
}

struct PlayerBoundsPreferenceKey: PreferenceKey {
    static let defaultValue = PlayerGeometryPreference()

    static func reduce(value: inout PlayerGeometryPreference, nextValue: () -> PlayerGeometryPreference) {
        let next = nextValue()
        value.playerBounds = next.playerBounds ?? value.playerBounds
        value.viewportBounds = next.viewportBounds ?? value.viewportBounds
    }
}

extension View {
    func reportsPlayerBounds() -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: PlayerBoundsPreferenceKey.self,
                    value: PlayerGeometryPreference(
                        playerBounds: proxy.frame(in: .global)
                    )
                )
            }
        }
    }

    func reportsPlayerViewportBounds() -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: PlayerBoundsPreferenceKey.self,
                    value: PlayerGeometryPreference(
                        viewportBounds: proxy.frame(in: .global)
                    )
                )
            }
        }
    }
}

private struct PlayerControlSurface: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .environment(\.colorScheme, .dark)
                .glassEffect(
                    .regular.tint(.black.opacity(0.62)).interactive(),
                    in: .rect(cornerRadius: 14)
                )
        } else {
            content
                .environment(\.colorScheme, .dark)
                .background {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(.ultraThinMaterial)
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(.black.opacity(0.48))
                        }
                }
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.16)))
                .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
        }
    }
}

private struct MiniPlayerCloseSurface: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .environment(\.colorScheme, .dark)
                .glassEffect(
                    .regular.tint(.black.opacity(0.7)).interactive(),
                    in: Circle()
                )
        } else {
            content
                .environment(\.colorScheme, .dark)
                .background(.ultraThinMaterial, in: Circle())
                .background(.black.opacity(0.58), in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.16), lineWidth: 1))
                .shadow(color: .black.opacity(0.3), radius: 5, y: 2)
        }
    }
}

struct PlayerLoadingOverlay: View {
    let message: String
    @State private var ringRotation: Double = 0

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [.black.opacity(0.28), .black.opacity(0.52)],
                startPoint: .top,
                endPoint: .bottom
            )

            HStack(spacing: 13) {
                ZStack {
                    Circle()
                        .fill(.black.opacity(0.22))
                    Circle()
                        .stroke(.white.opacity(0.13), lineWidth: 2.5)
                    Circle()
                        .trim(from: 0.08, to: 0.76)
                        .stroke(
                            AngularGradient(
                                colors: [.white.opacity(0.25), Color.accentColor, .white],
                                center: .center
                            ),
                            style: StrokeStyle(lineWidth: 3, lineCap: .round)
                        )
                        .rotationEffect(.degrees(ringRotation))
                        .shadow(color: Color.accentColor.opacity(0.55), radius: 4)
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 3) {
                    Text(message)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("请稍候")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.58))
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .environment(\.colorScheme, .dark)
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(.black.opacity(0.38))
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(.white.opacity(0.15), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.38), radius: 18, y: 8)
        }
        .contentShape(Rectangle())
        .onAppear { ringRotation = 360 }
        .animation(
            .linear(duration: 0.9).repeatForever(autoreverses: false),
            value: ringRotation
        )
    }
}


@MainActor
private final class PageScrollViewFinder {
    private weak var cached: NSScrollView?

    func scrollView(beneath windowPoint: NSPoint, in root: NSView) -> NSScrollView? {
        if let cached, cached.window != nil, !cached.isHidden, cached.alphaValue > 0,
           cached.bounds.contains(cached.convert(windowPoint, from: nil)) {
            return cached
        }

        var matches: [NSScrollView] = []

        func visit(_ view: NSView) {
            if let scrollView = view as? NSScrollView,
               !scrollView.isHidden,
               scrollView.alphaValue > 0,
               scrollView.bounds.contains(scrollView.convert(windowPoint, from: nil)) {
                matches.append(scrollView)
            }
            for subview in view.subviews { visit(subview) }
        }

        visit(root)
        // Prefer the largest matching scroll view. This avoids forwarding to a
        // small nested control if one happens to overlap the video coordinates.
        let found = matches.max {
            $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height
        }
        cached = found
        return found
    }

    func invalidate() {
        cached = nil
    }
}


/// 承载画面画布的 AppKit 宿主视图。
///
/// 与 VLC 时代的区别只有一个：VLC 是内部持有一块**持久**的 GL 画布、反复挪窝；
/// mpv 这边画布由控制器持有（`MPVPlaybackController.videoSurface`），
/// 宿主只负责把它贴到页面预留的矩形上，并转发滚轮事件。
///
/// 之所以保留"宿主 + 挂载"这套结构而不是直接放视图：页面滚动时画布要一直贴在
/// 预留矩形上，而 SwiftUI 的 `NSViewRepresentable` 在滚动中会被重建 —
/// 由控制器统一持有画布、按 generation 判归属，才不会出现"滚动时画面漂移"。
final class MPVVideoHostView: NSView {
    private weak var videoSurface: MPVVideoSurface?
    private let pageScrollViewFinder = PageScrollViewFinder()
    private var mouseTrackingArea: NSTrackingArea?
    private var topOcclusion: CGFloat = 0
    var mouseMovedHandler: (() -> Void)?
    var forwardsScrollEvents = false

    func install(_ surface: MPVVideoSurface) {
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
        guard let videoSurface else { return }
        videoSurface.frame = bounds
        updateOcclusionMask()
    }

    func setTopOcclusion(_ value: CGFloat) {
        let value = max(0, value)
        guard topOcclusion != value else { return }
        topOcclusion = value
        updateOcclusionMask()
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

    private func updateOcclusionMask() {
        guard topOcclusion > 0 else {
            layer?.mask = nil
            return
        }
        wantsLayer = true
        let visibleHeight = max(0, bounds.height - topOcclusion)
        let mask = CAShapeLayer()
        mask.path = CGPath(
            rect: CGRect(x: 0, y: 0, width: bounds.width, height: visibleHeight),
            transform: nil
        )
        layer?.mask = mask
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

    override func scrollWheel(with event: NSEvent) {
        // 转发出去的滚轮可能又被浮动视图收到，形成递归（Monterey 上崩过一次）。
        guard !PlayerScrollForwardingGuard.isForwarding else { return }
        ScrollActivity.shared.noteScrollEvent()
        guard forwardsScrollEvents,
              let contentView = window?.contentView,
              let pageScrollView = pageScrollViewFinder.scrollView(
                beneath: event.locationInWindow,
                in: contentView
              ) else {
            super.scrollWheel(with: event)
            return
        }
        PlayerScrollForwardingGuard.forward(event, to: pageScrollView)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pageScrollViewFinder.invalidate()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // 卡片盖在画面上的那块，事件让给卡片（见 `PlayerOverlayExclusion`）。
        if PlayerOverlayExclusion.contains(windowPoint: superview?.convert(point, to: nil) ?? point, in: window) {
            return nil
        }
        if topOcclusion > 0 {
            let isInOccludedArea = isFlipped
                ? point.y < topOcclusion
                : point.y > bounds.height - topOcclusion
            if isInOccludedArea { return nil }
        }
        return super.hitTest(point)
    }
}

@MainActor
private enum PlayerScrollForwardingGuard {
    static var isForwarding = false

    static func forward(_ event: NSEvent, to scrollView: NSScrollView) {
        guard !isForwarding else { return }
        isForwarding = true
        defer { isForwarding = false }
        // Preserve AppKit's own gesture phases, momentum, elasticity and
        // SwiftUI scroll-state notifications. Directly moving NSClipView.bounds
        // desynchronizes those pieces on Monterey and can shift the page.
        scrollView.scrollWheel(with: event)
    }
}

private final class PlayerScrollForwardingView: NSView {
    var isForwardingEnabled = false
    private var eventMonitor: Any?
    private let pageScrollViewFinder = PageScrollViewFinder()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeEventMonitor()
        pageScrollViewFinder.invalidate()
        guard window != nil else { return }

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self,
                  !PlayerScrollForwardingGuard.isForwarding,
                  self.isForwardingEnabled,
                  let window = self.window,
                  event.window === window,
                  self.bounds.contains(self.convert(event.locationInWindow, from: nil)),
                  !PlayerOverlayExclusion.contains(windowPoint: event.locationInWindow, in: window),
                  let contentView = window.contentView,
                  let pageScrollView = self.pageScrollViewFinder.scrollView(
                    beneath: event.locationInWindow,
                    in: contentView
                  ) else { return event }

            // 这个监听会把滚轮截下来转给页面，后面的监听（包括记录"正在捲动"的那个）就收不到了，所以这里补记一次。
            ScrollActivity.shared.noteScrollEvent()
            PlayerScrollForwardingGuard.forward(event, to: pageScrollView)
            return nil
        }
    }

    func stopForwarding() {
        removeEventMonitor()
    }

    private func removeEventMonitor() {
        guard let eventMonitor else { return }
        NSEvent.removeMonitor(eventMonitor)
        self.eventMonitor = nil
    }
}

private struct PlayerScrollEventForwarder: NSViewRepresentable {
    let isEnabled: Bool

    func makeNSView(context: Context) -> PlayerScrollForwardingView {
        let view = PlayerScrollForwardingView(frame: .zero)
        view.isForwardingEnabled = isEnabled
        return view
    }

    func updateNSView(_ nsView: PlayerScrollForwardingView, context: Context) {
        nsView.isForwardingEnabled = isEnabled
    }

    static func dismantleNSView(_ nsView: PlayerScrollForwardingView, coordinator: Void) {
        nsView.stopForwarding()
    }
}

struct MPVPlayerView: NSViewRepresentable {
    let controller: MPVPlaybackController
    let role: MPVVideoHostRole
    var onMouseMoved: () -> Void = {}
    var topOcclusion: CGFloat = 0

    final class Coordinator {
        var generation = 0
        var isMounted = true
        var reclaimScheduled = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Mini Player 上两角圆；视频页 / 直播间的播放区（非全屏）四角圆；全屏是直角。
    private func applyCorners(to host: MPVVideoHostView) {
        if role == .mini {
            host.setCornerRadius(8)
        } else if role == .detail {
            host.setCornerRadius(MPVPlaybackController.playerCornerRadius, allCorners: true)
        } else {
            host.setCornerRadius(0)
        }
    }

    func makeNSView(context: Context) -> NSView {
        let host = MPVVideoHostView(frame: .zero)
        host.mouseMovedHandler = onMouseMoved
        host.forwardsScrollEvents = role == .detail
        applyCorners(to: host)
        host.setTopOcclusion(topOcclusion)
        context.coordinator.generation = controller.mountVideoSurface(in: host, role: role)
        return host
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let host = nsView as? MPVVideoHostView {
            host.mouseMovedHandler = onMouseMoved
            host.forwardsScrollEvents = role == .detail
            applyCorners(to: host)
            host.setTopOcclusion(topOcclusion)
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
    }
}

struct MPVPlayerControls: View {
    /// 控件栏从画面底部往上占用的高度（点）。
    ///
    /// 只有 `PlayerHoldGestureOverlay` 用得到：手势层盖住整块画面，必须把
    /// 这一条让出去，否则进度条、清晰度、弹幕、倍速、全屏这些控件全部点不到。
    /// 它是**故意写死**的一个上界：控件栏内容基本固定（一行进度 + 一行按钮），
    /// 用一个偏大的常量比在每次布局里量一次再回传稳定得多 —— 手势层拿不到
    /// SwiftUI 的实测尺寸，而算错的代价是"控件偶尔点不到"这种极难复现的毛病。
    static let reservedHeight: CGFloat = 96

    @ObservedObject var controller: MPVPlaybackController
    var onInteractionChanged: (Bool) -> Void = { _ in }
    @State private var isShowingDanmakuComposer = false

    var body: some View {
        VStack(spacing: 7) {
            if controller.isLive {
                // 直播没有进度条：只放一个"直播中"标记。
                HStack(spacing: 7) {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                    Text("直播中")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.primary)
            } else {
                // 进度条单独成一个小视图：只有它观察进度，控件栏其它部分不会每 0.1 秒跟着重算。
                PlayerProgressRow(controller: controller, onInteractionChanged: onInteractionChanged)
            }

            HStack(spacing: 14) {
                controlButton(
                    controller.isPlaying ? "pause.fill" : "play.fill",
                    help: controller.isPlaying ? "暂停" : "播放"
                ) { controller.togglePlayback() }

                MPVVolumeControl(
                    controller: controller,
                    onPresentationChanged: onInteractionChanged
                )

                Menu {
                    ForEach(controller.qualityOptions, id: \.0) { quality in
                        Button {
                            controller.requestQuality(quality.0)
                        } label: {
                            if quality.0 == controller.selectedQuality {
                                Label(quality.1, systemImage: "checkmark")
                            } else if controller.vipRequiredQualities.contains(quality.0),
                                      !controller.hasVIPAccess {
                                Label("\(quality.1) · 大会员", systemImage: "lock.fill")
                            } else { Text(quality.1) }
                        }
                        .disabled(
                            controller.vipRequiredQualities.contains(quality.0)
                            && !controller.hasVIPAccess
                        )
                    }
                } label: {
                    Label(selectedQualityName, systemImage: "rectangle.on.rectangle")
                }
                .modifier(MontereyCompactPlayerMenu())

                if !controller.isLive {
                    controlButton(
                        controller.danmakuEnabled ? "text.bubble.fill" : "text.bubble",
                        help: controller.danmakuEnabled ? "关闭弹幕" : "开启弹幕"
                    ) { controller.danmakuEnabled.toggle() }

                    Menu {
                        Button {
                            controller.flowingDanmaku = false
                        } label: {
                            HStack {
                                Text("简洁弹幕")
                                if !controller.flowingDanmaku { Image(systemName: "checkmark") }
                            }
                        }
                        Button {
                            controller.flowingDanmaku = true
                        } label: {
                            HStack {
                                Text("正常弹幕")
                                if controller.flowingDanmaku { Image(systemName: "checkmark") }
                            }
                        }
                    } label: {
                        Text(controller.flowingDanmaku ? "正常弹幕" : "简洁弹幕")
                    }
                    .modifier(MontereyCompactPlayerMenu())
                    .disabled(!controller.danmakuEnabled)
                    .help("选择弹幕形式")

                    controlButton("paperplane.fill", help: "发送弹幕") {
                        isShowingDanmakuComposer.toggle()
                    }
                    .disabled(!controller.canSendDanmaku)
                    .popover(isPresented: $isShowingDanmakuComposer, arrowEdge: .bottom) {
                        DanmakuComposerView(controller: controller) {
                            isShowingDanmakuComposer = false
                        }
                    }
                }

                Spacer(minLength: 4)

                if !controller.isLive {
                    Menu {
                        ForEach(MPVPlaybackController.speedChoices, id: \.self) { rate in
                            Button { controller.setRate(rate) } label: {
                                if rate == controller.speed {
                                    Label(MPVPlaybackController.rateLabel(rate), systemImage: "checkmark")
                                } else { Text(MPVPlaybackController.rateLabel(rate)) }
                            }
                        }
                    } label: {
                        Label(MPVPlaybackController.rateLabel(controller.speed), systemImage: "speedometer")
                    }
                    .modifier(MontereyCompactPlayerMenu())
                }

                controlButton(
                    controller.isVideoFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    help: controller.isVideoFullscreen ? "退出全屏" : "视频全屏"
                ) { controller.toggleFullScreen() }
            }
            .menuStyle(.borderlessButton)
            .font(.system(size: 12, weight: .medium))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .tint(.primary)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(maxWidth: 680)
        .modifier(PlayerControlSurface())
        .onChange(of: isShowingDanmakuComposer) { isShowing in
            onInteractionChanged(isShowing)
        }
        .onDisappear {
            if isShowingDanmakuComposer { onInteractionChanged(false) }
        }
    }

    private var selectedQualityName: String {
        controller.qualityOptions.first(where: { $0.0 == controller.selectedQuality })?.1 ?? "清晰度"
    }

    private func controlButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName).frame(width: 22, height: 22)
        }
        .contentShape(Rectangle())
        .help(help)
    }
}

/// 控件栏里的进度行：已播时间 + 进度条 + 总时长。
///
/// **只有它观察播放进度（`clock`）**，进度每 0.1 秒变一次，重算的就是这一小行，
/// 而不是整条控件栏（音量、清晰度、弹幕、倍速、全屏……）。
struct PlayerProgressRow: View {
    @ObservedObject var controller: MPVPlaybackController
    @ObservedObject private var clock: PlaybackClock
    var onInteractionChanged: (Bool) -> Void
    @State private var scrubTime: Double = 0
    @State private var isScrubbing = false

    init(controller: MPVPlaybackController, onInteractionChanged: @escaping (Bool) -> Void) {
        self.controller = controller
        self.clock = controller.clock
        self.onInteractionChanged = onInteractionChanged
    }

    var body: some View {
        HStack(spacing: 9) {
            Text(time(isScrubbing ? scrubTime : clock.timeSeconds))
            Slider(
                value: Binding(
                    get: { isScrubbing ? scrubTime : clock.timeSeconds },
                    set: { scrubTime = $0 }
                ),
                in: 0...max(1, controller.durationSeconds),
                onEditingChanged: { editing in
                    if editing {
                        isScrubbing = true
                        onInteractionChanged(true)
                    } else {
                        // Publish the selected playback time before switching
                        // the slider back to the live value. This prevents
                        // the thumb from briefly rendering at the old position.
                        controller.seek(to: scrubTime)
                        isScrubbing = false
                        onInteractionChanged(false)
                    }
                }
            )
            .modifier(AdaptivePlayerSliderTint())
            Text(time(controller.durationSeconds))
        }
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .foregroundStyle(.primary)
        .onAppear { scrubTime = clock.timeSeconds }
        .onChange(of: clock.timeSeconds) { newTime in
            // Keep the next drag's temporary value initialized to the current
            // position. Previously it remained zero until the first drag update.
            if !isScrubbing { scrubTime = newTime }
        }
        .onDisappear {
            if isScrubbing { onInteractionChanged(false) }
        }
    }

    private func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let value = Int(seconds)
        return value >= 3600
            ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
            : String(format: "%d:%02d", value / 60, value % 60)
    }
}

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
                Text("\(MPVPlaybackController.rateLabel(PlayerKeyMonitor.boostRate)) 快进中")
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.black.opacity(0.62), in: Capsule())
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
    @ObservedObject var controller: MPVPlaybackController

    var body: some View {
        if controller.hasReachedEnd, !controller.isLoadingVideo {
            VStack(spacing: 12) {
                Text("已播放完")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)

                if !controller.nextEpisodeTitle.isEmpty {
                    Text("下一集：\(controller.nextEpisodeTitle)")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }

                HStack(spacing: 10) {
                    Button("重新播放") {
                        controller.seek(to: 0)
                        controller.togglePlayback()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.white.opacity(0.14), in: Capsule())

                    if !controller.nextEpisodeTitle.isEmpty {
                        Button("播放下一集") { controller.requestNextEpisode() }
                            .buttonStyle(.plain)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                            .background(Color.accentColor, in: Capsule())
                    }
                }
                .font(.system(size: 13, weight: .semibold))
            }
            .padding(24)
            .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(.white.opacity(0.14))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black.opacity(0.28))
            // 这一层只在播完时出现，但一旦出现就要能点 —— 上面的 VLC AppKit
            // 视图会吃掉鼠标事件，所以必须显式打开命中测试并挡住下面。
            .contentShape(Rectangle())
        }
    }
}

private struct DanmakuComposerView: View {
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject var controller: MPVPlaybackController
    let dismiss: () -> Void
    @State private var message = ""
    @State private var isSending = false
    @State private var errorMessage: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("发送弹幕", systemImage: "paperplane.fill")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("发送到 \(time(controller.timeSeconds))")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            TextField("说点什么…", text: $message)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit { submit() }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Text("\(message.count)/100")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(message.count > 100 ? .red : .secondary)
                Spacer()
                Button("取消", action: dismiss)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                Button {
                    submit()
                } label: {
                    if isSending {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("发送")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(trimmedMessage.isEmpty || message.count > 100 || isSending)
            }
        }
        .padding(16)
        .frame(width: 300)
        // Player controls intentionally force a dark color scheme. A popover is
        // presented on its own system material, so inheriting that override can
        // produce white text on a light glass background. Resolve the app's real
        // appearance for this presentation instead.
        .environment(\.colorScheme, resolvedColorScheme)
        .tint(.biliPink)
        .onAppear { isFocused = true }
    }

    private var resolvedColorScheme: ColorScheme {
        switch settings.appearance {
        case .light:
            return .light
        case .dark:
            return .dark
        case .system:
            return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? .dark
                : .light
        }
    }

    private var trimmedMessage: String {
        message.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func submit() {
        guard !trimmedMessage.isEmpty, message.count <= 100, !isSending else { return }
        isSending = true
        errorMessage = nil
        Task {
            do {
                try await controller.sendDanmaku(trimmedMessage)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isSending = false
            }
        }
    }

    private func time(_ seconds: Double) -> String {
        let value = max(0, Int(seconds))
        return value >= 3600
            ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
            : String(format: "%d:%02d", value / 60, value % 60)
    }
}

private struct MPVVolumeControl: View {
    @ObservedObject var controller: MPVPlaybackController
    var onPresentationChanged: (Bool) -> Void = { _ in }
    @State private var isShowingVolume = false

    var body: some View {
        Button {
            isShowingVolume.toggle()
        } label: {
            Image(systemName: volumeSymbol)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .popover(isPresented: $isShowingVolume, arrowEdge: .bottom) {
            VStack(spacing: 10) {
                Text("\(controller.volume)%")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)

                VerticalVolumeSlider(
                    value: Binding(
                        get: { Double(controller.volume) },
                        set: { controller.setVolume(Int($0.rounded())) }
                    )
                )
                .frame(width: 24, height: 96)
                .accessibilityLabel("音量")
                .accessibilityValue("\(controller.volume)%")

                Button {
                    controller.toggleMute()
                } label: {
                    Image(systemName: controller.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 24, height: 20)
                }
                .help(controller.isMuted ? "取消静音" : "静音")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            // 播放控制区固定是深色；弹层自己是一个独立窗口，继承不到上面的
            // `colorScheme` 覆盖，会随系统外观变成浅色。这里把弹层窗口本身钉成深色外观。
            .environment(\.colorScheme, .dark)
            .background(ForcedDarkPopoverAppearance())
        }
        .onChange(of: isShowingVolume) { showing in
            onPresentationChanged(showing)
        }
        .onDisappear { onPresentationChanged(false) }
        .help("调节音量")
    }

    private var volumeSymbol: String {
        if controller.isMuted || controller.volume == 0 { return "speaker.slash.fill" }
        if controller.volume < 34 { return "speaker.wave.1.fill" }
        if controller.volume < 67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }
}

private struct VerticalVolumeSlider: NSViewRepresentable {
    @Binding var value: Double

    func makeCoordinator() -> Coordinator { Coordinator(value: $value) }

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(
            value: value,
            minValue: 0,
            maxValue: 100,
            target: context.coordinator,
            action: #selector(Coordinator.valueChanged(_:))
        )
        slider.isVertical = true
        slider.isContinuous = true
        slider.altIncrementValue = 1
        slider.trackFillColor = .controlAccentColor
        slider.setAccessibilityLabel("音量")
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.value = $value
        if abs(slider.doubleValue - value) >= 0.5 {
            slider.doubleValue = value
        }
    }

    final class Coordinator: NSObject {
        var value: Binding<Double>

        init(value: Binding<Double>) {
            self.value = value
        }

        @objc func valueChanged(_ sender: NSSlider) {
            value.wrappedValue = sender.doubleValue
        }
    }
}

private struct MontereyCompactPlayerMenu: ViewModifier {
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

struct MPVFullscreenPlayer: View {
    @ObservedObject var controller: MPVPlaybackController

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            MPVPlayerView(controller: controller, role: .fullscreen)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .ignoresSafeArea()
            if controller.hasStartedPlayback && !controller.isLoadingVideo {
                DanmakuOverlay(messages: controller.danmakuMessages, controller: controller)
            }
            MPVPlayerControls(controller: controller).padding(.horizontal, 28).padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .onExitCommand {
            if controller.isVideoFullscreen { controller.toggleFullScreen() }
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

struct MPVPlayerStage: View, Equatable {
    @ObservedObject var controller: MPVPlaybackController
    let isMini: Bool
    let montereyTopOcclusion: CGFloat
    @EnvironmentObject private var appState: AppState
    @State private var controlsVisible = true
    @State private var hideControlsTask: Task<Void, Never>?
    @State private var controlsInteractionActive = false
    /// 当前是否处于"长按加速"状态。
    ///
    /// 这是给**兜底复位**用的：按住期间倍速已经被改掉了，万一某个场景
    /// （播完、换集、页面消失）把鼠标事件链打断，得有人把倍速还回去。
    @State private var speedBoostArmed = false
    /// 进入加速档之前的倍速，松手要还回去。
    @State private var speedBoostRestoreRate: Float = 1

    /// `nonisolated` because `View` is main-actor isolated in Swift 6 while
    /// `Equatable.==` is not, so an isolated witness would cross actors. That
    /// also fixes what may be compared: only `let` properties of `Sendable`
    /// type. `controller` is deliberately left out - there is a single shared
    /// `MPVPlaybackController`, and observing it is `@ObservedObject`'s job, not
    /// this comparison's.
    nonisolated static func == (lhs: MPVPlayerStage, rhs: MPVPlayerStage) -> Bool {
        lhs.isMini == rhs.isMini
            && lhs.montereyTopOcclusion == rhs.montereyTopOcclusion
    }

    private var stageClipShape: PlayerStageShape {
        if isMini { return PlayerStageShape(topRadius: 8, bottomRadius: 0) }
        if !controller.isVideoFullscreen {
            let r = MPVPlaybackController.playerCornerRadius
            return PlayerStageShape(topRadius: r, bottomRadius: r)
        }
        return PlayerStageShape(topRadius: 0, bottomRadius: 0)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
            MPVPlayerView(
                controller: controller,
                role: isMini ? .mini : (controller.isVideoFullscreen ? .fullscreen : .detail),
                onMouseMoved: revealControls,
                topOcclusion: montereyTopOcclusion
            )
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
                        onHoldBegan: revealControls,
                        onHoldRecognized: {
                            guard !controller.isLive, !speedBoostArmed else { return }
                            speedBoostArmed = true
                            speedBoostRestoreRate = controller.speed
                            controller.setRate(MPVPlaybackController.boostRate)
                        },
                        onHoldEnded: {
                            guard speedBoostArmed else { return }
                            speedBoostArmed = false
                            controller.setRate(speedBoostRestoreRate)
                        },
                        isPointInteractive: { point in
                            // 控件栏那一整条（含进度条、清晰度、弹幕、倍速、全屏）
                            // 必须让出去，否则那些控件会全部点不到。
                            let controlsHeight = MPVPlayerControls.reservedHeight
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
                            Text("\(MPVPlaybackController.rateLabel(controller.speed)) 快进中")
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.black.opacity(0.62), in: Capsule())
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
                VStack {
                    HStack {
                        Spacer()
                        Button { controller.stop() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 28, height: 28)
                                .modifier(MiniPlayerCloseSurface())
                        }
                        .buttonStyle(.plain).padding(8).help("关闭 Mini Player")
                    }
                    Spacer()
                }
            } else {
                if controller.hasStartedPlayback {
                    DanmakuOverlay(messages: controller.danmakuMessages, controller: controller)
                        .opacity(controller.isLoadingVideo ? 0 : 1)
                }
                if controlsVisible {
                    MPVPlayerControls(
                        controller: controller,
                        onInteractionChanged: setControlsInteractionActive
                    )
                        .padding(14)
                        // 只在"从未起播"时才把控件压掉。
                        //
                        // 旧实现是 `isLoadingVideo ? 0 : 1` + 禁止命中，而
                        // isLoadingVideo 在拖进度条期间也为真，于是**整条控件栏
                        // （进度条本身、清晰度、弹幕、倍速）会消失且点不到**，
                        // 暂停状态下还要等满 5 秒兜底超时才恢复。
                        // 视频已经在跑时，加载只是"本次 seek 还没落地"，
                        // 不该把控件藏起来。
                        .opacity(controller.showsBlockingLoadingOverlay ? 0 : 1)
                        .allowsHitTesting(!controller.showsBlockingLoadingOverlay)
                }
                if controller.isLoadingVideo {
                    // Keep VLC, danmaku and controls in a stable ZStack. On
                    // SwiftUI 3 replacing this subtree with a scaled transition
                    // can briefly place the black AppKit surface at (0, 0).
                    PlayerLoadingOverlay(message: controller.videoLoadingMessage)
                        .transition(.opacity)
                        // 初始加载时遮罩吃掉点击没问题；seek 期间必须放行，
                        // 否则下层控件照样点不到。
                        .allowsHitTesting(controller.showsBlockingLoadingOverlay)
                }
                if controller.isLive {
                    LiveEndedOverlay(controller: controller)
                } else {
                    PlaybackEndedOverlay(controller: controller)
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
        }
        .clipShape(stageClipShape)
        .background {
            PlayerScrollEventForwarder(
                // Both the detail player and Mini Player float above the page's
                // ScrollView. Forward wheel/trackpad events in either mode;
                // native fullscreen is the only mode without a page underneath.
                isEnabled: !controller.isVideoFullscreen
            )
        }
        .modifier(MontereyPlayerTopClip(topOcclusion: montereyTopOcclusion))
        .onHover { inside in
            guard !isMini else { return }
            if inside {
                revealControls()
            } else {
                scheduleControlsHide()
            }
        }
        .onDisappear { hideControlsTask?.cancel() }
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
        PlaybackTrace.log("hold -> 兜底复位倍速到 \(speedBoostRestoreRate)")
        controller.setRate(speedBoostRestoreRate)
    }

    private func openPlayingVideo() {
        guard isMini, let bvid = controller.bvid else { return }
        appState.openVideo(bvid)
    }

    private func scheduleControlsHide() {
        hideControlsTask?.cancel()
        guard !controlsInteractionActive else { return }
        hideControlsTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, !controlsInteractionActive else { return }
            withAnimation(.easeOut(duration: 0.2)) { controlsVisible = false }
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
        guard !isMini else { return }
        hideControlsTask?.cancel()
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

private struct MiniPlayerTopRoundedShape: Shape {
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let radius = min(radius, rect.width / 2, rect.height)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + radius, y: rect.minY),
            control: CGPoint(x: rect.minX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY + radius),
            control: CGPoint(x: rect.maxX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

private struct MontereyPlayerTopClip: ViewModifier {
    let topOcclusion: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 13.0, *) {
            content
        } else {
            let visibleShape = MontereyPlayerVisibleShape(topOcclusion: topOcclusion)
            content
                .clipShape(visibleShape)
                .contentShape(visibleShape)
        }
    }
}

private struct MontereyPlayerVisibleShape: Shape {
    let topOcclusion: CGFloat

    func path(in rect: CGRect) -> Path {
        let inset = min(max(0, topOcclusion), rect.height)
        return Path(CGRect(x: 0, y: inset, width: rect.width, height: rect.height - inset))
    }
}

/// 把承载它的窗口（NSPopover 的窗口）固定成深色外观。
///
/// SwiftUI 的 `.environment(\.colorScheme, .dark)` 只改 SwiftUI 的取色，
/// 弹层背后那层系统材质仍按窗口外观渲染，所以浅色系统下会是一块白玻璃。
private struct ForcedDarkPopoverAppearance: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { AppearanceView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class AppearanceView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.appearance = NSAppearance(named: .darkAqua)
        }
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
                .fill(.white.opacity(0.22))
                .frame(width: 84, height: 4)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(.white)
                        .frame(width: 84 * CGFloat(effectiveVolume) / 100, height: 4)
                }
            Text("\(effectiveVolume)%")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .frame(minWidth: 34, alignment: .trailing)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.black.opacity(0.62), in: Capsule())
        .animation(.easeOut(duration: 0.12), value: effectiveVolume)
    }
}


/// 直播断流 / 主播下播后的画面提示。点播的"播完"提示（下一集、重播）在直播里没有意义。
struct LiveEndedOverlay: View {
    @ObservedObject var controller: MPVPlaybackController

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
                            .background(Color.biliPink, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                }
            }
            .transition(.opacity)
        }
    }
}
