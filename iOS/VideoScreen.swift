import AVKit
import Combine
import SwiftUI
import SwiftliliKit

/// 视频页的数据：详情 + 取流 + 播放器。取流 / 本机 HLS 桥与 macOS 版是同一份代码（`SwiftliliKit`）。
@MainActor
final class VideoPageModel: ObservableObject {
    private(set) var bvid: String
    /// 从历史记录进入时的上次位置（秒）。
    private var resumeSeconds: Int?
    /// 番剧分集：非 nil 时页面显示番剧的「选集」，一集播完自动接下一集。
    @Published private(set) var seasonID: Int64?
    @Published var episodes: [BangumiEpisode] = []
    @Published private var season: BangumiSeason?
    /// 番剧分集的显示标题；普通稿件为 nil。
    var bangumiTitle: String? { season?.playbackTitle(bvid: bvid) }
    private var endObserver: NSObjectProtocol?
    /// 「接下来播放」的提示（最后 30 秒）；nil = 不显示。规则和 Mac 端一致。
    @Published private(set) var upNext: UpNextInfo?
    private var upNextObserver: AnyCancellable?
    private var upNextCancelled = false
    /// 一次播放结束只推进一次。
    private var hasAdvanced = false
    private var hasReachedEnd = false
    /// 页面在眼前时才自动跳到下一个。
    private var isPageVisible = true
    /// 续播（自动连播、手动点下一个）：不受「自动播放」开关影响。
    private var forcesPlay = false
    /// 正在就地换另一个视频：笔记本姿态的版面要留着。
    @Published private(set) var isSwitching = false
    private var switchTask: Task<Void, Never>?
    /// 每次取流加一：连着换几次时，只有最后一次能接手播放。
    private var playRequest = 0
    /// 就地换过视频后，详情回来前的标题等占位。
    @Published private(set) var switched: Video?
    @Published var detail: VideoDetailPayload?
    @Published var playback: PlaybackState?
    /// 全屏：页面其余内容让位，播放器铺满屏幕。
    @Published var isFullscreen = false
    /// 当前视频是竖屏视频（宽 < 高）：不自动全屏，手动全屏也不旋转。
    private(set) var isPortraitVideo = false
    private var shouldResume = false
    private var reporter: PlaybackReporter?
    @Published var pageIndex = 0
    /// 画面宽高比：按视频本身的比例排版，4:3 的老视频就不会左右留黑边。
    @Published var aspectRatio: CGFloat = 16 / 9
    /// 画面区比例的可用范围：竖屏视频按 1:1 摆。
    private static func clampedAspect(_ value: CGFloat) -> CGFloat { min(max(value, 1.0), 2.4) }
    let danmaku = DanmakuSession()
    @Published var comments = MobileCommentsModel()
    enum SideTab: Hashable { case related, comments }
    @Published var sideTab: SideTab = .related
    @Published var related: [Video] = []
    @Published var isLoadingRelated = false
    @Published var relatedFailed = false
    @Published var errorMessage: String? { didSet { if errorMessage == nil { isRegionLocked = false } } }
    /// 当前地区没有版权：只说明原因，不给重试。
    private(set) var isRegionLocked = false
    @Published var isPreparing = false
    struct QualityOption: Identifiable, Hashable { let qn: Int; let title: String; var id: Int { qn } }
    /// 这个视频真正能选的清晰度（取流结果里确实有对应视频流的档位）。
    @Published private(set) var qualities: [QualityOption] = []
    @Published private(set) var currentQuality = 0
    /// 听视频模式：只拉音频流，画面换成封面，可后台播放。
    @Published private(set) var isAudioOnly = false
    private var rateBeforeAudio: Float?
    private var qualityOverride: Int?
    @Published private(set) var isLiked = false
    @Published private(set) var isFavorited = false
    @Published private(set) var userCoinCount = 0
    @Published private(set) var likeCount = 0
    @Published private(set) var coinCount = 0
    @Published private(set) var favoriteCount = 0
    var seasonType: Int? { season?.type }
    @Published private(set) var shareCount = 0
    @Published var isPerformingAction = false
    /// UP 主一行：粉丝数和关注状态（nil = 还没查到 / 未登录）。
    @Published private(set) var ownerFollowers: Int?
    @Published private(set) var ownerFollowing: Bool?
    @Published private(set) var isUpdatingFollow = false
    private var ownerMID: Int64?
    private var statusObserver: AnyCancellable?

    init(bvid: String, resumeSeconds: Int? = nil, seasonID: Int64? = nil, aspect: Double? = nil) {
        if let aspect { aspectRatio = Self.clampedAspect(CGFloat(aspect)) }
        self.bvid = bvid
        self.resumeSeconds = resumeSeconds
        self.seasonID = seasonID
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-debugCommentsTab") { sideTab = .comments }
        #endif
    }

    func load() async {
        // 切到别的标签再回来：详情还在、播放器没了（或没起来）→ 只需要重新取流，不用重新拉详情。
        if detail != nil {
            if playback == nil, !isPreparing { await play(pageIndex: pageIndex) }
            return
        }
        do {
            let response = try await APIClient.shared.send(VideoDetailEndpoint(bvid: bvid))
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            try Task.checkCancellation()
            // 历史等入口只给了 bvid：稿件是番剧分集时按番剧打开。
            if seasonID == nil, let episode = data.bangumiEpisodeID,
               let season = try? await APIClient.shared.send(BangumiSeasonEndpoint(episodeID: episode)).result {
                self.season = season
                episodes = season.episodes
                seasonID = season.seasonID
            }
            // 从番剧页进来的：同样在页面成型前拿到番剧名和选集，标题不会先显示稿件编号。
            if let seasonID, season == nil,
               let found = try? await APIClient.shared.send(BangumiSeasonEndpoint(seasonID: seasonID)).result {
                season = found
                episodes = found.episodes
            }
            // 放在番剧判断之后：页面一次成型，评论区不会被重建、请求不会中途取消。
            guard data.bvid == bvid else { return }
            detail = data
            likeCount = data.stat.like
            coinCount = data.stat.coin
            favoriteCount = data.stat.favorite
            shareCount = data.stat.share
            Task { await loadInteractionState() }
            if seasonID == nil { Task { await loadRelated() } }
            // 分 P 视频回到上次看的那一 P。
            var start: Double?
            if MobileSettings.shared.rememberProgress, let first = data.pages.first,
               let point = await HistoryReports.resumePoint(aid: data.aid, bvid: bvid, cid: first.cid),
               let index = data.pages.firstIndex(where: { $0.cid == point.cid }),
               HistoryReports.shouldResume(seconds: point.seconds, duration: data.pages[index].duration) {
                pageIndex = index
                start = point.seconds
            }
            #if DEBUG
            // 调试：`-debugPage 序号`（从 1 起）直接打开这一 P。
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-debugPage"), args.indices.contains(i + 1), let page = Int(args[i + 1]),
               data.pages.indices.contains(page - 1) { pageIndex = page - 1; start = nil }
            #endif
            await play(pageIndex: pageIndex, resumeAt: start)
        } catch is CancellationError {
            // 切标签 / 离开页面会取消正在进行的取流：不是错误，回来时 `load()` 会重新开始。
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            let error = await BangumiRegion.explain(error, bvid: bvid, seasonID: seasonID)
            isRegionLocked = APIError.isRegionLocked(error)
            errorMessage = error.localizedDescription
        }
    }

    func loadOwner(signedIn: Bool) async {
        guard let mid = detail?.owner.mid else { return }
        if ownerMID != mid { ownerMID = mid; ownerFollowers = nil; ownerFollowing = nil }
        if !signedIn { ownerFollowing = nil }
        if let r = try? await APIClient.shared.send(UserStatEndpoint(mid: mid)), r.code == 0, ownerMID == mid {
            ownerFollowers = r.data?.follower
        }
        if signedIn, let r = try? await APIClient.shared.send(UserRelationEndpoint(mid: mid)), r.code == 0, ownerMID == mid {
            ownerFollowing = r.data?.isFollowing
        }
    }

    /// 返回 nil = 成功；否则是错误提示。
    func setFollowing(_ follow: Bool) async -> String? {
        guard let mid = ownerMID, !isUpdatingFollow else { return nil }
        isUpdatingFollow = true
        defer { isUpdatingFollow = false }
        let error = await FollowService.set(mid: mid, follow: follow)
        if error == nil, ownerMID == mid {
            ownerFollowing = follow
            ownerFollowers = ownerFollowers.map { max(0, $0 + (follow ? 1 : -1)) }
        }
        return error
    }

    func retryLoad() async {
        errorMessage = nil
        await load()
    }

    func loadRelated() async {
        guard !isLoadingRelated else { return }
        isLoadingRelated = true; relatedFailed = false
        defer { isLoadingRelated = false }
        do {
            let response = try await APIClient.shared.send(RelatedVideosEndpoint(bvid: bvid))
            guard response.code == 0 else { throw APIError.server(code: response.code, message: response.message) }
            related = response.data.map(Video.init)
        } catch is CancellationError {
        } catch { relatedFailed = true }
    }

    /// 播放中换清晰度：重新取流，回到刚才的位置、保持播放状态和倍速。
    func changeQuality(_ qn: Int) async {
        guard qn != currentQuality, !isPreparing, let playback else { return }
        qualityOverride = qn
        MobileSettings.shared.defaultQuality = CodecSelector.defaultQuality(afterPicking: qn)
        await switchStream(from: playback, rate: playback.rate)
    }

    /// 听视频 ⇄ 看视频：重新取流（听视频只拉音频），位置、播放状态、倍速不变。
    func setAudioOnly(_ on: Bool) async {
        guard on != isAudioOnly, !isPreparing, let playback else { return }
        // 听视频没有倍速入口：进入时回到 1×（记住原倍速），回到看视频时恢复，免得停在一个看不见也改不了的倍速上。
        let rate: Float
        if on { rateBeforeAudio = playback.rate; rate = 1 } else { rate = rateBeforeAudio ?? playback.rate; rateBeforeAudio = nil }
        if on { playback.isFullscreen = false }       // 听视频没有全屏
        isAudioOnly = on
        await switchStream(from: playback, rate: rate)
    }

    /// 记下操作那一刻的进度并定格旧画面，新流就绪后从同一位置接上。
    private func switchStream(from old: PlaybackState, rate: Float) async {
        let time = old.position, wasPlaying = old.isPlaying
        old.pause()
        await play(pageIndex: pageIndex, resumeAt: time, keepPlaying: wasPlaying, rate: rate)
        // 没换成：旧画面还在，接着放。
        if playback === old, wasPlaying, !old.isPlaying { old.togglePlay() }
    }

    private static func size(of stream: DASHStream) -> (Int, Int)? {
        guard let width = stream.width, let height = stream.height, width > 0, height > 0 else { return nil }
        return (width, height)
    }

