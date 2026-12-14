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
    /// 画面亮度采样结果：控制层的玻璃按钮 / 提示据此在浅色和深色之间切换（图标始终与底下画面反差最大）。
    @Published private(set) var backdropIsLight = false
    private var videoOutput: AVPlayerItemVideoOutput?
    private var lumaTask: Task<Void, Never>?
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
        startLumaSampling()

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

    // MARK: 画面亮度采样

    /// 每 0.4 秒从视频输出里取一帧，抽样画面中部约 16×9 个点算平均亮度。
    /// 迟滞：亮度 > 0.58 才判为「亮」，< 0.42 才判为「暗」，之间保持原判断，避免在临界值上来回闪。
    private func startLumaSampling() {
        guard let item = player.currentItem else { return }
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(output)
        videoOutput = output
        lumaTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let self, let output = self.videoOutput else { return }
                let time = output.itemTime(forHostTime: CACurrentMediaTime())
                guard output.hasNewPixelBuffer(forItemTime: time),
                      let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil),
                      let luma = Self.averageLuma(buffer) else { continue }
                #if DEBUG
                try? String(format: "%.3f", luma).write(toFile: "/tmp/luma.txt", atomically: true, encoding: .utf8)
                #endif
                if luma > 0.58, !self.backdropIsLight { self.backdropIsLight = true }
                else if luma < 0.42, self.backdropIsLight { self.backdropIsLight = false }
            }
        }
    }

    nonisolated private static func averageLuma(_ buffer: CVPixelBuffer) -> Double? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        guard width > 8, height > 8 else { return nil }
        let pointer = base.assumingMemoryBound(to: UInt8.self)
        var sum = 0.0, count = 0.0
        // 取画面中间 60% 的区域（按钮、提示都在这一带）。
        for gy in 0..<9 {
            let y = Int(Double(height) * (0.2 + 0.6 * Double(gy) / 8))
            for gx in 0..<16 {
                let x = Int(Double(width) * (0.2 + 0.6 * Double(gx) / 15))
                let px = pointer + y * stride + x * 4      // BGRA
                sum += 0.114 * Double(px[0]) + 0.587 * Double(px[1]) + 0.299 * Double(px[2])
                count += 1
            }
        }
        return count > 0 ? sum / count / 255 : nil
    }

    func tearDown() {
        lumaTask?.cancel(); lumaTask = nil
        if let videoOutput, let item = player.currentItem { item.remove(videoOutput) }
        videoOutput = nil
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
