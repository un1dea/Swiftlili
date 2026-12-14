import AVFoundation
import AVKit
import Combine
import SwiftUI

/// 播放器的可观察状态 + 操作：自绘控制层读它、改它。
@MainActor
final class PlaybackState: ObservableObject {
    let player: AVPlayer
    let fallbackDuration: Double

    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    @Published private(set) var rate: Float = 1
    @Published var controlsVisible = true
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
    #endif
    @Published private(set) var isPiPActive = false

    static let rates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    private var timeObserver: Any?
    private var cancellables = Set<AnyCancellable>()
    private var hideTask: Task<Void, Never>?
    private var pip: AVPictureInPictureController?
    private var pipObservers = Set<AnyCancellable>()

    init(player: AVPlayer, fallbackDuration: Double) {
        self.player = player
        self.fallbackDuration = fallbackDuration
        duration = fallbackDuration

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.isScrubbing else { return }
                let seconds = time.seconds
                if seconds.isFinite { self.currentTime = seconds }
            }
        }
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                isPlaying = status != .paused
                isBuffering = status == .waitingToPlayAtSpecifiedRate
                if status == .paused { showControls() } else { scheduleHide() }
            }
            .store(in: &cancellables)
        player.publisher(for: \.currentItem)
            .compactMap { $0 }
            .flatMap { $0.publisher(for: \.duration) }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in
                guard let self else { return }
                let seconds = value.seconds
                if seconds.isFinite, seconds > 0 { duration = seconds }
            }
            .store(in: &cancellables)
    }

    func tearDown() {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        hideTask?.cancel()
        onFullscreenChange = nil
        cancellables.removeAll()
        pipObservers.removeAll()
        pip = nil
    }

    // MARK: 播放操作

    func togglePlay() {
        if player.timeControlStatus == .paused {
            if duration > 0, currentTime >= duration - 0.5 { seek(to: 0) }
            player.defaultRate = rate
            player.play()
        } else {
            player.pause()
        }
        showControls()
    }

    func play() { player.defaultRate = rate; player.play() }
    func pause() { player.pause() }

    func skip(_ seconds: Double) { seek(to: min(max(0, currentTime + seconds), max(duration, 0))); showControls() }

    func seek(to seconds: Double) {
        currentTime = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .positiveInfinity, toleranceAfter: .zero)
    }

    func setRate(_ value: Float) {
        rate = value
        player.defaultRate = value
        if isPlaying { player.rate = value }
        showControls()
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
}
