import Foundation
import Combine
import SwiftliliKit

@MainActor
final class VideoDetailViewModel: ObservableObject {
    @Published private(set) var detail: VideoDetailPayload?
    @Published private(set) var availableQualities: [(Int, String)] = []
    @Published var selectedQuality = 80
    @Published var isLoading = true
    @Published var errorMessage: String?
    /// 当前地区没有版权：播放区直接说明原因，不给重试。
    @Published private(set) var isRegionLocked = false
    @Published private(set) var isLiked = false
    @Published private(set) var isFavorited = false
    @Published private(set) var userCoinCount = 0
    @Published private(set) var likeCount = 0
    @Published private(set) var coinCount = 0
    @Published private(set) var favoriteCount = 0
    @Published private(set) var relatedVideos: [Video] = []
    @Published private(set) var isLoadingRelatedVideos = false
    /// 相关推荐拉取失败（或返回空）。用来在页面上给出重试入口。
    @Published private(set) var relatedVideosFailed = false
    let vlcController = PlaybackController.shared
    @Published private(set) var danmaku: [DanmakuMessage] = []
    /// 当前视频所属的播放队列（分P 或合集）。单项/无所属时为 nil。
    @Published private(set) var playlist: PlaybackPlaylist?
    /// 队列里"下一集"的标题。没有下一集时为 nil —— 界面据此决定是否给入口。
    @Published private(set) var nextEpisode: PlaylistEntry?
    /// 当前视频 UP 主的投稿与粉丝数。
    @Published private(set) var creator: UserViewModel?
    @Published private(set) var isLoadingCreator = true
    /// 右侧栏的评论。
    let comments = CommentsViewModel(accumulatesPages: true)
    let bvid: String
    private var qualityRequestGeneration = 0
    private var danmakuCID: Int64?
    private var danmakuDuration = 0
    private var loadedDanmakuSegments: Set<Int> = []
    private var loadingDanmakuSegments: Set<Int> = []
    private var danmakuRetryAfter: [Int: Date] = [:]
    private var playbackTimeObservation: AnyCancellable?
    /// 自动续播的一次性闸门。
    ///
    /// VLC 的 `.ended` 有时会连着送两条（先 ended 再 stopped），而且换集过程中
    /// 旧媒体的 ended 可能迟到。用这个标记保证"一次播放结束只推进一次"，
    /// 换集成功/失败都会复位，不会把用户卡在死状态里。
    private var hasAdvancedForCurrentEpisode = false
    /// `load()` 是否已经跑过。`.task` 被取消后可能重跑，重跑会重新请求详情并
    /// 重启播放（用户会看到画面跳回开头），所以只允许第一次生效。
    private var hasLoaded = false
    /// 最近一个让播放器显示加载中的页面：连着换几集时，被取代的那次失败不能把加载提示收掉。
    private static weak var loader: VideoDetailViewModel?
    /// 当前正在播的分P cid。多分P 的队列定位要靠它，不能用 `pages.first`。
    private(set) var currentPartCID: Int64?
    private let danmakuPrefetchLeadTime: TimeInterval = 90

    /// 由视频页注入的设置。view model 不自己拿 `SettingsStore` 单例，
    /// 免得非 UI 层反过来依赖 UI 层；页面消失后为 nil（此时按"连续播放"处理）。
    weak var settings: SettingsStore?
    /// 由视频页注入的"播放队列里的某一集"。分P 场景下**必须按 cid 定位**，
    /// 见 `PlaylistEntry` 的说明。
    var onRequestPlay: ((PlaylistEntry) -> Void)?
    /// 没有队列下一集时，接着播第一个相关推荐（只给 bvid）。
    var onRequestOpenVideo: ((String) -> Void)?
    /// 用户在"接下来播放"提示里点了取消：这一集播完后不再续播。
    private var upNextCancelled = false
    /// 这个视频页当前是否真的在屏幕上。
    ///
    /// 自动连播**只在用户看着这一页时才允许跳转**：模型比页面活得久（切到收藏、
    /// 切到设置时页面还在视图树里），不加这道闸门就会出现"用户在别处看网页，
    /// 视频播完了把 App 强推到下一集"。
    var isPageVisible = true

    /// 番剧分集：非 nil 时，播放队列取番剧的全部分集（普通稿件的 `ugc_season` / 分P 不适用）。
    private(set) var seasonID: Int64?
    /// 番剧类型（决定按钮叫「追番」还是「追剧」），剧集信息回来后才有。
    @Published private(set) var seasonType: Int?
    private var bangumiPlaylist: PlaybackPlaylist?
    /// 番剧分集的显示标题；普通稿件为 nil。
    private(set) var bangumiTitle: String?

    init(bvid: String, seasonID: Int64? = nil) {
        self.bvid = bvid
        self.seasonID = seasonID
        attachToPlayer()
        playbackTimeObservation = vlcController.clock.$timeSeconds
            .sink { [weak self] time in
                Task { @MainActor [weak self] in
                    self?.loadDanmakuIfNeeded(at: time)
                    self?.updateUpNext(at: time)
                }
            }
    }

