import AppKit
import SwiftUI
import SwiftliliKit

/// 播放会话控制器。
///
/// 它是**整个 App 与播放器之间唯一的门面**：视频页、Mini Player、工具栏、键盘监听、长按手势、弹幕位置通道
/// 全部只经它访问播放器（核心是 `AVPlayerCore`，系统的 AVFoundation）。合集连播、播完暂停、方向键、
/// 按住加速这些不依赖具体播放器的功能都在这里。
///
/// ## 视频画面怎么出来
///
/// `AVPlayerLayer`（见 `AVPlayerSurfaceView`），由系统的硬件解码 + Metal 合成。点播的 DASH 通过本机 HLS 桥
/// （`LocalHLSBridge`）变成可边下边播的 HLS；直播本来就是 HLS。
///
/// ## 倍速
///
/// 上限 2x：AVFoundation 播 HLS 超过 2x 会改走"关键帧快进"模式，反复暂停重评估缓冲。
/// 播放进度（秒）。
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var timeSeconds: Double = 0
    /// 当前位置所在缓冲段的结束秒（进度条上的缓冲条）。
    @Published var bufferedSeconds: Double = 0
}

@MainActor
final class PlaybackController: NSObject, ObservableObject {
    static let shared = PlaybackController()
    /// 按了回车、等控制栏接手的「发弹幕」请求。控制栏收起时不在视图树里，所以存成状态而不是发通知。
    @Published var wantsDanmakuComposer = false

    // MARK: - 门面：与原 VLC 控制器逐条对齐

    @Published private(set) var isPlaying = false { didSet { systemNowPlaying.update() } }
    @Published private(set) var hasStartedPlayback = false
    /// 起播前铺在播放区的封面。
    /// 当前分集的章节，没有则为空。
    @Published private(set) var chapters: [VideoChapter] = []
    /// 这一集的评分 / 投票互动。
    @Published var commands: [CommandDanmaku] = []
    @Published var loadingCover: URL?
    /// 点播视频的显示宽高比：视频页按它定播放区高度。未知为 nil（按 16:9）。
    @Published var videoAspect: CGFloat?
    /// 外挂字幕轨（系统 AVMediaSelection 提供；没有外挂字幕就是空，菜单里不显示）。`(id, 名称)`。
    @Published private(set) var subtitleOptions: [(id: Int, name: String)] = []
    /// 当前选中的字幕轨；`nil` = 关闭（默认）。
    @Published private(set) var selectedSubtitle: Int?
    func selectSubtitle(_ id: Int?) {
        selectedSubtitle = id
        Self.core.selectSubtitle(id)
    }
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
    @Published var danmakuEnabled = SettingsStore.shared.defaultDanmakuEnabled
    @Published var flowingDanmaku = true
    @Published var danmakuMessages: [DanmakuMessage] = []
    let danmakuFilterCache = DanmakuFilterCache()
    private var liveDanmakuSeq: UInt64 = 0

    /// 直播间收到的弹幕：打上稍晚于弹幕时间轴当前位置的时间戳追加到列表。画布追加时只发射时间在它上一帧
    /// 之后 0.05 秒以外的弹幕，用当前时间（或更新得更慢的 `timeSeconds`）会被当成已经过去而整批跳过。
    func appendLiveDanmaku(_ messages: [LiveDanmakuMessage]) {
        guard isLive, !messages.isEmpty else { return }
        var now = max(0, danmakuTime) + 0.1
        var list = danmakuMessages
        // 重连、换清晰度后时间轴从头开始；列表必须保持按时间排序，画布靠二分查找定位。
        if let last = list.last?.time, last > now {
            if last - now > 1 { list.removeAll() } else { now = last }
        }
        // 列表只增不减，设个上限；超过时丢掉旧的（弹幕层会据此重新同步一次）。
        if list.count > 3000 { list.removeFirst(list.count - 1500) }
        for message in messages {
            liveDanmakuSeq += 1
            var item = DanmakuMessage(id: DanmakuMarks.localID(liveDanmakuSeq), time: now, text: message.text, color: 0xFFFFFF,
                                      mode: 1, pool: 0, weight: 10, attr: 0,
                                      midHash: DanmakuMarks.senderHash(String(message.userID)))
            item.emotes = message.emotes
            item.isOwn = message.isOwn
            list.append(item)
        }
        danmakuMessages = list
    }
    /// 自己刚发出的弹幕：不进普通弹幕列表（不受过滤 / 密度 / 轨道占满限制），由弹幕层直接优先显示并加框。
    @Published private(set) var ownDanmaku: DanmakuMessage?
    @Published var isVideoFullscreen = false
    /// 系统画中画窗口是否正在显示。
    @Published var isPiPActive = false
    var isPiPAvailable: Bool { Self.core.isPiPSupported }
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
    /// 临近结尾时的"接下来播放"提示；`nil` = 不显示。由视频页的 view model 维护。
    @Published var upNext: UpNextInfo?
    var upNextAcceptHandler: (() -> Void)?
    /// 选集菜单（番剧分集）：空 = 不显示入口。由视频页的 view model 维护。
    struct EpisodeChoice: Identifiable, Equatable {
        let id: Int          // 队列里的下标
        let title: String
        let isCurrent: Bool
    }
    @Published var episodeChoices: [EpisodeChoice] = []
    var selectEpisodeHandler: ((Int) -> Void)?
    var upNextCancelHandler: (() -> Void)?
    func acceptUpNext() { upNextAcceptHandler?() }
    func cancelUpNext() { upNextCancelHandler?() }
    var playbackEndedHandler: (() -> Void)?

    /// 倍速上限 2x。AVFoundation 播放 HLS 时，超过 2x 系统就改用"关键帧快进"模式，会反复暂停重评估缓冲（实测 2.5x/3x 一抽一抽、
    /// 请求风暴），所以上限就是 2x。
    static let maximumRate: Float = 2
    /// 视频页 / 直播间播放区的圆角。页面里的黑色占位和浮动的播放器都用它，必须是同一个值。
    static let playerCornerRadius: CGFloat = 10
    static let miniCornerRadius: CGFloat = 12
    static let speedChoices: [Float] = [0.5, 1, 1.25, 1.5, 2]
    /// "按住加速"用的倍速。
    static let boostRate: Float = maximumRate

    /// 倍速显示文案。菜单、控件栏、画面徽标共用一套口径。
    static func rateLabel(_ rate: Float) -> String {
        rate == floor(rate) ? String(format: "%.0fx", rate) : String(format: "%gx", rate)
    }

    func requestNextEpisode() {
        upNextAcceptHandler?()
    }

    // MARK: - 内部

