import SwiftUI
import VLCKit

enum VLCVideoHostRole {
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
final class VLCPlaybackController: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    static let shared = VLCPlaybackController()
    let player = VLCMediaPlayer(options: ["--no-video-title-show", "--network-caching=1000"])
    private let persistentVideoSurface = VLCVideoView(frame: .zero)
    private weak var activeVideoHost: VLCVideoHostView?
    private weak var detailVideoHost: VLCVideoHostView?
    private var videoHostGeneration = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var hasStartedPlayback = false
    @Published private(set) var timeSeconds: Double = 0
    @Published private(set) var durationSeconds: Double = 0
    @Published private(set) var errorMessage: String?
    @Published var title = ""
    @Published var bvid: String?
    @Published var selectedQuality = 80
    @Published var qualityOptions: [(Int, String)] = []
    @Published var vipRequiredQualities: Set<Int> = []
    @Published var hasVIPAccess = false
    @Published var speed: Float = 1
    @Published var danmakuEnabled = true
    @Published var flowingDanmaku = true
    @Published var danmakuMessages: [DanmakuMessage] = []
    @Published var isVideoFullscreen = false
    @Published private(set) var volume = 100
    @Published private(set) var isMuted = false
    @Published private(set) var playbackSeekGeneration = 0
    @Published private(set) var isLoadingVideo = false
    @Published private(set) var videoLoadingMessage = "正在加载视频…"
    var qualityChangeHandler: ((Int) -> Void)?
    private var aid: Int64?
    private var cid: Int64?
    private var duration = 0
    private var startTimestamp = 0
    private var lastHeartbeatSecond = -1
    private weak var fullscreenWindow: NSWindow?
    private var videoFullscreenChangedWindowMode = false
    private var toolbarWasVisibleBeforeVideoFullscreen: Bool?
    private var pendingSeekTime: Double?
    private var shouldPlayAfterPendingSeek = true
    private var isPreparingReplacementMedia = false
    private var mediaLoadGeneration = 0
    private var mediaLoadStartedAt = Date.distantPast
    private var isMediaLoading = false
    private var pendingLoadingSeekTarget: Double?
    private var pendingLoadingSeekGeneration = 0

    private override init() {
        super.init()
        persistentVideoSurface.backColor = .black
        persistentVideoSurface.fillScreen = false
        player.drawable = persistentVideoSurface
        player.delegate = self
    }

    @discardableResult
    func mountVideoSurface(in host: VLCVideoHostView, role: VLCVideoHostRole) -> Int {
        if role == .detail { detailVideoHost = host }
        if activeVideoHost === host, persistentVideoSurface.superview === host {
            return videoHostGeneration
        }
        videoHostGeneration += 1
        let generation = videoHostGeneration
        activeVideoHost = host
        persistentVideoSurface.removeFromSuperview()
        host.install(persistentVideoSurface)
        return generation
    }

    func ownsVideoHost(_ host: VLCVideoHostView, generation: Int) -> Bool {
        videoHostGeneration == generation && activeVideoHost === host && persistentVideoSurface.superview === host
    }

    func shouldActivateVideoHost(role: VLCVideoHostRole) -> Bool {
        switch role {
        case .fullscreen: isVideoFullscreen
        case .detail, .mini: !isVideoFullscreen
        }
    }

    private func makeMedia(videoURL: URL, audioURL: URL, bvid: String,
                           startTime: Double? = nil) -> VLCMedia {
        let media = VLCMedia(url: videoURL)
        media.addOption(":input-slave=\(audioURL.absoluteString)")
        media.addOption(":http-referrer=https://www.bilibili.com/video/\(bvid)")
        media.addOption(":http-user-agent=Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36")
        media.addOption(":network-caching=1000")
        if let startTime, startTime > 1 {
            // Start the replacement stream near the current playback position
            // instead of briefly rendering it from zero before the seek lands.
            media.addOption(":start-time=\(String(format: "%.3f", startTime))")
        }
        return media
    }

