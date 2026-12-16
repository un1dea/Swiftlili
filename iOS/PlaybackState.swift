import AVFoundation
import AVKit
import Combine
import MediaPlayer
import SwiftUI
import UIKit

/// 播放器的可观察状态 + 操作：自绘控制层读它、改它。
@MainActor
final class PlaybackState: ObservableObject {
    let player: AVPlayer
    let fallbackDuration: Double

    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    /// 当前位置所在缓冲段的结束秒（进度条上的缓冲条）。
    @Published private(set) var bufferedTime: Double = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    @Published private(set) var rate: Float = 1
    @Published var controlsVisible = true
    /// 画面顶部的氛围色（YouTube 式微光）：取视频画面最上面一条，左 / 中 / 右三段；0.5 秒一次，暂停时保持上一次。
    @Published private(set) var ambientColors: [Color]?
    @Published private(set) var isScrubbing = false
    /// 手势提示（进度 / 亮度 / 音量）。
    @Published var hud: PlayerHUD?
    private var hudTask: Task<Void, Never>?

    func dismissHUD(after delay: Double) {
        hudTask?.cancel()
        hudTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.hud = nil
        }
    }
    @Published private(set) var scrubTime: Double = 0
    /// 弹幕输入面板是否打开（打开时暂停视频，关闭后按原状态恢复）。
    @Published var isComposing = false {
        didSet {
            guard isComposing != oldValue else { return }
            if isComposing { resumeAfterCompose = isPlaying; pause() } else if resumeAfterCompose { play() }
        }
    }
    private var resumeAfterCompose = false
    @Published var isFullscreen = false { didSet { if isFullscreen != oldValue { onFullscreenChange?(isFullscreen) } } }
    /// 进 / 出全屏的呈现由页面注册（UIKit 呈现，不依赖 SwiftUI 视图刷新——被全屏盖住的视图可能不再更新）。
    var onFullscreenChange: ((Bool) -> Void)?
    #if DEBUG
    static var debugFullscreenDone = false
    static var debugAudioDone = false
    #endif
    @Published private(set) var isPiPActive = false

    static let rates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    private var timeObserver: Any?
    private var cancellables = Set<AnyCancellable>()
    private var hideTask: Task<Void, Never>?
    private var pip: AVPictureInPictureController?
    private var pipObservers = Set<AnyCancellable>()
    private var nowPlayingInfo: [String: Any] = [:]
    private var nowPlayingConfigured = false
    private var lastNowPlayingPush: Double = -10
    private var remoteTargets: [(MPRemoteCommand, Any)] = []
    private var resignObserver: NSObjectProtocol?
    private var ambientOutput: AVPlayerItemVideoOutput?

    init(player: AVPlayer, fallbackDuration: Double) {
        self.player = player
        self.fallbackDuration = fallbackDuration
        duration = fallbackDuration
        // 退到后台继续播放（音频照常，画中画才有画面）；否则系统会在 App 进后台时直接暂停。
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible

        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        ambientOutput = output
        player.currentItem?.add(output)
        Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.sampleAmbient() } }
            .store(in: &cancellables)

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.isScrubbing else { return }
                let seconds = time.seconds
                if seconds.isFinite { self.currentTime = seconds }
                if let item = self.player.currentItem {
                    let now = seconds.isFinite ? seconds : 0
                    let end = item.loadedTimeRanges.map(\.timeRangeValue)
                        .first { $0.start.seconds <= now + 0.5 && $0.end.seconds >= now }?.end.seconds ?? now
                    if end.isFinite, abs(end - self.bufferedTime) > 0.3 || end < self.bufferedTime { self.bufferedTime = end }
                }
                if self.nowPlayingConfigured, abs(seconds - self.lastNowPlayingPush) >= 1 { self.pushNowPlayingProgress() }
            }
        }
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                isPlaying = status != .paused
                isBuffering = status == .waitingToPlayAtSpecifiedRate || isPrerolling
                if status == .paused { showControls() } else { scheduleHide() }
                if nowPlayingConfigured { pushNowPlayingProgress() }
            }
            .store(in: &cancellables)
        player.publisher(for: \.currentItem)
            .compactMap { $0 }
            .flatMap { $0.publisher(for: \.duration) }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in
                guard let self else { return }
                let seconds = value.seconds
                if seconds.isFinite, seconds > 0 { duration = seconds; if nowPlayingConfigured { pushNowPlayingProgress() } }
            }
            .store(in: &cancellables)
    }

    /// 取视频画面最上面 8% 的一条，左 / 中 / 右各算一个平均色（抽样几十个像素）。
    /// 取的是视频本身的像素（不含控制层的压暗），所以和叠在画面上的 UI 无关。第一帧出来前不动，出来后立刻有值。
    private func sampleAmbient() {
        guard let output = ambientOutput, player.timeControlStatus == .playing || ambientColors == nil else { return }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        guard let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), stride = CVPixelBufferGetBytesPerRow(buffer)
        guard w > 8, h > 8 else { return }
        let rows = 4, cols = 8, segments = 3
        var colors: [Color] = []
        for seg in 0..<segments {
            var r = 0.0, g = 0.0, b = 0.0, n = 0.0
            for j in 0..<rows {
                let y = min(h - 1, (j * 2 + 1) * (h * 8 / 100) / (rows * 2))
                let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
                for i in 0..<cols {
                    let x = min(w - 1, (seg * cols + i) * w / (cols * segments) + w / (cols * segments * 2))
                    b += Double(row[x * 4]); g += Double(row[x * 4 + 1]); r += Double(row[x * 4 + 2]); n += 1
                }
            }
            colors.append(Color(.sRGB, red: r / n / 255, green: g / n / 255, blue: b / n / 255, opacity: 1))
        }
        ambientColors = colors
    }

    func tearDown() {
        prerollTask?.cancel(); prerollTask = nil
        SystemVolume.release()
        clearNowPlaying()
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        hideTask?.cancel()
        onFullscreenChange = nil
        cancellables.removeAll()
        pipObservers.removeAll()
        pip = nil
        ambientOutput = nil
    }

    // MARK: 播放操作

    func togglePlay() {
        if isPrerolling { cancelPreroll(); player.pause(); showControls(); return }
        if player.timeControlStatus == .paused {
            if duration > 0, currentTime >= duration - 0.5 { seek(to: 0) }
            player.defaultRate = rate
            player.play()
        } else {
            player.pause()
        }
        showControls()
    }

    func play() { cancelPreroll(); player.defaultRate = rate; player.play() }
    func pause() { cancelPreroll(); player.pause() }

    // MARK: 起播前缓冲

    private var prerollTask: Task<Void, Never>?
    private var isPrerolling = false

    /// 先攒够 `seconds` 秒画面再开始播（最长等 20 秒）；0 = 立刻播，由系统决定缓冲量。
    func playAfterBuffering(seconds: Double) {
        guard seconds > 0, let item = player.currentItem else { play(); return }
        cancelPreroll()
        isPrerolling = true
        isBuffering = true
        player.automaticallyWaitsToMinimizeStalling = false
        prerollTask = Task { [weak self] in
            let deadline = Date().addingTimeInterval(20)
            while !Task.isCancelled, Date() < deadline {
                guard let self else { return }
                if item.status == .failed { break }
                let now = item.currentTime().seconds
                let ahead = item.loadedTimeRanges
                    .map(\.timeRangeValue)
                    .first { $0.start.seconds <= now + 0.5 && $0.end.seconds >= now }
                    .map { $0.end.seconds - now } ?? 0
                let total = item.duration.seconds
                let reachesEnd = total.isFinite && total > 0 && now + ahead >= total - 0.5
                if ahead >= seconds || reachesEnd { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard !Task.isCancelled, let self else { return }
            self.isPrerolling = false
            self.prerollTask = nil
            self.player.automaticallyWaitsToMinimizeStalling = true
            self.player.defaultRate = self.rate
            self.player.play()
        }
    }

    private func cancelPreroll() {
        guard isPrerolling else { return }
        prerollTask?.cancel(); prerollTask = nil
        isPrerolling = false
        isBuffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        player.automaticallyWaitsToMinimizeStalling = true
    }

    func skip(_ seconds: Double) { seek(to: min(max(0, currentTime + seconds), max(duration, 0))); showControls() }

    func seek(to seconds: Double) {
        currentTime = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .positiveInfinity, toleranceAfter: .zero)
    }

    /// 开始播放前套用「默认倍速」（不弹控制层）。
    func applyInitialRate(_ value: Float) {
        rate = value
        player.defaultRate = value
    }

    func setRate(_ value: Float) {
        rate = value
        player.defaultRate = value
        if isPlaying { player.rate = value }
        showControls()
    }

    // MARK: 长按 2 倍速

    private var boostRestoreRate: Float?
    var isBoosting: Bool { boostRestoreRate != nil }

    /// 长按：临时 2 倍速（只在播放中生效）；松手恢复原倍速。
    func setBoost(_ on: Bool) {
        if on {
            guard isPlaying, boostRestoreRate == nil else { return }
            boostRestoreRate = rate
            player.defaultRate = 2
            player.rate = 2
            hud = PlayerHUD(kind: .boost)
        } else if let restore = boostRestoreRate {
            boostRestoreRate = nil
            player.defaultRate = restore
            if isPlaying { player.rate = restore }
            if hud?.kind == .boost { hud = nil }
        }
    }

    // MARK: 拖动进度条

    func beginScrub() { isScrubbing = true; hideTask?.cancel() }
    func scrub(to seconds: Double) { scrubTime = min(max(0, seconds), max(duration, 0)) }
    func endScrub() {
        isScrubbing = false
        seek(to: scrubTime)
        scheduleHide()
    }

    // MARK: 控制层显隐

    func showControls() {
        controlsVisible = true
        scheduleHide()
    }

    func toggleControls() {
        if controlsVisible { hideTask?.cancel(); controlsVisible = false } else { showControls() }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard isPlaying, !isScrubbing else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, let self, self.isPlaying, !self.isScrubbing else { return }
            self.controlsVisible = false
        }
    }

    // MARK: 画中画

    var isPiPSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    func attachPiP(to layer: AVPlayerLayer) {
        guard isPiPSupported, pip == nil || pip?.playerLayer !== layer else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        if resignObserver == nil {
            // 自动画中画没触发时的兜底：App 即将退到后台、正在播放且画中画可用，就手动启动。
            resignObserver = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isPlaying, let pip = self.pip,
                          pip.isPictureInPicturePossible, !pip.isPictureInPictureActive else { return }
                    pip.startPictureInPicture()
                }
            }
        }
        let controller = AVPictureInPictureController(playerLayer: layer)
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
        pip = controller
        pipObservers.removeAll()
        controller?.publisher(for: \.isPictureInPictureActive)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active in self?.isPiPActive = active }
            .store(in: &pipObservers)
    }

    func togglePiP() {
        guard let pip else { return }
        if pip.isPictureInPictureActive { pip.stopPictureInPicture() } else { pip.startPictureInPicture() }
    }

    // MARK: 控制中心 / 锁屏「正在播放」

    /// 设置标题 / UP 主 / 封面，并注册遥控命令（播放、暂停、进度条、快进快退 10 秒）。
    func configureNowPlaying(title: String, artist: String, artworkURL: URL?, isLive: Bool = false) {
        try? AVAudioSession.sharedInstance().setActive(true)
        nowPlayingConfigured = true
        nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: artist,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: isLive,
        ]
        pushNowPlayingProgress()
        registerRemoteCommands(isLive: isLive)
        guard let artworkURL else { return }
        Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: artworkURL),
                  let image = UIImage(data: data) else { return }
            let artwork = Self.makeArtwork(image)
            await MainActor.run {
                guard let self, self.nowPlayingConfigured else { return }
                self.nowPlayingInfo[MPMediaItemPropertyArtwork] = artwork
                MPNowPlayingInfoCenter.default().nowPlayingInfo = self.nowPlayingInfo
            }
        }
    }

    /// 取图回调由系统在后台线程调用，必须在非主线程隔离的上下文里创建。
    nonisolated private static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
    }

    private func pushNowPlayingProgress() {
        lastNowPlayingPush = currentTime
        nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        if duration > 0 { nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration }
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? Double(rate) : 0
        nowPlayingInfo[MPNowPlayingInfoPropertyDefaultPlaybackRate] = Double(rate)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    private func registerRemoteCommands(isLive: Bool) {
        unregisterRemoteCommands()
        let center = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, _ handler: @escaping @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) {
            command.isEnabled = true
            remoteTargets.append((command, command.addTarget(handler: handler)))
        }
        add(center.playCommand) { [weak self] _ in Task { @MainActor in self?.play() }; return .success }
        add(center.pauseCommand) { [weak self] _ in Task { @MainActor in self?.pause() }; return .success }
        add(center.togglePlayPauseCommand) { [weak self] _ in
            Task { @MainActor in guard let self else { return }; if self.isPlaying { self.pause() } else { self.play() } }
            return .success
        }
        guard !isLive else { return }
        center.skipForwardCommand.preferredIntervals = [10]
        center.skipBackwardCommand.preferredIntervals = [10]
        add(center.skipForwardCommand) { [weak self] _ in Task { @MainActor in self?.skip(10) }; return .success }
        add(center.skipBackwardCommand) { [weak self] _ in Task { @MainActor in self?.skip(-10) }; return .success }
        add(center.changePlaybackPositionCommand) { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in self?.seek(to: position); self?.pushNowPlayingProgress() }
            return .success
        }
    }

    private func unregisterRemoteCommands() {
        for (command, target) in remoteTargets { command.removeTarget(target) }
        remoteTargets.removeAll()
    }

    private func clearNowPlaying() {
        guard nowPlayingConfigured else { return }
        nowPlayingConfigured = false
        unregisterRemoteCommands()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