    func play(pageIndex index: Int, resumeAt: Double? = nil, keepPlaying: Bool? = nil, rate keepRate: Float? = nil) async {
        guard let detail, detail.pages.indices.contains(index) else { return }
        playRequest += 1
        let request = playRequest
        pageIndex = index
        upNext = nil; hasReachedEnd = false
        if let notice = detail.chargeNotice { errorMessage = notice; return }
        isPreparing = true; errorMessage = nil
        defer { if request == playRequest { isPreparing = false } }
        watchForegroundRecovery()
        do {
            let cid = detail.pages[index].cid, aid = detail.aid, bvid = bvid
            // 外挂字幕和取流并行取；听视频模式不需要。
            let subtitleTask = isAudioOnly ? nil : Task { await SubtitleService.load(aid: detail.aid, bvid: bvid, cid: cid) }
            // 续播位置也和取流并行查。
            let resumeTask = resumeAt == nil && MobileSettings.shared.rememberProgress
                ? Task { await HistoryReports.resumePoint(aid: aid, bvid: bvid, cid: cid) } : nil
            let streams = try await PlaybackService.shared.streamCandidates(bvid: bvid, cid: cid, quality: qualityOverride ?? MobileSettings.shared.defaultQuality)
            // 手动换集 / 换 P：看过一部分的接着看。
            var start = resumeAt
            if let point = await resumeTask?.value, point.cid == cid, HistoryReports.shouldResume(seconds: point.seconds, duration: detail.pages[index].duration) {
                start = point.seconds
            }
            guard request == playRequest else { return }
            // 换清晰度 / 换集：旧流没下完的分片作废，起播阶段不预取（开始播放后由播放器打开），别和新流抢带宽。
            LocalHLSBridge.shared.setPrefetchEnabled(false)
            LocalHLSBridge.shared.cancelAllPending()
            qualities = Self.qualityOptions(from: streams.payload)
            let chosen: DASHStream? = streams.videoStream
            // 实际播放的档位以选中的视频流为准：接口回报的 quality 可能不在可选列表里（如请求 4K 却只有 1080P），底栏会因此找不到名称。
            currentQuality = streams.videoStream.id
            if let stream = chosen,
               let w = stream.width, let h = stream.height, w > 0, h > 0 {
                aspectRatio = Self.clampedAspect(CGFloat(w) / CGFloat(h))
                #if DEBUG
                if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-debugAspect"), let v = Double(ProcessInfo.processInfo.arguments[i + 1]) { aspectRatio = CGFloat(v) }
                #endif
                isPortraitVideo = h > w
                if UIDevice.current.userInterfaceIdiom == .phone { OrientationPolicy.shared.setPortraitLocked(isPortraitVideo) }
            }
            let subtitles = await subtitleTask?.value ?? []
            // 节点不通或数据不完整时，桥会自己换备用节点。
            let master = isAudioOnly
                ? try await LocalHLSBridge.shared.prepareAudioOnly(audio: streams.audio, headers: Self.streamHeaders())
                : try await LocalHLSBridge.shared.prepare(video: streams.video, audio: streams.audio, headers: Self.streamHeaders(),
                                                         resolution: Self.size(of: streams.videoStream),
                                                         frameRate: streams.videoStream.frameRate.flatMap(Double.init),
                                                         subtitles: subtitles)
            guard request == playRequest else { return }
            let wasFullscreen = playback?.isFullscreen ?? isFullscreen
            let item = AVPlayerItem(asset: AVURLAsset(url: master))
            item.preferredForwardBufferDuration = 30      // 只往前缓冲约 30 秒，随播放往后推（默认策略会把低码率视频整个缓冲完）
            statusObserver = item.publisher(for: \.status).sink { [weak self] status in
                guard status == .failed else { return }
                Task { @MainActor in self?.errorMessage = item.error?.localizedDescription ?? "播放失败" }
            }
            playback?.pause()
            playback?.tearDown()
            if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
            endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handlePlaybackEnded() }
            }
            let next = AVPlayer(playerItem: item)
            let state = PlaybackState(player: next, fallbackDuration: TimeInterval(detail.pages[index].duration),
                                      samplesFrames: ![125, 126, 129].contains(currentQuality))
            playback = state
            state.setUpSubtitles(subtitles)
            // 章节不挡起播：拿到了再填进这一次的播放状态。
            Task { [weak state] in
                let chapters = await ChapterService.load(aid: aid, bvid: bvid, cid: cid)
                state?.chapters = chapters
                let commands = await CommandDanmakuService.load(aid: aid, cid: cid)
                state?.commandTarget = (aid, cid)
                state?.commands = commands
            }
            state.previewSource = (bvid, cid)
            upNextObserver = state.$currentTime.sink { [weak self, weak state] time in
                guard let self, let state else { return }
                self.updateUpNext(at: time, duration: state.duration)
            }
            state.fastStart = true          // 点播：快速起播（见 PlaybackState.fastStart）
            state.onFullscreenChange = { [weak self] fullscreen in self?.setFullscreen(fullscreen) }
            state.watchStream(live: false) { [weak self, weak state] in
                guard let self, let state, !self.isPreparing else { return }
                await self.play(pageIndex: self.pageIndex, resumeAt: max(state.currentTime, 0),
                                keepPlaying: true, rate: state.rate)
            }
            // 加载中已经横屏全屏、拿到流才知道是竖屏视频：退出来，按竖屏视频的布局放。
            if playback == nil, isFullscreen, isPortraitVideo { setFullscreen(false) }
            else if wasFullscreen || (wantsFullscreen && !isPortraitVideo) { state.isFullscreen = true }
            reporter?.stop()
            reporter = PlaybackReporter(aid: detail.aid, bvid: bvid, cid: cid, playback: state, reportsProgress: MobileSettings.shared.rememberProgress)
            // 账号里查不到时，用入口带来的位置（不到开头 / 结尾 5 秒才续播）。
            let saved = TimeInterval(resumeSeconds ?? 0)
            if let start { state.seek(to: start, precise: true) }
            else if MobileSettings.shared.rememberProgress, index == 0, saved > 5, saved < TimeInterval(detail.pages[index].duration) - 5 { state.seek(to: saved) }
            danmaku.start(bvid: bvid, cid: cid, duration: TimeInterval(detail.pages[index].duration), player: next)
            state.configureNowPlaying(title: bangumiTitle ?? detail.title, artist: detail.owner.name, artworkURL: URL(string: detail.pic.hasPrefix("//") ? "https:\(detail.pic)" : detail.pic.replacingOccurrences(of: "http://", with: "https://")))
            state.applyInitialRate(keepRate ?? Float(MobileSettings.shared.defaultSpeed))
            let autoplay = forcesPlay || MobileSettings.shared.autoplay
            forcesPlay = false
            if keepPlaying ?? autoplay { state.playAfterBuffering(seconds: MobileSettings.shared.bufferSeconds) }
        } catch is CancellationError {
            // 切标签 / 离开页面会取消正在进行的取流：不是错误，回来时 `load()` 会重新开始。
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            let error = await BangumiRegion.explain(error, bvid: bvid, seasonID: seasonID)
            guard request == playRequest else { return }
            isRegionLocked = APIError.isRegionLocked(error)
            errorMessage = error.localizedDescription
        }
    }

    private static func qualityOptions(from payload: PlayURLPayload) -> [QualityOption] {
        let present = Set(payload.dash.video.map(\.id))
        let names = Dictionary(zip(payload.acceptQuality, payload.acceptDescription), uniquingKeysWith: { a, _ in a })
        var list: [QualityOption] = []
        if let formats = payload.supportFormats, !formats.isEmpty {
            list = formats.map { QualityOption(qn: $0.quality, title: $0.newDescription ?? names[$0.quality] ?? "清晰度 \($0.quality)") }
        } else {
            list = zip(payload.acceptQuality, payload.acceptDescription).map { QualityOption(qn: $0.0, title: $0.1) }
        }
        list.removeAll { !CodecSelector.canPresent(quality: $0.qn) }
        let real = list.filter { present.contains($0.qn) }
        return real.isEmpty ? list : real
    }

    var currentEpisodeIndex: Int? { episodes.firstIndex { $0.bvid == bvid } }

    // MARK: 接下来播放

    /// 接下来播什么：番剧下一集 / 分 P / 合集的下一个 → 否则（非番剧）第一个相关推荐。
    private var upNextTarget: (title: String, cover: URL?, play: () -> Void)? {
        if seasonID != nil {
            guard let i = currentEpisodeIndex, episodes.indices.contains(i + 1) else { return nil }
            let episode = episodes[i + 1]
            let title = episode.showTitle.isEmpty ? "第\(episode.number)话 \(episode.longTitle)" : episode.showTitle
            return (title, nil, { [weak self] in self?.switchEpisode(episode) })
        }
        guard let detail, detail.pages.indices.contains(pageIndex) else { return nil }
        if let next = PlaybackPlaylist.make(from: detail, currentBVID: bvid)?
            .next(afterBVID: bvid, cid: detail.pages[pageIndex].cid) {
            return (next.title, nil, { [weak self] in self?.play(entry: next) })
        }
        guard let video = related.first(where: { $0.bvid != bvid }) else { return nil }
        return (video.title, video.thumbnailURL, { [weak self] in self?.switchVideo(to: video) })
    }

    /// 最后 30 秒弹出提示；取消后本集不再弹，也不再续播。
    private func updateUpNext(at time: Double, duration: Double) {
        guard isPageVisible else { return }
        let remaining = duration - time
        // 退出最后 30 秒的区间（拖回去、重新播放）就重新武装。
        if duration > 60, remaining > 31 { upNextCancelled = false; hasAdvanced = false; hasReachedEnd = false }
        var info: UpNextInfo?
        if duration > 60, !upNextCancelled, !hasReachedEnd, !MobileSettings.shared.pauseAfterEnd, MobileSettings.shared.showsUpNext,
           SleepTimer.shared.option != .endOfItem, time > 0,
           remaining > 0, remaining <= 30, let target = upNextTarget {
            info = UpNextInfo(title: target.title, cover: target.cover, seconds: Int(remaining.rounded(.up)))
        }
        if upNext != info { upNext = info }
    }

    private func handlePlaybackEnded() {
        hasReachedEnd = true
        upNext = nil
        guard !hasAdvanced else { return }
        hasAdvanced = true
        // 定时关闭选了「播完本集」：停在这里，用过就关。
        if SleepTimer.shared.option == .endOfItem { SleepTimer.shared.select(.off); return }
        guard isPageVisible, !upNextCancelled, !MobileSettings.shared.pauseAfterEnd else { return }
        // 正在写评论 / 弹幕时不换视频，换了就把写的东西丢了。
        guard !comments.isWriting, playback?.isComposing != true else { return }
        upNextTarget?.play()
    }

    func acceptUpNext() {
        guard let target = upNextTarget else { return }
        hasAdvanced = true
        // 点下去到真正换掉之间旧画面还在走，不压住的话提示会立刻又弹出来。
        upNextCancelled = true
        upNext = nil
        target.play()
    }

    func cancelUpNext() {
        upNextCancelled = true
        upNext = nil
    }

    /// 队列里的下一项：分 P 在本稿件里换，合集换到另一个稿件。
    private func play(entry: PlaylistEntry) {
        if entry.bvid == bvid {
            guard let index = detail?.pages.firstIndex(where: { $0.cid == entry.cid }) else { return }
            switchPage(to: index)
        } else {
            replaceVideo(bvid: entry.bvid, placeholder: Video(id: entry.bvid, title: entry.title, creator: detail?.owner.name ?? "",
                                                             views: "", published: "", duration: "", thumbnailURL: nil, ownerID: detail?.owner.mid),
                         keepsSeason: false)
        }
    }

    /// 换分 P：旧的马上停，画面转为加载中。
    func switchPage(to index: Int) {
        guard let detail, detail.pages.indices.contains(index) else { return }
        endPlayback()
        pageIndex = index
        switchTask = Task {
            await play(pageIndex: index)
            if !Task.isCancelled { isSwitching = false }
        }
    }

    /// 就地换内容前：结束正在播的，还没走完的取流作废。
    private func endPlayback() {
        switchTask?.cancel()
        playRequest += 1; isPreparing = false
        isSwitching = true
        forcesPlay = true
        reporter?.stop(); reporter = nil
        danmaku.stop()
        upNextObserver = nil; upNext = nil
        playback?.pause()
        playback?.tearDown()
        playback = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
        errorMessage = nil
    }

    /// 番剧选集：就地换集（同一个视频页，不再往导航栈里压新页面）。
    func switchEpisode(_ episode: BangumiEpisode) {
        guard episode.bvid != bvid else { return }
        replaceVideo(bvid: episode.bvid, placeholder: nil, keepsSeason: true)
    }

    /// 就地换成另一个视频（自动连播、笔记本姿态下屏的推荐）。
    func switchVideo(to video: Video) {
        guard video.bvid != bvid else { return }
        if let aspect = video.aspect { aspectRatio = Self.clampedAspect(CGFloat(aspect)) }
        replaceVideo(bvid: video.bvid, placeholder: video, keepsSeason: false)
    }

    private func replaceVideo(bvid newID: String, placeholder: Video?, keepsSeason: Bool) {
        endPlayback()
        bvid = newID
        switched = placeholder
        resumeSeconds = nil
        if !keepsSeason { seasonID = nil; season = nil; episodes = [] }
        detail = nil
        related = []
        pageIndex = 0
        comments = MobileCommentsModel()
        isLiked = false; isFavorited = false; userCoinCount = 0
        switchTask = Task {
            await load()
            if !Task.isCancelled { isSwitching = false }
        }
    }

    /// 离开页面（切标签、被盖住）：暂停并记住"刚才在播"，回来时自动接着播。
    func pause() {
        // 进全屏会让下面的页面触发 onDisappear：那不是离开页面，不能暂停。
        if playback?.isFullscreen != true { isPageVisible = false }
        guard let playback, !playback.isFullscreen else { return }
        reporter?.flush()
        shouldResume = playback.isPlaying
        playback.pause()
    }

    // MARK: iPhone 方向：横握自动全屏，竖握自动退出（iPad 不做）

    private var orientationObserver: NSObjectProtocol?
    private var wantsFullscreen = false

    func startOrientationTracking() {
        guard UIDevice.current.userInterfaceIdiom == .phone, orientationObserver == nil else { return }
        OrientationPolicy.shared.retainLandscape()
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        orientationObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyDeviceOrientation() }
        }
        applyDeviceOrientation()
    }

    func stopOrientationTracking() {
        guard let token = orientationObserver else { return }
        NotificationCenter.default.removeObserver(token)
        orientationObserver = nil
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
        OrientationPolicy.shared.setPortraitLocked(false)
        if OrientationPolicy.shared.releaseLandscape() { OrientationRequest.portrait() }
    }

    /// iPhone Duo 开合：合上后按直板 iPhone（横握自动全屏，全屏即横屏），展开后按 iPad（不强制方向、不自动全屏）。
    func screenSizeChanged() {
        guard orientationObserver != nil, DeviceLayout.isSmallPhone else { return }
        applyDeviceOrientation()
        // 在内屏进的全屏没有转过屏：合上后补上横屏。等根控制器按小屏更新完方向限制再请求。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.playback?.isFullscreen == true && !isPortraitVideo else { return }
            OrientationRequest.landscape()
        }
    }

    /// 直板 iPhone 的规则：界面是横的就全屏。只靠设备转动通知会漏掉"本来就横着"的情况
    /// （横着打开视频页、横着合上 iPhone Duo）。
    func matchInterfaceShape() {
        guard orientationObserver != nil, DeviceLayout.isSmallPhone && !isPortraitVideo && !isAudioOnly,
              let size = DeviceLayout.window?.bounds.size, size.width > size.height, !isFullscreen else { return }
        setAutoFullscreen(true)
    }

    private func applyDeviceOrientation() {
        guard DeviceLayout.isSmallPhone else { return }
        OrientationRequest.relaxIfSatisfied()
        switch UIDevice.current.orientation {
        case .landscapeLeft, .landscapeRight: setAutoFullscreen(true)
        // 只撤销"横握"带来的全屏：手动全屏时手机本来就是竖着的，晃一下不该退出。
        case .portrait: if heldLandscape { setAutoFullscreen(false) } else { wantsFullscreen = false }
        default: break      // 倒置 / 平放 / 未知：保持现状
        }
    }

    private var heldLandscape = false

    private func setAutoFullscreen(_ value: Bool) {
        wantsFullscreen = value
        // 竖屏视频：横握手机也不自动全屏（画面本来就是竖的，转过去只会缩成一条）。
        if isPortraitVideo, value { return }
        heldLandscape = value
        if let playback { if playback.isFullscreen != value { playback.isFullscreen = value } }
        // 播放器还没建好（加载中）：页面自己先进 / 出全屏，建好后在 `play` 里接过去。
        else if isFullscreen != value { setFullscreen(value) }
    }

    func exitLoadingFullscreen() { setAutoFullscreen(false) }

    private func setFullscreen(_ fullscreen: Bool) {
        // 正在写评论时转成了全屏：键盘一起收掉（草稿留着）。
        if fullscreen { dismissKeyboard() }
        if !DeviceLayout.isSmallPhone || isPortraitVideo {
            // 竖屏视频手动全屏不转屏：没有系统转屏动画，自己做"原位置 → 铺满"的布局动画。
            withAnimation(.easeInOut(duration: 0.35)) { isFullscreen = fullscreen }
        } else {
            // iPhone 进 / 出全屏会同时转屏：转屏本身就是系统给的动画，这里不能再叠一层布局动画，
            // 否则两层动画同时插值，画面会在旋转途中被拉扯变形。直接切到目标布局，让它随系统转屏一起转过去。
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { isFullscreen = fullscreen }
        }
        FullscreenCoordinator.shared.isFullscreen = fullscreen
        StatusBarStyleCenter.shared.setFullscreen(fullscreen)
        // 竖屏视频手动全屏：只放大画面、不转屏。
        if fullscreen { if !isPortraitVideo { OrientationRequest.landscape() } } else { OrientationRequest.portrait() }
    }

    private var activeObserver: NSObjectProtocol?

    /// 回到前台：App 被挂起一阵后，本机 HLS 监听可能已被系统回收，已装载的播放项再也取不到分片（画面黑、无法续播）。
    /// 发现监听失效或播放项已失败，就在当前位置重新装载，并保持原来的播放 / 暂停状态。
    private func watchForegroundRecovery() {
        guard activeObserver == nil else { return }
        activeObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.recoverIfNeeded() }
        }
    }

    private func recoverIfNeeded() async {
        guard let playback, !isPreparing else { return }
        let failed = playback.player.currentItem?.status == .failed
        let alive = await LocalHLSBridge.shared.isAlive()
        guard failed || !alive else { return }
        let wasPlaying = playback.isPlaying || shouldResume
        shouldResume = false
        await play(pageIndex: pageIndex, resumeAt: max(playback.currentTime, 0), keepPlaying: wasPlaying)
    }

    func resume() {
        isPageVisible = true
        // 从别的视频页返回：按本页视频重新设定是否锁竖屏。
        if UIDevice.current.userInterfaceIdiom == .phone, playback != nil { OrientationPolicy.shared.setPortraitLocked(isPortraitVideo) }
        guard shouldResume else { return }
        shouldResume = false
        playback?.play()
    }

    func stop() {
        isPageVisible = false
        switchTask?.cancel(); upNext = nil
        playRequest += 1; isPreparing = false
        reporter?.stop(); reporter = nil
        danmaku.stop()
        playback?.pause()
        if isFullscreen { setFullscreen(false) }
        stopOrientationTracking()
        playback?.tearDown()
        playback = nil
        shouldResume = false
    }

    // MARK: 互动（点赞 / 投币 / 收藏 / 一键三连）

    func loadInteractionState() async {
        guard let aid = detail?.aid else { return }
        guard let relation = try? await fetchRelation(aid: aid) else { return }
        apply(relation)
    }

    func toggleLike() async throws -> Bool {
        guard let aid = detail?.aid else { throw APIError.invalidResponse }
        let csrf = try await AuthService.shared.authenticatedCSRFToken()
        let relation = try await fetchRelation(aid: aid)
        let newValue = !relation.like
        let response = try await APIClient.shared.send(LikeVideoEndpoint(aid: aid, isLike: newValue, csrf: csrf))
        guard response.code == 0 else { throw APIError.server(code: response.code, message: response.message) }
        isLiked = newValue
        likeCount = max(0, likeCount + (newValue ? 1 : -1))
        return newValue
    }

    func addCoins(_ count: Int) async throws {
        guard count == 1 || count == 2 else { throw APIError.server(code: -1, message: "投币数量无效") }
        guard let aid = detail?.aid else { throw APIError.invalidResponse }
        let csrf = try await AuthService.shared.authenticatedCSRFToken()
        let response = try await APIClient.shared.send(CoinVideoEndpoint(aid: aid, count: count, csrf: csrf))
        guard response.code == 0 else { throw APIError.server(code: response.code, message: response.message) }
        userCoinCount += count
        coinCount += count
        if let relation = try? await fetchRelation(aid: aid) { apply(relation) }
    }

    /// 「收藏到」提交成功后：按钮状态和数量跟着改。
    func favoritesChanged(was: Bool, now: Bool) {
        isFavorited = now
        if was != now { favoriteCount = max(0, favoriteCount + (now ? 1 : -1)) }
    }

    /// 一键三连：只补齐未完成的（点赞 + 投币 2 枚/不足退 1 枚 + 收藏），三步互相独立。
    func tripleAction(user: AuthenticatedUser) async throws -> String {
        guard let aid = detail?.aid else { throw APIError.invalidResponse }
        let csrf = try await AuthService.shared.authenticatedCSRFToken()
        let relation = try? await fetchRelation(aid: aid)

        var liked = false
        var coined = false
        var favorited = false
        var errors: [String] = []

        if relation?.like != true {
            do {
                let response = try await APIClient.shared.send(LikeVideoEndpoint(aid: aid, isLike: true, csrf: csrf))
                guard response.code == 0 else { throw APIError.server(code: response.code, message: response.message) }
                isLiked = true
                likeCount += 1
                liked = true
            } catch {
                errors.append("点赞失败：\(error.localizedDescription)")
            }
        }

        if (relation?.coin ?? 0) == 0 {
            let balance = try? await APIClient.shared.send(CurrentUserEndpoint()).data?.money
            if let balance, balance <= 0 {
                errors.append("投币失败：硬币不足")
            } else {
                for attempt in [2, 1] {
                    if let balance, balance < Double(attempt) { continue }
                    do {
                        try await addCoins(attempt)
                        coined = true
                        break
                    } catch {
                        if attempt == 1 { errors.append("投币失败：\(error.localizedDescription)") }
                    }
                }
                if !coined, balance == nil {
                    errors.append("投币失败：无法确认硬币余额")
                }
            }
        }

        if relation?.favorite != true {
            do {
                try await FavoriteService.addToDefaultFolder(aid: aid, mid: user.id)
                isFavorited = true
                favoriteCount += 1
                favorited = true
            } catch {
                errors.append("收藏失败：\(error.localizedDescription)")
            }
        }

        if let latest = try? await fetchRelation(aid: aid) { apply(latest) }

        var parts: [String] = []
        if liked { parts.append("已点赞") }
        if coined { parts.append("已投币") }
        if favorited { parts.append("已收藏") }
        if parts.isEmpty, errors.isEmpty { return "已经三连过了" }
        var text = parts.joined(separator: "、")
        if !errors.isEmpty {
            text += text.isEmpty ? errors.joined(separator: "；") : "（\(errors.joined(separator: "；"))）"
        }
        return text
    }

    private func fetchRelation(aid: Int64) async throws -> VideoRelationPayload {
        let response = try await APIClient.shared.send(VideoRelationEndpoint(aid: aid))
        guard response.code == 0, let relation = response.data else {
            throw APIError.server(code: response.code, message: response.message)
        }
        return relation
    }

    private func apply(_ relation: VideoRelationPayload) {
        isLiked = relation.like
        isFavorited = relation.favorite
        userCoinCount = relation.coin
    }

    /// 取流要带会话 Cookie（登录态下是高码率流，服务端会校验）。只带 bilibili 域，且值里有逗号就不带。
    private static func streamHeaders() -> [String: String] {
        let cookies = (HTTPCookieStorage.shared.cookies ?? []).filter { $0.domain.hasSuffix("bilibili.com") }
        // CDN 要求 Referer / User-Agent（与 macOS 版 `AVPlayerCore` 一致），登录态下再带 Cookie。
        var headers = [
            "Referer": "https://www.bilibili.com/",
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
        ]
        let value = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        if !cookies.isEmpty, !value.contains(",") { headers["Cookie"] = value }
        return headers
    }
}

