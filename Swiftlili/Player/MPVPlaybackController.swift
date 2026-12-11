import AppKit
import SwiftUI

/// 播放会话控制器（mpv 实现）。
///
/// ## 这个类为什么存在
///
/// 它是**整个 App 与播放器之间唯一的门面**：视频页、Mini Player、工具栏、
/// 键盘监听、长按手势、弹幕位置通道全部只经它访问播放器。所以移植播放组件时
/// **只要这个门面的成员一个不差，其它文件一行都不用改** ——
/// 合集连播、播完暂停、方向键、按住加速这些不依赖播放器的功能原样保留。
///
/// ## 与 VLC 时代的两处行为差异（都是改进，不是妥协）
///
/// 1. **倍速没有"隐形代价"了**：VLC 3.x 从 3x 切回 1x 会有几秒没声音、
///    高倍速下时间伸缩器还会把流拖死在 buffering。mpv 原生做保音调变速
///    （`scaletempo2`），实测同一条流上来回切换音频管线零报错。
///    因此上限**恢复到 3x**（VLC 时代为了绕开失声被压到 2x）。
/// 2. **不再需要"先还倍速再 seek"那套规避动作**：那是 VLC 的组合缺陷。
///    mpv 下 `seek` 与 `speed` 互不干扰，`setRate` 就是一行。
///
/// ## 视频画面怎么出来
///
/// 走**软件渲染**（`MPV_RENDER_API_TYPE_SW`）→ 内存 BGRA 缓冲 → 包成 `CGImage`
/// 贴到 AppKit 视图。这条路是实测定的：OpenGL 路线两版都黑屏，而软件渲染
/// 出画稳定、可直接读像素验证。**代价是色彩转换与缩放在 CPU 上单线程做**，
/// 比 GPU 渲染费 CPU —— 若以后报"播放时 CPU 高"，第一个要动的就是它。
/// 播放进度（秒）。见 `MPVPlaybackController.clock`。
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var timeSeconds: Double = 0
}

@MainActor
final class MPVPlaybackController: NSObject, ObservableObject {
    static let shared = MPVPlaybackController()

    // MARK: - 门面：与原 VLC 控制器逐条对齐

    @Published private(set) var isPlaying = false
    @Published private(set) var hasStartedPlayback = false
    /// 播放进度。**单独放在 `clock` 里，不再是控制器自己的 `@Published`。**
    ///
    /// 进度每 0.1 秒变一次。它要是控制器的 `@Published`，所有用 `@ObservedObject` 观察控制器的视图
    /// （舞台、控件栏、弹幕层、音量控件、Mini Player……）每 0.1 秒都要整个重算一遍，
    /// 而真正需要进度的只有进度条和时间文字。现在只有观察 `clock` 的视图才会跟着刷新。
    let clock = PlaybackClock()
    var timeSeconds: Double {
        get { clock.timeSeconds }
        set { clock.timeSeconds = newValue }
    }
    @Published private(set) var durationSeconds: Double = 0
    @Published private(set) var errorMessage: String?
    @Published var title = ""
    @Published var bvid: String?
    /// 正在播放的分P cid。分P 队列里所有项 bvid 相同，只有它不同。
    @Published private(set) var cid: Int64?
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
    /// 键盘调音量时短暂显示的音量提示。
    @Published private(set) var showsVolumeHUD = false
    private var volumeHUDHideTask: Task<Void, Never>?
    @Published private(set) var isMuted = false
    @Published private(set) var playbackSeekGeneration = 0
    @Published private(set) var isLoadingVideo = false
    @Published private(set) var videoLoadingMessage = "正在加载视频…"
    /// 当前这一集是否已经播到结尾。
    @Published private(set) var hasReachedEnd = false
    /// 当前播放的是**直播流**（而不是点播视频）。直播模式下没有进度、没有倍速、不存进度、
    /// 不上报历史，播放器控件也相应精简。
    @Published private(set) var isLive = false
    /// 直播断流 / 主播下播后，用户点"重新连接"时调用。由直播间页面设置。
    var liveReconnectHandler: (() -> Void)?
    var qualityChangeHandler: ((Int) -> Void)?
    /// 队列里"下一集"的标题。空字符串 = 没有下一集。
    @Published var nextEpisodeTitle = ""
    var playbackEndedHandler: (() -> Void)?

