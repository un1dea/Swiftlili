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
    let player = AVPlayer()
    /// 全屏过渡用的第二份画面，见 `PlayerMirror`。取帧口刚挂上时首帧要等 0.1～0.2 秒，
    /// 所以第一次用到才挂，之后跟着这个播放项留着：没全屏过就没有开销，退出和再次进入不用等。
    func makeMirror() -> PlayerMirror? {
        guard let item = player.currentItem else { return nil }
        if let output = mirrorOutput, mirrorItem === item { return PlayerMirror(output: output) }
        let output = PlayerMirror.makeOutput()
        item.add(output)
        mirrorItem = item
        mirrorOutput = output
        return PlayerMirror(output: output)
    }
    private weak var mirrorItem: AVPlayerItem?
    private var mirrorOutput: AVPlayerItemVideoOutput?
    /// 控制条上各控件身后画面的明暗。
    private(set) lazy var backdrop = BackdropSampler(player: player, layer: surface.playerLayer)

    /// 给弹幕用的连续时间和实际状态（`onTimeChange` 只有 10Hz；缓冲时 `timeControlStatus` 不是 playing）。
    var preciseTime: Double { player.currentTime().seconds }
    var isAdvancing: Bool { player.timeControlStatus == .playing }
    var actualRate: Float { player.rate }

    // MARK: 画中画（系统 AVPictureInPictureController，用户点按钮才进入，不自动触发）

    private var pip: AVPictureInPictureController?
    private let pipDelegate = PiPDelegate()
    var onPiPChange: ((Bool) -> Void)? {
        get { pipDelegate.onChange }
        set {
            pipDelegate.onChange = { [weak self] active in
                MainActor.assumeIsolated { self?.overlaySubtitles?.refresh() }
                newValue?(active)
            }
        }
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
    private var pendingAudioURLs: [URL] = []
    private var pendingVideoBackups: [URL] = []
    private var userPaused = true
    private var rate: Double = 1
    private var volume: Float = 1
    private var muted = false
    private var loadResult: Bool?
    private var loadContinuation: CheckedContinuation<Bool, Never>?
    private var loadTask: Task<Void, Never>?
    private var itemObservation: NSKeyValueObservation?
    private var controlObservation: NSKeyValueObservation?
    private var rateObserver: NSObjectProtocol?
    private var changingRateInternally = false
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var startTime: Double?
    private var isLiveStream = false
    private var hasBecomeReady = false
    /// 起播前先缓冲（设置里「起播缓冲」，默认 3 秒）：只在每次装载后的第一次开始播放时做。
    private var prerollTask: Task<Void, Never>?
    private var isPrerolling = false
    private var didPrerollThisLoad = false
    /// 已经把 asset 挂上播放器的那一次装载（用于超时判断：能走到这一步说明节点是通的）。
    private var attachedGeneration = -1
    private var stallObserver: NSObjectProtocol?
    /// 快速起播：点播不让 AVPlayer 自己「为了不卡而多等缓冲」（`automaticallyWaitsToMinimizeStalling`），由我们自己控制：
    /// 数据一够就播，真卡住了再缓冲几秒接着播。4K / 杜比的码率接近带宽时，AVPlayer 自己的判断会让它在换清晰度、
    /// 拖进度条后多等好几个大分片才肯播（实测 10–60 秒）。关掉：`defaults write life.vae.Swiftlili fastStart -bool NO`。
    private var fastStart: Bool { UserDefaults.standard.object(forKey: "fastStart") as? Bool ?? true }
    /// 平时（不在我们自己缓冲时）该用的 `automaticallyWaitsToMinimizeStalling`：直播永远用系统默认；点播看 `fastStart`。
    private var systemWaits: Bool { isLiveStream || !fastStart }
    private var loadStartedAt: CFAbsoluteTime = 0
    private func logStage(_ s: String) { PlayerLog.write(String(format: "[av +%.2fs] ", CFAbsoluteTimeGetCurrent() - loadStartedAt) + s) }

    init() {
        surface.playerLayer.player = player
        LocalHLSBridge.logger = { PlayerLog.write($0) }
        player.automaticallyWaitsToMinimizeStalling = true
        player.actionAtItemEnd = .pause
        controlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.timeControlChanged() }
        }
        // 停下的原因只有这个通知会说：没数据时“停了”比“缓冲空了”先到，光看缓冲状态会把断流当成用户按了暂停。
        rateObserver = NotificationCenter.default.addObserver(forName: AVPlayer.rateDidChangeNotification, object: player, queue: nil) { [weak self] note in
            let reason = note.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated { self?.rateChanged(reason: reason) }
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.publishTime(time) }
        }
    }

    // MARK: - 装载

    /// 下一次装载用的音频流（直播没有，传空）和画面的备用节点。
    func setAudioURLs(_ urls: [URL], videoBackups: [URL] = []) {
        pendingAudioURLs = urls
        pendingVideoBackups = videoBackups
    }

    // MARK: 字幕（系统 AVMediaSelection：字幕轨由本机 HLS 桥以 WebVTT 提供，默认关闭；画面上的字幕由系统自己渲染，
    // 样式跟随「系统设置 → 辅助功能 → 字幕」，画中画 / AirPlay 同理，不要再自己叠一层。唯一的例外是带不了字幕轨的流，见 `OverlaySubtitles`）

    /// 下一次装载要带上的外挂字幕（由控制器在装载前发起获取；桥在拿到后再生成播放列表）。
    private var pendingSubtitles: Task<[SubtitleFile], Never>?
    func setSubtitleSource(_ task: Task<[SubtitleFile], Never>?) { pendingSubtitles = task }
    /// 字幕轨列表变化（就绪后）：`(id, 名称)`，id 是系统选项在组里的序号。
    var onSubtitleOptions: (([(Int, String)], _ selected: Int?) -> Void)?
    /// 有非 AI 的中文字幕时自动打开它（名称用来在系统选项里找到对应的一条）；其余情况默认关闭。
    private var autoSubtitleName: String?
    private var legibleGroup: AVMediaSelectionGroup?
    /// 只有带不了字幕轨的流（`LocalHLSBridge.carriesSubtitles` 为否）才有值。
    private var overlaySubtitles: OverlaySubtitles?

    func selectSubtitle(_ id: Int?) {
        if let overlaySubtitles { return overlaySubtitles.select(id) }
        guard let item = player.currentItem, let group = legibleGroup else { return }
        if let id, group.options.indices.contains(id) { item.select(group.options[id], in: group) }
        else { item.select(nil, in: group) }
    }

    private func setUpOverlaySubtitles(_ files: [SubtitleFile]) {
        let overlay = OverlaySubtitles(files: files, player: player, surface: surface) { [weak self] in self?.isPiPActive ?? false }
        overlaySubtitles = overlay
        let auto = autoSubtitleName.flatMap { name in files.firstIndex { $0.name == name } }
        overlay.select(auto)
        onSubtitleOptions?(files.enumerated().map { ($0.offset, $0.element.name) }, auto)
        logStage("字幕由 App 自己画，共 \(files.count) 种")
    }

    private func setUpLegible(item: AVPlayerItem, generation gen: Int) {
        Task { @MainActor [weak self] in
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return }
            guard let self, gen == self.generation, self.player.currentItem === item else { return }
            self.legibleGroup = group
            // 默认关闭（烧录字幕的视频不需要）；只有存在非 AI 的中文字幕时才自动打开。
            let auto = self.autoSubtitleName.flatMap { name in group.options.firstIndex { $0.displayName == name } }
            item.select(auto.map { group.options[$0] }, in: group)
            self.onSubtitleOptions?(group.options.enumerated().map { ($0.offset, $0.element.displayName) }, auto)
        }
    }

    /// 装载一条流。立即返回；结果用 `awaitCurrentLoad()` 取。`httpHeaders` 是额外要带的头（Cookie）。
    func load(url: String, startTime: Double?, autoplay: Bool, httpHeaders: [String: String]) {
        generation += 1
        let gen = generation
        loadStartedAt = CFAbsoluteTimeGetCurrent()
        LocalHLSBridge.shared.setPrefetchEnabled(false)   // 起播阶段不预取，开始播放后再开（见 timeControlChanged）
        PlayerLog.write("[av] load 开始 \(url.prefix(60))")
        teardownItem()
        LocalHLSBridge.shared.cancelAllPending()   // 旧流没下完的分片作废，别和新流抢带宽
        loadResult = nil
        hasBecomeReady = false
        prerollTask?.cancel(); prerollTask = nil; isPrerolling = false; didPrerollThisLoad = false
        self.startTime = startTime
        userPaused = !autoplay
        state = .loading
        guard let videoURL = URL(string: url) else { finishLoad(gen, success: false, message: "无效的地址"); return }
        let audioURLs = pendingAudioURLs, videoURLs = [videoURL] + pendingVideoBackups
        let subtitleTask = pendingSubtitles
        pendingSubtitles = nil
        isLiveStream = audioURLs.isEmpty
        player.automaticallyWaitsToMinimizeStalling = systemWaits

        var headers = httpHeaders
        headers["Referer"] = "https://www.bilibili.com/"
        headers["User-Agent"] = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"

        loadTask?.cancel()
        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let subtitles = await subtitleTask?.value ?? []
                self.autoSubtitleName = subtitles.first { !$0.isAI && $0.language.lowercased().hasPrefix("zh") }?.name
                let asset = try await Self.makeAsset(video: videoURLs, audio: audioURLs, headers: headers, subtitles: subtitles)
                guard gen == self.generation, !Task.isCancelled else { return }
                self.attach(asset: asset, subtitles: subtitles, generation: gen)
            } catch {
                guard gen == self.generation, !Task.isCancelled else { return }
                self.finishLoad(gen, success: false, message: "\(error)")
            }
        }
        // 兜底超时：节点没有响应时让调用方换下一个节点。
        // 10 秒内连分片索引都读不到（还没走到 attach）= 节点不通，直接换。
        // 点播一旦已经 attach，说明节点是通的、只是在下第一个分片（4K / 杜比的分片可达几十 MB，
        // 10 秒不够），这时再多给 30 秒，避免把"慢"误判成"失败"而白白换节点重来。
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, gen == self.generation, self.loadResult == nil else { return }
            if !self.isLiveStream, self.attachedGeneration == gen {
                DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                    guard let self, gen == self.generation, self.loadResult == nil else { return }
                    self.finishLoad(gen, success: false, message: "加载超时")
                }
                return
            }
            self.finishLoad(gen, success: false, message: "加载超时")
        }
    }

    /// 点播：视频 + 音频两条 fMP4 → 合成；直播：单条 HLS。
    private static func makeAsset(video videoURLs: [URL], audio: [URL], headers: [String: String], subtitles: [SubtitleFile]) async throws -> AVAsset {
        let options: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": headers]
        guard !audio.isEmpty else {
            let video = videoURLs[0]
            // 直播 HLS：播放列表经本机转一道，给分片补上签名参数（见 `LocalHLSBridge.registerLive`）。
            if video.pathExtension == "m3u8", video.query != nil {
                let local = try await LocalHLSBridge.shared.registerLive(url: video, headers: headers)
                return AVURLAsset(url: local, options: options)
            }
            return AVURLAsset(url: video, options: options)
        }
        // 点播：本机 HLS 桥（见 LocalHLSBridge）。分片请求由桥带着 Referer/Cookie 转发，所以资源本身不需要请求头。
        let master = try await LocalHLSBridge.shared.prepare(video: videoURLs, audio: audio, headers: headers, subtitles: subtitles)
        return AVURLAsset(url: master)
    }

    private enum PlayerError: LocalizedError {
        case noTrack(String)
        var errorDescription: String? { switch self { case .noTrack(let k): return "没有找到\(k)轨道" } }
    }

    private func attach(asset: AVAsset, subtitles: [SubtitleFile], generation gen: Int) {
        attachedGeneration = gen
        logStage("asset 已就绪，挂到播放器")
        let item = AVPlayerItem(asset: asset)
        legibleGroup = nil
        onSubtitleOptions?([], nil)
        item.audioTimePitchAlgorithm = .timeDomain         // 倍速 0.5–3x 保持音调
        item.preferredForwardBufferDuration = 30           // 倍速时需要更深的缓冲
        itemObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in self?.itemStatusChanged(item, generation: gen) }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didPlayToEnd(generation: gen) }
        }
        // 带着播放位置装载时（换清晰度 / 续播），在 item 就绪之前就先 seek 过去：
        // 这样 AVPlayer 直接去取目标位置的分片，不会先把开头的分片（4K / 杜比可达十几 MB）下一遍，
        // 也不会因此和真正要播的那段抢带宽。就绪后若位置没有到位，还有一次兜底 seek（见 itemStatusChanged）。
        if let start = startTime, start > 1 {
            item.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
            logStage("就绪前预先 seek 到 \(String(format: "%.1f", start))s")
        }
        if let stallObserver { NotificationCenter.default.removeObserver(stallObserver); self.stallObserver = nil }
        stallObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.playbackStalled(generation: gen) }
        }
        if PlayerLog.isEnabled { logLoadDiagnostics(item: item, generation: gen) }
        backdrop.isHDR = (asset as? AVURLAsset).map { LocalHLSBridge.shared.isHDR($0.url) } ?? false
        player.replaceCurrentItem(with: item)
        if !subtitles.isEmpty, let url = (asset as? AVURLAsset)?.url, !LocalHLSBridge.shared.carriesSubtitles(url) {
            setUpOverlaySubtitles(subtitles)
        } else {
            setUpLegible(item: item, generation: gen)
        }
        player.volume = volume
        player.isMuted = muted
    }

    /// 调试：就绪之前每 0.5 秒记一次 item 状态和已缓冲范围，用来判断"分片已经到了、AVPlayer 却还没报告就绪"。
    private func logLoadDiagnostics(item: AVPlayerItem, generation gen: Int) {
        Task { @MainActor [weak self] in
            for _ in 0..<80 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, gen == self.generation, !self.hasBecomeReady else { return }
                let ranges = item.loadedTimeRanges.map { String(format: "%.1f-%.1f", $0.timeRangeValue.start.seconds, $0.timeRangeValue.end.seconds) }
                self.logStage("等待就绪 status=\(item.status.rawValue) 已缓冲=\(ranges) likelyToKeepUp=\(item.isPlaybackLikelyToKeepUp)")
            }
        }
    }

    private func itemStatusChanged(_ item: AVPlayerItem, generation gen: Int) {
        guard gen == generation else { return }
        switch item.status {
        case .readyToPlay:
            guard !hasBecomeReady else { return }
            hasBecomeReady = true
            logStage("item readyToPlay")
            startVideoDiagnostics(item: item, generation: gen)
            Task { @MainActor [weak self] in
                guard let self, gen == self.generation else { return }
                if let start = self.startTime, start > 1, abs(self.player.currentTime().seconds - start) > 1.5 {
                    self.logStage("就绪后兜底 seek（当前 \(String(format: "%.1f", self.player.currentTime().seconds))s）")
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
        if userPaused {
            cancelPreroll(); setPlayerRate(0)
            if state != .ended, state != .idle, state != .loading { state = .paused }   // 缓冲期间用户点了暂停：缓冲好了也保持暂停
            return
        }
        let seconds = UserDefaults.standard.object(forKey: "bufferSeconds") as? Double ?? 3
        if !didPrerollThisLoad, !isLiveStream, seconds > 0, let item = player.currentItem {
            didPrerollThisLoad = true
            startPreroll(item: item, seconds: seconds, generation: generation)
        } else if !isPrerolling {
            setPlayerRate(Float(rate))
        }
    }

    private func startPreroll(item: AVPlayerItem, seconds: Double, generation gen: Int) {
        isPrerolling = true
        logStage("起播缓冲开始（目标 \(seconds)s）")
        state = .buffering
        player.automaticallyWaitsToMinimizeStalling = false
        prerollTask = Task { @MainActor [weak self] in
            let deadline = Date().addingTimeInterval(20)
            while !Task.isCancelled, Date() < deadline {
                if item.status == .failed { break }
                guard let ahead = self?.bufferedAhead(of: item) else { return }
                let now = item.currentTime().seconds
                let total = item.duration.seconds
                if ahead >= seconds || (total.isFinite && total > 0 && now + ahead >= total - 0.5) { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard !Task.isCancelled, let self, gen == self.generation else { return }
            self.logStage("起播缓冲结束")
            self.isPrerolling = false
            self.prerollTask = nil
            self.player.automaticallyWaitsToMinimizeStalling = self.systemWaits
            if !self.userPaused { self.setPlayerRate(Float(self.rate)) }
        }
    }

    private func cancelPreroll() {
        guard isPrerolling else { return }
        prerollTask?.cancel(); prerollTask = nil
        isPrerolling = false
        player.automaticallyWaitsToMinimizeStalling = systemWaits
    }

    func setPaused(_ paused: Bool) { userPaused = paused; if hasBecomeReady { applyPlayback() } }
    func pause() { setPaused(true) }
    func resume() { setPaused(false) }
    func togglePause() { setPaused(!userPaused) }
    var isPaused: Bool { userPaused }

    func setRate(_ value: Double) {
        rate = max(0.1, value)
        if hasBecomeReady, !userPaused, !isPrerolling { setPlayerRate(Float(rate)) }
    }

    private func setPlayerRate(_ value: Float) {
        changingRateInternally = true
        defer { changingRateInternally = false }
        if value == 0 { player.pause() } else { player.rate = value }
    }

    private func rateChanged(reason: AVPlayer.RateDidChangeReason?) {
        guard !changingRateInternally, hasBecomeReady, !isPrerolling, let item = player.currentItem, state != .ended else { return }
        let new = player.rate
        PlayerLog.write("[av] 速率变为 \(new) 原因=\(reason?.rawValue ?? "-")")
        guard reason == .setRateCalled else {
            // 播放器自己停下：没数据了，攒够再接着播。
            if new == 0 { playbackStalled(generation: generation) }
            return
        }
        // 画中画的播放键直接操作 AVPlayer，不经过我们的按钮：把用户的意思同步过来。
        guard isControlledExternally else { return }
        if new == 0 {
            userPaused = true
            state = .paused
        } else if userPaused {
            userPaused = false
            if fastStart, !isLiveStream, bufferedAhead(of: item) < 0.5 {
                // 还没有数据，现在播会马上又停下：先停稳，攒够再播。
                playbackStalled(generation: generation)
                setPlayerRate(0)
            } else {
                if abs(new - Float(rate)) > 0.01 { setPlayerRate(Float(rate)) }
                state = .playing
            }
        }
    }

    /// 当前位置之后已经缓冲了多少秒。
    private func bufferedAhead(of item: AVPlayerItem) -> Double {
        let now = item.currentTime().seconds
        return item.loadedTimeRanges.map(\.timeRangeValue)
            .first { $0.start.seconds <= now + 0.5 && $0.end.seconds >= now }
            .map { $0.end.seconds - now } ?? 0
    }

    #if DEBUG
    private var debugExternalControl = false
    /// 模拟画中画窗口上的播放键：直接改 AVPlayer 的速率。
    func debugExternalRate(_ value: Float) { debugExternalControl = true; player.rate = value }
    private var isControlledExternally: Bool { isPiPActive || debugExternalControl }
    #else
    private var isControlledExternally: Bool { isPiPActive }
    #endif

    func seek(to seconds: Double) {
        guard player.currentItem != nil else { return }
        // 跳转：旧位置之后的预取已经没用，先取消并暂停预取，免得和新位置要播的分片抢带宽（拖进度条后卡住的原因）；
        // 这次 seek 完成后再恢复。连续拖动时，被新 seek 顶掉的旧 seek `finished == false`，只有最后一次会恢复。
        LocalHLSBridge.shared.setPrefetchEnabled(false)
        LocalHLSBridge.shared.cancelPendingPrefetch()
        let t0 = CFAbsoluteTimeGetCurrent()
        PlayerLog.write(String(format: "[av] seek 到 %.1fs", seconds))
        let gen = generation
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            PlayerLog.write(String(format: "[av] seek %@ 用时 %.2fs", finished ? "完成" : "被新的 seek 取代", CFAbsoluteTimeGetCurrent() - t0))
            guard finished else { return }
            LocalHLSBridge.shared.setPrefetchEnabled(true)
            Task { @MainActor [weak self] in self?.restartAfterSeek(generation: gen) }
        }
        if state == .ended { state = userPaused ? .paused : .playing }
    }

    func setVolume(_ value: Int) { volume = Float(min(100, max(0, value))) / 100; player.volume = volume }
    func setMuted(_ value: Bool) { muted = value; player.isMuted = value }

    func stop() {
        cancelPreroll()
        generation += 1
        loadTask?.cancel()
        teardownItem()
        LocalHLSBridge.shared.cancelAllPending()
        loadContinuation?.resume(returning: false)
        loadContinuation = nil
        userPaused = true
        state = .idle
    }

    func shutdown() { stop() }

    // MARK: - 观察

    private func teardownItem() {
        overlaySubtitles?.invalidate(); overlaySubtitles = nil
        itemObservation = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
        if let stallObserver { NotificationCenter.default.removeObserver(stallObserver); self.stallObserver = nil }
        setPlayerRate(0)
        player.replaceCurrentItem(with: nil)
    }

    /// macOS 12：跳到没缓冲的位置后，AVPlayer 可能一直不出画面，却仍自称在播放（不会回调卡顿），
    /// 要手动暂停再播放才恢复。所以跳转落地后按**新位置**重新缓冲、重新开播。
    /// 落地前触发的卡顿缓冲量的是旧位置，会立刻"缓冲完成"，这里一并作废。
    private func restartAfterSeek(generation gen: Int) {
        guard gen == generation, fastStart, !isLiveStream, !userPaused, hasBecomeReady,
              let item = player.currentItem else { return }
        let total = item.duration.seconds
        if total.isFinite, total > 0, item.currentTime().seconds >= total - 1 { return }
        cancelPreroll()
        let configured = UserDefaults.standard.object(forKey: "bufferSeconds") as? Double ?? 3
        // 先进入缓冲状态再暂停，播放键才不会闪成暂停。
        startPreroll(item: item, seconds: max(2, configured), generation: gen)
        setPlayerRate(0)
    }

    /// 播放中真的没数据了（快速起播模式下 AVPlayer 不会自己等）：停下来攒几秒再接着播。
    /// 拖进度条后也走这里：先立刻开播，没数据就攒一下，所以起播时间 ≈ 目标位置那一个分片下完的时间。
    private func playbackStalled(generation gen: Int) {
        guard gen == generation, fastStart, !isLiveStream, !userPaused, !isPrerolling, hasBecomeReady,
              let item = player.currentItem else { return }
        let total = item.duration.seconds
        if total.isFinite, total > 0, item.currentTime().seconds >= total - 1 { return }
        let configured = UserDefaults.standard.object(forKey: "bufferSeconds") as? Double ?? 3
        let seconds = max(2, configured)
        logStage("播放卡住，重新缓冲 \(seconds)s")
        startPreroll(item: item, seconds: seconds, generation: gen)
    }

    private func timeControlChanged() {
        guard hasBecomeReady, state != .ended else { return }
        let wasPlaying = state == .playing
        switch player.timeControlStatus {
        case .playing: if state != .playing { logStage("开始播放（playing）"); LocalHLSBridge.shared.setPrefetchEnabled(true) }; state = .playing
        case .waitingToPlayAtSpecifiedRate: state = userPaused ? .paused : .buffering
        case .paused:
            // 用户没点暂停时，AVPlayer 停下只可能是"没数据了"（快速起播下它不会自己等）：对外一直是"缓冲中"，
            // 绝不能报成 `.paused`，否则播放键会变成暂停图标，看起来像是误触了暂停。只有用户自己暂停才是 `.paused`。
            let stalledNotPaused = fastStart && !isLiveStream && !userPaused && (isPrerolling || wasPlaying || state == .buffering)
            state = (isPrerolling || stalledNotPaused) ? .buffering : .paused
            // 快速起播下卡住时 AVPlayer 可能直接停下（rate = 0）而不是进入 waiting，这里补一道兜底。
            if stalledNotPaused, !isPrerolling { playbackStalled(generation: generation) }
        @unknown default: break
        }
    }

    /// 黑屏排查：就绪后每 2 秒记一行（共 6 次）——时间、速率、画面尺寸、视频轨是否启用、是否有帧输出。
    private func startVideoDiagnostics(item: AVPlayerItem, generation gen: Int) {
        guard PlayerLog.isEnabled else { return }
        Task { @MainActor [weak self] in
            for i in 0..<6 {
                guard let self, gen == self.generation, self.player.currentItem === item else { return }
                let video = item.tracks.filter { $0.assetTrack?.mediaType == .video }
                let enabled = video.map { $0.isEnabled ? "on" : "off" }.joined(separator: ",")
                let size = item.presentationSize
                PlayerLog.write("[diag +\(i * 2)s] t=\(String(format: "%.1f", self.player.currentTime().seconds)) rate=\(self.player.rate) size=\(Int(size.width))x\(Int(size.height)) 视频轨=[\(enabled)] status=\(item.status.rawValue) state=\(self.state) 画布就绪=\((self.surface as? AVPlayerSurfaceView)?.playerLayer.isReadyForDisplay ?? false) 画布尺寸=\(Int((self.surface as? AVPlayerSurfaceView)?.bounds.width ?? 0))x\(Int((self.surface as? AVPlayerSurfaceView)?.bounds.height ?? 0)) 画布有播放器=\((self.surface as? AVPlayerSurfaceView)?.playerLayer.player === self.player) 挂载=\((self.surface as? NSView)?.superview != nil) 在窗口=\((self.surface as? NSView)?.window != nil) 隐藏=\((self.surface as? NSView)?.isHidden ?? false) frame=\((self.surface as? NSView).map { "\(Int($0.frame.width))x\(Int($0.frame.height))@\(Int($0.frame.minX)),\(Int($0.frame.minY))" } ?? "-")")
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func didPlayToEnd(generation gen: Int) {
        guard gen == generation, !isLiveStream else { return }
        PlayerLog.write("[av] 系统报播放结束 当前=\(player.currentTime().seconds) 总长=\(player.currentItem?.duration.seconds ?? -1)")
        userPaused = true
        state = .ended
    }

    private func publishTime(_ time: CMTime) {
        guard hasBecomeReady, let item = player.currentItem else { return }
        // 视频尺寸要等解码后才知道，换清晰度也可能变；没变化时只是一次比较。
        surface.updateGravity()
        let current = time.seconds.isFinite ? max(0, time.seconds) : 0
        let total = item.duration.isNumeric && item.duration.seconds.isFinite ? item.duration.seconds : 0
        onTimeChange?(current, total)
        let end = item.loadedTimeRanges.map(\.timeRangeValue)
            .first { $0.start.seconds <= current + 0.5 && $0.end.seconds >= current }?.end.seconds ?? current
        onBufferedChange?(end.isFinite ? end : current)
    }

    var videoSize: CGSize { player.currentItem?.presentationSize ?? .zero }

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

    override func layout() {
        super.layout()
        updateGravity()
    }

    /// 画面始终完整显示，比例对不上就留黑边，不裁切。
    /// 只有差距不到 1.5%（取整、编码对齐造成）时才铺满，免得边上露出一条细黑线。
    func updateGravity() {
        let video = playerLayer.player?.currentItem?.presentationSize ?? .zero
        var gravity = AVLayerVideoGravity.resizeAspect
        if video.width > 0, video.height > 0, bounds.width > 0, bounds.height > 0 {
            let ratio = (bounds.width / bounds.height) / (video.width / video.height)
            if abs(ratio - 1) < 0.015 { gravity = .resizeAspectFill }
        }
        guard playerLayer.videoGravity != gravity else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.videoGravity = gravity
        CATransaction.commit()
    }
}

/// 画中画的状态回调：窗口出现 / 关闭（含用户点画中画窗口上的"回到应用"或关闭）。
final class PiPDelegate: NSObject, AVPictureInPictureControllerDelegate {
    var onChange: ((Bool) -> Void)?
    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) { onChange?(true) }
    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) { onChange?(false) }
    /// 点了画中画窗口上的「回到应用」（点叉号关闭时不会调用）。系统只把画面送回来，把窗口带到最前要自己做：
    /// App 在后台、窗口被最小化或关掉时都要能看到画面。
    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        MainActor.assumeIsolated { MainWindowController.shared?.showFromBackground() }
        completionHandler(true)
    }
    func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) { onChange?(false) }
}