struct VideoScreen: View {
    let video: Video
    @StateObject private var model: VideoPageModel
    @EnvironmentObject private var session: SessionModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dismiss) private var dismiss
    @State private var sideBar = SafeInsets.hasSideStatusBar
    /// Duo 笔记本姿态时铰链占的区域。
    @State private var fold: CGRect?
    private var laptopFold: CGRect? { model.isAudioOnly ? nil : fold }
    /// 详情回来前的占位：就地换过视频就用换到的那个。
    private var shownVideo: Video { model.switched ?? video }

    init(video: Video) {
        self.video = video
        _model = StateObject(wrappedValue: VideoPageModel(bvid: video.bvid, resumeSeconds: video.resumeSeconds, seasonID: video.seasonID, aspect: video.aspect))
    }

    /// iPad 横屏：像 Mac 一样，推荐 / 评论放在右侧栏；其余（iPhone、iPad 竖屏）放在播放器下方。
    /// 按**可用尺寸**决定（layout.md：依据可用空间，而不是设备或方向）：够宽够高才放右栏，
    /// 否则右栏会把画面挤得很窄。iPad 右侧的标签栏不算在内。
    private static let sidePaneMinWidth: CGFloat = 900
    private static let columnMaxWidth: CGFloat = 820
    /// iPad：列表铺到屏幕右边缘（滚动条贴边），只有内容让开标签栏。Duo 由外层整体让开。
    private var listTrailing: CGFloat { UIDevice.current.userInterfaceIdiom == .pad ? safeRight : 0 }

    @State private var safeTop: CGFloat = 0
    /// 竖排时切换器已滚到画面下方：向下的微光会染在它和列表上，收掉。
    @State private var tabsRaised = false
    @Environment(\.openVideo) private var openVideo
    @State private var safeBottom: CGFloat = 0
    @State private var safeRight: CGFloat = 0
    @State private var showCoinDialog = false
    @State private var showsAllEpisodes = false
    /// 长按三连的蓄力进度（0…1）：点赞 / 投币 / 收藏三个按钮外的虚线圆环共用。
    @State private var tripleProgress: CGFloat = 0
    /// 蓄满闭合后的扩散淡出。
    @State private var tripleDone = false
    @State private var toastText: String?
    @State private var toastTask: Task<Void, Never>?

    /// 播放器、详情、右栏是**同一棵视图里的几层**，各自按"普通 / 全屏"两套矩形摆放：
    /// 进出全屏时只有矩形在变，播放器从原位置放大并位移到整个屏幕（系统相册 / 视频类 App 的做法），
    /// 而不是换一棵视图树。
    var body: some View {
        GeometryReader { geo in
            let full = model.isFullscreen
            let W = geo.size.width, H = geo.size.height
            // iPhone Duo 展开：左右对半分，分界正好落在折痕上。
            let duo = UIDevice.current.userInterfaceIdiom == .phone
            let usable = duo ? W : W - safeRight
            let side = min(W, H) >= 600 && usable >= Self.sidePaneMinWidth
            let paneW = side ? (duo ? W / 2 : min(420, max(340, usable * 0.32)) + safeRight) : 0
            // Duo：视频画面直接顶到上沿和右沿（听视频除外）。
            let bleed = SafeInsets.hasSideStatusBar && !model.isAudioOnly
            let top = full || bleed ? 0 : safeTop
            let right = full ? 0 : safeRight
            // iPad 竖着：画面在右侧竖栏上方就铺满宽度，会碰到才让开。
            let clearsBar = !duo && safeTop + (model.isAudioOnly ? min(600, H * 0.6) : W / max(model.aspectRatio, 0.1)) <= H - PadTabBar.columnHeight
            let pw = full ? W : (side ? W - paneW : (bleed || clearsBar ? W : W - right))
            // 听视频：唱机要放下机身和按键，手机上比方形略高（iPad 限制一个上限，免得把下面的内容挤没）。
            let audioSide = !DeviceLayout.isSmallPhone ? min(pw, min(600, H * 0.6)) : min(pw * 1.14, H * 0.56)
            let ph = full ? H : (model.isAudioOnly ? audioSide : pw / max(model.aspectRatio, 0.1))
            let belowH = max(0, H - top - ph)

            ZStack(alignment: .topLeading) {
                Color(.systemBackground)

                // 状态栏（刘海 / 灵动岛）那一条也涂黑：播放器顶在它的下沿。
                Color.black.frame(width: side ? pw : W, height: top + ph)

                // 微光：画面像光源一样向上（状态栏）和向下（标题区）晕开、逐渐消失。垫在详情下面（不给文字染色）、压在播放器下。
                if let playback = model.playback, !full, !model.isAudioOnly {
                    AmbientGlow(playback: playback, width: pw, top: top, playerHeight: ph,
                                showsSpill: side || model.seasonID != nil || !tabsRaised)
                }

                // 详情 / 评论：全屏时淡出。
                Group {
                    if side {
                        ScrollView { infoBlock.padding(16).frame(maxWidth: .infinity, alignment: .leading) }
                            .frame(width: pw, height: belowH)
                            .offset(y: top + ph)
                        // Duo 的状态栏在右侧，右栏顶部不留安全区；iPad 只让切换器让开状态栏，毛玻璃一直顶到屏幕顶。
                        (model.seasonID != nil ? AnyView(commentsOnly(bottomInset: safeBottom).padding(.top, duo ? 0 : safeTop))
                                               : AnyView(pagedTabs(topInset: duo ? 0 : safeTop)))
                        .padding(.trailing, duo ? right : 0)
                        // 内容（番剧的评论列表）自身高度可能超过 H：不钉住顶部的话会被居中、上下各溢出一截，标题和首条评论就顶出屏幕。
                        .frame(width: paneW, height: H, alignment: .top)
                        .clipped()
                        .background(Color(.secondarySystemGroupedBackground))
                        .offset(x: pw)
                    } else {
                        Group {
                            if model.seasonID != nil {
                                commentsOnly(bottomInset: SafeInsets.bottomBar + safeBottom,
                                             header: AnyView(infoBlock
                                                 .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
                                                 .frame(maxWidth: .infinity, alignment: .leading)))
                            } else {
                                stickyPagedTabs
                            }
                        }
                            .frame(width: duo ? W - right : W, height: belowH)
                            .offset(y: top + ph)
                    }
                }
                .opacity(full ? 0 : 1)
                .allowsHitTesting(!full)

                // 播放器：位置和大小随全屏变化（动画）。
                // 听视频：背景向上顶满到屏幕顶部（盖住状态栏那条黑），内容仍在状态栏下面。
                let audioFill = model.isAudioOnly && !full
                playerContent
                    .frame(width: pw, height: ph + (audioFill ? top : 0))
                    .clipped()
                    .offset(y: audioFill ? 0 : top)

                // 操作反馈浮层（点赞 / 投币 / 收藏 / 三连）：屏幕居中液态玻璃卡片。
                if let toastText {
                    Text(toastText)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 14)
                        .modifier(FloatingGlassRounded(cornerRadius: 16))
                        .padding(.horizontal, 32)
                        .frame(width: W, height: H, alignment: .center)
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .frame(width: W, height: H, alignment: .topLeading)
            // 看视频 ⇄ 听视频：区域高度（16:9 ⇄ 方形）走弹簧。放在下面那个 transaction 的内侧，不会被"iPhone 不加布局动画"清掉。
            .animation(PlayerHost.modeSpring, value: model.isAudioOnly)
            .transaction { t in if DeviceLayout.isSmallPhone && !model.isPortraitVideo { t.animation = nil } }
            .animation(!DeviceLayout.isSmallPhone || model.isPortraitVideo ? .easeInOut(duration: 0.35) : nil, value: full)
            .animation(.easeOut(duration: 0.2), value: model.aspectRatio)
            .animation(.easeInOut(duration: 0.2), value: toastText)
            .onAppear { refreshInsets() }
            .onChange(of: geo.size) { _ in refreshInsets(); model.matchInterfaceShape() }
            .onChange(of: min(geo.size.width, geo.size.height) >= 600) { _ in model.screenSizeChanged() }
            // 右栏是浅色底：Duo 的状态栏落在它上面，不能再用浅色状态栏文字。
            // 一直放着、只改颜色：按条件插入的话要等布局动画结束才移除，状态栏淡入时会是白字落在白底上。
            .background(LightStatusBar(light: !side || full))
            // 旋转时尺寸先变、安全区后变：安全区一变就重读，否则沿用旧值会错位。
            .background(SafeAreaObserver { refreshInsets() })
        }
        // 版面自己按安全区算（上面 `safeTop`），所以整体忽略系统安全区。
        .ignoresSafeArea()
        .confirmationDialog(
            model.userCoinCount > 0 ? "已投 \(model.userCoinCount) 枚硬币，继续投币" : "投币支持一下",
            isPresented: $showCoinDialog,
            titleVisibility: .visible
        ) {
            Button("投 1 枚硬币") {
                performAction { _ in
                    try await model.addCoins(1)
                    return "已投 1 枚硬币"
                }
            }
            Button("投 2 枚硬币") {
                performAction { _ in
                    try await model.addCoins(2)
                    return "已投 2 枚硬币"
                }
            }
            Button("取消", role: .cancel) {}
        }
        .toolbar(model.isFullscreen || laptopFold != nil ? .hidden : .automatic, for: .tabBar)
        .persistentSystemOverlays(model.isFullscreen ? .hidden : .automatic)
        .background(LaptopFoldReader(fold: $fold))
        .overlay {
            if let laptopFold, model.playback != nil || model.isSwitching {
                LaptopStage(playback: model.playback, danmaku: model.danmaku, fold: laptopFold,
                            title: model.bangumiTitle ?? model.detail?.title ?? shownVideo.title,
                            subtitle: model.detail.map { "\($0.owner.name) · \(Formatters.count($0.stat.view))播放" } ?? shownVideo.creator,
                            qualityMenu: qualityMenu,
                            upNext: AnyView(UpNextOverlay(model: model, sharesScreenWithControls: false)),
                            shelf: laptopShelf,
                            errorMessage: model.errorMessage) { model.stop(); dismiss() }
                    .background { LightStatusBar() }
            }
        }
        .sideControls($sideBar, isFullscreen: model.isFullscreen, isFolded: laptopFold != nil, playback: model.playback,
                      canFullscreen: !model.isAudioOnly) { model.stop(); dismiss() }
        .task { await model.load() }
        .task(id: "\(model.detail?.owner.mid ?? 0)-\(session.user?.id ?? 0)") { await model.loadOwner(signedIn: session.user != nil) }
        #if DEBUG
        .onAppear {
            // 调试：`-debugSwipeTab` —— 8 秒后用与滑动手势相同的入口切到评论，再 4 秒后切回。
            guard ProcessInfo.processInfo.arguments.contains("-debugSwipeTab") else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { model.sideTab = .comments }
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { model.sideTab = .related }
        }
        #endif
        .sheet(isPresented: $showsAllEpisodes) {
            EpisodeSheet(items: episodeItems, currentID: currentEpisodeID) { item in
                showsAllEpisodes = false
                selectEpisode(item)
            }
        }
        .onAppear { model.resume(); model.startOrientationTracking(); model.matchInterfaceShape() }
        .onDisappear { model.pause(); if !model.isFullscreen { model.stopOrientationTracking() } }
        .onSectionChange { if $0 { model.resume() } else { model.pause() } }
    }

    /// 笔记本姿态下屏底部：番剧放选集，其它放相关推荐。
    private var laptopShelf: AnyView {
        if model.seasonID != nil {
            return AnyView(EpisodeStrip(items: episodeItems, currentID: currentEpisodeID,
                                        onShowAll: { showsAllEpisodes = true }, onSelect: selectEpisode)
                .padding(.horizontal, 16))
        }
        return AnyView(LaptopRelated(videos: model.related, isLoading: model.related.isEmpty && !model.relatedFailed) { model.switchVideo(to: $0) })
    }

    private var infoBlock: some View {
        VStack(alignment: .leading, spacing: Self.infoSpacing) {
            titleBlock
            detailBlock
        }
    }

    private var detailBlock: some View {
        VStack(alignment: .leading, spacing: Self.infoSpacing) {
            authorBlock
            if !failedToOpen { actionBar }
            let items = episodeItems
            if !items.isEmpty {
                EpisodeStrip(items: items, currentID: currentEpisodeID, onShowAll: { showsAllEpisodes = true }, onSelect: selectEpisode)
            } else if model.seasonID != nil, isPending {
                EpisodeStripSkeleton()
            }
        }
    }

    private var shareURL: URL {
        URL(string: "https://www.bilibili.com/video/\(model.bvid)")!
    }

    /// 四个等宽的格子，数字只占一行、放不下就缩小：不会换行，也挤不到旁边。长按点赞是一键三连。
    private var actionBar: some View {
        HStack(spacing: 0) {
            LikeTripleButton(
                isLiked: model.isLiked,
                countText: model.likeCount > 0 ? Formatters.count(model.likeCount) : "点赞",
                isDisabled: model.isPerformingAction || model.detail == nil,
                progress: $tripleProgress,
                done: $tripleDone,
                onTap: {
                    performAction { _ in
                        let liked = try await model.toggleLike()
                        return liked ? "已点赞" : "已取消点赞"
                    }
                },
                onTriple: {
                    performAction { user in
                        try await model.tripleAction(user: user)
                    }
                }
            )

            actionItem(
                asset: model.userCoinCount > 0 ? "IconActionCoinFill" : "IconActionCoin",
                ring: tripleProgress,
                ringDone: tripleDone,
                label: model.coinCount > 0 ? Formatters.count(model.coinCount) : "投币",
                name: "投币",
                active: model.userCoinCount > 0
            ) {
                guard session.user != nil else {
                    showToast("请先登录后再投币")
                    return
                }
                showCoinDialog = true
            }

            actionItem(
                asset: model.isFavorited ? "IconActionFavoriteFill" : "IconActionFavorite",
                ring: tripleProgress,
                ringDone: tripleDone,
                label: model.favoriteCount > 0 ? Formatters.count(model.favoriteCount) : "收藏",
                name: "收藏",
                active: model.isFavorited
            ) {
                guard session.user != nil else {
                    showToast("请先登录后再收藏")
                    return
                }
                FavoriteSheets.pick(bvid: model.bvid, aid: model.detail?.aid) { was, now in
                    model.favoritesChanged(was: was, now: now)
                }
            }

            ShareLink(
                item: shareURL,
                subject: Text(model.bangumiTitle ?? model.detail?.title ?? shownVideo.title),
                message: Text(model.bangumiTitle ?? model.detail?.title ?? shownVideo.title)
            ) {
                ActionLabel(asset: "IconActionShare", text: model.shareCount > 0 ? Formatters.count(model.shareCount) : "转发")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("转发")
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .disabled(model.detail == nil)
    }

    private func actionItem(asset: String, ring: CGFloat, ringDone: Bool, label: String, name: String, active: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ActionLabel(asset: asset, text: label, ring: ring, ringDone: ringDone)
                .foregroundStyle(active ? Color("AccentColor") : .secondary)
        }
        .buttonStyle(.plain)
        .disabled(model.isPerformingAction)
        .accessibilityLabel("\(name)，\(label)")
    }

    private func performAction(_ work: @escaping (AuthenticatedUser) async throws -> String) {
        guard let user = session.user else {
            showToast("请先登录后再操作")
            return
        }
        guard !model.isPerformingAction else { return }
        model.isPerformingAction = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task {
            defer { model.isPerformingAction = false }
            do {
                let message = try await work(user)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                showToast(message)
            } catch {
                showToast(error.localizedDescription)
            }
        }
    }

    private func showToast(_ text: String) {
        toastTask?.cancel()
        toastText = text
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            if !Task.isCancelled { toastText = nil }
        }
    }

    private var commentsTitle: String {
        let count = model.detail?.stat.reply ?? 0
        return count > 0 ? "评论 \(Formatters.count(count))" : "评论"
    }

    private var tabIndex: Binding<Int> {
        Binding(get: { model.sideTab == .related ? 0 : 1 },
                set: { model.sideTab = $0 == 0 ? .related : .comments })
    }

    /// 番剧没有相关推荐：只显示评论。
    /// 详情都没拿到（地区没有版权、视频不存在……）：下面没有内容可放。
    private var failedToOpen: Bool { model.detail == nil && model.errorMessage != nil }

    /// `header` 是评论上面跟着一起滚动的内容（窄屏时的标题、UP 主、选集）。
    private func commentsOnly(bottomInset: CGFloat, header: AnyView? = nil) -> some View {
        commentsList(bottomInset: bottomInset, header: AnyView(VStack(alignment: .leading, spacing: 10) {
            header
            Text(commentsTitle).font(.headline).padding(.horizontal, 16).padding(.top, 8)
        }.padding(.bottom, 10).frame(maxWidth: .infinity, alignment: .leading)))
    }

    private func commentsList(contentTop: CGFloat = 0, bottomInset: CGFloat, header: AnyView? = nil) -> some View {
        CommentsList(model: model.comments, subject: model.detail.map { .video(aid: $0.aid) }, currentUserID: session.user?.id,
                     isUnavailable: failedToOpen, header: header, contentTop: contentTop, bottomInset: bottomInset,
                     trailingInset: listTrailing, maxWidth: Self.columnMaxWidth)
            // 换集会换一个评论模型，列表跟着重建。
            .id(ObjectIdentifier(model.comments))
            .tint(Color("AccentColor"))
    }

    private func relatedList(contentTop: CGFloat, bottomInset: CGFloat) -> some View {
        RelatedList(videos: model.related, isLoading: model.isLoadingRelated || model.detail == nil && !failedToOpen,
                    failed: model.relatedFailed, retry: { Task { await model.loadRelated() } },
                    open: openVideo, contentTop: contentTop, bottomInset: bottomInset,
                    trailingInset: listTrailing, maxWidth: Self.columnMaxWidth)
            .tint(Color("AccentColor"))
    }

    /// iPad 横屏右栏：相关推荐 / 评论，可跟手左右拖动，顶部液态玻璃切换器悬浮在内容上方。
    private func pagedTabs(topInset: CGFloat) -> some View {
        PagedTabs(titles: ["相关推荐", commentsTitle], selection: tabIndex, topInset: topInset, trailingInset: listTrailing) {
            relatedList(contentTop: 50 + topInset, bottomInset: safeBottom)
        } second: {
            commentsList(contentTop: 50 + topInset, bottomInset: safeBottom)
        }
    }

    /// iPhone / iPad 竖屏：标题、UP主、选集、简介与下方两页整体滚动，液态玻璃标签切换器吸附在视频画面底部。
    private var stickyPagedTabs: some View {
        let bottomInset: CGFloat = SafeInsets.bottomBar + safeBottom
        return StickyPagedTabs(titles: ["相关推荐", commentsTitle], selection: tabIndex,
                               trailingInset: listTrailing, maxWidth: Self.columnMaxWidth, onRaisedChange: { tabsRaised = $0 }) {
            titleBlock
                .environment(\.revealsByClipping, true)
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
        } header: {
            detailBlock
                .padding(.horizontal, 16)
                .padding(.top, Self.infoSpacing)
                .padding(.bottom, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
        } first: {
            relatedList(contentTop: 50, bottomInset: bottomInset)
        } second: {
            commentsList(contentTop: 50, bottomInset: bottomInset)
        }
    }

    /// 进全屏后状态栏隐藏，窗口的安全区会变成 0：只在非全屏时更新缓存。
    private func refreshInsets() {
        guard !model.isFullscreen,
              let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.keyWindow else { return }
        safeTop = SafeInsets.top
        safeBottom = window.safeAreaInsets.bottom
        safeRight = SafeInsets.right
    }

    private static func shortQualityName(_ name: String) -> String {
        if name.contains("杜比") { return "杜比" }
        if name.contains("HDR") { return "HDR" }
        let words = name.split(separator: " ").map(String.init)
        // 带帧率的保留帧率（"1080P 60帧" → "1080P60"），"高码率"记作加号。
        guard let head = words.first(where: { $0.uppercased().contains("P") || $0.uppercased().contains("K") }) else { return name }
        if let fps = words.first(where: { $0.hasSuffix("帧") }) { return head + fps.dropLast() }
        return name.contains("高码率") ? head + "+" : head
    }

    /// 点播清晰度菜单（只列这个视频真正有的档位）。
    private var qualityMenu: AnyView? {
        guard model.qualities.count > 1 else { return nil }
        let current = model.qualities.first { $0.qn == model.currentQuality }?.title ?? "清晰度"
        // 底栏上只放短名（"杜比" / "HDR" / "4K" / "1080P+"），完整名称在菜单里。
        let short = Self.shortQualityName(current)
        return AnyView(
            Menu {
                Picker("清晰度", selection: Binding(get: { model.currentQuality }, set: { qn in Task { await model.changeQuality(qn) } })) {
                    ForEach(model.qualities) { Text($0.title).tag($0.qn) }
                }
            } label: {
                Text(short).font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize()
                    .padding(.horizontal, 6).frame(minWidth: 42, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("清晰度")
        )
    }

    private var loadingBackButton: some View {
        let full = model.isFullscreen
        let insets = DeviceLayout.window?.safeAreaInsets ?? .zero
        return Button {
            // 横屏全屏时先退回竖屏，和播放中的收起按钮一致。
            if full { model.exitLoadingFullscreen() } else { model.stop(); dismiss() }
        } label: {
            Image(systemName: full ? "chevron.down" : "chevron.left")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44)
                .modifier(PlayerGlassChip())
        }
        .buttonStyle(PlayerPressStyle())
        .accessibilityLabel(full ? "退出全屏" : "返回")
        .padding(.leading, full ? max(insets.left, 12) : 12)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var playerContent: some View {
        ZStack {
            Color.black
            if let playback = model.playback, laptopFold == nil {
                PlayerHost(playback: playback, danmaku: model.danmaku, onBack: { model.stop(); dismiss() },
                           qualityMenu: qualityMenu, isAudioOnly: model.isAudioOnly, audioTopInset: model.isAudioOnly && !model.isFullscreen ? safeTop : 0,
                           coverURL: model.detail.flatMap { URL(string: $0.pic.hasPrefix("//") ? "https:\($0.pic)" : $0.pic.replacingOccurrences(of: "http://", with: "https://")) },
                           onToggleAudio: { Task { await model.setAudioOnly(!model.isAudioOnly) } })
                UpNextOverlay(model: model)
            }
            // 播放器一旦存在，加载 / 缓冲就由播放器自己的控制层表现（占用播放按钮的位置），这里不再叠第二个指示。
            if model.playback == nil, model.errorMessage == nil {
                PlayerStatusView(kind: .loading(model.isPreparing ? "正在准备播放…" : "正在加载…"), showsSpeed: true)
            }
            if let message = model.errorMessage {
                failureView(message)
            }
            // 控制层要等播放器建好才有：加载中 / 失败时也得能返回。右侧竖栏里有返回时不用。
            if model.playback == nil, laptopFold == nil, !SafeInsets.hasSideBack {
                loadingBackButton
            }
        }
    }

    /// 充电专属视频重试也没用，只说明原因；其它失败给重试。
    private func failureView(_ message: String) -> PlayerStatusView {
        let retry: (title: String, run: () -> Void) = ("重试", {
            // 详情都没拿到时要从头来，只重新取流什么也不会发生。
            Task { model.detail == nil ? await model.retryLoad() : await model.play(pageIndex: model.pageIndex) }
        })
        if model.detail?.chargeNotice != nil {
            return PlayerStatusView(kind: .message(symbol: "bolt.fill", text: message, action: nil))
        }
        if model.isRegionLocked {
            return PlayerStatusView(kind: .message(symbol: "globe", text: message, action: nil))
        }
        return PlayerStatusView(kind: .message(symbol: "exclamationmark.circle", text: message, action: retry))
    }

    /// 标题、数据和简介。单独成段：吸顶页头里简介展开时，下面的内容由 UIKit 整块推开（见 `StickyPagedTabs`）。
    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            let title = model.bangumiTitle ?? model.detail?.title ?? shownVideo.title
            if title.isEmpty, isPending { SkeletonLine(.title3, width: 260).skeleton() }
            else { PageTitle(title) }
            if let detail = model.detail {
                let desc = detail.desc.trimmingCharacters(in: .whitespacesAndNewlines)
                VideoSummary(meta: [
                    "\(Formatters.count(detail.stat.view))播放", "\(Formatters.count(detail.stat.danmaku))弹幕",
                    Formatters.relativeDate(detail.pubdate)
                ].filter { !$0.isEmpty }.joined(separator: " · "), desc: desc == "-" ? "" : desc)
                .id(detail.bvid)
            } else if isPending {
                SkeletonLine(VideoSummary.font, width: 230).skeleton()
            } else {
                Text(shownVideo.statsLine).font(VideoSummary.font).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private static let infoSpacing: CGFloat = 10
    /// 详情还没到（也没失败）：标题、简介、UP 主没有现成文字的地方用骨架占位。
    private var isPending: Bool { model.detail == nil && !failedToOpen }

    /// 头像、名字、粉丝数和关注按钮。按钮按自己的宽度，名字放不下就截断。
    private var authorBlock: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                if let face = model.detail.flatMap({ URL(string: $0.owner.face.replacingOccurrences(of: "http://", with: "https://")) }) {
                    CachedImage(url: face, placeholder: Color.secondary.opacity(0.2))
                        .frame(width: 36, height: 36).clipShape(Circle())
                } else if isPending {
                    SkeletonCircle(size: 36).skeleton()
                }
                let name = model.detail?.owner.name ?? shownVideo.creator
                VStack(alignment: .leading, spacing: 1) {
                    if name.isEmpty, isPending { SkeletonLine(.subheadline, width: 90).skeleton() }
                    else { Text(name).font(.subheadline.weight(.semibold)).lineLimit(1) }
                    Text(model.ownerFollowers.map { "\(Formatters.count($0))粉丝" } ?? " ")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .opensUserPage(model.detail?.owner.mid ?? shownVideo.ownerID)
            Spacer(minLength: 8)
            // 番剧：这个位置放追番，投稿账号是官方号。
            if let seasonID = model.seasonID, let seasonType = model.seasonType {
                BangumiFollowButton(seasonID: seasonID, seasonType: seasonType, onMessage: showToast) { title, followed in
                    followPill(title, filled: !followed)
                }
            } else {
                followButton
            }
        }
        .frame(minHeight: 40)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    @ViewBuilder private var followButton: some View {
        if let owner = model.detail?.owner.mid, session.user?.id != owner {
            if session.user == nil {
                Button { showToast("请先登录后再关注") } label: { followPill("关注", filled: true) }
                    .buttonStyle(.plain)
            } else if model.ownerFollowing == true {
                Menu {
                    Button("取消关注", role: .destructive) { follow(false) }
                } label: { followPill("已关注", filled: false) }
                .disabled(model.isUpdatingFollow)
            } else if model.ownerFollowing == false {
                Button { follow(true) } label: { followPill("关注", filled: true) }
                    .buttonStyle(.plain)
                    .disabled(model.isUpdatingFollow)
            }
        }
    }

    private func followPill(_ title: String, filled: Bool) -> some View {
        Text(title).font(.footnote.weight(.semibold)).lineLimit(1)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .padding(.horizontal, 16).frame(minWidth: 68, minHeight: 32)
            .foregroundStyle(filled ? Color.white : Color.secondary)
            .background(filled ? Color("AccentColor") : Color.secondary.opacity(0.14), in: Capsule())
            .fixedSize()
            .frame(minHeight: 40).contentShape(Rectangle())
    }

    private func follow(_ follow: Bool) {
        Task {
            if let error = await model.setFollowing(follow) { showToast(error) }
            else { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        }
    }

    /// 选集：番剧的分集，或普通视频的分 P。只有一集时是空的。
    private var episodeItems: [EpisodeItem] {
        if !model.episodes.isEmpty { return model.episodes.map(EpisodeItem.init) }
        guard let detail = model.detail, detail.pages.count > 1 else { return [] }
        return detail.pages.map { EpisodeItem(page: $0, videoCover: detail.pic) }
    }

    private var currentEpisodeID: Int64? {
        if !model.episodes.isEmpty { return model.currentEpisodeIndex.map { model.episodes[$0].id } }
        guard let pages = model.detail?.pages, pages.indices.contains(model.pageIndex) else { return nil }
        return Int64(pages[model.pageIndex].page)
    }

    private func selectEpisode(_ item: EpisodeItem) {
        guard item.id != currentEpisodeID else { return }
        if let episode = model.episodes.first(where: { $0.id == item.id }) {
            model.switchEpisode(episode)
        } else if let index = model.detail?.pages.firstIndex(where: { Int64($0.page) == item.id }) {
            model.switchPage(to: index)
        }
    }
}

/// 弹幕开关与外观。系统播放器（iOS）的控制栏没有可挂自定义按钮的位置，所以放在画面右上角。
/// 弹幕控制（与 Mac 端同一套图标和顺序）：开关 · 设置 · 发送。关掉弹幕时只剩开关。
struct DanmakuControls: View {
    @ObservedObject var danmaku: DanmakuSession
    /// nil = 这里不能发。
    var onCompose: (() -> Void)?

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            danmaku.toggle()
        } label: {
            // 关闭时变淡并加一道斜杠。
            ZStack {
                Image("IconDanmaku").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 23, height: 23)
                    .opacity(danmaku.isEnabled ? 1 : 0.55)
                if !danmaku.isEnabled {
                    Capsule().frame(width: 2, height: 25).rotationEffect(.degrees(45))
                }
            }
            .frame(width: 40, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(danmaku.isEnabled ? "关闭弹幕" : "开启弹幕")

        if danmaku.isEnabled {
            Menu {
                Picker("不透明度", selection: $danmaku.opacity) {
                    Text("50%").tag(0.5); Text("75%").tag(0.75); Text("90%").tag(0.9); Text("100%").tag(1.0)
                }
                Picker("字号", selection: $danmaku.fontScale) {
                    Text("小").tag(0.8); Text("标准").tag(1.0); Text("大").tag(1.25)
                }
            } label: {
                // 「弹」字加小齿轮：弹幕的设置，不是通用设置。
                ZStack(alignment: .bottomTrailing) {
                    Text("弹").font(.system(size: 19, weight: .semibold)).padding(.trailing, 4).padding(.bottom, 2)
                    Image(systemName: "gearshape.fill").font(.system(size: 10, weight: .bold))
                }
                .frame(width: 40, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("弹幕设置")

            if let onCompose {
                Button(action: onCompose) {
                    Image("IconDanmakuSend").renderingMode(.template).resizable().scaledToFit()
                        .frame(width: 26, height: 26)
                        .frame(width: 40, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("发弹幕")
            }
        }
    }
}

/// 播放器 = 画面层 + 自绘控制层。全屏不是另开页面：就是这个视图自己放大铺满屏幕（并转到横屏）。
struct PlayerHost: View {
    @ObservedObject var playback: PlaybackState
    let danmaku: DanmakuSession
    let onBack: () -> Void
    var qualityMenu: AnyView?
    var isAudioOnly = false
    var audioTopInset: CGFloat = 0
    var coverURL: URL?
    var onToggleAudio: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 看视频 ⇄ 听视频共用的弹簧（播放器区域高度与内容过渡同步）。
    static let modeSpring = Animation.spring(response: 0.5, dampingFraction: 0.86)

    var body: some View {
        ZStack {
            if isAudioOnly {
                // 听视频：方形舞台 + 黑胶唱片；没有画面手势、清晰度 / 弹幕 / 倍速（见 `AudioPlayerView.swift`）。
                AudioStage(playback: playback, coverURL: coverURL, isFullscreen: playback.isFullscreen, topInset: audioTopInset, hidesLeading: !playback.isFullscreen && SafeInsets.hasSideBack, onLeading: {
                    if playback.isFullscreen { playback.isFullscreen = false } else { onBack() }
                }, onToggleAudio: { onToggleAudio?() })
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
            } else {
                ZStack {
                    PlayerSurface(playback: playback, overlay: danmaku.canvas, attachesPiP: true)
                    PlayerControlsView(playback: playback, danmaku: danmaku, isFullscreen: playback.isFullscreen, onLeading: {
                        if playback.isFullscreen { playback.isFullscreen = false } else { onBack() }
                    }, qualityMenu: qualityMenu, isAudioOnly: false, onToggleAudio: onToggleAudio)
                        .withSideStatusInsets(fullscreen: playback.isFullscreen)
                        .hidingBackButton(!playback.isFullscreen && SafeInsets.hasSideBack)
                    CommandDanmakuOverlay(playback: playback)
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 1.04)))
            }
        }
        // 看视频 ⇄ 听视频：内容交叉过渡；播放器区域的高度变化（16:9 ⇄ 方形）在外层同一条弹簧上。
        // 放在 `.sheet` 之前、`.animation` 在最内层，不受外层"iPhone 旋转时不加布局动画"的 transaction 影响。
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : Self.modeSpring, value: isAudioOnly)
        .sheet(isPresented: $playback.isComposing) {
            DanmakuComposer(danmaku: danmaku, playback: playback)
        }
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-debugCompose") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { playback.isComposing = true }
            }
            if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-debugHUD"), ProcessInfo.processInfo.arguments.indices.contains(i + 1) {
                let kind = ProcessInfo.processInfo.arguments[i + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 9) {
                    switch kind {
                    case "brightness": playback.hud = PlayerHUD(kind: .brightness(0.6))
                    case "volume": playback.hud = PlayerHUD(kind: .volume(0.35))
                    default: playback.hud = PlayerHUD(kind: .seek(current: 83, total: 213, delta: 24))
                    }
                }
            }
            // 调试：`-debugAudio` —— 6 秒后切到听视频，16 秒后切回（只触发一次）；`-debugAudioHold` 则不切回。
            if ProcessInfo.processInfo.arguments.contains("-debugAudio"), !PlaybackState.debugAudioDone {
                PlaybackState.debugAudioDone = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { onToggleAudio?() }
                if !ProcessInfo.processInfo.arguments.contains("-debugAudioHold") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 16) { onToggleAudio?() }
                }
            }
            // 调试：`-debugFullscreen` —— 播放 6 秒后进入全屏，14 秒后退出（只触发一次）。
            guard ProcessInfo.processInfo.arguments.contains("-debugFullscreen"), !PlaybackState.debugFullscreenDone else { return }
            PlaybackState.debugFullscreenDone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { playback.isFullscreen = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 14) { playback.isFullscreen = false }
        }
        #endif
    }
}

