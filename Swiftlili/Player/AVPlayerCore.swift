import AVKit
import AVFoundation
import AppKit
import Combine
import SwiftliliKit

/// 播放状态（对界面层的语义）。
enum PlayerState: Equatable {
    case idle, loading, playing, paused, buffering, ended
    case failed(String)
}

/// 承载画面的视图接口。
protocol VideoSurface: NSView {
    var onFrameRendered: (() -> Void)? { get set }
    func renderTick()
}

/// 播放核心：**系统的 AVFoundation（`AVPlayer` + `AVPlayerLayer`）**。
///
/// 为什么不用 mpv + OpenGL：在 macOS 27 上，OpenGL（已弃用，现在是跑在 Metal 之上的转换层）配合 VideoToolbox 解码，
/// 对个别视频会让 GPU 任务永远不完成，WindowServer 随之看门狗超时，整台电脑无响应，只能强制重启
/// （见 `/Library/Logs/DiagnosticReports` 里的 WindowServer 报告：`IOGPU Completion` 线程 24 秒没有运行）。
/// AVFoundation 走系统自己的视频管线（硬件解码 + Metal 合成），HIG 也建议优先用系统播放器（`playing-video.md`）。
///
/// B 站点播是 DASH：视频和音频是**两条分开的 fMP4（.m4s）流**。AVFoundation 不认裸 `.m4s`，
/// 所以：① 给每条流指定 MIME 为 `video/mp4`；② 带上 Referer / UA / Cookie 请求头；
/// ③ 用 `AVMutableComposition` 把视频轨和音频轨合成一个可播放的资源。直播是 HLS，直接播。
@MainActor
final class AVPlayerCore {
    // MARK: 对外回调（与旧核心一致）

    var onStateChange: ((PlayerState) -> Void)?
    var onBufferedChange: ((Double) -> Void)?       // 当前播放位置所在缓冲段的结束秒
    var onTimeChange: ((Double, Double) -> Void)?   // (当前秒, 总秒)

    private(set) var state: PlayerState = .idle {
        didSet { if state != oldValue { onStateChange?(state) } }
    }

    /// 画面视图（`AVPlayerLayer`）。
    let surface = AVPlayerSurfaceView()
    private let player = AVPlayer()

    // MARK: 画中画（系统 AVPictureInPictureController，用户点按钮才进入，不自动触发）