    /// 倍速上限。**mpv 下回到 3x**：VLC 时代压到 2x 是为了绕开它的失声缺陷，
    /// 而那个缺陷在 mpv 上不存在（POC 实测：3x/2x/1x 来回切，音频管线零报错）。
    static let maximumRate: Float = 3
    /// 视频页 / 直播间播放区的圆角。页面里的黑色占位和浮动的播放器都用它，必须是同一个值。
    static let playerCornerRadius: CGFloat = 18
    static let speedChoices: [Float] = [0.5, 1, 1.25, 1.5, 2, 3]
    /// "按住加速"用的倍速。
    static let boostRate: Float = maximumRate

    /// 倍速显示文案。菜单、控件栏、画面徽标共用一套口径。
    static func rateLabel(_ rate: Float) -> String {
        rate == floor(rate) ? String(format: "%.0fx", rate) : String(format: "%gx", rate)
    }

    func requestNextEpisode() {
        playbackEndedHandler?()
    }

    // MARK: - 内部

    /// 播放核心。**刻意做成静态单例**：视频画布在控制器 `init` 期间就要拿到它
    /// （`MPVSoftwareVideoView(player:)`），而 Swift 不允许在 `init` 里先于 `self`
    /// 使用实例属性 —— 用 static 是最干净的绕法，且天然只有一个 core。
    static let core = MPVPlayerCore()

    private var aid: Int64?
    private var duration = 0
    private var startTimestamp = 0
    private var lastHeartbeatSecond = -1
    private var lastTraceSampleSecond = -1
    private var pendingSeekTime: Double?
    private var shouldPlayAfterPendingSeek = true
    private var rateBeforeBoost: Float?
    /// 装载代次。
    ///
    /// 核心里的 `.ended` / `.idle` 等状态是**跨媒体**的：换视频时旧媒体的事件
    /// 可能在新视频 `load()` **之后**才被处理。实测症状是——点开下一个视频，
    /// 立刻弹出"已播放完"并跳到队列最后一集（旧媒体的收尾事件被算到了新媒体头上）。
    /// 用代次把这类迟到事件作废：只有与当前代次一致的状态才允许影响界面。
    private var loadGeneration = 0
    /// 已交给核心的装载代次。核心事件只有与它一致时才被采纳。
    private var pendingLoadGeneration = 0
    private var renderTimer: Timer?
    private var renderTickScheduled = false
    private var renderTickCounter = 0

    /// 承载画面的 AppKit 视图。与 VLC 时代同构：页面预留一块矩形，
    /// 播放器的画布贴在同一个人尺寸上。
    let videoSurface: MPVVideoSurface
    private weak var activeVideoHost: MPVVideoHostView?
    private var videoHostGeneration = 0
    private weak var fullscreenWindow: NSWindow?
    private var videoFullscreenChangedWindowMode = false
    private var toolbarWasVisibleBeforeVideoFullscreen: Bool?

    /// 默认 GPU 渲染（`MPVOpenGLVideoView`）。想改用软件渲染（调试用）：
    /// `defaults write life.vae.Swiftlili SoftwareRenderer -bool YES`，重启生效。
    static let usesOpenGL = !UserDefaults.standard.bool(forKey: "SoftwareRenderer")