/// 状态栏压在黑色画面上时要浅色文字，但页面本身仍跟随设备外观，所以不能用 `preferredColorScheme`。
/// 做法见 `StatusBarStyleCenter`：出现时登记，消失或被移除时撤销。用 UIKit 的出现 / 消失时机，推入、返回时先后顺序才可靠。
struct LightStatusBar: UIViewControllerRepresentable {
    var light = true

    final class Controller: UIViewController {
        var light = true { didSet { if isShown, light != oldValue { StatusBarStyleCenter.shared.request(style, by: self) } } }
        private var isShown = false
        private var style: UIStatusBarStyle { light ? .lightContent : .default }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            isShown = true
            StatusBarStyleCenter.shared.request(style, by: self)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            withdraw()
        }

        /// 推入动画期间版面从单栏变成双栏，这个视图会直接被移除，系统不调用 `viewWillDisappear`。
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            if parent == nil { withdraw() }
        }

        private func withdraw() {
            isShown = false
            StatusBarStyleCenter.shared.withdraw(self)
        }
    }

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.light = light
        controller.view.isUserInteractionEnabled = false
        return controller
    }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.light = light }
}

/// SwiftUI 没有"这一页的状态栏用浅色文字、页面外观不变"的接口。
/// 这里把窗口的根控制器包进一层容器，由容器提供 `preferredStatusBarStyle`。
@MainActor
final class StatusBarStyleCenter {
    static let shared = StatusBarStyleCenter()
    private weak var container: StatusBarContainer?
    /// 正在显示的页面各自要的颜色，最后登记的生效；没人登记就跟随外观。
    private var requests: [(owner: ObjectIdentifier, style: UIStatusBarStyle)] = []
    private var style: UIStatusBarStyle { requests.last?.style ?? .default }
    private var isFullscreen = false
    private var controlsShown = true
    private var isHidden = false
    /// iPad 全屏播放时给状态栏留的高度，不管它此刻显示没有；不在全屏时是 0。
    private(set) var reservedTop: CGFloat = 0