    // MARK: 离开页面后继续播放

    /// 离开视频页后在小窗里接着播的那一页。回来时直接用它，画面、详情、评论都不重新加载；
    /// 播放器关闭或换了视频就放掉。
    private static var suspended: VideoDetailViewModel?
    private var suspendedObservation: AnyCancellable?
    /// 正在小窗里播，这一页的数据留着等回来。
    var isSuspended: Bool { Self.suspended === self }
    /// 这次显示是从小窗接回来的：沿用当前的倍速和弹幕开关。
    private(set) var isResumed = false
    /// 上次按设置应用的「简洁弹幕模式」。
    var appliedSimpleMode: Bool?

    /// 打开视频页用的数据：正在播的就是它时接着用原来那一份。
    static func make(bvid: String, cid: Int64?, seasonID: Int64?) -> VideoDetailViewModel {
        guard let kept = suspended, kept.bvid == bvid, cid == nil || cid == kept.currentPartCID,
              kept.isPlayingHere, !kept.isLoading, kept.errorMessage == nil else {
            return VideoDetailViewModel(bvid: bvid, seasonID: seasonID)
        }
        return kept
    }

    /// 播放器里正是这一页的视频。
    private var isPlayingHere: Bool {
        currentPartCID != nil && vlcController.bvid == bvid && vlcController.cid == currentPartCID
    }

    func pageDidAppear() {
        isPageVisible = true
        isResumed = Self.suspended === self
        Self.suspended = nil
        suspendedObservation = nil
        guard isResumed else { return }
        // 离开期间可能点开过别的视频又退了回来，播放器上的回调和提示要重新接上。
        attachToPlayer()
        hasAdvancedForCurrentEpisode = false
        refreshNextTitle()
        let page = detail?.pages.first { $0.cid == currentPartCID }
        if let aspect = page?.dimension?.aspect, vlcController.videoAspect != aspect { vlcController.videoAspect = aspect }
    }

    func pageDidDisappear() {
        isPageVisible = false
        // 还在缓冲也先留着，回来时再看有没有加载完。
        guard isPlayingHere else { return }
        Self.suspended = self
        suspendedObservation = vlcController.$bvid.combineLatest(vlcController.$cid).sink { [weak self] bvid, cid in
            guard let self, bvid != self.bvid || cid != self.currentPartCID, Self.suspended === self else { return }
            Self.suspended = nil
            if VideoSidePaneCenter.shared.model === self { VideoSidePaneCenter.shared.model = nil }
        }
    }

    func loadCreator(isLoggedIn: Bool, userID: Int64?) async {
        guard let owner = detail?.owner else { return }
        let needsRelation = isLoggedIn && userID != owner.mid
        if let creator, creator.mid == owner.mid, !isLoadingCreator {
            // 离开期间可能在别处关注 / 取关过。
            if needsRelation { await creator.loadRelation() }
            return
        }
        let user = UserViewModel(mid: owner.mid)
        user.knownName = owner.name
        creator = user
        async let follower: Void = user.loadFollowerCount()
        async let videos: Void = user.loadVideos(reset: true)
        async let relation: Void = needsRelation ? user.loadRelation() : ()
        _ = await (follower, videos, relation)
        if !Task.isCancelled { isLoadingCreator = false }
    }

    private func attachToPlayer() {
        vlcController.qualityChangeHandler = { [weak self] quality in
            guard let self else { return }
            Task { await self.changeQuality(quality) }
        }
        // 连续播放：一集播完由播放器回调，这里决定"接下一集"还是"停下"。
        // 单例控制器只保留最后挂上的那个 handler，正好等于"当前视频页"。
        vlcController.playbackEndedHandler = { [weak self] in
            Task { @MainActor [weak self] in
                self?.handlePlaybackEnded()
            }
        }
        vlcController.upNextAcceptHandler = { [weak self] in self?.acceptUpNext() }
        vlcController.upNextCancelHandler = { [weak self] in self?.cancelUpNext() }
    }

    /// 播放自然结束。
    ///
    /// 两种走向：
    /// - 有下一集、且用户没开「播完暂停」→ 换到下一集；
    /// - 其余情况（没有下一集 / 用户开了暂停 / 队列里找不到自己）→ 原地停在结尾。
    ///
    /// 刻意**不在这里改播放器状态**：`PlaybackController` 已经把
    /// `hasReachedEnd`、`isPlaying` 设好了，这里只负责"要不要换集"。
    private func handlePlaybackEnded() {
        guard !hasAdvancedForCurrentEpisode else { return }
        hasAdvancedForCurrentEpisode = true
        guard let target = upNextTarget else {
            PlaybackTrace.log("playbackEnded -> 没有下一个可播，停下")
            return
        }
        guard !upNextCancelled else {
            PlaybackTrace.log("playbackEnded -> 用户取消了续播，停在 \(bvid)")
            return
        }
        guard !pauseAfterEnd else {
            PlaybackTrace.log("playbackEnded -> 用户开启「播完暂停」，停在 \(bvid)")
            return
        }
        guard isPageVisible else {
            PlaybackTrace.log("playbackEnded -> 用户已离开视频页，不自动跳集")
            return
        }
        PlaybackTrace.log("playbackEnded -> 自动连播《\(target.title)》")
        vlcController.upNext = nil
        target.play()
    }