    /// 播放核心。**刻意做成静态单例**：视频画布在控制器 `init` 期间就要拿到它
    /// （`core.surface`），而 Swift 不允许在 `init` 里先于 `self`
    /// 使用实例属性 —— 用 static 是最干净的绕法，且天然只有一个 core。
    static let core = AVPlayerCore()

    /// 弹幕时间轴。跳转刚发起时播放器还停在旧位置，这时以已经更新的 `timeSeconds` 为准。
    var danmakuTime: Double {
        let precise = Self.core.preciseTime
        return precise.isFinite && abs(precise - timeSeconds) < 1 ? precise : timeSeconds
    }
    var isDanmakuAdvancing: Bool { isPlaying && Self.core.isAdvancing }
    var danmakuRate: Float { Self.core.actualRate }
    private lazy var systemNowPlaying = SystemNowPlaying(controller: self)

    private var aid: Int64?
    private var duration = 0
    private var startTimestamp = 0
    private var lastHeartbeatSecond = -1
    /// 「记住播放进度」：关闭时只在开始播放时上报一次（历史里有这条记录），之后不再上报进度。
    var reportsProgress = true
    private var hasReportedPlay = false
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
    private var lastFullscreenToggle = Date.distantPast
    private var frameBeforeWindowedFullscreen: NSRect?
    /// 是否用 macOS 原生全屏（独立 Space）。默认开启；`defaults write life.vae.Swiftlili NativeFullscreen -bool NO` 可改回窗口内铺满。
    /// 全屏时是否显示弹幕。默认关（见 project 记录：全屏 + 弹幕 + 拖进度条会让整机死机）。验证用：`defaults write life.vae.Swiftlili FullscreenDanmaku -bool YES`。
    static let showsDanmakuInFullscreen = UserDefaults.standard.object(forKey: "FullscreenDanmaku") as? Bool ?? true
    static let usesNativeFullscreen = UserDefaults.standard.object(forKey: "NativeFullscreen") as? Bool ?? true

    /// 承载画面的 AppKit 视图。与 VLC 时代同构：页面预留一块矩形，
    /// 播放器的画布贴在同一个人尺寸上。
    let videoSurface: VideoSurface
    private weak var activeVideoHost: VideoHostView?
    private var activeVideoRole: VideoHostRole?
    /// 进出小窗时画面的飞行动画。
    let flight = VideoFlight()
    private let transition = FullscreenTransition()
    /// 挂在窗口里的弹幕画布。进出全屏换画布时新旧两个会同时在，先后也不固定，所以都记着，用的时候按状态挑。
    let danmakuCanvases = NSHashTable<DanmakuCanvasView>.weakObjects()
    private var danmakuCanvas: DanmakuCanvasView? {
        danmakuCanvases.allObjects.first { $0.window != nil && $0.isFullscreen == isVideoFullscreen }
    }
    /// 正随全屏过渡飞行的弹幕；新画布照它的安排摆放。
    var danmakuFlight: DanmakuFlight? { transition.danmaku }
    let specialDanmakuViews = NSHashTable<SpecialDanmakuView>.weakObjects()
    private var specialDanmakuView: SpecialDanmakuView? {
        specialDanmakuViews.allObjects.first { $0.window != nil && $0.isFullscreen == isVideoFullscreen }
    }
    private var pendingAnimatedEnter = false
    private var windowFrameBeforeAnimation: NSRect?
    private var videoAreaBeforeFullscreen = CGRect.zero
    private var transitionToken = 0
    private var needsToolbarReattach = false
    /// 当前（或刚离开的）视频页 / 直播间是哪一条，格式同 `bvid`。
    /// 和播放器里的不是同一条时，画面不该飞过去。
    var pageMediaID: String?
    private var videoHostGeneration = 0
    private weak var fullscreenWindow: NSWindow?
    private var videoFullscreenChangedWindowMode = false
    private var toolbarWasVisibleBeforeVideoFullscreen: Bool?