    func orientationPolicyChanged() {
        container?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }

    /// 全屏播放：iPhone 一直隐藏；iPad 和控制按钮同时显示、同时隐藏。
    func setFullscreen(_ value: Bool) {
        if value, !isFullscreen, UIDevice.current.userInterfaceIdiom == .pad {
            reservedTop = DeviceLayout.window?.safeAreaInsets.top ?? 0
        }
        if !value { reservedTop = 0 }
        if !value, isFullscreen { DuoSideBars.fadeIn() }
        isFullscreen = value
        if UIDevice.current.userInterfaceIdiom == .pad, #unavailable(iOS 18) { showOverlay(value) }
        updateHidden()
    }

    /// iPadOS 17 及以下没有 `container`：全屏时盖一层透明、不接触摸的窗口，由它决定状态栏的颜色和显隐。
    private var overlay: UIWindow?
    private func showOverlay(_ show: Bool) {
        guard show else { overlay?.isHidden = true; overlay = nil; return }
        guard overlay == nil, let scene = DeviceLayout.window?.windowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .normal + 1
        window.backgroundColor = .clear
        window.isUserInteractionEnabled = false
        let controller = StatusBarContainer(child: nil)
        controller.style = .lightContent
        controller.setStatusBarHidden(isHidden)
        window.rootViewController = controller
        window.isHidden = false
        overlay = window
    }