    // MARK: 接下来播放（临近结尾的提示）

    /// 接下来播什么：队列下一集（分P / 合集 / 番剧）→ 否则（非番剧）第一个相关推荐。
    private var upNextTarget: (title: String, cover: URL?, play: () -> Void)? {
        if let next = nextEpisode {
            return (next.title, nil, { [weak self] in self?.onRequestPlay?(next) })
        }
        guard seasonID == nil, let related = relatedVideos.first(where: { $0.bvid != bvid }) else { return nil }
        return (related.title, related.thumbnailURL, { [weak self] in self?.onRequestOpenVideo?(related.bvid) })
    }

    /// 播放器"下一集"按钮用的标题（相关推荐也算）。
    private func refreshNextTitle() {
        vlcController.nextEpisodeTitle = upNextTarget?.title ?? ""
        refreshEpisodeChoices()
    }

    /// 播放器控制栏的「选集」：只对番剧（`.season` 队列）提供。
    private func refreshEpisodeChoices() {
        guard let playlist, case .season = playlist.source, playlist.entries.count > 1 else {
            vlcController.episodeChoices = []
            return
        }
        let current = currentEntry
        vlcController.episodeChoices = playlist.entries.enumerated().map { offset, entry in
            .init(id: offset, title: entry.title, isCurrent: entry.bvid == current?.bvid && entry.cid == current?.cid)
        }
        vlcController.selectEpisodeHandler = { [weak self] index in
            guard let self, let entries = self.playlist?.entries, entries.indices.contains(index) else { return }
            self.play(entries[index])
        }
    }

    /// 最后 30 秒弹出提示；用户取消后本集不再弹，也不再续播。
    private func updateUpNext(at time: Double) {
        // 页面已离开的旧 view model 不能碰共享的播放器状态：它的时钟订阅可能还活着，会把新页面的提示清掉。
        guard isPageVisible else { return }
        // 换集的瞬间播放器里还是上一集的时钟（接近结尾）：新页面必须等自己这一集真正载入后才判断，
        // 否则「接下来播放」会在新页面里再弹一次。
        guard !isLoading, let part = currentPartCID, vlcController.bvid == bvid, vlcController.cid == part else {
            if vlcController.upNext != nil { vlcController.upNext = nil }
            return
        }
        let duration = vlcController.durationSeconds
        let remaining = duration - time
        // 退出最后 30 秒的区间（拖回去、重新播放）就重新武装：取消过的、已经换过集的，下次进入区间都应再提示 / 再续播。
        if duration > 60, remaining > 31 {
            upNextCancelled = false
            hasAdvancedForCurrentEpisode = false
        }
        guard duration > 60, !upNextCancelled, !pauseAfterEnd, settings?.showsUpNext != false, !vlcController.hasReachedEnd,
              vlcController.hasStartedPlayback, let target = upNextTarget,
              remaining > 0, remaining <= 30 else {
            if vlcController.upNext != nil { vlcController.upNext = nil }
            return
        }
        let info = UpNextInfo(title: target.title, cover: target.cover, seconds: Int(remaining.rounded(.up)))
        if vlcController.upNext != info { vlcController.upNext = info }
    }

    private func acceptUpNext() {
        // 用户明确点了"下一集 / 立即播放"：不看自动连播的闸门（播完停下后 `hasAdvancedForCurrentEpisode` 已被置位，会让按钮失效）。
        guard let target = upNextTarget else { return }
        PlayerLog.write("[切集] 立即播放/下一集 -> \(target.title) 当前 t=\(String(format: "%.1f", vlcController.timeSeconds)) 时长=\(Int(vlcController.durationSeconds))")
        hasAdvancedForCurrentEpisode = true
        // 点下去到页面真正换掉之间，旧页面的时钟还在走（仍在最后几秒），不压住的话提示会立刻又弹出来。
        upNextCancelled = true
        vlcController.upNext = nil
        target.play()
    }

    private func cancelUpNext() {
        upNextCancelled = true
        vlcController.upNext = nil
    }

    /// 用户主动点队列里的某一集。与自动连播走同一个注入点，但历史行为由
    /// 视频页决定（手动点击记一笔导航历史，自动连播不记）。
    /// 换集会新建 view model。详情回来之前先沿用上一页的队列，
    /// 否则"选集"标签会消失一下，右侧栏跳到别的标签。
    func adoptPlaylist(from previous: PlaybackPlaylist?, cid: Int64?) {
        guard playlist == nil, let previous, let cid,
              previous.position(ofBVID: bvid, cid: cid) != nil else { return }
        playlist = previous
        currentPartCID = cid
    }