    func load(videoURL: URL, audioURL: URL, bvid: String, title: String,
              aid: Int64, cid: Int64, duration: Int, autoplay: Bool,
              startTime: Double? = nil) {
        reportProgress()
        saveProgress()
        errorMessage = nil
        self.bvid = bvid; self.title = title; self.aid = aid; self.cid = cid
        self.duration = duration; durationSeconds = Double(duration)
        startTimestamp = Int(Date().timeIntervalSince1970)
        lastHeartbeatSecond = -1
        pendingSeekTime = startTime.flatMap { $0 > 1 ? $0 : nil }
        // Publish the replacement media's starting position immediately.
        // Otherwise mini-player controls keep showing the previous video's
        // time until VLC delivers its first time-changed callback.
        timeSeconds = pendingSeekTime ?? 0
        if pendingSeekTime != nil { playbackSeekGeneration += 1 }
        let replacementMedia = makeMedia(
            videoURL: videoURL,
            audioURL: audioURL,
            bvid: bvid,
            startTime: pendingSeekTime
        )
        shouldPlayAfterPendingSeek = autoplay
        // Mark preparation before assigning media. On a second playback VLC can
        // synchronously emit state changes from `player.media = ...`; setting
        // this afterwards misses that callback and leaves the overlay visible.
        isPreparingReplacementMedia = true
        mediaLoadGeneration += 1
        mediaLoadStartedAt = Date()
        let generation = mediaLoadGeneration
        hasStartedPlayback = false
        player.media = replacementMedia
        // Assigning media can synchronously deliver callbacks belonging to the
        // previous item. Require a later time callback from the new media before
        // allowing danmaku onto the screen.
        hasStartedPlayback = false
        if !autoplay {
            // Assigning the media is enough to prepare a manually started
            // session. Calling play() here and pausing from the readiness
            // callback lets a few video/audio frames escape, which violates
            // the user's explicit no-autoplay preference. The :start-time
            // media option above is applied when the user eventually presses
            // Play, so a remembered position still works without prerolling.
            isPreparingReplacementMedia = false
            pendingSeekTime = nil
            isPlaying = false
            setVideoLoading(false)
            report(playedTime: 0)
            return
        }
        // VLC can only seek reliably after the replacement media becomes
        // playable. Start it for preparation, then seek/pause in the delegate.
        player.play()
        isPlaying = autoplay
        report(playedTime: 0)

        // Last-resort guard for malformed streams that emit neither a playing
        // nor a time callback. The generation prevents an older load from
        // dismissing a newer video's overlay.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.mediaLoadGeneration == generation,
                  self.isPreparingReplacementMedia else { return }
            self.isPreparingReplacementMedia = false
            self.pendingSeekTime = nil
            self.setVideoLoading(false)
        }
    }

    func setVideoLoading(_ loading: Bool, message: String = "正在加载视频…") {
        isMediaLoading = loading
        if loading { videoLoadingMessage = message }
        updateVideoLoadingPresentation()
    }

    func togglePlayback() {
        if player.isPlaying || isPlaying { player.pause(); isPlaying = false }
        else { player.play(); isPlaying = true }
    }
    func stop() {
        saveProgress(); reportProgress()
        player.stop(); player.media = nil; isPlaying = false; hasStartedPlayback = false
        isMediaLoading = false
        pendingLoadingSeekTarget = nil
        updateVideoLoadingPresentation()
        bvid = nil; title = ""; aid = nil; cid = nil
    }
    func setRate(_ rate: Float) { speed = rate; player.rate = rate }
    func seek(by seconds: Double) {
        let target = max(0, min(Double(duration), timeSeconds + seconds))
        performSeek(to: target)
    }
    func seek(to seconds: Double) {
        let target = max(0, min(Double(duration), seconds))
        performSeek(to: target)
    }

    private func performSeek(to target: Double) {
        playbackSeekGeneration += 1
        pendingLoadingSeekGeneration += 1
        let generation = pendingLoadingSeekGeneration
        pendingLoadingSeekTarget = target
        videoLoadingMessage = "正在加载跳转位置…"
        updateVideoLoadingPresentation()
        timeSeconds = target
        player.time = VLCTime(int: Int32(target * 1000))

        // Some streams do not emit another time callback after a failed seek.
        // Avoid leaving the loading overlay permanently visible in that case.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.pendingLoadingSeekGeneration == generation else { return }
            self.pendingLoadingSeekTarget = nil
            self.updateVideoLoadingPresentation()
        }
    }
    func changeVolume(by delta: Int) {
        setVolume(volume + delta)
    }
    func setVolume(_ value: Int) {
        volume = min(100, max(0, value))
        player.audio?.volume = Int32(volume)
        if volume > 0, isMuted {
            isMuted = false
            player.audio?.isMuted = false
        }
    }
    func toggleMute() {
        isMuted.toggle()
        player.audio?.isMuted = isMuted
    }
    func requestQuality(_ quality: Int) {
        guard quality != selectedQuality else { return }
        guard hasVIPAccess || !vipRequiredQualities.contains(quality) else { return }
        qualityChangeHandler?(quality)
    }

    var canSendDanmaku: Bool { bvid != nil && cid != nil }

    func sendDanmaku(_ rawMessage: String) async throws {
        let message = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else {
            throw APIError.server(code: -1, message: "弹幕内容不能为空")
        }
        guard message.count <= 100 else {
            throw APIError.server(code: -1, message: "弹幕不能超过 100 个字符")
        }
        guard let bvid, let cid else { throw APIError.invalidResponse }
        let cookies = HTTPCookieStorage.shared.cookies ?? []
        guard cookies.contains(where: { $0.name == "SESSDATA" && $0.domain.hasSuffix("bilibili.com") }),
              let csrf = cookies.first(where: {
                  $0.name == "bili_jct" && $0.domain.hasSuffix("bilibili.com")
              })?.value else {
            throw APIError.server(code: -1, message: "请先登录后再发送弹幕")
        }

        let playbackTime = max(0, min(durationSeconds, timeSeconds))
        let response = try await APIClient.shared.send(SendDanmakuEndpoint(
            bvid: bvid,
            cid: cid,
            message: message,
            progressMilliseconds: Int(playbackTime * 1_000),
            csrf: csrf
        ))
        guard response.code == 0 else {
            throw APIError.server(code: response.code, message: response.message)
        }

        let localMessage = DanmakuMessage(
            id: UInt64(Date().timeIntervalSince1970 * 1_000_000),
            time: playbackTime + 0.12,
            text: message,
            color: 0xFFFFFF
        )
        danmakuMessages.append(localMessage)
        danmakuMessages.sort { $0.time < $1.time }
        danmakuEnabled = true
        await DanmakuService.shared.invalidate(cid: cid, at: playbackTime)
    }

    func toggleFullScreen() {
        // The key window can briefly be a menu/popover when this button is
        // clicked. The VLC surface always identifies the actual player window.
        guard let window = fullscreenWindow ?? persistentVideoSurface.window ?? NSApp.mainWindow else { return }
        if isVideoFullscreen {
            if videoFullscreenChangedWindowMode {
                // This video action originally moved a normal window into its
                // fullscreen Space, so leaving video fullscreen must undo it.
                window.toggleFullScreen(nil)
            } else {
                // The app window was already fullscreen. Only remove the
                // immersive video layer and keep the window in that Space.
                finishVideoFullscreen(in: window)
            }
        } else {
            fullscreenWindow = window
            toolbarWasVisibleBeforeVideoFullscreen = window.toolbar?.isVisible
            let windowWasAlreadyFullscreen = window.styleMask.contains(.fullScreen)
            videoFullscreenChangedWindowMode = !windowWasAlreadyFullscreen
            window.collectionBehavior.insert(.fullScreenPrimary)
            window.toolbar?.isVisible = false
            isVideoFullscreen = true
            guard !windowWasAlreadyFullscreen else { return }
            // Give SwiftUI one layout pass to resize the existing host. It is
            // intentionally not dismantled or reparented for fullscreen.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.isVideoFullscreen,
                      self.fullscreenWindow === window else { return }
                window.toggleFullScreen(nil)
            }
        }
    }

    func nativeFullscreenDidExit(_ window: NSWindow?) {
        // Fullscreen notifications are application-wide. Ignore unrelated
        // windows so they cannot tear down and remount the VLC surface.
        guard let window, let fullscreenWindow,
              window === fullscreenWindow, isVideoFullscreen else { return }
        // Notification arrives after the system transition, so moving the
        // persistent VLC surface back now preserves time and playback state.
        finishVideoFullscreen(in: window)
    }

    private func finishVideoFullscreen(in window: NSWindow) {
        isVideoFullscreen = false
        fullscreenWindow = nil
        videoFullscreenChangedWindowMode = false
        if let toolbarWasVisibleBeforeVideoFullscreen {
            window.toolbar?.isVisible = toolbarWasVisibleBeforeVideoFullscreen
        }
        self.toolbarWasVisibleBeforeVideoFullscreen = nil
    }
    func savedProgress(for bvid: String) -> Double { UserDefaults.standard.double(forKey: "playbackProgress.\(bvid)") }

    nonisolated func mediaPlayerStateChanged(_ aNotification: Notification) {
        Task { @MainActor in
            if player.state == .playing {
                player.audio?.volume = Int32(volume)
                player.audio?.isMuted = isMuted
            }
            let wasPreparing = player.state == .playing && isPreparingReplacementMedia
            if wasPreparing {
                finishReplacementMediaPreparation()
            }
            isPlaying = wasPreparing && !shouldPlayAfterPendingSeek ? false : player.isPlaying
            if player.state == .error {
                errorMessage = "VLC 无法播放此媒体流"
                setVideoLoading(false)
            }
        }
    }

    nonisolated func mediaPlayerTimeChanged(_ aNotification: Notification) {
        Task { @MainActor in
            timeSeconds = Double(player.time.intValue) / 1000
            if !hasStartedPlayback { hasStartedPlayback = true }
            // Replacing an already-playing VLC media does not always produce a
            // second `.playing` state notification. A time callback from the new
            // media is an equally valid readiness signal.
            if isPreparingReplacementMedia,
               Date().timeIntervalSince(mediaLoadStartedAt) >= 0.15 {
                finishReplacementMediaPreparation()
            }
            completeSeekLoadingIfReady()
            let second = Int(timeSeconds)
            if second > 0, second % 15 == 0, second != lastHeartbeatSecond {
                lastHeartbeatSecond = second; saveProgress(); reportProgress()
            }
        }
    }

    private func finishReplacementMediaPreparation() {
        guard isPreparingReplacementMedia else { return }
        isPreparingReplacementMedia = false
        let target = pendingSeekTime
        let shouldResume = shouldPlayAfterPendingSeek
        let generation = mediaLoadGeneration
        pendingSeekTime = nil

        // libVLC can report readiness slightly before a replacement DASH stream
        // is reliably seekable. Apply the saved position after a short window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.mediaLoadGeneration == generation else { return }
            if let target {
                self.player.time = VLCTime(int: Int32(target * 1000))
                self.timeSeconds = target
            }
            if !shouldResume { self.player.pause() }
            self.isPlaying = shouldResume
            self.setVideoLoading(false)
        }
        if let target {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self] in
                guard let self, self.mediaLoadGeneration == generation else { return }
                let actualTime = Double(self.player.time.intValue) / 1000
                guard abs(actualTime - target) > 2 else { return }
                self.player.time = VLCTime(int: Int32(target * 1000))
                self.timeSeconds = target
                if !shouldResume { self.player.pause() }
            }
        }
    }

    private func completeSeekLoadingIfReady() {
        guard let target = pendingLoadingSeekTarget,
              abs(timeSeconds - target) <= 1.5 else { return }
        let generation = pendingLoadingSeekGeneration
        // Keep the feedback visible long enough to be perceptible, while the
        // generation check prevents an older seek from clearing a newer one.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self,
                  self.pendingLoadingSeekGeneration == generation,
                  self.pendingLoadingSeekTarget != nil else { return }
            self.pendingLoadingSeekTarget = nil
            self.updateVideoLoadingPresentation()
        }
    }

    private func updateVideoLoadingPresentation() {
        if isMediaLoading {
            isLoadingVideo = true
        } else if pendingLoadingSeekTarget != nil {
            videoLoadingMessage = "正在加载跳转位置…"
            isLoadingVideo = true
        } else {
            isLoadingVideo = false
        }
    }

    private func saveProgress() {
        guard let bvid, timeSeconds > 0 else { return }
        UserDefaults.standard.set(timeSeconds, forKey: "playbackProgress.\(bvid)")
    }
    private func reportProgress() { if bvid != nil { report(playedTime: Int(timeSeconds)) } }
    private func report(playedTime: Int) {
        guard let aid, let bvid, let cid,
              let csrf = HTTPCookieStorage.shared.cookies?.first(where: { $0.name == "bili_jct" })?.value else { return }
        let endpoint = HistoryHeartbeatEndpoint(
            aid: aid, bvid: bvid, cid: cid, playedTime: min(playedTime, duration),
            realTime: max(0, Int(Date().timeIntervalSince1970) - startTimestamp),
            startTimestamp: startTimestamp, csrf: csrf
        )
        Task { _ = try? await APIClient.shared.send(endpoint) }
    }
}