    /// 只对 iPad 生效：iPhone（含 Duo）全屏时状态栏一直隐藏，和控制按钮无关。
    func setControlsShown(_ value: Bool) {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        controlsShown = value
        updateHidden()
    }

    private func updateHidden() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let value = isFullscreen && !(isPad && controlsShown)
        guard value != isHidden else { return }
        isHidden = value
        container?.setStatusBarHidden(value)
        (overlay?.rootViewController as? StatusBarContainer)?.setStatusBarHidden(value)
    }

    func request(_ style: UIStatusBarStyle, by owner: UIViewController) {
        let id = ObjectIdentifier(owner)
        if let index = requests.firstIndex(where: { $0.owner == id }) { requests[index].style = style } else { requests.append((id, style)) }
        container?.style = self.style
    }

    func withdraw(_ owner: UIViewController) {
        requests.removeAll { $0.owner == ObjectIdentifier(owner) }
        container?.style = style
    }

    /// 把窗口当前的根控制器（SwiftUI 的 hosting controller）装进容器；只做一次。
    func install(in window: UIWindow?) {
        // iPadOS 17 及以下：把根控制器挪进容器后，NavigationStack 就不再展示推入的页面（模拟器 iPadOS 17.4 复现）。
        // iPad 本来就能自由旋转，用不上这个容器的"放行横屏"，所以这些系统上不装，全屏时改用 `overlay`。
        if UIDevice.current.userInterfaceIdiom == .pad, #unavailable(iOS 18) { return }
        guard let window, container == nil, let hosting = window.rootViewController,
              !(hosting is StatusBarContainer) else { return }
        let box = StatusBarContainer(child: hosting)
        box.style = style
        box.setStatusBarHidden(isHidden)
        container = box
        window.rootViewController = box
    }
}