    func play(_ entry: PlaylistEntry) {
        PlaybackTrace.log("手动选集 -> \(entry.bvid) cid=\(entry.cid)")
        onRequestPlay?(entry)
    }

    private var pauseAfterEnd: Bool { settings?.pauseAfterEnd ?? false }

    /// 正在播放的那一项。
    ///
    /// 判据是 **bvid + cid 都吻合**，而不是只看 bvid：分P 队列里所有项 bvid
    /// 相同，只比 bvid 会让"当前集高亮"永远停在第 1 项。
    var currentEntry: PlaylistEntry? {
        guard let currentPartCID else { return nil }
        return playlist?.entries.first { $0.bvid == bvid && $0.cid == currentPartCID }
    }

    /// 开始加载时播放器的关闭次数。
    private var closeToken = 0

    /// 加载途中用户点了叉号：后面的步骤都不做了。
    private func checkNotClosed() throws {
        if vlcController.closeCount != closeToken { throw CancellationError() }
    }

    func load(quality: Int = 80, autoplay: Bool = true, resumeTime: Double? = nil,
              preferredCID: Int64? = nil) async {
        // `.task` 在取消后会重跑，重跑时不能把已经接手的播放又停掉重来。
        guard !hasLoaded else { return }
        hasLoaded = true
        closeToken = vlcController.closeCount
        Task { [weak self] in
            await self?.loadRelatedVideos()
        }
        // 分P 共用一个 bvid：是不是"正在播的就是它"必须连 cid 一起看。
        let needsPlayerLoadingOverlay = vlcController.bvid != bvid || !vlcController.hasMedia
            || (preferredCID != nil && preferredCID != vlcController.cid)
        var autoplay = autoplay
        if needsPlayerLoadingOverlay {
            // 上一个视频马上停，不要在新页面取流期间接着播；本来就在播的，换过来也接着播。
            autoplay = autoplay || vlcController.isPlaying
            if vlcController.hasMedia { vlcController.stop() }
            vlcController.setVideoLoading(true)
            Self.loader = self
        }
        // 指定了分 P：和详情一起取流，不用等前面几个请求。
        let bvid = bvid
        let prefetched = preferredCID.map { cid in
            (cid: cid, task: Task { try await PlaybackService.shared.streamCandidates(bvid: bvid, cid: cid, quality: quality) })
        }
        isLoading = true; errorMessage = nil; isRegionLocked = false
        selectedQuality = quality
        // 番剧：并行拉分集列表，建好再 applyPlaylist。
        let seasonTask: Task<BangumiSeason?, Never>? = seasonID.map { id in
            Task { try? await APIClient.shared.send(BangumiSeasonEndpoint(seasonID: id)).result }
        }
        do {
            let envelope = try await APIClient.shared.send(VideoDetailEndpoint(bvid: bvid))
            guard envelope.code == 0, let detail = envelope.data, let page = detail.pages.first else {
                throw APIError.server(code: envelope.code, message: envelope.message)
            }
            try checkNotClosed()
            // 历史等入口只给了 bvid：稿件是番剧分集时按番剧打开。
            var redirected: BangumiSeason?
            if seasonID == nil, let episode = detail.bangumiEpisodeID {
                redirected = try? await APIClient.shared.send(BangumiSeasonEndpoint(episodeID: episode)).result
                seasonID = redirected?.seasonID
            }
            // 番剧要在发布 detail 之前拿到：标题一次就是对的。
            var loadedSeason = redirected
            if loadedSeason == nil { loadedSeason = await seasonTask?.value }
            try checkNotClosed()
            bangumiTitle = loadedSeason?.playbackTitle(bvid: bvid)
            let shownPage = detail.pages.first { $0.cid == preferredCID } ?? page
            if let aspect = shownPage.dimension?.aspect { vlcController.videoAspect = aspect }
            self.detail = detail
            if vlcController.loadingCover == nil { vlcController.loadingCover = URL(string: detail.pic.hasPrefix("//") ? "https:\(detail.pic)" : detail.pic.replacingOccurrences(of: "http://", with: "https://")) }
            likeCount = detail.stat.like
            coinCount = detail.stat.coin
            favoriteCount = detail.stat.favorite
            if let notice = detail.chargeNotice {
                // 上一个视频别在提示后面接着播。
                vlcController.stop()
                errorMessage = notice
                isLoading = false
                return
            }
            // 队列必须在换播放项之前建好：`nextEpisode` 是"这一集播完要不要
            // 往下走"的唯一依据，晚一拍就等于第一集播完时还不知道有下一集。
            seasonType = loadedSeason?.type
            if let season = loadedSeason, !season.episodes.isEmpty {
                bangumiPlaylist = Self.makePlaylist(from: season)
                AppState.shared.rememberBangumiEpisodes(season.episodes.map(\.bvid), seasonID: season.seasonID)
            }
            applyPlaylist(detail)
            // 多分P：用户点的是"第 3 个分P"就得播第 3 个，不能一律回落到
            // `pages.first`（那正是"分P 点不动"的成因）。
            // 没指定分P（如从小窗返回）时，沿用正在播的那一P。
            var point: (cid: Int64, seconds: Double)?
            if settings?.rememberProgress != false {
                point = await HistoryReports.resumePoint(aid: detail.aid, bvid: bvid, cid: page.cid)
            }
            // 没指定分 P 时回到上次看的那一 P。
            let wantedCID = preferredCID ?? (vlcController.bvid == bvid ? vlcController.cid : point?.cid)
            let target = detail.pages.first { $0.cid == wantedCID } ?? page
            currentPartCID = target.cid
            // 上面 applyPlaylist 时还不知道实际要播哪一 P（会拿上一个视频的 cid 或第 1 P 去定位，
            // 分P 就找不到「下一P」而落到相关推荐），定下 P 之后必须按它重算一次队列。
            applyPlaylist(detail)
            if vlcController.bvid == bvid, vlcController.cid == target.cid, vlcController.hasMedia {
                // 正在播的就是它，但原来那一页没留住（例如还没加载完就离开了）：
                // 只补页面数据，不重新载入播放器。
                selectedQuality = vlcController.selectedQuality
                availableQualities = vlcController.qualityOptions
                isLoading = false
            } else {
                try await replacePlayerItem(cid: target.cid, quality: selectedQuality,
                                            preservingTime: false, autoplay: autoplay,
                                            prefetched: prefetched?.cid == target.cid ? prefetched?.task : nil,
                                            // 上次停在结尾附近（最后 30 秒 / 8%，多半是片尾黑场）就当没看过，从头播；
                                            // 否则「立即播放 / 连播」会直接落在片尾，看起来像黑屏。
                                            resumeTime: point.flatMap { saved in
                                                saved.cid == target.cid && HistoryReports.shouldResume(seconds: saved.seconds, duration: target.duration)
                                                    && saved.seconds < Double(target.duration) - Swift.max(30, Double(target.duration) * 0.08) ? saved.seconds : nil
                                            } ?? resumeTime)
            }
            configureDanmakuLoading(cid: target.cid, duration: target.duration)
        } catch {
            // 已经关掉：播放器可能正给别的视频用，不要碰它。
            guard vlcController.closeCount == closeToken else { isLoading = false; return }
            let error = await BangumiRegion.explain(error, bvid: bvid, seasonID: seasonID)
            guard vlcController.closeCount == closeToken else { isLoading = false; return }
            if Self.loader === self { vlcController.setVideoLoading(false) }
            isRegionLocked = APIError.isRegionLocked(error)
            hasLoaded = false   // 「重试」要能重新走一遍
            // 上一个视频别在提示后面接着播。
            if isRegionLocked { vlcController.stop() }
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    /// 拉取相关推荐。
    ///
    /// 失败/返回空时旧实现是"静默什么都不做"，而这个请求每个视频页只跑一次，
    /// 所以一次瞬时失败 == 这一整页再也看不到相关推荐，而且没有任何提示、不会重试。
    /// 现在失败会记下 `relatedVideosFailed`，由界面给一个"重试"入口。
    func loadRelatedVideos() async {
        guard !isLoadingRelatedVideos, relatedVideos.isEmpty else { return }
        isLoadingRelatedVideos = true
        defer { isLoadingRelatedVideos = false }
        do {
            let response = try await APIClient.shared.send(RelatedVideosEndpoint(bvid: bvid))
            guard response.code == 0 else {
                relatedVideosFailed = true
                return
            }
            relatedVideos = response.data
                .filter { $0.bvid != bvid }
                .prefix(12)
                .map(Video.init)
            relatedVideosFailed = relatedVideos.isEmpty
            refreshNextTitle()
        } catch {
            // Recommendations are supplementary. A transient failure must not
            // replace the detail/player error state or interrupt playback ——
            // 但要把失败记下来，让界面能提示并重试。
            relatedVideosFailed = true
        }
    }

    /// 番剧分集 → 播放队列（正片在前；PV/花絮等 `section` 不在 `episodes` 里，不会混入）。
    private static func makePlaylist(from season: BangumiSeason) -> PlaybackPlaylist {
        let entries = season.episodes.enumerated().map { offset, ep in
            PlaylistEntry(index: offset + 1, bvid: ep.bvid, aid: ep.aid, cid: ep.cid,
                          title: ep.showTitle.isEmpty ? "第\(ep.number)话 \(ep.longTitle)" : ep.showTitle,
                          duration: ep.durationSeconds)
        }
        return PlaybackPlaylist(source: .season(title: season.title), entries: entries)
    }

    /// 根据稿件详情建立播放队列，并算出"下一集"。
    ///
    /// 再进同一个视频页（比如从 Mini Player 回来）要重算一次：那时 `detail`
    /// 是刚拿到的，队列仍是同一份，但 `hasAdvancedForCurrentEpisode` 是新的
    /// view model 的，必须放开闸门，否则这一集播完不会再续。
    private func applyPlaylist(_ detail: VideoDetailPayload) {
        let playlist = bangumiPlaylist ?? PlaybackPlaylist.make(from: detail, currentBVID: bvid)
        self.playlist = playlist
        // 队列定位优先用"本次实际要播的分P cid"，它比 `vlcController.cid` 更及时
        // （后者要等播放器换完 media 才更新，界面高亮会慢一拍）。
        let anchorCID = currentPartCID ?? vlcController.cid ?? detail.pages.first?.cid
        let next: PlaylistEntry?
        if let playlist, let anchorCID {
            next = playlist.next(afterBVID: bvid, cid: anchorCID)
        } else {
            next = nil
        }
        nextEpisode = next
        // 播放器只负责把"下一集叫什么"显示出来，所以只把标题给它。
        refreshNextTitle()
        hasAdvancedForCurrentEpisode = false
        PlaybackTrace.log("playlist bvid=\(bvid) source=\(String(describing: playlist?.source)) count=\(playlist?.count ?? 0) current=\(currentPartCID.map(String.init) ?? "-") next=\(next?.bvid ?? "-")")
    }

    private func configureDanmakuLoading(cid: Int64, duration: Int) {
        danmakuCID = cid
        danmakuDuration = duration
        loadedDanmakuSegments.removeAll()
        loadingDanmakuSegments.removeAll()
        danmakuRetryAfter.removeAll()
        danmaku = []
        vlcController.danmakuMessages = []
        loadDanmakuIfNeeded(at: vlcController.timeSeconds)
    }

    /// 弹幕列表和播放时钟都是共用的：播放器里不是这一个视频时，既不加载也不写入。
    private func isPlaying(cid: Int64) -> Bool {
        danmakuCID == cid && vlcController.bvid == bvid && vlcController.cid == cid
    }

    private func loadDanmakuIfNeeded(at playbackTime: TimeInterval) {
        guard let cid = danmakuCID, isPlaying(cid: cid), playbackTime.isFinite else { return }
        let segmentLength = DanmakuService.segmentDuration
        let totalSegments = max(1, Int(ceil(Double(danmakuDuration) / segmentLength)))
        let currentSegment = min(totalSegments, max(1, Int(playbackTime / segmentLength) + 1))
        requestDanmakuSegment(currentSegment, cid: cid)

        let currentSegmentEnd = Double(currentSegment) * segmentLength
        if playbackTime >= currentSegmentEnd - danmakuPrefetchLeadTime,
           currentSegment < totalSegments {
            requestDanmakuSegment(currentSegment + 1, cid: cid)
        }
    }

    private func requestDanmakuSegment(_ segment: Int, cid: Int64) {
        guard !loadedDanmakuSegments.contains(segment),
              !loadingDanmakuSegments.contains(segment),
              danmakuRetryAfter[segment, default: .distantPast] <= Date() else { return }
        loadingDanmakuSegments.insert(segment)

        Task { [weak self] in
            do {
                let messages = try await DanmakuService.shared.load(cid: cid, segment: segment)
                guard let self, self.danmakuCID == cid else { return }
                self.loadingDanmakuSegments.remove(segment)
                guard self.isPlaying(cid: cid) else { return }
                self.loadedDanmakuSegments.insert(segment)
                self.danmakuRetryAfter.removeValue(forKey: segment)

                let fresh = Set(messages.map(\.id))
                self.danmaku = (self.danmaku.filter { !fresh.contains($0.id) } + messages).sorted { $0.time < $1.time }
                self.vlcController.danmakuMessages = self.danmaku
            } catch {
                guard let self, self.danmakuCID == cid else { return }
                self.loadingDanmakuSegments.remove(segment)
                // Playback time updates frequently. Delay retries so a temporary
                // network failure cannot turn into a burst of segment requests.
                self.danmakuRetryAfter[segment] = Date().addingTimeInterval(30)
            }
        }
    }

    func changeQuality(_ quality: Int) async {
        guard let cid = currentPartCID ?? detail?.pages.first?.cid,
              quality != vlcController.selectedQuality else { return }
        guard vlcController.hasVIPAccess || !vlcController.vipRequiredQualities.contains(quality) else {
            return
        }
        settings?.defaultQuality = CodecSelector.defaultQuality(afterPicking: quality)
        closeToken = vlcController.closeCount
        qualityRequestGeneration += 1
        let requestGeneration = qualityRequestGeneration
        // 记下操作这一刻的进度并定格，新清晰度从同一位置接上。
        let frozen = (time: vlcController.timeSeconds, playing: vlcController.isPlaying)
        if frozen.playing { vlcController.togglePlayback() }
        vlcController.setVideoLoading(true, message: "正在切换清晰度…")
        do {
            // Keep the current media and player view completely untouched while
            // the replacement URLs are being requested. Publishing loading or
            // selection state here can rebuild RootView's preference overlay and
            // reparent VLC's persistent drawable before the new stream is ready.
            try await replacePlayerItem(
                cid: cid,
                quality: quality,
                preservingTime: true,
                autoplay: true,
                showsLoadingIndicator: false,
                qualityRequestGeneration: requestGeneration,
                frozen: frozen
            )
        } catch {
            guard requestGeneration == qualityRequestGeneration, vlcController.closeCount == closeToken else { return }
            vlcController.setVideoLoading(false)
            errorMessage = error.localizedDescription
            // 没换成：旧流还在，接着放。
            if frozen.playing, !vlcController.isPlaying { vlcController.togglePlayback() }
        }
    }

    private func replacePlayerItem(cid: Int64, quality: Int, preservingTime: Bool,
                                   autoplay: Bool, prefetched: Task<PlaybackService.StreamCandidates, Error>? = nil, resumeTime: Double? = nil,
                                   showsLoadingIndicator: Bool = true,
                                   qualityRequestGeneration: Int? = nil,
                                   frozen: (time: Double, playing: Bool)? = nil) async throws {
        if showsLoadingIndicator { isLoading = true }
        // 取流时保留**全部候选节点**：B 站 CDN 会间歇性拒服务，失败要能换节点。
        let candidates: PlaybackService.StreamCandidates
        if let prefetched { candidates = try await prefetched.value }
        else { candidates = try await PlaybackService.shared.streamCandidates(bvid: bvid, cid: cid, quality: quality) }
        try Task.checkCancellation()
        try checkNotClosed()
        let payload = candidates.payload
        if let qualityRequestGeneration,
           qualityRequestGeneration != self.qualityRequestGeneration { return }
        // The old stream keeps playing while the replacement URL is fetched.
        // Capture its latest state immediately before swapping media so the
        // quality change does not jump back by the request duration.
        let oldTime = vlcController.timeSeconds
        let wasPlaying = frozen?.playing ?? vlcController.isPlaying
        let currentRate = vlcController.speed
        let acceptedNames = Dictionary(
            uniqueKeysWithValues: zip(payload.acceptQuality, payload.acceptDescription)
        )
        if let formats = payload.supportFormats, !formats.isEmpty {
            availableQualities = formats.map {
                ($0.quality, $0.newDescription ?? acceptedNames[$0.quality] ?? "清晰度 \($0.quality)")
            }
        } else {
            availableQualities = Array(zip(payload.acceptQuality, payload.acceptDescription)).map { ($0.0, $0.1) }
        }
        availableQualities.removeAll { !CodecSelector.canPresent(quality: $0.0) }
        let serverVIPQualities = payload.supportFormats?
            .filter { $0.needVIP == true }
            .map(\.quality) ?? []
        // Some playurl responses omit need_vip for 4K even though the account
        // is not entitled to request it. Keep the known 4K tier protected too.
        vlcController.vipRequiredQualities = Set(serverVIPQualities).union([120])
        selectedQuality = candidates.videoStream.id
        vlcController.qualityOptions = availableQualities
        vlcController.selectedQuality = selectedQuality
        let startTime = frozen?.time ?? (preservingTime && oldTime > 0 ? oldTime : resumeTime)
        PlayerLog.write("[切集] 载入 bvid=\(bvid) cid=\(cid) startTime=\(startTime.map { String(format: "%.1f", $0) } ?? "nil") resumeTime=\(resumeTime.map { String(format: "%.1f", $0) } ?? "nil") 来自冻结=\(frozen != nil)")
        // 逐个节点尝试；全部失败时控制器会给出错误提示。
        let loaded = await vlcController.load(
            videoURLs: candidates.video, audioURLs: candidates.audio, bvid: bvid,
            title: bangumiTitle ?? detail?.title ?? "", artist: detail?.owner.name ?? "",
            artworkURL: detail.flatMap { URL(string: $0.pic.hasPrefix("//") ? "https:\($0.pic)" : $0.pic.replacingOccurrences(of: "http://", with: "https://")) },
            aid: detail?.aid ?? 0, cid: cid,
            duration: (detail?.pages.first { $0.cid == cid } ?? detail?.pages.first)?.duration ?? 0,
            autoplay: frozen?.playing ?? (wasPlaying || (!preservingTime && autoplay)), startTime: startTime
        )
        if loaded { vlcController.setRate(currentRate) }
        if showsLoadingIndicator { isLoading = false }
    }

    func setRate(_ rate: Float) {
        vlcController.setRate(rate)
    }

    func loadInteractionState() async {
        guard let aid = detail?.aid else { return }
        guard let relation = try? await fetchRelation(aid: aid) else { return }
        apply(relation)
    }

    func toggleLike() async throws -> Bool {
        guard let aid = detail?.aid else { throw APIError.invalidResponse }
        try await AuthService.shared.prepareAuthenticatedRequest()
        let csrf = try requireCSRFToken()
        let relation = try await fetchRelation(aid: aid)
        let newValue = !relation.like
        let response = try await APIClient.shared.send(LikeVideoEndpoint(
            aid: aid,
            isLike: newValue,
            csrf: csrf
        ))
        try validate(response)
        isLiked = newValue
        likeCount = max(0, likeCount + (newValue ? 1 : -1))
        return newValue
    }

    func addCoins(_ count: Int) async throws {
        guard count == 1 || count == 2 else {
            throw APIError.server(code: -1, message: "投币数量无效")
        }
        guard let aid = detail?.aid else { throw APIError.invalidResponse }
        try await AuthService.shared.prepareAuthenticatedRequest()
        // `select_like` 由端点固定为 "1"：B 站语义是"投币时若未点赞则一并点赞"，
        // 旧值恒为 "0" 导致投币永远不会连带点赞。
        let response = try await APIClient.shared.send(CoinVideoEndpoint(
            aid: aid,
            count: count,
            csrf: try requireCSRFToken()
        ))
        try validate(response)
        userCoinCount += count
        coinCount += count
        // 服务端可能因为这次投币把点赞状态也改了，重新拉一次关系状态，
        // 免得界面显示"已投币但未点赞"与服务端不一致。
        if let relation = try? await fetchRelation(aid: aid) { apply(relation) }
    }

    // MARK: - 一键三连

    /// 一键三连的结果：记录实际做成了哪些、哪一步失败。
    struct TripleResult {
        var liked = false
        var coined = false
        var favorited = false
        var errors: [String] = []

        var summary: String {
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
    }

    /// 一键三连：点赞 + 投币 + 收藏。
    ///
    /// 几个刻意的设计：
    /// - **只补齐，不撤销**：已经点过赞的视频不会被"取消点赞"（`toggleLike` 是取反语义，
    ///   三连不能复用它）。
    /// - **投币先试 2 枚，硬币不足再退 1 枚**：这也是 B 站自己的行为。
    /// - **三步互相独立**：某一步失败不影响其余两步，最后把失败项写进结果里。
    func tripleAction(user: AuthenticatedUser) async throws -> TripleResult {
        guard let aid = detail?.aid else { throw APIError.invalidResponse }
        try await AuthService.shared.prepareAuthenticatedRequest()

        var result = TripleResult()
        let relation = try? await fetchRelation(aid: aid)

        // 1) 点赞
        if relation?.like == true {
            result.liked = isLiked
        } else {
            do {
                try await performLike(aid: aid)
                result.liked = true
            } catch {
                result.errors.append("点赞失败：\(error.localizedDescription)")
            }
        }

        // 2) 投币
        if (relation?.coin ?? 0) > 0 {
            result.coined = userCoinCount > 0
        } else {
            let balance = try? await fetchCoinBalance()
            if let balance, balance <= 0 {
                result.errors.append("投币失败：硬币不足")
            } else {
                // 想给 2 枚；不够就退到 1 枚；都不够才算失败。
                for attempt in [2, 1] {
                    if let balance, balance < Double(attempt) { continue }
                    do {
                        try await addCoins(attempt)
                        result.coined = true
                        break
                    } catch {
                        if attempt == 1 {
                            result.errors.append("投币失败：\(error.localizedDescription)")
                        }
                    }
                }
                if !result.coined, balance == nil {
                    result.errors.append("投币失败：无法确认硬币余额")
                }
            }
        }

        // 3) 收藏
        if relation?.favorite == true {
            result.favorited = isFavorited
        } else {
            do {
                try await FavoriteService.addToDefaultFolder(aid: aid, mid: user.id)
                favoritesChanged(was: false, now: true)
                result.favorited = true
            } catch {
                result.errors.append("收藏失败：\(error.localizedDescription)")
            }
        }

        if let relation = try? await fetchRelation(aid: aid) { apply(relation) }
        return result
    }

    /// 当前用户的硬币数（`/x/web-interface/nav` 的 `data.money`）。
    private func fetchCoinBalance() async throws -> Double? {
        let response = try await APIClient.shared.send(CurrentUserEndpoint())
        return response.data?.money
    }

    private func performLike(aid: Int64) async throws {
        let csrf = try requireCSRFToken()
        let response = try await APIClient.shared.send(LikeVideoEndpoint(
            aid: aid,
            isLike: true,
            csrf: csrf
        ))
        try validate(response)
        isLiked = true
        likeCount += 1
    }

    /// 「收藏到」面板提交后。
    func favoritesChanged(was: Bool, now: Bool) {
        isFavorited = now
        if was != now { favoriteCount = max(0, favoriteCount + (now ? 1 : -1)) }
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

    private func requireCSRFToken() throws -> String {
        guard let value = HTTPCookieStorage.shared.cookies?
            .first(where: { $0.name == "bili_jct" && $0.domain.hasSuffix("bilibili.com") })?
            .value else {
            throw APIError.server(code: -1, message: "登录状态异常，请重新登录后再试")
        }
        return value
    }

    private func validate(_ response: VideoActionResponse) throws {
        guard response.code == 0 else {
            throw APIError.server(code: response.code, message: response.message)
        }
    }

    private func validate(_ response: LibraryActionResponse) throws {
        guard response.code == 0 else {
            throw APIError.server(code: response.code, message: response.message)
        }
    }
}
