import AVFoundation
import CoreImage
import AVKit
import Combine
import MediaPlayer
import SwiftliliKit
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
    @Published private(set) var ambientStrip: CGImage?
    private(set) var ambientAspect: CGFloat = 16.0 / 9
    private var ambientLine: Data?
    private var ambientBusy = false
    private weak var ambientItem: AVPlayerItem?
    @Published private(set) var isScrubbing = false
    /// 当前分集的章节，没有则为空。
    @Published var chapters: [VideoChapter] = []
    /// 这一集的评分 / 投票互动。
    @Published var commands: [CommandDanmaku] = []
    var commandTarget: (aid: Int64, cid: Int64)?

    /// 提交评分 / 投票，成功后就地更新卡片。
    func submitCommand(_ item: CommandDanmaku, value: Int) async throws {
        guard let target = commandTarget else { return }
        try await CommandDanmakuService.submit(item, value: value, aid: target.aid, cid: target.cid, progress: currentTime)
        guard let index = commands.firstIndex(where: { $0.id == item.id }) else { return }
        commands[index].apply(value)
    }
    // MARK: 字幕（系统 AVMediaSelection；字幕轨由本机 HLS 桥以 WebVTT 提供）
    @Published private(set) var subtitleOptions: [(id: Int, name: String)] = []
    /// 当前选中的字幕；`nil` = 关闭（默认；有非 AI 的中文字幕时自动打开）。
    @Published private(set) var selectedSubtitle: Int?
    private var legibleGroup: AVMediaSelectionGroup?

    func setUpSubtitles(_ subtitles: [SubtitleFile]) {
        guard !subtitles.isEmpty, let item = player.currentItem else { return }
        let autoName = subtitles.first { !$0.isAI && $0.language.lowercased().hasPrefix("zh") }?.name
        Task { @MainActor [weak self] in
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
                  let self, self.player.currentItem === item else { return }
            self.legibleGroup = group
            let auto = autoName.flatMap { name in group.options.firstIndex { $0.displayName == name } }
            item.select(auto.map { group.options[$0] }, in: group)
            self.subtitleOptions = group.options.enumerated().map { (id: $0.offset, name: $0.element.displayName) }
            self.selectedSubtitle = auto
        }
    }

    func selectSubtitle(_ id: Int?) {
        guard let item = player.currentItem, let group = legibleGroup else { return }
        if let id, group.options.indices.contains(id) { item.select(group.options[id], in: group) }
        else { item.select(nil, in: group) }
        selectedSubtitle = id
    }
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
    @Published var isFullscreen = false {
        didSet {
            guard isFullscreen != oldValue else { return }
            onFullscreenChange?(isFullscreen)
            if !isFullscreen { sampleAmbient() }      // 全屏期间没有取色，马上补一次
        }
    }
    /// 半折叠的控制台正在显示微光：即使是从全屏折过来的也要继续取色。
    var showsPanelGlow = false { didSet { if showsPanelGlow, !oldValue { sampleAmbient() } } }
    /// 进 / 出全屏的呈现由页面注册（UIKit 呈现，不依赖 SwiftUI 视图刷新——被全屏盖住的视图可能不再更新）。
    var onFullscreenChange: ((Bool) -> Void)?
    private var watchdog: PlaybackWatchdog?
    /// 长时间断网后自动恢复（见 `PlaybackWatchdog`）。画中画时不重新装载，否则画中画会被结束掉。
    func watchStream(live: Bool, recover: @escaping () async -> Void) {
        watchdog = PlaybackWatchdog(player: player, isLive: { live },
                                    wantsPlaying: { [weak self] in
                                        guard let self else { return false }
                                        return (self.isPlaying || self.isSeeking || self.watchdog?.stoppedByItself == true) && !self.isPiPActive
                                    },
                                    recover: recover)
    }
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

    // MARK: 快速起播（点播专用；与 macOS 的 AVPlayerCore 同一套逻辑）
    /// 点播打开：不让 AVPlayer 自己「为了不卡而多等缓冲」，由我们控制——数据一够就播，真卡住了再攒几秒接着播。
    /// 4K / 杜比的码率接近带宽时，AVPlayer 自己的判断会让它在换清晰度 / 拖进度条后多等好几个大分片才肯播。
    /// 直播保持系统默认（不设置）。
    var fastStart = false {
        didSet { player.automaticallyWaitsToMinimizeStalling = systemWaits }
    }
    private var systemWaits: Bool { !fastStart }
    private var wantsPlaying = false
    /// 拖进度条 / 跳转后，等目标位置的数据到了再接着播的这段时间（对外仍是播放中）。
    private var seekResuming = false
    /// 跳转落地前播放器还在报旧位置，这期间不更新进度，否则进度条先缩回去再跳过去。
    /// 每次跳转 +1；互动卡片靠它区分"跳过去"和"自然播到"。
    private(set) var seekGeneration = 0
    private var isSeeking = false
    private var stallObserver: NSObjectProtocol?

    init(player: AVPlayer, fallbackDuration: Double, samplesFrames: Bool = true) {
        self.player = player
        self.fallbackDuration = fallbackDuration
        duration = fallbackDuration
        // 退到后台继续播放（音频照常，画中画才有画面）；否则系统会在 App 进后台时直接暂停。
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        NotificationCenter.default.publisher(for: SleepTimer.didFire)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.pause(); self?.showControls() } }
            .store(in: &cancellables)

        // HDR / 杜比视界不挂取帧输出：要求 BGRA 帧会把画面压成 SDR。
        // 只做柔化的背景光，让系统输出缩小的画面（96×54）就够了。画面比例要等首帧才知道；取帧输出按设置开关挂上 / 摘下。
        if samplesFrames, let item = player.currentItem {
            item.publisher(for: \.presentationSize)
                .first { $0.width > 0 && $0.height > 0 }
                .receive(on: DispatchQueue.main)
                .sink { [weak self, weak item] size in
                    MainActor.assumeIsolated {
                        self?.ambientAspect = size.width / size.height
                        // 竖屏视频两侧是黑边，光晕只剩中间一截，不好看：不取色也不显示。
                        if size.width >= size.height { self?.ambientItem = item }
                    }
                }
                .store(in: &cancellables)
        }
        Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.sampleAmbient() } }
            .store(in: &cancellables)

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.isScrubbing, !self.isSeeking else { return }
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
                let wasPlaying = isPlaying
                // 快速起播下，用户没点暂停时 AVPlayer 停下只可能是"没数据了"（正在重新缓冲 / 跳转后等数据）：
                // 播放键必须一直显示"播放中"，不能闪成暂停。只有用户自己暂停、或画中画 / 系统打断造成的暂停才显示暂停。
                let atEnd = duration > 0 && currentTime >= duration - 1     // 播完了：缓冲区空是正常的，不是卡顿
                let rebuffering = fastStart && status == .paused && wantsPlaying && !atEnd
                    && (isPrerolling || seekResuming || player.currentItem?.isPlaybackBufferEmpty == true)
                isPlaying = status != .paused || rebuffering
                isBuffering = status == .waitingToPlayAtSpecifiedRate || isPrerolling || rebuffering
                if fastStart {
                    // 真正开始播放后才打开预取（起播阶段只让带宽服务当前要播的分片）。
                    if status == .playing { LocalHLSBridge.shared.setPrefetchEnabled(true) }
                    // 快速起播下卡住时 AVPlayer 可能直接停下（rate = 0）而不是进入 waiting：补一道兜底。
                    // 只在缓冲真的空了时才算卡住：画中画 / 系统打断 / 耳机拔出引起的暂停不能被自动续播。
                    if status == .paused, wasPlaying, player.currentItem?.isPlaybackBufferEmpty == true { playbackStalled() }
                }
                if status == .paused, !rebuffering { showControls() } else { scheduleHide() }
                if nowPlayingConfigured { pushNowPlayingProgress() }
            }
            .store(in: &cancellables)
        player.publisher(for: \.currentItem)
            .compactMap { $0 }
            .sink { [weak self] item in
                guard let self else { return }
                if let stallObserver { NotificationCenter.default.removeObserver(stallObserver) }
                stallObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.playbackStalled() }
                }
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
    /// 设置里关掉微光时连取帧输出一起摘掉（不只是不显示），开回来再挂。
    private func updateAmbientOutput() {
        guard let item = ambientItem else { return }
        if MobileSettings.shared.ambientGlow {
            guard ambientOutput == nil else { return }
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                                         kCVPixelBufferWidthKey as String: 96,
                                                                         kCVPixelBufferHeightKey as String: 54])
            item.add(output)
            ambientOutput = output
        } else if let output = ambientOutput {
            item.remove(output)
            ambientOutput = nil
            ambientStrip = nil
            ambientLine = nil
        }
    }

    /// 取帧和计算都在后台做（全宽一次十几毫秒，放主线程会掉帧），上一次没做完就跳过这一拍。
    /// 全屏时没有微光，不取（半折叠的控制台除外）。
    private func sampleAmbient() {
        updateAmbientOutput()
        guard !isFullscreen || showsPanelGlow else { return }
        guard let output = ambientOutput, !ambientBusy, player.timeControlStatus == .playing || ambientStrip == nil else { return }
        ambientBusy = true
        let sampler = AmbientSampler(output: output), previous = ambientLine
        Task.detached(priority: .utility) { [weak self] in
            let result = sampler.sample(skipping: previous)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.ambientBusy = false
                if let result, self.ambientOutput != nil { self.ambientLine = result.line; self.ambientStrip = result.image }
            }
        }
    }

    func tearDown() {
        prerollTask?.cancel(); prerollTask = nil
        if let stallObserver { NotificationCenter.default.removeObserver(stallObserver); self.stallObserver = nil }
        SystemVolume.release()
        clearNowPlaying()
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        hideTask?.cancel()
        onFullscreenChange = nil
        watchdog?.stop(); watchdog = nil
        cancellables.removeAll()
        pipObservers.removeAll()
        pip = nil
        ambientOutput = nil
    }

    // MARK: 播放操作

    func togglePlay() {
        if isPrerolling { cancelPreroll(); wantsPlaying = false; seekResuming = false; isPlaying = false; player.pause(); showControls(); return }
        // 以对外的播放状态为准（缓冲 / 跳转等数据期间 AVPlayer 本身是停着的，但用户看到的是"播放中"，这时点一下应当是暂停）。
        if !isPlaying {
            if duration > 0, currentTime >= duration - 0.5 { seek(to: 0) }
            wantsPlaying = true
            player.defaultRate = rate
            player.play()
        } else {
            // 缓冲期间用户自己点了暂停：之后即使缓冲好了也保持暂停。
            watchdog?.userPaused()
            wantsPlaying = false
            seekResuming = false
            cancelPreroll()
            isPlaying = false
            player.pause()
        }
        showControls()
    }

    func play() { cancelPreroll(); wantsPlaying = true; player.defaultRate = rate; player.play() }
    func pause() { cancelPreroll(); watchdog?.userPaused(); wantsPlaying = false; seekResuming = false; player.pause() }

    // MARK: 起播前缓冲

    private var prerollTask: Task<Void, Never>?
    private var isPrerolling = false

    /// 先攒够 `seconds` 秒画面再开始播（最长等 20 秒）；0 = 立刻播，由系统决定缓冲量。
    func playAfterBuffering(seconds: Double) {
        guard seconds > 0, let item = player.currentItem else { play(); return }
        cancelPreroll()
        isPrerolling = true
        isBuffering = true
        if fastStart { wantsPlaying = true; isPlaying = true }   // 重新缓冲期间对外仍是播放中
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
            self.player.automaticallyWaitsToMinimizeStalling = self.systemWaits
            self.wantsPlaying = true
            self.player.defaultRate = self.rate
            self.player.play()
        }
    }

    private func cancelPreroll() {
        guard isPrerolling else { return }
        prerollTask?.cancel(); prerollTask = nil
        isPrerolling = false
        isBuffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        player.automaticallyWaitsToMinimizeStalling = systemWaits
    }

    /// 播放中真的没数据了（快速起播模式下 AVPlayer 不会自己等）：停下来攒几秒再接着播。拖进度条后也走这里。
    private func playbackStalled() {
        guard fastStart, wantsPlaying, !isPrerolling, player.currentItem != nil else { return }
        let total = duration
        if total > 0, currentTime >= total - 1 { return }
        playAfterBuffering(seconds: max(2, MobileSettings.shared.bufferSeconds))
    }

    func skip(_ seconds: Double) { seek(to: min(max(0, currentTime + seconds), max(duration, 0))); showControls() }

    /// 切清晰度 / 听视频前的定格位置：正在跳转时用目标位置，否则用播放器此刻的精确时间（比界面半秒一次的刷新准）。
    var position: Double {
        let now = player.currentTime().seconds
        return isSeeking || isScrubbing || !now.isFinite || now <= 0 ? currentTime : now
    }

    /// `precise`：续播和切流要落在原位置，不能退到前一个关键帧。
    func seek(to seconds: Double, precise: Bool = false) {
        currentTime = seconds
        if fastStart {
            // 跳转：旧位置之后的预取已经没用，先取消并暂停预取，免得和新位置要播的分片抢带宽；这次 seek 完成后再恢复。
            LocalHLSBridge.shared.setPrefetchEnabled(false)
            LocalHLSBridge.shared.cancelPendingPrefetch()
        }
        // 快速起播下 AVPlayer 不会自己等数据：跳转到还没缓冲的位置时它会直接停下（rate = 0），之后不会自己恢复。
        // 所以"原本在播放"的话，这里明确接上：先显示缓冲，seek 完成（目标位置的数据到了）后继续播。
        let resumeAfter = fastStart && wantsPlaying && isPlaying
        if resumeAfter { isBuffering = true; isPlaying = true; seekResuming = true }
        seekGeneration += 1
        isSeeking = true
        let generation = seekGeneration
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: precise ? .zero : .positiveInfinity, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor [weak self] in if self?.seekGeneration == generation { self?.isSeeking = false } }
            guard finished else { return }    // 被新的 seek 顶掉：由最后一次负责恢复
            Task { @MainActor [weak self] in
                guard let self, self.fastStart else { return }
                LocalHLSBridge.shared.setPrefetchEnabled(true)
                self.seekResuming = false
                if resumeAfter, self.wantsPlaying, !self.isPrerolling {
                    self.player.defaultRate = self.rate
                    self.player.play()
                }
            }
        }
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

    /// 进度条缩略图取自哪个稿件；直播等没有的场景为 nil。
    var previewSource: (bvid: String, cid: Int64)?

    func beginScrub() {
        isScrubbing = true; hideTask?.cancel()
        SeekPreviewStore.shared.prepare(bvid: previewSource?.bvid, cid: previewSource?.cid)
    }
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

    /// 菜单开着时别自动隐藏控制层：藏起来后菜单里点什么都没反应。选完或再点画面后恢复计时。
    func holdControls() { hideTask?.cancel() }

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

/// `AVPlayerItemVideoOutput` 的取帧是线程安全的，包一层好带到后台。
private struct AmbientSampler: @unchecked Sendable {
    let output: AVPlayerItemVideoOutput

    private static let context = CIContext()

    /// 整帧的低分图像，虚化并略提饱和度后当光源用；画面没变返回 nil。
    /// 虚化做在图上（96×54，开销很小），界面上就可以直接用图层做连续的淡化过渡。
    func sample(skipping previous: Data?) -> (line: Data, image: CGImage)? {
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        guard let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        let data = CVPixelBufferGetBaseAddress(buffer).map {
            Data(bytes: $0, count: CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer))
        }
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        guard let data, data != previous else { return nil }
        let source = CIImage(cvPixelBuffer: buffer)
        let soft = source.clampedToExtent()
            .applyingGaussianBlur(sigma: 8)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.35])
        guard let image = Self.context.createCGImage(soft, from: source.extent) else { return nil }
        return (data, image)
    }
}