/// iPhone Duo 展开、退出全屏：右侧竖栏（返回、播放、标签栏）和状态栏随画面缩小一起淡入。
/// 系统切换侧边竖栏时没有过渡（`setTabBarHidden(_:animated:)` 也不起作用），会整块突然出现在还没缩小的画面上。
@MainActor
enum DuoSideBars {
    static var isActive: Bool { UIDevice.current.userInterfaceIdiom == .phone && !DeviceLayout.isSmallPhone }

    /// 比画面缩小（0.35 秒）晚一点开始，等右边露出页面底色。
    static func animate(_ changes: @escaping () -> Void) {
        UIView.animate(withDuration: 0.3, delay: 0.12, options: [.curveEaseInOut, .allowUserInteraction], animations: changes)
    }

    static func fadeIn() {
        guard isActive, let tabs = tabController(DeviceLayout.window?.rootViewController), let page = tabs.selectedViewController?.view else { return }
        // 竖栏都放在标签控制器自己的视图里，和页面内容平级。
        let bars = tabs.view.subviews.filter { !page.isDescendant(of: $0) }
        UIView.performWithoutAnimation { bars.forEach { $0.alpha = 0 } }
        animate { bars.forEach { $0.alpha = 1 } }
    }

    private static func tabController(_ controller: UIViewController?) -> UITabBarController? {
        guard let controller else { return nil }
        if let tabs = controller as? UITabBarController { return tabs }
        for child in controller.children { if let found = tabController(child) { return found } }
        return nil
    }
}

final class StatusBarContainer: UIViewController {
    var style: UIStatusBarStyle = .default { didSet { setNeedsStatusBarAppearanceUpdate() } }
    private let child: UIViewController?

    init(child: UIViewController?) {
        self.child = child
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        guard let child else { return }
        addChild(child)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(child.view)
        child.didMove(toParent: self)
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { style }
    private var isStatusBarHidden = false
    func setStatusBarHidden(_ hidden: Bool) {
        isStatusBarHidden = hidden
        // iPad 和控制层同一段淡入淡出；Duo 展开退出全屏时和右侧竖栏一起淡入；其余 iPhone 随转屏直接切换。
        if UIDevice.current.userInterfaceIdiom == .pad {
            UIView.animate(withDuration: 0.2) { self.setNeedsStatusBarAppearanceUpdate() }
        } else if !hidden, DuoSideBars.isActive {
            DuoSideBars.animate { self.setNeedsStatusBarAppearanceUpdate() }
        } else {
            setNeedsStatusBarAppearanceUpdate()
        }
    }
    override var prefersStatusBarHidden: Bool { isStatusBarHidden }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }
    // 根控制器必须明确放行横屏，否则全屏播放时请求横屏会被它拒绝。
    // 开合 iPhone Duo 会改变窗口尺寸：方向限制按当前屏幕重新评估。
    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.setNeedsUpdateOfSupportedInterfaceOrientations() }
        }
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        MainActor.assumeIsolated { OrientationPolicy.shared.mask }
    }
}

/// 放在根视图背景里，拿到所在窗口后装上状态栏容器。
struct StatusBarContainerInstaller: UIViewControllerRepresentable {
    final class Controller: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            StatusBarStyleCenter.shared.install(in: view.window)
        }
    }

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}
}

/// 隐藏导航栏后系统会关掉"边缘右滑返回"；把它重新打开。
extension UINavigationController: UIGestureRecognizerDelegate {
    open override func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1 && !MainActor.assumeIsolated { FullscreenCoordinator.shared.isFullscreen }
    }
}

/// 全屏状态的全局旗标：全屏时不响应左滑返回。
@MainActor
final class FullscreenCoordinator: ObservableObject {
    static let shared = FullscreenCoordinator()
    @Published var isFullscreen = false
}

/// 高度逐帧变化的裁切框：每一帧都是真实布局，外层（番剧评论列表的页头格子、iPad 的滚动视图）跟着一起推开下面的内容。
/// 手机 / 竖屏的吸顶页头不用它，见 `revealsByClipping`。
/// 直接动画 `.frame(height:)` 时外层拿到的是终值，下面的内容会先跳过去。
private struct RevealFrame: ViewModifier, Animatable {
    var height: CGFloat
    nonisolated var animatableData: CGFloat {
        get { height }
        set { height = newValue }
    }
    func body(content: Content) -> some View {
        content
            .frame(height: height, alignment: .top)
            .clipped()
    }
}

private enum AnyReveal: ViewModifier {
    /// 占位高度立刻到位，多出来的文字照画，由外层的 UIKit 动画裁切。
    case fixed(CGFloat)
    case animated(CGFloat)
    func body(content: Content) -> some View {
        switch self {
        case .fixed(let h): content.frame(height: h, alignment: .top)
        case .animated(let h): content.modifier(RevealFrame(height: h))
        }
    }
}

private struct RevealsByClippingKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// 外层会用动画裁切高度（`StickyPagedTabs` 的 `lead`）：里面的高度直接到位，不逐帧排版。
    var revealsByClipping: Bool {
        get { self[RevealsByClippingKey.self] }
        set { self[RevealsByClippingKey.self] = newValue }
    }
}

/// 标题下的一行数据，有简介时行尾是「展开」，点开在下面显示整段简介。
struct VideoSummary: View {
    let meta: String
    let desc: String
    @State private var expanded = false
    /// 文字的淡入淡出单独一个状态：外层负责裁切时，高度要立刻到位，只有透明度和箭头走动画。
    @State private var showsFull = false
    @Environment(\.revealsByClipping) private var revealsByClipping
    @State private var rowHeight: CGFloat = 18
    @State private var descHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let font: Font = .footnote
    /// 与 `StickyPagedTabsController` 的推开动画同时长、同曲线。
    static let duration = 0.28

    var body: some View {
        if desc.isEmpty {
            row
        } else {
            Button(action: toggle) {
                VStack(alignment: .leading, spacing: 0) {
                    row.background(height($rowHeight))
                    // 整段一直按完整高度排好，只改露出多少。
                    Text(desc).font(Self.font).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                        .padding(.top, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(height($descHeight))
                        .opacity(showsFull ? 1 : 0)
                }
                .modifier(revealsByClipping ? AnyReveal.fixed(shown) : .animated(shown))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(meta)，\(expanded ? "收起简介" : "展开简介")")
            .accessibilityValue(expanded ? desc : "")
        }
    }

    private var shown: CGFloat { expanded ? rowHeight + descHeight : rowHeight }

    private var row: some View {
        HStack(spacing: 8) {
            Text(meta).font(Self.font).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
            if !desc.isEmpty {
                HStack(spacing: 2) {
                    Text(expanded ? "收起" : "展开").font(Self.font)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(showsFull ? 180 : 0))
                }
                .foregroundStyle(.primary)
                .fixedSize()
            }
            Spacer(minLength: 0)
        }
        // 一行里放得下为止；下面的简介正文照常随系统字号放大。
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        // 收起时外层按一行的高度裁切：不固定高度的话，系统会缩小字号去迁就它。
        .fixedSize(horizontal: false, vertical: true)
    }

    private func height(_ value: Binding<CGFloat>) -> some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { value.wrappedValue = geo.size.height }
                .onChange(of: geo.size.height) { value.wrappedValue = $0 }
        }
    }

    private func toggle() {
        let open = !expanded
        let animation: Animation? = reduceMotion ? nil : .easeInOut(duration: Self.duration)
        if revealsByClipping { expanded = open }
        withAnimation(animation) { expanded = open; showsFull = open }
    }
}