    private override init() {
        videoSurface = Self.usesOpenGL
            ? MPVOpenGLVideoView(player: MPVPlaybackController.core)
            : MPVSoftwareVideoView(player: MPVPlaybackController.core)
        super.init()
        configureCore()
        if let glView = videoSurface as? MPVOpenGLVideoView {
            // **必须在 mpv 初始化之后、且 GL 上下文 current 的情况下创建渲染上下文。**
            glView.makeRenderContextCurrent()
            if !Self.core.createOpenGLRenderContext() { MPVLogSink.write("[gl] GPU 渲染上下文创建失败，画面可能黑屏") }
        } else {
            Self.core.createSoftwareRenderContext()
        }
        videoSurface.onFrameRendered = { [weak self] in
            self?.renderTickScheduled = true
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(observedWindowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )
    }

    private func configureCore() {
        Self.core.configure(options: [
            "vo": "libmpv",                    // 由 App 提供渲染（本构建不能自己开窗）
            // 解码用 VideoToolbox 硬件解码，但用 `-copy`：解码结果拷回内存、再作为普通纹理交给 GPU。
            // **不要改回零拷贝的 `videotoolbox`**：它把 IOSurface 直接当 OpenGL 纹理用，实测（系统 WindowServer 看门狗报告：
            // IOGPU Completion 24 秒没有完成任何任务）会让 GPU 挂死、整台电脑无响应，只能强制重启。
            "hwdec": "videotoolbox-copy",
            "ao": "coreaudio",                 // macOS 原生音频输出
            "keep-open": "yes",                // 播完停在结尾，不退出
            "terminal": "no",
            "msg-level": "all=warn",
            // **B 站取流必需的两个头**，用 mpv 的专用选项而不是
            // `http-header-fields`：后者是逗号分隔的列表，而 User-Agent
            // 自带逗号（`(KHTML, like Gecko)`），塞进去会被切成两半 →
            // 畸形头 → 服务端 400。专用选项各占独立字段，没有这个问题。
            "referrer": "https://www.bilibili.com/",
            "user-agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
                + "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
            // 注：这里**不要**加 `ytdl=no` —— 这份 libmpv 的构建里没有 ytdl 支持，
            // 设置了会报 "option not found"（无害但会污染日志，且说明选项名拼错时
            // 同样只有一行日志，容易漏看）。
        ])
        Self.core.onStateChange = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                // 迟到的收尾事件（旧媒体）不能影响当前这一集。
                guard self.pendingLoadGeneration == self.loadGeneration else {
                    MPVLogSink.write("[state] 忽略迟到状态（代次不匹配）")
                    return
                }
                self.apply(coreState: state)
            }
        }
        Self.core.onTimeChange = { [weak self] time, total in
            MainActor.assumeIsolated { self?.applyProgress(time: time, duration: total) }
        }
        startRenderLoop()
    }

    /// 画面刷新循环。
    ///
    /// 软件渲染是把每一帧"拉"出来的：必须有人定时向 core 要帧并触发视图重绘。
    /// 用主线程定时器而不是 `CVDisplayLink`：后者在后台线程回调，
    /// 而这里的渲染结果要交给 AppKit 视图，跨线程反而多一层同步。
    private func startRenderLoop() {
        guard renderTimer == nil else { return }
        // 30Hz 而不是 60Hz：B 站视频源普遍是 25~30fps，按 60Hz 拉帧只是白烧 CPU
        // （软件渲染每帧都要做色彩转换+缩放）。超过源帧率的渲染没有任何观感收益。
        // 页面捲动期间只渲染一半的帧（约 15Hz）：画面渲染和页面捲动抢的是同一个主线程，
        // 实测（用户）"暂停影片再捲动就变顺了"，说明卡顿的来源是播放中的渲染负载。
        // 捲动停下（最后一个滚轮事件后 0.15 秒）立刻恢复满帧率。
        ScrollActivity.shared.startMonitoringIfNeeded()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.renderTickCounter &+= 1
                if ScrollActivity.shared.isScrolling, self.renderTickCounter % 2 != 0 { return }
                self.videoSurface.renderTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        renderTimer = timer
    }

    // MARK: - 播放项装载

    /// 按候选节点逐个尝试装载。
    ///
    /// B 站的 CDN 节点会间歇性拒服务（实测同一条 URL、同一套请求头，
    /// curl 与独立 mpv 都正常，App 内约一半概率 400/403）。同一条流在
    /// `playurl` 里通常带 1~2 个备用节点，这里**失败就换下一个**，
    /// 全部失败才报错 —— 比直接放弃多一次（多数情况下是决定性的）机会。
    ///
    /// 返回是否成功装载。
    @discardableResult
    func load(videoURLs: [URL], audioURLs: [URL], bvid: String, title: String,
              aid: Int64, cid: Int64, duration: Int, autoplay: Bool,
              startTime: Double? = nil) async -> Bool {
        guard let firstVideo = videoURLs.first, let firstAudio = audioURLs.first else { return false }
        let attempts = max(videoURLs.count, audioURLs.count)
        for index in 0..<max(1, attempts) {
            let video = videoURLs[min(index, videoURLs.count - 1)]
            let audio = audioURLs[min(index, audioURLs.count - 1)]
            load(videoURL: video, audioURL: audio, bvid: bvid, title: title,
                 aid: aid, cid: cid, duration: duration, autoplay: autoplay,
                 startTime: startTime, isRetry: index > 0)
            // load() 是异步的，等核心回执（成功 / 失败 / 超时）。
            let succeeded = await Self.core.awaitCurrentLoad()
            if succeeded {
                if index > 0 { MPVLogSink.write("[retry] 第 \(index + 1) 个节点装载成功") }
                return true
            }
            MPVLogSink.write("[retry] 第 \(index + 1)/\(attempts) 个节点失败，换下一个")
        }
        // 一个都没成：退回首选地址并报错，界面才有东西可显示。
        load(videoURL: firstVideo, audioURL: firstAudio, bvid: bvid, title: title,
             aid: aid, cid: cid, duration: duration, autoplay: false,
             startTime: startTime, isRetry: false)
        errorMessage = "所有播放节点均不可用，请稍后重试"
        return false
    }

    func load(videoURL: URL, audioURL: URL, bvid: String, title: String,
              aid: Int64, cid: Int64, duration: Int, autoplay: Bool,
              startTime: Double? = nil, isRetry: Bool = false) {
        reportProgress()
        saveProgress()
        isLive = false
        errorMessage = nil
        hasReachedEnd = false
        self.bvid = bvid; self.title = title; self.aid = aid; self.cid = cid
        self.duration = duration; durationSeconds = Double(duration)
        startTimestamp = Int(Date().timeIntervalSince1970)
        lastHeartbeatSecond = -1
        pendingSeekTime = startTime.flatMap { $0 > 1 ? $0 : nil }
        shouldPlayAfterPendingSeek = autoplay
        timeSeconds = pendingSeekTime ?? 0
        if pendingSeekTime != nil { playbackSeekGeneration += 1 }

        hasStartedPlayback = false
        isLoadingVideo = true
        videoLoadingMessage = "正在加载视频…"
        loadGeneration += 1

        // 音频是独立的一条流，必须在文件加载完成后挂（`audio-add`）。
        // 早于 FILE_LOADED 调用会回 "error running command"。
        Self.core.setAudioURL(audioURL.absoluteString)
        // 记录"这一代装载已经开始"：核心回调只有代次相同时才被采纳。
        pendingLoadGeneration = loadGeneration
        Self.core.load(url: videoURL.absoluteString, startTime: pendingSeekTime,
                       autoplay: autoplay, httpHeaders: Self.streamHeaders())
        // **必须显式设定 pause，不能用"只在需要暂停时才动它"。**
        //
        // `pause` 是**跨媒体保留**的属性：mpv 在 EOF（配合 keep-open）时会把
        // 它置成 `yes`。如果这里只在 `autoplay == false` 时才设置，那么自动连播
        // 到下一集时会**继承上一集结尾的 `pause=yes`** —— 表现为"播完就停着，
        // 换集了也不播"，而且无论「播完暂停」开关如何都一样。
        Self.core.setPaused(!autoplay)
        isPlaying = autoplay
        report(playedTime: 0)
    }

    /// 装载一条直播流。`urls` 是按优先级排好的候选地址，前面的失败就换下一个。
    ///
    /// 与点播的区别：没有独立音轨、没有起播位置、不存进度、不上报历史；
    /// 用 `bvid = "live:<房间号>"` 占位，让"页面里有没有播放器"这类判断照常工作。
    @discardableResult
    func loadLive(urls: [URL], roomID: Int64, title: String, autoplay: Bool = true) async -> Bool {
        guard !urls.isEmpty else {
            errorMessage = "没有可用的直播流"
            return false
        }
        // 先收尾上一条点播的进度（此时 isLive 还是 false，才会真的保存）。
        reportProgress()
        saveProgress()
        isLive = true
        errorMessage = nil
        hasReachedEnd = false
        bvid = "live:\(roomID)"
        self.title = title
        aid = nil; cid = nil
        duration = 0; durationSeconds = 0; timeSeconds = 0
        nextEpisodeTitle = ""
        playbackEndedHandler = nil   // 点播页留下的"连播到下一集"回调，直播断流时不该被触发
        hasStartedPlayback = false
        isLoadingVideo = true
        videoLoadingMessage = "正在连接直播间…"
        loadGeneration += 1
        pendingLoadGeneration = loadGeneration
        // 直播没有独立音轨：必须清掉上一条点播留下的音频地址，否则会反复 audio-add 失败。
        Self.core.setAudioURL(nil)
        // 直播不要倍速，免得上一个视频的倍速带进来。
        setRate(1)

        for (index, url) in urls.enumerated() {
            Self.core.load(url: url.absoluteString, startTime: nil, autoplay: autoplay,
                           httpHeaders: Self.streamHeaders())
            Self.core.setPaused(!autoplay)
            isPlaying = autoplay
            if await Self.core.awaitCurrentLoad() {
                if index > 0 { MPVLogSink.write("[live] 第 \(index + 1) 个候选地址装载成功") }
                return true
            }
            MPVLogSink.write("[live] 第 \(index + 1)/\(urls.count) 个候选地址失败，换下一个")
        }
        errorMessage = "直播流暂时无法播放，请稍后重试"
        isLoadingVideo = false
        isPlaying = false
        return false
    }

    func setVideoLoading(_ loading: Bool, message: String = "正在加载视频…") {
        isLoadingVideo = loading
        if loading { videoLoadingMessage = message }
    }

    // MARK: - 传输控制

    func togglePlayback() {
        if hasReachedEnd { hasReachedEnd = false }
        let before = Self.core.isPaused
        Self.core.togglePause()
        let after = Self.core.isPaused
        MPVLogSink.write("[toggle] 点击播放/暂停：before=\(before) after=\(after)")
        isPlaying = !after
    }

    func stop() {
        saveProgress(); reportProgress()
        Self.core.stop()
        isPlaying = false; hasStartedPlayback = false; hasReachedEnd = false
        isLoadingVideo = false
        bvid = nil; title = ""; aid = nil; cid = nil
        isLive = false
    }

    func setRate(_ rate: Float) {
        let clamped = min(Self.maximumRate, max(0.1, rate))
        if clamped != speed {
            PlaybackTrace.log("rate \(speed) -> \(clamped)")
        }
        speed = clamped
        // mpv 一行搞定，不需要 VLC 时代那套"先还倍速再 seek"的规避动作。
        Self.core.setRate(Double(clamped))
    }

    /// 在倍速档位里上 / 下移一档（`[` 减速、`]` 加速）。
    func stepRate(by delta: Int) {
        let choices = Self.speedChoices
        let current = choices.firstIndex(where: { abs($0 - speed) < 0.01 }) ?? choices.firstIndex(of: 1) ?? 1
        let next = min(max(current + delta, 0), choices.count - 1)
        setRate(choices[next])
    }

    func seek(by seconds: Double) {
        let target = max(0, min(Double(duration), timeSeconds + seconds))
        performSeek(to: target)
    }

    func seek(to seconds: Double) {
        let target = max(0, min(Double(duration), seconds))
        performSeek(to: target)
    }

    private func performSeek(to target: Double) {
        if hasReachedEnd { hasReachedEnd = false }
        playbackSeekGeneration += 1
        timeSeconds = target
        videoLoadingMessage = "正在加载跳转位置…"
        isLoadingVideo = true
        Self.core.seek(to: target)

        // mpv 的 seek 也有落地时间：等位置追上目标就收起遮罩，另设兜底超时。
        let generation = playbackSeekGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.playbackSeekGeneration == generation else { return }
            self.isLoadingVideo = false
        }
    }

    // MARK: - 音量

    /// 键盘 / 菜单调音量。除了改音量，还要让播放器上浮出一个短暂的音量提示。
    func changeVolume(by delta: Int) {
        setVolume(volume + delta)
        flashVolumeHUD()
    }

    /// 音量提示停留多久（秒）。每次调整都重新计时。
    private static let volumeHUDDuration: Double = 1.2

    private func flashVolumeHUD() {
        showsVolumeHUD = true
        volumeHUDHideTask?.cancel()
        volumeHUDHideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.volumeHUDDuration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.showsVolumeHUD = false
        }
    }

    func setVolume(_ value: Int) {
        volume = min(100, max(0, value))
        Self.core.setVolume(volume)
        if volume > 0, isMuted {
            isMuted = false
            Self.core.setMuted(false)
        }
    }

    func toggleMute() {
        isMuted.toggle()
        Self.core.setMuted(isMuted)
    }

    // MARK: - 清晰度

    func requestQuality(_ quality: Int) {
        guard quality != selectedQuality else { return }
        guard hasVIPAccess || !vipRequiredQualities.contains(quality) else { return }
        qualityChangeHandler?(quality)
    }

    // MARK: - 弹幕

    /// 是否有已装载的媒体。
    ///
    /// 用来替代 VLC 时代直接读 `player.media != nil` 的写法：页面需要判断
    /// "当前播放器里是不是已经有这个视频"，把播放器内部细节留在控制器里。
    var hasMedia: Bool { bvid != nil }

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
            color: 0xFFFFFF,
            // 自己刚发的弹幕按普通滚动池处理，避免被自己的过滤器吃掉。
            mode: 1,
            pool: 0,
            weight: 0,
            attr: 1
        )
        danmakuMessages.append(localMessage)
        danmakuMessages.sort { $0.time < $1.time }
        danmakuEnabled = true
        await DanmakuService.shared.invalidate(cid: cid, at: playbackTime)
    }

    // MARK: - 视频全屏

    func toggleFullScreen() {
        if !FlightRecorder.isRecording {
            FlightRecorder.begin(fullscreenContext())
        }
        FlightRecorder.log("toggleFullScreen 入口 isVideoFullscreen=\(isVideoFullscreen)")
        guard let window = fullscreenWindow ?? videoSurface.window ?? NSApp.mainWindow else { return }
        if isVideoFullscreen {
            if videoFullscreenChangedWindowMode {
                window.toggleFullScreen(nil)
            } else {
                finishVideoFullscreen(in: window)
            }
        } else {
            fullscreenWindow = window
            toolbarWasVisibleBeforeVideoFullscreen = window.toolbar?.isVisible
            let windowWasAlreadyFullscreen = window.styleMask.contains(.fullScreen)
            videoFullscreenChangedWindowMode = !windowWasAlreadyFullscreen
            window.collectionBehavior.insert(.fullScreenPrimary)
            FlightRecorder.log("隐藏工具栏")
            window.toolbar?.isVisible = false
            FlightRecorder.log("置 isVideoFullscreen = true（侧栏收起、画面铺满由此触发）")
            isVideoFullscreen = true
            FlightRecorder.log("isVideoFullscreen 已置位，请求系统全屏 alreadyFS=\(windowWasAlreadyFullscreen)")
            guard !windowWasAlreadyFullscreen else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.isVideoFullscreen,
                      self.fullscreenWindow === window else { return }
                guard !window.styleMask.contains(.fullScreen) else { return }
                FlightRecorder.log("调用 window.toggleFullScreen（进入）")
                window.toggleFullScreen(nil)
                FlightRecorder.log("window.toggleFullScreen 已返回")
            }
        }
    }

    /// 全屏会话开头记录的环境信息。
    private func fullscreenContext() -> String {
        let screen = NSApp.mainWindow?.screen ?? NSScreen.main
        let screens = NSScreen.screens.map { "\(Int($0.frame.width))x\(Int($0.frame.height))@\($0.backingScaleFactor)x" }.joined(separator: ", ")
        return "视频 bvid=\(bvid ?? "-") cid=\(cid.map(String.init) ?? "-") 画质=\(selectedQuality) 直播=\(isLive) 播放中=\(isPlaying) 进度=\(Int(timeSeconds))s/\(Int(durationSeconds))s 倍速=\(speed)\n屏幕: \(screens) 当前=\(screen.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "-")\n播放器: \(Self.core.debugVideoInfo())\n画面视图: \(videoSurface.frame.width)x\(videoSurface.frame.height)"
    }

    func nativeFullscreenDidExit(_ window: NSWindow?) {
        guard let window, let fullscreenWindow,
              window === fullscreenWindow, isVideoFullscreen else { return }
        finishVideoFullscreen(in: window)
    }

    private func finishVideoFullscreen(in window: NSWindow?) {
        FlightRecorder.log("退出全屏 finishVideoFullscreen")
        FlightRecorder.scheduleEnd()
        isVideoFullscreen = false
        fullscreenWindow = nil
        videoFullscreenChangedWindowMode = false
        if let toolbarWasVisibleBeforeVideoFullscreen {
            window?.toolbar?.isVisible = toolbarWasVisibleBeforeVideoFullscreen
        }
        self.toolbarWasVisibleBeforeVideoFullscreen = nil
    }

    @objc nonisolated func observedWindowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window else { return }
            self.resetFullscreenIfNeeded(for: window)
        }
    }

    @MainActor
    private func resetFullscreenIfNeeded(for window: NSWindow) {
        guard isVideoFullscreen else { return }
        if let tracked = fullscreenWindow, tracked !== window { return }
        if let surfaceWindow = videoSurface.window, surfaceWindow !== window { return }
        finishVideoFullscreen(in: window)
    }

    // MARK: - 画布挂载（页面预留矩形 → 贴画布）

    @discardableResult
    func mountVideoSurface(in host: MPVVideoHostView, role: MPVVideoHostRole) -> Int {
        if activeVideoHost === host, videoSurface.superview === host {
            return videoHostGeneration
        }
        videoHostGeneration += 1
        let generation = videoHostGeneration
        activeVideoHost = host
        videoSurface.removeFromSuperview()
        host.install(videoSurface)
        return generation
    }

    func ownsVideoHost(_ host: MPVVideoHostView, generation: Int) -> Bool {
        videoHostGeneration == generation && activeVideoHost === host && videoSurface.superview === host
    }

    func shouldActivateVideoHost(role: MPVVideoHostRole) -> Bool {
        switch role {
        case .fullscreen: isVideoFullscreen
        case .detail, .mini: !isVideoFullscreen
        }
    }

    /// 取流要带的 HTTP 头。
    ///
    /// **Cookie 是必须的**：登录态下 B 站给的是高码率流，服务端会校验会话。
    /// VLCKit 会自动共享 `HTTPCookieStorage`，mpv 不会 —— 不显式带上就是 403。
    /// 只带 bilibili 域的 Cookie，避免把无关站点的凭据发给 CDN。
    private static func streamHeaders() -> [String: String] {
        // **只放 Cookie。**
        //
        // 踩坑记录（两次误判，值得记牢）：
        // `http-header-fields` 是**逗号分隔的列表选项**，而
        // **User-Agent 里自带逗号**（`(KHTML, like Gecko)`）。
        // 把 `User-Agent` 放进这个选项，它就会被列表解析切成两半，
        // 产生一个没有冒号的畸形头 → 服务端返回 **400 Bad Request**。
        //
        // 我曾据此误判为"分隔符必须用 `,`、`;` 是错的"（还写进了注释），
        // 实际恰恰相反：用 `;` 时整串被当成一个字段，反而不会切坏 UA。
        // 真正的解法是**别让含逗号的值进入列表选项**：
        // - `Referer` / `User-Agent` 用 mpv 的专用选项（`referrer` / `user-agent`），
        //   它们在 `configure()` 里已经设好，各占一个独立字段，不存在分隔问题；
        // - Cookie 本身不含逗号（B 站的会话 Cookie 值是 base64/数字，逗号会以
        //   `%2C` 转义），所以只留它一个字段，永远不会触发切分。
        var headers: [String: String] = [:]
        let cookies = (HTTPCookieStorage.shared.cookies ?? [])
            .filter { $0.domain.hasSuffix("bilibili.com") }
        if !cookies.isEmpty {
            let value = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            // 兜底：万一某个 Cookie 值里真有逗号，宁可整个不发 Cookie，
            // 也不能让它把列表切坏（Referer/UA 走专用选项，不影响取流）。
            if value.contains(",") {
                MPVLogSink.write("[headers] Cookie 值含逗号，为安全起见不发送 Cookie")
            } else {
                headers["Cookie"] = value
            }
        }
        return headers
    }

    // MARK: - 状态与进度

    private func apply(coreState state: MPVPlayerCore.State) {
        switch state {
        case .idle:
            isPlaying = false
        case .loading:
            isLoadingVideo = true
            hasStartedPlayback = false
        case .playing:
            isLoadingVideo = false
            isPlaying = true
            hasStartedPlayback = true
        case .paused:
            isPlaying = false
            hasStartedPlayback = true
            isLoadingVideo = false
        case .buffering:
            break
        case .ended:
            MPVLogSink.write("[ended] 收到 ended 事件，当前 hasReachedEnd=\(hasReachedEnd) bvid=\(bvid ?? "-")")
            guard !hasReachedEnd else { return }
            hasReachedEnd = true
            isPlaying = false
            isLoadingVideo = false
            PlaybackTrace.log("ended bvid=\(bvid ?? "-") cid=\(cid.map(String.init) ?? "-") hasNext=\(!nextEpisodeTitle.isEmpty)")
            saveProgress()
            playbackEndedHandler?()
        case .failed(let message):
            errorMessage = message
            isLoadingVideo = false
            isPlaying = false
        }
    }

    /// 发布进度的最小间隔（秒）。
    ///
    /// 进度（`clock.timeSeconds`）是 `@Published`，而事件泵是 **100Hz** 调这里。若每次都赋值，
    /// SwiftUI 会**每秒重建播放器界面 100 次** —— 实测这是"播放时温度高"的主因之一，
    /// 而且是**常量开销**（暂停时也在烧，因为轮询照跑）。
    /// 内部仍按 100Hz 轮询（弹幕分段、心跳上报需要精度），
    /// 只是把"对外发布"降到 10Hz —— 进度条的视觉平滑度完全够。
    private static let progressPublishInterval: Double = 0.1

    private func applyProgress(time: Double, duration total: Double) {
        // 回退（seek 到更早的位置）要立刻发布；否则按最小间隔节流。
        if time < timeSeconds || abs(time - timeSeconds) >= Self.progressPublishInterval {
            timeSeconds = time
        }
        if total > 0, abs(total - durationSeconds) > 0.5 {
            durationSeconds = total
        }
        if !hasStartedPlayback, time > 0 { hasStartedPlayback = true }

        if PlaybackTrace.isEnabled {
            let sampled = Int(time)
            if sampled != lastTraceSampleSecond {
                lastTraceSampleSecond = sampled
                if sampled % 2 == 0 {
                    PlaybackTrace.log("progress t=\(sampled)s playing=\(isPlaying) vlcTime=\(sampled)s")
                }
            }
        }

        let second = Int(time)
        if !isLive, second > 0, second % 15 == 0, second != lastHeartbeatSecond {
            lastHeartbeatSecond = second
            saveProgress()
            reportProgress()
        }
    }

    // MARK: - 进度持久化与上报

    func savedProgress(for bvid: String) -> Double {
        UserDefaults.standard.double(forKey: "playbackProgress.\(bvid)")
    }

    var showsBlockingLoadingOverlay: Bool {
        isLoadingVideo && !hasStartedPlayback
    }

    private func saveProgress() {
        guard !isLive, let bvid, timeSeconds > 0 else { return }
        UserDefaults.standard.set(timeSeconds, forKey: "playbackProgress.\(bvid)")
    }

    private func reportProgress() {
        if bvid != nil, !isLive { report(playedTime: Int(timeSeconds)) }
    }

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