/// Finds the page's scroll view under a window point, and remembers it.
///
/// The lookup itself walks the window's whole view tree. That is fine once, but
/// it runs per wheel event, and a loaded video-detail page has thousands of
/// AppKit views in it - which is exactly why scrolling got heavy as soon as the
/// related videos and comments were on screen. The found scroll view almost
/// never changes, so verify the cheap case first and only walk again when the
/// cached one no longer covers the pointer.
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

final class VLCVideoHostView: NSView {
    private weak var videoSurface: VLCVideoView?
    private let pageScrollViewFinder = PageScrollViewFinder()
    private var mouseTrackingArea: NSTrackingArea?
    private var topOcclusion: CGFloat = 0
    var mouseMovedHandler: (() -> Void)?
    var forwardsScrollEvents = false

    func install(_ surface: VLCVideoView) {
        videoSurface = surface
        wantsLayer = true
        // VLC's macOS drawable is allowed to resize/re-layout its backing
        // layer after the first frame. The AppKit host is the authoritative
        // 16:9 viewport, so never allow that backing layer to draw beyond it.
        layer?.masksToBounds = true
        addSubview(surface)
        surface.frame = bounds
        surface.autoresizingMask = [.width, .height]
    }

    override func layout() {
        super.layout()
        guard let videoSurface else { return }
        videoSurface.frame = bounds
        // VLCKit sizes the vout layer from its own CALayoutManager on the
        // VLCVideoView's layer. That manager only runs when the layer is marked
        // dirty, and an AppKit frame change does not always mark it on macOS 12,
        // which can leave the rendered picture at a previous size.
        videoSurface.layer?.setNeedsLayout()
        updateOcclusionMask()
        PlayerGeometryDebug.logSurface(host: self, surface: videoSurface)
    }