    private var pip: AVPictureInPictureController?
    private let pipDelegate = PiPDelegate()
    var onPiPChange: ((Bool) -> Void)? {
        get { pipDelegate.onChange }
        set { pipDelegate.onChange = newValue }
    }
    var isPiPSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }
    var isPiPActive: Bool { pip?.isPictureInPictureActive ?? false }

    func togglePictureInPicture() {
        guard isPiPSupported else { return }
        if pip == nil {
            let controller = AVPictureInPictureController(playerLayer: surface.playerLayer)
            controller?.delegate = pipDelegate
            pip = controller
        }
        guard let pip else { return }
        if pip.isPictureInPictureActive { pip.stopPictureInPicture() }
        else { pip.startPictureInPicture() }
    }

    // MARK: 内部状态

    private var generation = 0
    private var pendingAudioURL: URL?
    private var userPaused = true
    private var rate: Double = 1
    private var volume: Float = 1
    private var muted = false
    private var loadResult: Bool?
    private var loadContinuation: CheckedContinuation<Bool, Never>?
    private var loadTask: Task<Void, Never>?
    private var itemObservation: NSKeyValueObservation?
    private var controlObservation: NSKeyValueObservation?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var startTime: Double?
    private var isLiveStream = false
    private var hasBecomeReady = false
    /// 起播前先缓冲（设置里「起播缓冲」，默认 3 秒）：只在每次装载后的第一次开始播放时做。
    private var prerollTask: Task<Void, Never>?
    private var isPrerolling = false
    private var didPrerollThisLoad = false

    init() {
        surface.playerLayer.player = player
        player.automaticallyWaitsToMinimizeStalling = true
        player.actionAtItemEnd = .pause
        controlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.timeControlChanged() }
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.publishTime(time) }
        }
    }

    // MARK: - 装载

    func setAudioURL(_ url: String?) { pendingAudioURL = url.flatMap(URL.init(string:)) }

    /// 装载一条流。立即返回；结果用 `awaitCurrentLoad()` 取。`httpHeaders` 是额外要带的头（Cookie）。
    func load(url: String, startTime: Double?, autoplay: Bool, httpHeaders: [String: String]) {
        generation += 1
        let gen = generation
        teardownItem()
        loadResult = nil
        hasBecomeReady = false
        prerollTask?.cancel(); prerollTask = nil; isPrerolling = false; didPrerollThisLoad = false
        self.startTime = startTime
        userPaused = !autoplay
        state = .loading
        guard let videoURL = URL(string: url) else { finishLoad(gen, success: false, message: "无效的地址"); return }
        let audioURL = pendingAudioURL
        isLiveStream = audioURL == nil

        var headers = httpHeaders
        headers["Referer"] = "https://www.bilibili.com/"
        headers["User-Agent"] = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"

        loadTask?.cancel()
        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let asset = try await Self.makeAsset(video: videoURL, audio: audioURL, headers: headers)
                guard gen == self.generation, !Task.isCancelled else { return }
                self.attach(asset: asset, generation: gen)
            } catch {
                guard gen == self.generation, !Task.isCancelled else { return }
                self.finishLoad(gen, success: false, message: "\(error)")
            }
        }
        // 兜底超时：节点没有响应时让调用方换下一个节点。
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, gen == self.generation, self.loadResult == nil else { return }
            self.finishLoad(gen, success: false, message: "加载超时")
        }
    }

    /// 点播：视频 + 音频两条 fMP4 → 合成；直播：单条 HLS。
    private static func makeAsset(video: URL, audio: URL?, headers: [String: String]) async throws -> AVAsset {
        let options: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": headers]
        guard let audio else {
            // 直播 HLS：播放列表经本机转一道，给分片补上签名参数（见 `LocalHLSBridge.registerLive`）。
            if video.pathExtension == "m3u8", video.query != nil {
                let local = try await LocalHLSBridge.shared.registerLive(url: video, headers: headers)
                return AVURLAsset(url: local, options: options)
            }
            return AVURLAsset(url: video, options: options)
        }
        // 点播：本机 HLS 桥（见 LocalHLSBridge）。分片请求由桥带着 Referer/Cookie 转发，所以资源本身不需要请求头。
        let master = try await LocalHLSBridge.shared.prepare(video: video, audio: audio, headers: headers)
        return AVURLAsset(url: master)
    }

    private enum PlayerError: LocalizedError {
        case noTrack(String)
        var errorDescription: String? { switch self { case .noTrack(let k): return "没有找到\(k)轨道" } }
    }

    private func attach(asset: AVAsset, generation gen: Int) {
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain         // 倍速 0.5–3x 保持音调
        item.preferredForwardBufferDuration = 30           // 倍速时需要更深的缓冲
        itemObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in self?.itemStatusChanged(item, generation: gen) }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didPlayToEnd(generation: gen) }
        }
        player.replaceCurrentItem(with: item)
        player.volume = volume
        player.isMuted = muted
    }

    private func itemStatusChanged(_ item: AVPlayerItem, generation gen: Int) {
        guard gen == generation else { return }
        switch item.status {
        case .readyToPlay:
            guard !hasBecomeReady else { return }
            hasBecomeReady = true
            Task { @MainActor [weak self] in
                guard let self, gen == self.generation else { return }
                if let start = self.startTime, start > 1 {
                    await self.player.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                }
                guard gen == self.generation else { return }
                self.applyPlayback()
                self.finishLoad(gen, success: true, message: nil)
            }
        case .failed:
            finishLoad(gen, success: false, message: item.error.map { "\($0) \(($0 as NSError).userInfo)" } ?? "加载失败")
        default: break
        }
    }

    // MARK: 装载结果

    func awaitCurrentLoad() async -> Bool {
        if let loadResult { return loadResult }
        return await withCheckedContinuation { continuation in
            loadContinuation?.resume(returning: false)
            loadContinuation = continuation
        }
    }

    private func finishLoad(_ gen: Int, success: Bool, message: String?) {
        guard gen == generation, loadResult == nil else { return }
        loadResult = success
        if !success { PlayerLog.write("[av] 装载失败: \(message ?? "-")"); NSLog("[AVPlayerCore] load failed: %@", message ?? "-") }
        if !success { state = .failed(message ?? "加载失败") }
        loadContinuation?.resume(returning: success)
        loadContinuation = nil
    }

    // MARK: - 传输控制

    private func applyPlayback() {
        guard player.currentItem != nil else { return }
        if userPaused { cancelPreroll(); player.pause(); return }
        let seconds = UserDefaults.standard.object(forKey: "bufferSeconds") as? Double ?? 3
        if !didPrerollThisLoad, !isLiveStream, seconds > 0, let item = player.currentItem {
            didPrerollThisLoad = true
            startPreroll(item: item, seconds: seconds, generation: generation)
        } else if !isPrerolling {
            player.rate = Float(rate)
        }
    }

    private func startPreroll(item: AVPlayerItem, seconds: Double, generation gen: Int) {
        isPrerolling = true
        state = .buffering
        player.automaticallyWaitsToMinimizeStalling = false
        prerollTask = Task { @MainActor [weak self] in
            let deadline = Date().addingTimeInterval(20)
            while !Task.isCancelled, Date() < deadline {
                if item.status == .failed { break }
                let now = item.currentTime().seconds
                let ahead = item.loadedTimeRanges.map(\.timeRangeValue)
                    .first { $0.start.seconds <= now + 0.5 && $0.end.seconds >= now }
                    .map { $0.end.seconds - now } ?? 0
                let total = item.duration.seconds
                if ahead >= seconds || (total.isFinite && total > 0 && now + ahead >= total - 0.5) { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard !Task.isCancelled, let self, gen == self.generation else { return }
            self.isPrerolling = false
            self.prerollTask = nil
            self.player.automaticallyWaitsToMinimizeStalling = true
            if !self.userPaused { self.player.rate = Float(self.rate) }
        }
    }

    private func cancelPreroll() {
        guard isPrerolling else { return }
        prerollTask?.cancel(); prerollTask = nil
        isPrerolling = false
        player.automaticallyWaitsToMinimizeStalling = true
    }

    func setPaused(_ paused: Bool) { userPaused = paused; if hasBecomeReady { applyPlayback() } }
    func pause() { setPaused(true) }
    func resume() { setPaused(false) }
    func togglePause() { setPaused(!userPaused) }
    var isPaused: Bool { userPaused }

    func setRate(_ value: Double) {
        rate = max(0.1, value)
        if hasBecomeReady, !userPaused, !isPrerolling { player.rate = Float(rate) }
    }

    func seek(to seconds: Double) {
        guard player.currentItem != nil else { return }
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        if state == .ended { state = userPaused ? .paused : .playing }
    }

    func setVolume(_ value: Int) { volume = Float(min(100, max(0, value))) / 100; player.volume = volume }
    func setMuted(_ value: Bool) { muted = value; player.isMuted = value }

    func stop() {
        cancelPreroll()
        generation += 1
        loadTask?.cancel()
        teardownItem()
        loadContinuation?.resume(returning: false)
        loadContinuation = nil
        userPaused = true
        state = .idle
    }

    func shutdown() { stop() }

    // MARK: - 观察

    private func teardownItem() {
        itemObservation = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func timeControlChanged() {
        guard hasBecomeReady, state != .ended else { return }
        switch player.timeControlStatus {
        case .playing: state = .playing
        case .waitingToPlayAtSpecifiedRate: state = userPaused ? .paused : .buffering
        case .paused: state = isPrerolling ? .buffering : .paused
        @unknown default: break
        }
    }

    private func didPlayToEnd(generation gen: Int) {
        guard gen == generation, !isLiveStream else { return }
        userPaused = true
        state = .ended
    }

    private func publishTime(_ time: CMTime) {
        guard hasBecomeReady, let item = player.currentItem else { return }
        let current = time.seconds.isFinite ? max(0, time.seconds) : 0
        let total = item.duration.isNumeric && item.duration.seconds.isFinite ? item.duration.seconds : 0
        onTimeChange?(current, total)
        let end = item.loadedTimeRanges.map(\.timeRangeValue)
            .first { $0.start.seconds <= current + 0.5 && $0.end.seconds >= current }?.end.seconds ?? current
        onBufferedChange?(end.isFinite ? end : current)
    }

    /// 全屏黑匣子日志用的一行描述。
    func debugVideoInfo() -> String {
        guard let item = player.currentItem else { return "无播放项" }
        let size = item.presentationSize
        return "AVPlayer 状态=\(item.status.rawValue) 尺寸=\(Int(size.width))x\(Int(size.height)) 速率=\(player.rate) 缓冲=\(item.isPlaybackBufferEmpty ? "空" : "有")"
    }
}

// MARK: - 画面视图

/// 由 `AVPlayerLayer` 承载的画面视图。
final class AVPlayerSurfaceView: NSView, VideoSurface {
    var onFrameRendered: (() -> Void)?
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
    }
    required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer { AVPlayerLayer() }
    override var isOpaque: Bool { true }
    func renderTick() {}
}

/// 画中画的状态回调：窗口出现 / 关闭（含用户点画中画窗口上的"回到应用"或关闭）。
final class PiPDelegate: NSObject, AVPictureInPictureControllerDelegate {
    var onChange: ((Bool) -> Void)?
    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) { onChange?(true) }
    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) { onChange?(false) }
    func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) { onChange?(false) }
}