/// 长按三连时点赞 / 投币 / 收藏三个按钮外的圆环：随按住的时间匀速画满，闭合后向外扩散淡出。
/// 画在按钮图标的 overlay 里，不参与布局，图标本身不会有任何位移或缩放。
private struct TripleRing: View {
    static let size: CGFloat = 36
    /// 本次长按蓄力时长；圆环自己按它做线性动画（不用 withAnimation，避免整页内容跟着动画——番剧页的评论列表就会异常）。
    nonisolated(unsafe) static var holdDuration: Double = 0.8
    let progress: CGFloat
    var done = false
    private let style = StrokeStyle(lineWidth: 2.5, lineCap: .round)

    var body: some View {
        // 圆环必须一直在视图树里：若用 `if progress > 0` 现建，它出现时 `trim` 已经是终值，就不会从 0 增长。
        ZStack {
            Circle().stroke(Color("AccentColor").opacity(progress > 0 ? 0.18 : 0), style: style)
            Circle().trim(from: 0, to: progress)
                .stroke(Color("AccentColor"), style: style)
                .rotationEffect(.degrees(-90))
                .opacity(progress > 0 ? 1 : 0)
        }
        .animation(progress > 0 ? .linear(duration: Self.holdDuration) : .easeOut(duration: 0.2), value: progress)
        .padding(1.25)
        .frame(width: Self.size, height: Self.size)
        .scaleEffect(done ? 1.35 : 1)
        .opacity(done ? 0 : 1)
        .animation(.easeOut(duration: 0.4), value: done)
        .allowsHitTesting(false)
    }
}

/// 互动栏的一格：图标（与 Mac 端同一套，24 格、2 线宽）+ 数字。图标框和圆环一样大，圆环不会压到数字。
private struct ActionLabel: View {
    let asset: String
    let text: String
    var ring: CGFloat = 0
    var ringDone = false
    var burst = 0

    var body: some View {
        HStack(spacing: 0) {
            Image(asset).renderingMode(.template).resizable().scaledToFit()
                .frame(width: 23, height: 23)
                .frame(width: TripleRing.size, height: TripleRing.size)
                .overlay { TripleRing(progress: ring, done: ringDone) }
                .overlay { if burst > 0 { ConfettiBurst().id(burst) } }
            Text(text).font(.footnote.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// 三连成功时在点赞按钮上喷出的彩带。
private struct ConfettiBurst: View {
    private struct Piece: Identifiable {
        let id: Int
        let angle: Double, distance: CGFloat, spin: Double, color: Color, size: CGSize, round: Bool
    }
    private let pieces: [Piece] = {
        let colors: [Color] = [Color("AccentColor"), .yellow, .cyan, .orange, .green, .purple, .red]
        return (0..<26).map { i in
            Piece(id: i,
                  angle: Double.random(in: (-.pi * 0.95)...(-.pi * 0.05)),     // 向上扇形喷出
                  distance: CGFloat.random(in: 46...120),
                  spin: Double.random(in: 180...720),
                  color: colors[i % colors.count],
                  size: CGSize(width: CGFloat.random(in: 4...8), height: CGFloat.random(in: 7...12)),
                  round: i % 4 == 0)
        }
    }()
    @State private var go = false

    var body: some View {
        ZStack {
            ForEach(pieces) { p in
                Group {
                    if p.round { Circle().fill(p.color).frame(width: p.size.width, height: p.size.width) }
                    else { Rectangle().fill(p.color).frame(width: p.size.width, height: p.size.height) }
                }
                .rotationEffect(.degrees(go ? p.spin : 0))
                .offset(x: go ? cos(p.angle) * p.distance : 0,
                        y: go ? sin(p.angle) * p.distance + 46 : 0)     // 末尾叠加下坠，像受重力
                .opacity(go ? 0 : 1)
                .animation(.easeOut(duration: 0.95), value: go)
            }
        }
        .allowsHitTesting(false)
        .onAppear { go = true }
    }
}

/// 点赞按钮：短按点赞/取消点赞；长按触发一键三连。
/// 按住期间三个按钮外的圆环匀速画满并分档震动（越来越强），满时点赞上喷彩带。手指滑动或页面在动（返回、滚动）立即作废。
private struct LikeTripleButton: View {
    let isLiked: Bool
    let countText: String
    let isDisabled: Bool
    @Binding var progress: CGFloat
    @Binding var done: Bool
    let onTap: () -> Void
    let onTriple: () -> Void

    @State private var burst = 0

    var body: some View {
        ActionLabel(asset: isLiked ? "IconActionLikeFill" : "IconActionLike", text: countText,
                    ring: progress, ringDone: done, burst: burst)
        .foregroundStyle(isLiked ? Color("AccentColor") : .secondary)
        .opacity(isDisabled ? 0.5 : 1)
        .overlay {
            HoldArea(isEnabled: !isDisabled, onTap: onTap,
                     onBegin: { duration in
                         done = false
                         TripleRing.holdDuration = duration
                         progress = 1
                     },
                     onCancel: { progress = 0 },
                     onFire: fire)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(isLiked ? "取消点赞" : "点赞")
        .accessibilityAction { onTap() }
        .accessibilityAction(named: "一键三连") { onTriple() }
    }

    private func fire() {
        burst += 1
        done = true
        onTriple()
        Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            progress = 0
            done = false
        }
    }
}

/// 长按识别。用窗口坐标判断移动：返回手势拖着整页走时，手指相对按钮几乎不动，SwiftUI 的长按照样会触发。
private struct HoldArea: UIViewRepresentable {
    let isEnabled: Bool
    let onTap: () -> Void
    let onBegin: (Double) -> Void
    let onCancel: () -> Void
    let onFire: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handle))
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude
        press.cancelsTouchesInView = false
        press.delegate = context.coordinator
        view.addGestureRecognizer(press)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.parent = self }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: HoldArea
        private var task: Task<Void, Never>?
        private var touch = CGPoint.zero
        private var origin = CGPoint.zero
        private var startedAt = Date()
        private var isActive = false
        private var hasBegun = false

        init(_ parent: HoldArea) { self.parent = parent }

        func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool { true }

        @objc func handle(_ press: UILongPressGestureRecognizer) {
            guard let view = press.view else { return }
            switch press.state {
            case .began:
                guard parent.isEnabled else { return }
                touch = press.location(in: nil)
                origin = view.convert(CGPoint.zero, to: nil)
                startedAt = Date()
                isActive = true; hasBegun = false
                start(on: view)
            case .changed:
                if isActive, moved(press.location(in: nil), view) { abort() }
            case .ended:
                guard isActive else { return }
                let tapped = !moved(press.location(in: nil), view) && Date().timeIntervalSince(startedAt) < 0.35
                abort()
                if tapped { parent.onTap() }
            default:
                abort()
            }
        }

        private func moved(_ point: CGPoint, _ view: UIView) -> Bool {
            let now = view.convert(CGPoint.zero, to: nil)
            return hypot(point.x - touch.x, point.y - touch.y) > 10 || hypot(now.x - origin.x, now.y - origin.y) > 3
        }

        private func start(on view: UIView) {
            task?.cancel()
            task = Task { [weak self, weak view] in
                // 先按住一小会儿才开始蓄力：轻点和滑动不会闪出圆环。
                try? await Task.sleep(nanoseconds: 200_000_000)
                let stages: [(UIImpactFeedbackGenerator.FeedbackStyle, CGFloat)] = [(.light, 0.6), (.medium, 0.7), (.rigid, 0.85), (.heavy, 1)]
                let step = 0.25
                for (index, stage) in stages.enumerated() {
                    guard !Task.isCancelled, let self, let view, self.isActive else { return }
                    if self.hasStalled(view) { return self.abort() }
                    if index == 0 { self.hasBegun = true; self.parent.onBegin(step * Double(stages.count)) }
                    UIImpactFeedbackGenerator(style: stage.0).impactOccurred(intensity: stage.1 * 0.8)
                    try? await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
                }
                guard !Task.isCancelled, let self, let view, self.isActive else { return }
                if self.hasStalled(view) { return self.abort() }
                self.isActive = false; self.hasBegun = false
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred(intensity: 1)
                self.parent.onFire()
            }
        }

        /// 手指没动但页面在移动（返回手势、滚动）。
        private func hasStalled(_ view: UIView) -> Bool {
            let now = view.convert(CGPoint.zero, to: nil)
            return view.window == nil || hypot(now.x - origin.x, now.y - origin.y) > 3
        }

        private func abort() {
            task?.cancel(); task = nil
            isActive = false
            if hasBegun { hasBegun = false; parent.onCancel() }
        }
    }
}

/// 换图时由系统在两张图之间连续插值（和取样间隔一样长），颜色一直在流动，不会一格一格地跳。
struct CrossfadingImage: UIViewRepresentable {
    let image: CGImage

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.layer.contents = image
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let layer = view.layer
        guard let old = layer.contents, (old as! CGImage) !== image else { return }
        let fade = CABasicAnimation(keyPath: "contents")
        // 上一段还没走完时从屏幕上的样子接着走。
        fade.fromValue = layer.presentation()?.contents ?? old
        fade.toValue = image
        fade.duration = 0.55
        fade.timingFunction = CAMediaTimingFunction(name: .linear)
        layer.contents = image
        layer.add(fade, forKey: "contents")
    }
}

/// 微光：只观察 `ambientStrip`，不让整页跟着刷新。
/// 把整帧画面大范围虚化当作光源：上下各露出紧挨画面的那一段，越远越淡，没有硬边。
private struct AmbientGlow: View {
    @ObservedObject var playback: PlaybackState
    let width: CGFloat, top: CGFloat, playerHeight: CGFloat
    var showsSpill = true
    @Environment(\.colorScheme) private var scheme

    /// 向下照进详情区的距离。
    private let spill: CGFloat = 150

    var body: some View {
        let frame = playback.ambientStrip
        let dimmed = playback.controlsVisible || playback.isScrubbing
        // 画面比播放区窄时（如 4:3）两侧有黑边，光只从画面实际宽度发出来（虚化后自然向两边散开）。竖屏视频没有微光。
        let videoWidth = min(width, playerHeight * playback.ambientAspect)
        ZStack(alignment: .top) {
            if let frame {
                // 上：状态栏那一条，靠画面处最亮。
                light(frame, videoWidth: videoWidth, height: top, edge: .bottom)
                    .mask(LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.8)], startPoint: .top, endPoint: .bottom))
                    .overlay(PlayerTheme.scrimTop.opacity(dimmed ? 1 : 0))
                // 下：深色下更明显，浅色下只留一层淡淡的光，不影响标题阅读。
                light(frame, videoWidth: videoWidth, height: spill, edge: .top)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                                 .init(color: .black.opacity(0.45), location: 0.35),
                                                 .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                    .opacity(showsSpill ? (scheme == .dark ? 0.38 : 0.22) : 0)
                    .animation(.easeInOut(duration: 0.25), value: showsSpill)
                    .offset(y: top + playerHeight)
            }
        }
        .frame(width: width, alignment: .top)
        .transition(.opacity)
        .animation(.easeInOut(duration: 0.8), value: frame == nil)
        .animation(.easeInOut(duration: 0.25), value: dimmed)
        .allowsHitTesting(false)
    }

    /// 以画面的上 / 下沿为轴镜像出去，接缝处颜色连续（图已虚化过）。
    private func light(_ image: CGImage, videoWidth: CGFloat, height: CGFloat, edge: Alignment) -> some View {
        Color.clear
            .frame(width: width, height: height)
            .overlay(alignment: edge) {
                CrossfadingImage(image: image)
                    .frame(width: videoWidth * 1.15, height: playerHeight)
                    .scaleEffect(x: 1, y: -1)
            }
            .clipped()
    }
}

/// 系统工具栏里的播放键：单独观察 `PlaybackState`，图标跟着播放状态走。
struct SideBarPlayButton: View {
    @ObservedObject var playback: PlaybackState

    var body: some View {
        Button { playback.togglePlay() } label: {
            Label(playback.isPlaying ? "暂停" : "播放", systemImage: playback.isPlaying ? "pause.fill" : "play.fill")
        }
        .tint(.primary)
    }
}