    func setTopOcclusion(_ value: CGFloat) {
        let value = max(0, value)
        guard topOcclusion != value else { return }
        topOcclusion = value
        updateOcclusionMask()
    }

    func setTopCornerRadius(_ radius: CGFloat) {
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        // This is not only a corner-radius clip. In the detail player the
        // radius is zero, but Monterey can still let VLCVideoView's opaque
        // background extend below the host after vout initialization.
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
        // A forwarded event can be routed back through the floating VLC view
        // on SwiftUI 3. Consume that nested delivery instead of forwarding it
        // again; this is the recursion that previously crashed Monterey.
        guard !PlayerScrollForwardingGuard.isForwarding else { return }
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
                  let contentView = window.contentView,
                  let pageScrollView = self.pageScrollViewFinder.scrollView(
                    beneath: event.locationInWindow,
                    in: contentView
                  ) else { return event }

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

struct VLCPlayerView: NSViewRepresentable {
    let controller: VLCPlaybackController
    let role: VLCVideoHostRole
    var onMouseMoved: () -> Void = {}
    var topOcclusion: CGFloat = 0

    final class Coordinator {
        var generation = 0
        var isMounted = true
        var reclaimScheduled = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let host = VLCVideoHostView(frame: .zero)
        host.mouseMovedHandler = onMouseMoved
        host.forwardsScrollEvents = role == .detail
        host.setTopCornerRadius(role == .mini ? 8 : 0)
        host.setTopOcclusion(topOcclusion)
        context.coordinator.generation = controller.mountVideoSurface(in: host, role: role)
        return host
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let host = nsView as? VLCVideoHostView {
            host.mouseMovedHandler = onMouseMoved
            host.forwardsScrollEvents = role == .detail
            host.setTopCornerRadius(role == .mini ? 8 : 0)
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

struct VLCPlayerControls: View {
    @ObservedObject var controller: VLCPlaybackController
    var onInteractionChanged: (Bool) -> Void = { _ in }
    @State private var scrubTime: Double = 0
    @State private var isScrubbing = false
    @State private var isShowingDanmakuComposer = false

    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: 9) {
                Text(time(isScrubbing ? scrubTime : controller.timeSeconds))
                Slider(
                    value: Binding(
                        get: { isScrubbing ? scrubTime : controller.timeSeconds },
                        set: { scrubTime = $0 }
                    ),
                    in: 0...max(1, controller.durationSeconds),
                    onEditingChanged: { editing in
                        if editing {
                            isScrubbing = true
                            onInteractionChanged(true)
                        } else {
                            // Publish the selected playback time before switching
                            // the slider back to VLC's live value. This prevents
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

            HStack(spacing: 14) {
                controlButton(
                    controller.isPlaying ? "pause.fill" : "play.fill",
                    help: controller.isPlaying ? "暂停" : "播放"
                ) { controller.togglePlayback() }

                VLCVolumeControl(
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

                Spacer(minLength: 4)

                Menu {
                    ForEach([Float(0.5), 1, 1.25, 1.5, 2], id: \.self) { rate in
                        Button { controller.setRate(rate) } label: {
                            if rate == controller.speed {
                                Label(rateText(rate), systemImage: "checkmark")
                            } else { Text(rateText(rate)) }
                        }
                    }
                } label: {
                    Label(rateText(controller.speed), systemImage: "speedometer")
                }
                .modifier(MontereyCompactPlayerMenu())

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
        .onAppear { scrubTime = controller.timeSeconds }
        .onChange(of: controller.timeSeconds) { newTime in
            // Keep the next drag's temporary value initialized to the current
            // position. Previously it remained zero until the first drag update.
            if !isScrubbing { scrubTime = newTime }
        }
        .onChange(of: isShowingDanmakuComposer) { isShowing in
            onInteractionChanged(isShowing)
        }
        .onDisappear {
            if isScrubbing { onInteractionChanged(false) }
            if isShowingDanmakuComposer { onInteractionChanged(false) }
        }
    }

    private var selectedQualityName: String {
        controller.qualityOptions.first(where: { $0.0 == controller.selectedQuality })?.1 ?? "清晰度"
    }

    private func rateText(_ rate: Float) -> String {
        rate == floor(rate) ? String(format: "%.0fx", rate) : String(format: "%gx", rate)
    }

    private func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let value = Int(seconds)
        return value >= 3600
            ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
            : String(format: "%d:%02d", value / 60, value % 60)
    }

    private func controlButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName).frame(width: 22, height: 22)
        }
        .contentShape(Rectangle())
        .help(help)
    }
}

private struct DanmakuComposerView: View {
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject var controller: VLCPlaybackController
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

private struct VLCVolumeControl: View {
    @ObservedObject var controller: VLCPlaybackController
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

struct VLCFullscreenPlayer: View {
    @ObservedObject var controller: VLCPlaybackController

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            VLCPlayerView(controller: controller, role: .fullscreen)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .ignoresSafeArea()
            if controller.hasStartedPlayback && !controller.isLoadingVideo {
                DanmakuOverlay(messages: controller.danmakuMessages, controller: controller)
            }
            VLCPlayerControls(controller: controller).padding(.horizontal, 28).padding(.bottom, 24)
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
struct VLCPlayerStage: View, Equatable {
    @ObservedObject var controller: VLCPlaybackController
    let isMini: Bool
    let montereyTopOcclusion: CGFloat
    @EnvironmentObject private var appState: AppState
    @State private var controlsVisible = true
    @State private var hideControlsTask: Task<Void, Never>?
    @State private var controlsInteractionActive = false

    /// `nonisolated` because `View` is main-actor isolated in Swift 6 while
    /// `Equatable.==` is not, so an isolated witness would cross actors. That
    /// also fixes what may be compared: only `let` properties of `Sendable`
    /// type. `controller` is deliberately left out - there is a single shared
    /// `VLCPlaybackController`, and observing it is `@ObservedObject`'s job, not
    /// this comparison's.
    nonisolated static func == (lhs: VLCPlayerStage, rhs: VLCPlayerStage) -> Bool {
        lhs.isMini == rhs.isMini
            && lhs.montereyTopOcclusion == rhs.montereyTopOcclusion
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
            VLCPlayerView(
                controller: controller,
                role: isMini ? .mini : (controller.isVideoFullscreen ? .fullscreen : .detail),
                onMouseMoved: revealControls,
                topOcclusion: montereyTopOcclusion
            )
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    guard !isMini else { return }
                    controller.toggleFullScreen()
                }
                .onTapGesture(count: 1) { hideControlsImmediately() }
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
                    VLCPlayerControls(
                        controller: controller,
                        onInteractionChanged: setControlsInteractionActive
                    )
                        .padding(14)
                        .opacity(controller.isLoadingVideo ? 0 : 1)
                        .allowsHitTesting(!controller.isLoadingVideo)
                }
                if controller.isLoadingVideo {
                    // Keep VLC, danmaku and controls in a stable ZStack. On
                    // SwiftUI 3 replacing this subtree with a scaled transition
                    // can briefly place the black AppKit surface at (0, 0).
                    PlayerLoadingOverlay(message: controller.videoLoadingMessage)
                        .transition(.opacity)
                }
            }
        }
        .clipShape(MiniPlayerTopRoundedShape(radius: isMini ? 8 : 0))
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