    private override init() {
        videoSurface = PlaybackController.core.surface
        super.init()
        configureCore()
        videoSurface.onFrameRendered = { [weak self] in
            _ = self
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(observedWindowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )
    }

    private func configureCore() {
        watchStream()
        Self.core.onStateChange = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                // 迟到的收尾事件（旧媒体）不能影响当前这一集。
                guard self.pendingLoadGeneration == self.loadGeneration else {
                    PlayerLog.write("[state] 忽略迟到状态（代次不匹配）")
                    return
                }
                self.apply(coreState: state)
            }
        }
        Self.core.onBufferedChange = { [weak self] end in
            guard let clock = self?.clock, abs(clock.bufferedSeconds - end) > 0.3 || end < clock.bufferedSeconds else { return }
            clock.bufferedSeconds = end
        }
        Self.core.onTimeChange = { [weak self] time, total in
            MainActor.assumeIsolated {
                guard let self else { return }
                // 以解码出来的实际尺寸为准（接口里的尺寸偶尔缺失或不准）。
                let size = Self.core.videoSize
                if !self.isLive, size.width > 0, size.height > 0,
                   abs(size.width / size.height - (self.videoAspect ?? 0)) > 0.01 {
                    self.videoAspect = size.width / size.height
                }
                self.applyProgress(time: time, duration: total)
            }
        }
        Self.core.onSubtitleOptions = { [weak self] options, selected in
            MainActor.assumeIsolated {
                self?.subtitleOptions = options.map { (id: $0.0, name: $0.1) }
                self?.selectedSubtitle = selected
            }
        }
    }

    // MARK: - 播放项装载

    /// 按候选节点逐个尝试装载。节点不通、数据不完整由 `LocalHLSBridge` 自己换节点；这里是整条装载失败后的再试。
    ///
    /// B 站的 CDN 节点会间歇性拒服务（实测同一条 URL、同一套请求头，
    /// curl 与独立播放器都正常，App 内约一半概率 400/403）。同一条流在
    /// `playurl` 里通常带 1~2 个备用节点，这里**失败就换下一个**，
    /// 全部失败才报错 —— 比直接放弃多一次（多数情况下是决定性的）机会。
    ///
    /// 返回是否成功装载。
    @discardableResult
    func load(videoURLs: [URL], audioURLs: [URL], bvid: String, title: String, artist: String, artworkURL: URL?,
              aid: Int64, cid: Int64, duration: Int, autoplay: Bool,
              startTime: Double? = nil) async -> Bool {
        DanmakuBlockList.shared.refreshIfStale()
        guard !videoURLs.isEmpty, !audioURLs.isEmpty else { return false }
        systemNowPlaying.configure(title: title, artist: artist, artworkURL: artworkURL, isLive: false)
        let session = closeCount
        let attempts = max(videoURLs.count, audioURLs.count)
        for index in 0..<max(1, attempts) {
            // 这一轮从第几个节点开始，其余的跟在后面备用。
            let v = min(index, videoURLs.count - 1), a = min(index, audioURLs.count - 1)
            load(video: Array(videoURLs[v...] + videoURLs[..<v]), audio: Array(audioURLs[a...] + audioURLs[..<a]), bvid: bvid, title: title,
                 aid: aid, cid: cid, duration: duration, autoplay: autoplay,
                 startTime: startTime, isRetry: index > 0)
            let generation = loadGeneration
            // load() 是异步的，等核心回执（成功 / 失败 / 超时）。
            let succeeded = await Self.core.awaitCurrentLoad()
            // 等的时候用户关掉了，或已经换成别的视频：不再试下一个节点。
            guard closeCount == session, loadGeneration == generation else { return false }
            if succeeded {
                if index > 0 { PlayerLog.write("[retry] 第 \(index + 1) 个节点装载成功") }
                return true
            }
            PlayerLog.write("[retry] 第 \(index + 1)/\(attempts) 个节点失败，换下一个")
        }
        // 一个都没成：退回首选地址并报错，界面才有东西可显示。
        load(video: videoURLs, audio: audioURLs, bvid: bvid, title: title,
             aid: aid, cid: cid, duration: duration, autoplay: false,
             startTime: startTime, isRetry: false)
        errorMessage = "所有播放节点均不可用，请稍后重试"
        return false
    }

    /// `video` / `audio` 是同一条流的各个节点，都不能为空。
    private func load(video: [URL], audio: [URL], bvid: String, title: String,
              aid: Int64, cid: Int64, duration: Int, autoplay: Bool,
              startTime: Double? = nil, isRetry: Bool = false) {
        reportProgress()
        isLive = false
        errorMessage = nil
        hasReachedEnd = false
        upNext = nil   // 换了新的一集，上一集遗留的「接下来播放」不能带过来
        self.bvid = bvid; self.title = title; self.aid = aid; self.cid = cid
        self.duration = duration; durationSeconds = Double(duration)
        startTimestamp = Int(Date().timeIntervalSince1970)
        lastHeartbeatSecond = -1
        hasReportedPlay = false
        pendingSeekTime = startTime.flatMap { $0 > 1 ? $0 : nil }
        shouldPlayAfterPendingSeek = autoplay
        timeSeconds = pendingSeekTime ?? 0
        if pendingSeekTime != nil { playbackSeekGeneration += 1 }

        hasStartedPlayback = false; seekSettle = nil
        isLoadingVideo = true
        videoLoadingMessage = "正在加载视频…"
        loadGeneration += 1

        // 外挂字幕：这里就开始取（和取分片索引并行），桥生成播放列表时再用；失败 / 超时都当没有字幕。
        Self.core.setSubtitleSource(Task { await SubtitleService.load(aid: aid, bvid: bvid, cid: cid) })
        loadChapters(aid: aid, bvid: bvid, cid: cid)
        loadCommands(aid: aid, cid: cid)
        // 音频是独立的一条流，必须在文件加载完成后挂（`audio-add`）。
        // 早于 FILE_LOADED 调用会回 "error running command"。
        Self.core.setAudioURLs(audio, videoBackups: Array(video.dropFirst()))
        // 记录"这一代装载已经开始"：核心回调只有代次相同时才被采纳。
        pendingLoadGeneration = loadGeneration
        Self.core.load(url: video[0].absoluteString, startTime: pendingSeekTime,
                       autoplay: autoplay, httpHeaders: Self.streamHeaders())
        // 显式设定暂停状态：自动连播到下一集时不能继承上一集结尾的暂停。
        Self.core.setPaused(!autoplay)
        isPlaying = autoplay
        report(playedTime: 0)
    }

    private func loadCommands(aid: Int64, cid: Int64) {
        commands = []
        Task { [weak self] in
            let loaded = await CommandDanmakuService.load(aid: aid, cid: cid)
            guard let self, self.cid == cid, !self.isLive else { return }
            self.commands = loaded
        }
    }

    /// 提交评分 / 投票，成功后就地更新卡片。
    func submitCommand(_ item: CommandDanmaku, value: Int) async throws {
        guard let aid, let cid else { return }
        try await CommandDanmakuService.submit(item, value: value, aid: aid, cid: cid, progress: clock.timeSeconds)
        guard let index = commands.firstIndex(where: { $0.id == item.id }) else { return }
        commands[index].apply(value)
    }

    private func loadChapters(aid: Int64, bvid: String, cid: Int64) {
        chapters = []
        Task { [weak self] in
            let loaded = await ChapterService.load(aid: aid, bvid: bvid, cid: cid)
            guard let self, self.cid == cid, !self.isLive else { return }
            self.chapters = loaded
        }
    }

    /// 装载一条直播流。`urls` 是按优先级排好的候选地址，前面的失败就换下一个。
    ///
    /// 与点播的区别：没有独立音轨、没有起播位置、不存进度、不上报历史；
    /// 用 `bvid = "live:<房间号>"` 占位，让"页面里有没有播放器"这类判断照常工作。
    @discardableResult
    func loadLive(urls: [URL], roomID: Int64, title: String, artist: String, artworkURL: URL?, autoplay: Bool = true,
                  quietly: Bool = false) async -> Bool {
        liveSource = (roomID, artist, artworkURL)
        DanmakuBlockList.shared.refreshIfStale()
        isLoadingLive = true
        defer { isLoadingLive = false }
        chapters = []
        guard !urls.isEmpty else {
            errorMessage = "没有可用的直播流"
            return false
        }
        // 先收尾上一条点播的进度（此时 isLive 还是 false，才会真的保存）。
        reportProgress()
        isLive = true
        videoAspect = nil
        errorMessage = nil
        hasReachedEnd = false
        bvid = "live:\(roomID)"
        self.title = title
        systemNowPlaying.configure(title: title, artist: artist, artworkURL: artworkURL, isLive: true)
        aid = nil; cid = nil
        duration = 0; durationSeconds = 0; timeSeconds = 0
        nextEpisodeTitle = ""
        playbackEndedHandler = nil   // 点播页留下的"连播到下一集"回调，直播断流时不该被触发
        hasStartedPlayback = false; seekSettle = nil
        isLoadingVideo = true
        videoLoadingMessage = "正在连接直播间…"
        loadGeneration += 1
        pendingLoadGeneration = loadGeneration
        // 直播没有独立音轨：必须清掉上一条点播留下的音频地址，否则会反复 audio-add 失败。
        Self.core.setAudioURLs([])
        // 直播不要倍速，免得上一个视频的倍速带进来。
        setRate(1)

        let session = closeCount, generation = loadGeneration
        for (index, url) in urls.enumerated() {
            Self.core.load(url: url.absoluteString, startTime: nil, autoplay: autoplay,
                           httpHeaders: Self.streamHeaders())
            Self.core.setPaused(!autoplay)
            isPlaying = autoplay
            let succeeded = await Self.core.awaitCurrentLoad()
            guard closeCount == session, loadGeneration == generation else { return false }
            if succeeded {
                if index > 0 { PlayerLog.write("[live] 第 \(index + 1) 个候选地址装载成功") }
                return true
            }
            PlayerLog.write("[live] 第 \(index + 1)/\(urls.count) 个候选地址失败，换下一个")
        }
        if !quietly { errorMessage = "直播流暂时无法播放，请稍后重试" }   // 自动重连失败不弹错误，下一轮再试
        isLoadingVideo = false
        isPlaying = false
        return false
    }

    // MARK: - 长时间断网后的恢复

    private var watchdog: PlaybackWatchdog?
    private var liveSource: (roomID: Int64, artist: String, artworkURL: URL?)?
    private var isLoadingLive = false

    private func watchStream() {
        watchdog = PlaybackWatchdog(
            player: Self.core.player,
            isLive: { [weak self] in self?.isLive ?? false },
            wantsPlaying: { [weak self] in
                guard let self, self.bvid != nil, !self.isLoadingLive, !self.hasReachedEnd else { return false }
                return !Self.core.isPaused
            },
            recover: { [weak self] in await self?.reloadStream() })
    }

    /// 重新取流并接上原来的位置。取不到（还没网）就什么都不改。放在控制器里：视频在小窗里播时页面可能已经不在了。
    private func reloadStream() async {
        let session = closeCount, generation = loadGeneration
        if isLive {
            guard let source = liveSource,
                  let response = try? await APIClient.shared.send(LivePlayInfoEndpoint(roomID: source.roomID, qn: selectedQuality)),
                  response.code == 0, let info = response.data?.makePlayInfo(), info.isLive, !info.candidateURLs.isEmpty,
                  closeCount == session, loadGeneration == generation, !Self.core.isPaused else { return }
            await loadLive(urls: info.candidateURLs.filter { $0.pathExtension != "flv" }, roomID: source.roomID,
                           title: title, artist: source.artist, artworkURL: source.artworkURL, quietly: true)
        } else {
            guard let bvid, let aid, let cid,
                  let streams = try? await PlaybackService.shared.streamCandidates(bvid: bvid, cid: cid, quality: selectedQuality),
                  closeCount == session, loadGeneration == generation else { return }
            load(video: streams.video, audio: streams.audio, bvid: bvid, title: title, aid: aid, cid: cid, duration: duration,
                 autoplay: !Self.core.isPaused, startTime: timeSeconds)
        }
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
        PlayerLog.write("[toggle] 点击播放/暂停：before=\(before) after=\(after)")
        isPlaying = !after
    }

    /// 用户关闭的次数。页面开始加载时记下它，加载途中发现变了就不再把视频交给播放器，否则会变成小窗继续播。
    private(set) var closeCount = 0

    /// 用户点叉号关闭：停止播放，还在加载的也作废。
    func close() {
        closeCount += 1
        stop()
    }

    func stop() {
        reportProgress()
        loadGeneration += 1   // 旧内容迟到的状态、还没试完的备用节点都作废
        Self.core.stop()
        isPlaying = false; hasStartedPlayback = false; hasReachedEnd = false
        isLoadingVideo = false
        bvid = nil; title = ""; aid = nil; cid = nil
        isLive = false
        systemNowPlaying.clear()
    }

    func setRate(_ rate: Float) {
        let clamped = min(Self.maximumRate, max(0.1, rate))
        if clamped != speed {
            PlaybackTrace.log("rate \(speed) -> \(clamped)")
        }
        speed = clamped
        Self.core.setRate(Double(clamped))
        systemNowPlaying.update()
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
        systemNowPlaying.update()
        // 播放中跳转：播放器在落地前还会上报旧位置，直接发布会让进度条/手柄先闪回旧位置再跳回来。
        // 在"位置追上目标"或超时之前，忽略这些旧位置。
        seekSettle = (target, Date().addingTimeInterval(2.5))
        videoLoadingMessage = "正在加载跳转位置…"
        isLoadingVideo = true
        Self.core.seek(to: target)

        // seek 也有落地时间：等位置追上目标就收起遮罩，另设兜底超时。
        let generation = playbackSeekGeneration
        // 位置追上目标（applyProgress 清 seekSettle）或超时后才收起，中途不收，避免"闪一下又出现"。
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
            guard let self, self.playbackSeekGeneration == generation else { return }
            self.seekSettle = nil
            if case .buffering = Self.core.state { return }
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

    /// 用户开关弹幕：同时记进设置。代码里临时改 `danmakuEnabled`（低功耗模式等）不算。
    func toggleDanmaku() {
        danmakuEnabled.toggle()
        SettingsStore.shared.defaultDanmakuEnabled = danmakuEnabled
    }

    /// 是否有已装载的媒体。
    ///
    /// 用来替代 VLC 时代直接读 `player.media != nil` 的写法：页面需要判断
    /// "当前播放器里是不是已经有这个视频"，把播放器内部细节留在控制器里。
    var hasMedia: Bool { bvid != nil }

    var canSendDanmaku: Bool { isLive ? LiveChatCenter.shared.chat.canSend : bvid != nil && cid != nil }
    /// 一条弹幕最多几个字。
    var danmakuLimit: Int { isLive ? LiveChatCenter.shared.chat.danmakuLimit : 100 }

    func sendDanmaku(_ rawMessage: String) async throws {
        // 直播间：发出后由消息连接推回来，和别人的弹幕一起上屏。
        if isLive {
            try await LiveChatCenter.shared.chat.send(rawMessage)
            danmakuEnabled = true
            return
        }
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

        let own = DanmakuMessage(
            id: response.dmid ?? DanmakuMarks.localID(UInt64(Date().timeIntervalSince1970 * 1_000_000)),
            time: playbackTime,
            text: message,
            color: 0xFFFFFF,
            mode: 1,
            pool: 0,
            weight: 0,
            attr: 1
        )
        DanmakuMarks.addSent(own, cid: cid)
        ownDanmaku = own
        danmakuEnabled = true
        await DanmakuService.shared.invalidate(cid: cid, at: playbackTime)
    }

    // MARK: - 视频全屏

    func togglePictureInPicture() {
        Self.core.onPiPChange = { [weak self] active in
            Task { @MainActor in self?.isPiPActive = active }
        }
        Self.core.togglePictureInPicture()
    }

    /// 触控板双指张开进全屏、捏合退全屏；切换的同时触控板震一下。返回是否切换了。
    func pinchFullScreen(opening: Bool) -> Bool {
        #if DEBUG
        // `-debugPinchDryRun YES`：只记下触发了什么，不真的进出全屏。
        let isDryRun = UserDefaults.standard.bool(forKey: "debugPinchDryRun")
        let isFullscreen = isDryRun ? dryRunFullscreen : isVideoFullscreen
        #else
        let isFullscreen = isVideoFullscreen
        #endif
        guard opening != isFullscreen, !isFullscreenToggleCoolingDown else { return false }
        // 先震动再切换：切换会占住主线程，放在后面手感会迟一拍。
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        #if DEBUG
        if isDryRun {
            lastFullscreenToggle = Date()
            dryRunFullscreen = opening
            NSLog("pinchFullScreen opening=%d", opening ? 1 : 0)
            return true
        }
        #endif
        toggleFullScreen()
        return true
    }

    #if DEBUG
    private var dryRunFullscreen = false
    #endif

    private var isFullscreenToggleCoolingDown: Bool { Date().timeIntervalSince(lastFullscreenToggle) <= 0.9 }

    func toggleFullScreen() {
        // 全屏切换要走一次 Space 动画（约 0.7 秒）；动画期间的重复请求（菜单快捷键、按键监视器、双击、按钮可能同时触发）一律忽略，
        // 否则会在转场中途又被翻回去，窗口和画面尺寸错乱。
        guard !isFullscreenToggleCoolingDown else { return }
        lastFullscreenToggle = Date()
        if !FlightRecorder.isRecording {
            FlightRecorder.begin(fullscreenContext())
        }
        FlightRecorder.log("toggleFullScreen 入口 isVideoFullscreen=\(isVideoFullscreen)")
        guard let window = fullscreenWindow ?? videoSurface.window ?? NSApp.mainWindow else { return }
        if isVideoFullscreen {
            if videoFullscreenChangedWindowMode, windowFrameBeforeAnimation != nil, canAnimateFullscreen(in: window),
               prepareTransition(for: window, backdrop: window.screen?.frame ?? window.frame) {
                let token = transitionToken
                transition.whenReady { [weak self, weak window] in
                    guard let self, let window, self.transitionToken == token else { return }
                    // 黑底要先上屏再请求退出：系统一开始退出就切回桌面，晚了画面上下会露出桌面。
                    self.transition.setBackdrop(opacity: 1)
                    self.after(0.02, token, window) { $1.toggleFullScreen(nil) }
                }
            } else if videoFullscreenChangedWindowMode {
                window.toggleFullScreen(nil)
            } else {
                finishVideoFullscreen(in: window)
            }
        } else {
            fullscreenWindow = window
            toolbarWasVisibleBeforeVideoFullscreen = window.toolbar?.isVisible
            let windowWasAlreadyFullscreen = window.styleMask.contains(.fullScreen)
            // 默认走"窗口内全屏"（见 `Self.usesNativeFullscreen` 的说明）：只把窗口铺满屏幕可用区域，不进系统全屏 Space。
            let useNative = Self.usesNativeFullscreen && !windowWasAlreadyFullscreen
            videoFullscreenChangedWindowMode = useNative
            window.collectionBehavior.insert(.fullScreenPrimary)
            if useNative, canAnimateFullscreen(in: window),
               prepareTransition(for: window, backdrop: window.screen?.frame ?? window.frame,
                                 cornerRadius: Self.playerCornerRadius) {
                // 状态等动画开始、主窗口隐藏之后再切换，见 `startFullscreenAnimation`。
                windowFrameBeforeAnimation = window.frame
                // 退出时直接用它当落点，不必等页面排完版。
                videoAreaBeforeFullscreen = window.convertToScreen(videoSurface.convert(videoSurface.bounds, to: nil))
                pendingAnimatedEnter = true
                transition.whenReady { [weak window] in window?.toggleFullScreen(nil) }
                return
            }
            windowFrameBeforeAnimation = nil
            FlightRecorder.log("隐藏工具栏")
            window.toolbar?.isVisible = false
            FlightRecorder.log("置 isVideoFullscreen = true（侧栏收起、画面铺满由此触发）")
            isVideoFullscreen = true
            FlightRecorder.log("isVideoFullscreen 已置位，请求系统全屏 alreadyFS=\(windowWasAlreadyFullscreen)")
            if !useNative, !windowWasAlreadyFullscreen {
                frameBeforeWindowedFullscreen = window.frame
                if let area = (window.screen ?? NSScreen.main)?.visibleFrame {
                    window.setFrame(area, display: true, animate: false)
                }
            }
            guard useNative else { return }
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

    // MARK: 全屏过渡动画

    /// `defaults write life.vae.Swiftlili AnimatedFullscreen -bool NO` 改回系统动画。
    private func canAnimateFullscreen(in window: NSWindow) -> Bool {
        (UserDefaults.standard.object(forKey: "AnimatedFullscreen") as? Bool ?? true)
            && hasStartedPlayback && !isPiPActive && videoPictureAspect > 0
            && videoSurface.window === window && !videoSurface.bounds.isEmpty && window.screen != nil
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func prepareTransition(for window: NSWindow, backdrop: CGRect, cornerRadius: CGFloat = 0) -> Bool {
        guard let screen = window.screen, let videoRect = screenRect(ofVideoIn: videoSurface),
              let mirror = Self.core.makeMirror() else { return false }
        flight.cancel()
        // 上一次过渡还没收尾就反向时，画布要照着它的安排摆好才能起飞，所以排在撤掉它之前。
        let danmaku = makeDanmakuFlight(entering: !isVideoFullscreen)
        let special = makeSpecialDanmakuFlight(entering: !isVideoFullscreen)
        let canvas: NSView? = danmakuCanvas ?? specialDanmakuView
        armTransitionWatchdog(window)
        transition.prepare(mirror, on: screen, videoRect: videoRect, backdropRect: backdrop,
                           cornerRadius: cornerRadius, danmaku: danmaku, specialDanmaku: special,
                           danmakuRect: canvas.map { window.convertToScreen($0.convert($0.bounds, to: nil)) } ?? .zero)
        return true
    }

    /// 带刘海的屏幕，全屏窗口在刘海下面。
    private static func fullscreenFrame(on screen: NSScreen) -> CGRect {
        var frame = screen.frame
        frame.size.height -= screen.safeAreaInsets.top
        return frame
    }

    /// 弹幕跟着全屏过渡一起飞。`defaults write life.vae.Swiftlili FullscreenCarriesDanmaku -bool NO` 可关掉。
    private static var carriesDanmaku: Bool { UserDefaults.standard.object(forKey: "FullscreenCarriesDanmaku") as? Bool ?? true }

    /// 让屏幕上的弹幕跟着画面一起放大 / 缩回。
    private func makeDanmakuFlight(entering: Bool) -> DanmakuFlight? {
        guard Self.carriesDanmaku, Self.showsDanmakuInFullscreen,
              let canvas = danmakuCanvas, let screen = canvas.window?.screen else { return nil }
        let size = entering ? Self.fullscreenFrame(on: screen).size : videoAreaBeforeFullscreen.size
        guard let flight = canvas.makeFlight(toFullscreen: entering, size: size) else { return nil }
        FlightRecorder.log("过渡动画：弹幕 \(flight.summary)")
        return flight
    }

    private func makeSpecialDanmakuFlight(entering: Bool) -> SpecialDanmakuFlight? {
        guard Self.carriesDanmaku, Self.showsDanmakuInFullscreen,
              let view = specialDanmakuView, let screen = view.window?.screen else { return nil }
        let size = entering ? Self.fullscreenFrame(on: screen).size : videoAreaBeforeFullscreen.size
        guard let flight = view.makeFlight(to: size) else { return nil }
        FlightRecorder.log("过渡动画：高级弹幕 \(flight.count) 条")
        return flight
    }

    #if DEBUG
    /// 走一遍进 / 出全屏的整段动画，只是不请求系统全屏（不切换桌面空间）：检查弹幕起飞、落地接不接得上。
    func debugTransition(duration: TimeInterval) {
        guard let window = fullscreenWindow ?? videoSurface.window, let screen = window.screen, canAnimateFullscreen(in: window) else { return }
        let entering = !isVideoFullscreen
        guard prepareTransition(for: window, backdrop: screen.frame, cornerRadius: entering ? Self.playerCornerRadius : 0) else { return }
        if entering {
            fullscreenWindow = window
            toolbarWasVisibleBeforeVideoFullscreen = window.toolbar?.isVisible
            videoFullscreenChangedWindowMode = true
            windowFrameBeforeAnimation = window.frame
            videoAreaBeforeFullscreen = window.convertToScreen(videoSurface.convert(videoSurface.bounds, to: nil))
            pendingAnimatedEnter = true
        }
        transition.whenReady { [weak self, weak window] in
            guard let self, let window else { return }
            self.startFullscreenAnimation(in: window, entering: entering, duration: duration)
        }
    }
    #endif

    /// 系统问全屏动画要动哪些窗口；返回 nil 走系统默认动画。
    func fullscreenAnimationWindows(for window: NSWindow, entering: Bool) -> [NSWindow]? {
        guard window === fullscreenWindow else { return nil }
        if entering {
            guard pendingAnimatedEnter else { return nil }
        } else if !transition.isActive {
            // 系统发起的退出（绿色按钮、⌃⌘F）。
            guard isVideoFullscreen, videoFullscreenChangedWindowMode, windowFrameBeforeAnimation != nil,
                  canAnimateFullscreen(in: window),
                  prepareTransition(for: window, backdrop: window.screen?.frame ?? window.frame) else { return nil }
        }
        return transition.window.map { [window, $0] }
    }

    func startFullscreenAnimation(in window: NSWindow, entering: Bool, duration: TimeInterval) {
        guard transition.isActive, let screen = window.screen, let before = windowFrameBeforeAnimation else { return }
        let token = transitionToken
        if entering {
            let final = Self.fullscreenFrame(on: screen)
            // 一段连续的动作：整屏像关灯一样暗下来，暗到一半画面就开始放大。
            // 主窗口等全黑之后才改尺寸、排版，那时画面正在快速移动。
            let dim = 0.2, lead = 0.1, zoom = duration - 0.06
            transition.setBackdrop(opacity: 1, duration: dim)
            transition.animate(videoRect: Self.fit(videoPictureAspect, in: final), danmakuRect: final, backdropRect: screen.frame,
                               cornerRadius: 0, duration: zoom, delay: lead)
            CATransaction.flush()
            after(dim, token, window) { controller, window in
                window.alphaValue = 0
                window.toolbar?.isVisible = false
                controller.pendingAnimatedEnter = false
                controller.isVideoFullscreen = true
                window.setFrame(final, display: true)
                controller.after(lead + zoom - dim + 0.02, token, window) { $0.finishTransition($1) }
            }
        } else {
            transition.whenReady(presented: false) { [weak self, weak window] in
                guard let self, let window, self.transitionToken == token else { return }
                self.transition.setBackdrop(opacity: 1)
                self.after(0.016, token, window) { controller, window in      // 黑底先上屏，再藏主窗口
                    controller.shrinkIntoPage(window, backdrop: screen.frame, duration: duration, token: token)
                }
            }
        }
    }

    /// 进入的反向：画面先在黑底上缩回进全屏前的位置，快到位时「开灯」。主窗口在动画途中才改尺寸、排版：
    /// 动画已经单独交给系统，主线程再忙也不会停在原地或被跳过；排版过程一直盖在黑底后面。
    private func shrinkIntoPage(_ window: NSWindow, backdrop: CGRect, duration: TimeInterval, token: Int) {
        guard let before = windowFrameBeforeAnimation else { return finishTransition(window) }
        window.alphaValue = 0
        let target = Self.fit(videoPictureAspect, in: videoAreaBeforeFullscreen)
        FlightRecorder.log("过渡动画：开始缩回")
        // 旧系统上页面排版要 0.4~0.7 秒，按系统时长缩回会先到位、黑屏干等：缩得慢一些，
        // 页面一排好就开灯，和缩回的后半段叠在一起、同时结束。
        let slow: Bool
        if #unavailable(macOS 26.0) { slow = true } else { slow = false }
        let shrink = slow ? max(duration - 0.06, 0.66) : duration - 0.06
        transition.animate(videoRect: target, danmakuRect: videoAreaBeforeFullscreen, backdropRect: backdrop,
                           cornerRadius: Self.playerCornerRadius, duration: shrink, timing: slow ? FullscreenTransition.evenTiming : nil)
        CATransaction.flush()
        let arrival = CACurrentMediaTime() + shrink
        // 新系统：灯在画面到位前 0.1 秒开始亮，用时 0.2 秒，和进入时的关灯对应。
        let lightsOn = slow ? CACurrentMediaTime() + 0.25 : arrival - 0.1
        after(0.03, token, window) { controller, window in
            controller.finishVideoFullscreen(in: window)
            window.styleMask.remove(.fullScreen)
            controller.needsToolbarReattach = true
            controller.reattachToolbarIfMissing(window)      // 要在排版和定位置之前装好
            // 旧系统排版慢：两侧栏要赶在改尺寸前恢复好（等发布者送达就晚了一轮，页面得排两遍，
            // macOS 12 实测亮灯晚约 0.3 秒，黑屏停住）。同一轮里做完，只在最终尺寸排一次。
            var redraw = true
            if #unavailable(macOS 26.0) {
                (window.delegate as? MainWindowController)?.videoFullscreenChanged(false)
                redraw = false
            }
            FlightRecorder.log("过渡动画：改窗口尺寸")
            window.setFrame(before, display: redraw)
            FlightRecorder.log("过渡动画：窗口尺寸已改")
            controller.after(0.02, token, window) { controller, window in
                controller.reattachToolbarIfMissing(window)
                window.contentView?.layoutSubtreeIfNeeded()
                FlightRecorder.log("过渡动画：页面已排版")
                window.alphaValue = 1
                // 慢机器上排版可能晚于预定时刻，那就排好了再亮。
                controller.after(max(lightsOn - CACurrentMediaTime(), 0), token, window) { controller, window in
                    let fade = slow ? max(arrival - CACurrentMediaTime(), 0.24) : 0.2
                    FlightRecorder.log("过渡动画：开灯 用时 \(Int(fade * 1000))ms")
                    controller.transition.setBackdrop(opacity: 0, duration: fade,
                                                      timing: slow ? FullscreenTransition.evenTiming : nil)
                    controller.after(fade, token, window) { $0.finishTransition($1) }
                }
            }
        }
    }

    /// 延后执行动画的下一步；期间过渡被结束或换了一次就作废。
    private func after(_ seconds: TimeInterval, _ token: Int, _ window: NSWindow,
                       _ action: @escaping @MainActor (PlaybackController, NSWindow) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self, weak window] in
            MainActor.assumeIsolated {
                guard let self, let window, self.transitionToken == token else { return }
                action(self, window)
            }
        }
    }

    /// 过渡动画里手动摘过全屏样式，工具栏可能留在系统的全屏容器里没回来，要重新装一次。
    /// 工具栏在不在看它有没有占地方：只有标题栏时约 28pt，带工具栏时 50pt 以上。
    private func reattachToolbarIfMissing(_ window: NSWindow) {
        guard needsToolbarReattach, !isVideoFullscreen, let toolbar = window.toolbar,
              !toolbar.isVisible || window.frame.height - window.contentLayoutRect.height < 40 else { return }
        window.toolbar = nil
        window.toolbar = toolbar
        toolbar.isVisible = true
    }

    /// 系统退出全屏彻底结束后调用：收尾时工具栏若又没了，补装。
    func restoreToolbarAfterAnimatedExit(_ window: NSWindow) {
        reattachToolbarIfMissing(window)
        if !transition.isActive { needsToolbarReattach = false }
    }

    /// 露出主窗口，撤掉过渡窗口。正常结束和中途失败都走这里。
    func finishTransition(_ window: NSWindow) {
        transitionToken += 1
        let token = transitionToken
        if pendingAnimatedEnter {
            // 系统没有走到动画：没进成全屏就撤销，进成了就直接切换状态。
            pendingAnimatedEnter = false
            if window.styleMask.contains(.fullScreen) {
                window.toolbar?.isVisible = false
                isVideoFullscreen = true
            } else {
                fullscreenWindow = nil
                videoFullscreenChangedWindowMode = false
            }
        }
        window.alphaValue = 1
        guard transition.isActive else { return }
        window.displayIfNeeded()
        revealWindow(window, token: token, waited: 0)
    }

    /// 新画布要等尺寸停稳才摆弹幕，摆好之前留着过渡窗口（里面的画面和弹幕照常在走），最多多等 0.6 秒。
    private func revealWindow(_ window: NSWindow, token: Int, waited: Double) {
        let unsettled = transition.danmaku != nil && danmakuCanvas?.isSettled == false
            || transition.specialDanmaku != nil && specialDanmakuView?.isSettled == false
        if unsettled, waited < 0.6 {
            after(0.02, token, window) { $0.revealWindow($1, token: token, waited: waited + 0.02) }
            return
        }
        FlightRecorder.log("过渡动画：露出主窗口，等弹幕 \(Int(waited * 1000))ms")
        // 主窗口的画面上屏之后先把过渡窗口变透明，晚点再撤：直接撤掉铺满屏幕的窗口，屏幕会暗一帧。
        after(0.06, token, window) { controller, window in
            controller.transition.hide()
            controller.after(0.06, token, window) { controller, _ in
                controller.transition.cancel()
                FlightRecorder.log("过渡动画：过渡窗口已撤")
            }
        }
    }

    /// 系统回调没来齐时的兜底：绝不能把主窗口留在透明状态。
    private func armTransitionWatchdog(_ window: NSWindow) {
        transitionToken += 1
        after(3, transitionToken, window) { $0.finishTransition($1) }
    }

    private func screenRect(ofVideoIn view: NSView) -> CGRect? {
        guard let window = view.window, view.bounds.width > 1, view.bounds.height > 1 else { return nil }
        return window.convertToScreen(view.convert(Self.fit(videoPictureAspect, in: view.bounds), to: nil))
    }

    private static func fit(_ aspect: CGFloat, in rect: CGRect) -> CGRect {
        guard rect.width > 0, rect.height > 0, aspect > 0 else { return rect }
        let size = rect.width / rect.height > aspect
            ? CGSize(width: rect.height * aspect, height: rect.height)
            : CGSize(width: rect.width, height: rect.width / aspect)
        return CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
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
        if let frame = frameBeforeWindowedFullscreen, let window, !window.styleMask.contains(.fullScreen) {
            window.setFrame(frame, display: true, animate: false)
        }
        frameBeforeWindowedFullscreen = nil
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

    /// 所有还活着的画布宿主（弱引用）。页面切换时新旧页面的宿主会同时存在一小会儿，
    /// 画布若恰好被即将销毁的那个宿主抢走，就会"有声音、能点、画面全黑"——
    /// 宿主销毁时要把画布交给另一个还在窗口里的宿主（见 `releaseVideoHost`）。
    private let liveVideoHosts = NSMapTable<VideoHostView, NSNumber>(keyOptions: .weakMemory, valueOptions: .strongMemory)

    /// 宿主即将销毁：它若正持有画布，就转交给别的仍在窗口里、角色匹配的宿主。
    func releaseVideoHost(_ host: VideoHostView) {
        liveVideoHosts.removeObject(forKey: host)
        guard activeVideoHost === host || videoSurface.superview === host else { return }
        if flight.target === host { flight.cancel() }
        let candidates = (liveVideoHosts.keyEnumerator().allObjects as? [VideoHostView]) ?? []
        for other in candidates where other.window != nil && other.superview != nil {
            let raw = liveVideoHosts.object(forKey: other)?.intValue ?? 0
            guard let role = VideoHostRole(rawValue: raw), shouldActivateVideoHost(role: role) else { continue }
            PlayerLog.write("[画布] 宿主销毁，画布转交给仍在窗口里的宿主")
            mountVideoSurface(in: other, role: role)
            return
        }
        PlayerLog.write("[画布] 宿主销毁，没有可转交的宿主")
    }

    @discardableResult
    func mountVideoSurface(in host: VideoHostView, role: VideoHostRole) -> Int {
        liveVideoHosts.setObject(NSNumber(value: role.rawValue), forKey: host)
        if activeVideoHost === host, videoSurface.superview === host || flight.target === host {
            return videoHostGeneration
        }
        let flies = willFly(to: role)
        videoHostGeneration += 1
        let generation = videoHostGeneration
        activeVideoHost = host
        PlayerLog.write("[画布] 挂载到新宿主 gen=\(generation) role=\(role) 宿主frame=\(Int(host.frame.width))x\(Int(host.frame.height)) 之前挂在窗口=\(videoSurface.window != nil)")
        activeVideoRole = role
        if flies, flight.begin(videoSurface, to: host, aspect: videoPictureAspect, completion: { [weak self, weak host] in
            guard let self, let host, self.activeVideoHost === host else { return }
            self.videoSurface.removeFromSuperview()
            host.install(self.videoSurface)
        }) { return generation }
        flight.cancel()
        videoSurface.removeFromSuperview()
        host.install(videoSurface)
        // 已经按「会飞」藏起来的控件要放出来。
        flight.phase.send(.idle)
        return generation
    }

    private var videoPictureAspect: CGFloat {
        let size = Self.core.videoSize
        return size.width > 0 && size.height > 0 ? size.width / size.height : 0
    }

    /// 画面挂到这个角色时要不要飞过去：只在视频页 / 直播间和小窗之间，而且播的就是这一页的内容。
    func willFly(to role: VideoHostRole) -> Bool {
        guard let from = activeVideoRole, (from == .detail && role == .mini) || (from == .mini && role == .detail) else { return false }
        return hasStartedPlayback && !isVideoFullscreen && !isPiPActive && videoPictureAspect > 0
            && bvid != nil && bvid == pageMediaID && videoSurface.window?.isVisible == true
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    func ownsVideoHost(_ host: VideoHostView, generation: Int) -> Bool {
        videoHostGeneration == generation && activeVideoHost === host
            && (videoSurface.superview === host || flight.target === host)
    }

    func shouldActivateVideoHost(role: VideoHostRole) -> Bool {
        switch role {
        case .fullscreen: isVideoFullscreen
        case .detail, .mini: !isVideoFullscreen
        }
    }

    /// 取流要带的 HTTP 头。
    ///
    /// **Cookie 是必须的**：登录态下 B 站给的是高码率流，服务端会校验会话。
    /// 取流请求不会自动带系统的 Cookie —— 不显式带上就是 403。
    /// 只带 bilibili 域的 Cookie，避免把无关站点的凭据发给 CDN。
    private static func streamHeaders() -> [String: String] {
        // **只放 Cookie。**
        //
        // Referer / User-Agent 由 `AVPlayerCore` 统一设置；这里只提供 Cookie（B 站的会话 Cookie 值不含逗号）。
        var headers: [String: String] = [:]
        let cookies = (HTTPCookieStorage.shared.cookies ?? [])
            .filter { $0.domain.hasSuffix("bilibili.com") }
        if !cookies.isEmpty {
            let value = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            // 兜底：万一某个 Cookie 值里真有逗号，宁可整个不发 Cookie，
            // 也不能让它把列表切坏（Referer/UA 走专用选项，不影响取流）。
            if value.contains(",") {
                PlayerLog.write("[headers] Cookie 值含逗号，为安全起见不发送 Cookie")
            } else {
                headers["Cookie"] = value
            }
        }
        return headers
    }

    // MARK: - 状态与进度

    private func apply(coreState state: PlayerState) {
        switch state {
        case .idle:
            isPlaying = false
        case .loading:
            isLoadingVideo = true
            hasStartedPlayback = false; seekSettle = nil
        case .playing:
            // 跳转落地前播放器还会报旧的 .playing，别因此把 loading 收掉再重新出现（闪一下）。
            if seekSettle == nil { isLoadingVideo = false }
            isPlaying = true
            hasStartedPlayback = true
        case .paused:
            isPlaying = false
            hasStartedPlayback = true
            if seekSettle == nil { isLoadingVideo = false }
        case .buffering:
            // 缓冲中（含卡顿后的自动重新缓冲）：播放键跟着"用户有没有主动暂停"走，用户没暂停就一直显示播放中。
            isPlaying = !Self.core.isPaused
            // 缓冲也要有 loading（跳转/切清晰度/卡顿后重新缓冲），落地到 .playing/.paused 时收起。
            if hasStartedPlayback, !isLoadingVideo { videoLoadingMessage = "正在缓冲…" }
            isLoadingVideo = true
        case .ended:
            PlayerLog.write("[ended] 收到 ended 事件，当前 hasReachedEnd=\(hasReachedEnd) bvid=\(bvid ?? "-")")
            guard !hasReachedEnd else { return }
            hasReachedEnd = true
            isPlaying = false
            isLoadingVideo = false
            PlaybackTrace.log("ended bvid=\(bvid ?? "-") cid=\(cid.map(String.init) ?? "-") hasNext=\(!nextEpisodeTitle.isEmpty)")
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

    private var seekSettle: (target: Double, deadline: Date)?

    private func applyProgress(time: Double, duration total: Double) {
        if let settle = seekSettle {
            if abs(time - settle.target) < 2 || Date() > settle.deadline {
                seekSettle = nil
                if case .buffering = Self.core.state {} else if isLoadingVideo, hasStartedPlayback { isLoadingVideo = false }
            } else {
                if total > 0, abs(total - durationSeconds) > 0.5 { durationSeconds = total }
                return
            }
        }
        // 回退（seek 到更早的位置）要立刻发布；否则按最小间隔节流。
        if time < timeSeconds || abs(time - timeSeconds) >= Self.progressPublishInterval {
            timeSeconds = time
        }
        if total > 0, abs(total - durationSeconds) > 0.5 {
            durationSeconds = total
        }
        systemNowPlaying.update(progressOnly: true)
        if !hasStartedPlayback, time > 0 { hasStartedPlayback = true }
        if !reportsProgress, !hasReportedPlay, !isLive, time > 0, bvid != nil {
            hasReportedPlay = true
            report(playedTime: Int(time))
        }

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
            reportProgress()
        }
    }

    // MARK: - 进度持久化与上报

    var showsBlockingLoadingOverlay: Bool {
        isLoadingVideo && !hasStartedPlayback
    }

    private func reportProgress() {
        guard reportsProgress else { return }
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
        HistoryReports.send(endpoint)
    }
}


/// 临近结尾的"接下来播放"：标题、封面、剩余秒数。
struct UpNextInfo: Equatable {
    var title: String
    var cover: URL?
    var seconds: Int
}
