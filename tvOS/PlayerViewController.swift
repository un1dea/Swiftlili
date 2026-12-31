import AVKit
import Combine
import VideoToolbox
import UIKit
import SwiftliliKit

/// 播放页：系统播放器（遥控器拖进度、快进快退都是现成的），上面叠一层弹幕；
/// 清晰度、弹幕开关、分 P 放在播放条的菜单里。
@MainActor
final class PlayerViewController: AVPlayerViewController, @preconcurrency AVPlayerViewControllerDelegate {
    private var video: Video
    /// 番剧播放时非空：连播和内容标签都走分集列表。
    private var season: BangumiSeason?
    private var detail: VideoDetailPayload?
    private var pageIndex = 0
    private var qualities: [(qn: Int, title: String)] = []
    private var quality = 0
    private var preferredQuality = UserDefaults.standard.object(forKey: "quality") as? Int ?? 80
    private let canvas = DanmakuCanvasView(frame: .zero)
    private var segments = Set<Int>()
    private var comments: [DanmakuMessage] = []
    private var timeObserver: Any?
    private var statusObservers = Set<AnyCancellable>()
    private var loadTask: Task<Void, Never>?
    private var generation = 0
    private var lastHeartbeat = Date.distantPast
    private var startTimestamp = Int(Date().timeIntervalSince1970)
    private var related = RelatedViewController(title: "相关推荐")
    private var relatedVideos: [Video] = []
    private let spinner = UIActivityIndicatorView(style: .large)
    private var proposalTask: Task<Void, Never>?
    private var endObserver: AnyCancellable?
    /// 在“即将播放”上点了取消：播完后不再自动切。
    private var declinedNext = false

    init(video: Video, season: BangumiSeason? = nil) {
        self.video = video
        self.season = season
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        if let overlay = contentOverlayView {
            canvas.frame = overlay.bounds
            canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            overlay.addSubview(canvas)
            spinner.color = .white
            spinner.center = CGPoint(x: overlay.bounds.midX, y: overlay.bounds.midY)
            spinner.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
            overlay.addSubview(spinner)
        }
        DanmakuSettings.apply(to: canvas)
        delegate = self
        installRelated()
        player = AVPlayer()
        canvas.currentTime = { [weak self] in
            let t = self?.player?.currentTime().seconds ?? 0
            return t.isFinite ? t : 0
        }
        canvas.isPlaying = { [weak self] in self?.player?.timeControlStatus == .playing }
        timeObserver = player?.addPeriodicTimeObserver(forInterval: CMTime(seconds: 2, preferredTimescale: 600), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        player?.publisher(for: \.timeControlStatus).sink { [weak self] status in
            if status == .playing { self?.spinner.stopAnimating() }
            // 起播就上报一次（历史里立刻有这条记录），暂停时再报一次落下进度；
            // 之前只靠 2 秒一次的 tick 里"间隔满 15 秒"才报，刚打开 / 刚暂停就退出的视频进不了历史。
            if let self {
                if status == .playing, self.lastHeartbeat == .distantPast { self.heartbeat() }
                else if status == .paused, self.lastHeartbeat != .distantPast { self.heartbeat() }
            }
            // 起播阶段不预取分片，开始播放后再打开，避免和当前分片抢带宽。
            if status == .playing { LocalHLSBridge.shared.setPrefetchEnabled(true) }
        }.store(in: &statusObservers)
        start()
    }

    /// 在这里上报：要赶在返回后的历史列表刷新之前发出。
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isBeingDismissed { heartbeat() }
    }

    private var watchdog: PlaybackWatchdog?

    /// 长时间断网后在原位置重新装载（见 `PlaybackWatchdog`）。
    private func watchStream() {
        guard watchdog == nil, let player else { return }
        watchdog = PlaybackWatchdog(player: player, isLive: { false }) { [weak self] in
            guard let self, let time = self.player?.currentTime().seconds, time.isFinite else { return }
            load(page: pageIndex, resumeAt: time, exact: true)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed else { return }
        saveProgress()
        loadTask?.cancel()
        proposalTask?.cancel()
        if let timeObserver { player?.removeTimeObserver(timeObserver); self.timeObserver = nil }
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        watchdog?.stop(); watchdog = nil
        LocalHLSBridge.shared.cancelAllPending()
    }

    /// 在同一个播放页里换一个视频（相关推荐 / 自动连播）。
    private func open(_ next: Video) {
        heartbeat()
        saveProgress()
        loadTask?.cancel(); proposalTask?.cancel()
        generation += 1
        player?.replaceCurrentItem(with: nil)
        video = next
        detail = nil; pageIndex = 0
        segments = []; comments = []; canvas.messages = []; canvas.specialMessages = []
        relatedVideos = []
        // 重建面板：沿用旧卡片会残留焦点放大状态，所有卡片挤在一起。
        installRelated()
        startTimestamp = Int(Date().timeIntervalSince1970)
        lastHeartbeat = .distantPast
        start()
    }

    private func installRelated() {
        related = RelatedViewController(title: season == nil ? "相关推荐" : "选集")
        related.onSelect = { [weak self] video in self?.open(video) }
        customInfoViewControllers = [related]
    }

    private func loadRelated() {
        if let season {
            related.show(season.episodes.map(\.asVideo), current: video.bvid)
            proposeNext()
            return
        }
        let bvid = video.bvid
        Task {
            guard let response = try? await APIClient.shared.send(RelatedVideosEndpoint(bvid: bvid)),
                  response.code == 0, bvid == video.bvid else { return }
            relatedVideos = response.data.map(Video.init)
            related.show(relatedVideos)
            proposeNext()
        }
    }

    private func start() {
        spinner.startAnimating()
        loadTask = Task {
            do {
                let response = try await APIClient.shared.send(VideoDetailEndpoint(bvid: video.bvid))
                guard response.code == 0, let data = response.data, !data.pages.isEmpty else {
                    throw APIError.server(code: response.code, message: response.message)
                }
                // 历史等入口只给了 bvid：稿件是番剧分集时带上选集。
                if season == nil, let episode = data.bangumiEpisodeID,
                   let found = try? await APIClient.shared.send(BangumiSeasonEndpoint(episodeID: episode)).result {
                    season = found
                    related.title = "选集"
                }
                detail = data
                loadRelated()
                if let notice = data.chargeNotice { return showChargeNotice(notice) }
                // 回到账号里上次看的那一 P 和位置；查不到再用入口带来的位置。
                var index = 0, start = video.resumeSeconds.map(Double.init)
                if let first = data.pages.first,
                   let point = await HistoryReports.resumePoint(aid: data.aid, bvid: video.bvid, cid: first.cid),
                   let found = data.pages.firstIndex(where: { $0.cid == point.cid }),
                   HistoryReports.shouldResume(seconds: point.seconds, duration: data.pages[found].duration) {
                    (index, start) = (found, point.seconds)
                }
                load(page: index, resumeAt: start)
            } catch {
                fail(await BangumiRegion.explain(error, bvid: video.bvid, seasonID: season?.seasonID))
            }
        }
    }

    /// `exact`：切清晰度，原样接着放；续播则忽略紧挨开头 / 结尾的位置。
    private func load(page index: Int, resumeAt: Double?, exact: Bool = false) {
        guard let detail, detail.pages.indices.contains(index) else { return }
        loadTask?.cancel()
        generation += 1
        let current = generation
        if index != pageIndex || comments.isEmpty {
            segments = []; comments = []; canvas.messages = []; canvas.specialMessages = []
        }
        pageIndex = index
        proposalTask?.cancel()
        spinner.startAnimating()
        canvas.isHidden = false
        let cid = detail.pages[index].cid
        player?.pause()
        LocalHLSBridge.shared.setPrefetchEnabled(false)
        LocalHLSBridge.shared.cancelAllPending()
        watchStream()
        loadTask = Task {
            do {
                let streams = try await PlaybackService.shared.streamCandidates(bvid: video.bvid, cid: cid, quality: preferredQuality)
                let chosen: DASHStream? = streams.videoStream
                quality = chosen?.id ?? streams.payload.quality
                let present = Set(streams.payload.dash.video.map(\.id))
                qualities = zip(streams.payload.acceptQuality, streams.payload.acceptDescription)
                    .filter { present.contains($0.0) && CodecSelector.canPresent(quality: $0.0) }.map { (qn: $0.0, title: $0.1) }
                // 有 HEVC 硬解时同一清晰度优先用 HEVC（更省带宽）；没有这一路就沿用默认的 AVC。
                var videoURLs = streams.video
                if VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC),
                   let hevc = streams.payload.dash.video.filter({ $0.id == quality && $0.codecid == 12 })
                       .max(by: { $0.bandwidth < $1.bandwidth }) {
                    let urls = PlaybackService.shared.candidateURLs(for: hevc)
                    if !urls.isEmpty { videoURLs = urls }
                }
                // 外挂字幕：转成 WebVTT 字幕轨交给系统播放器（AVPlayerViewController 自带字幕菜单与渲染）。
                let subtitles = await SubtitleService.load(aid: detail.aid, bvid: video.bvid, cid: cid)
                let url = try await prepare(video: videoURLs, audio: streams.audio, subtitles: subtitles)
                guard current == generation, !Task.isCancelled else { return }
                let item = AVPlayerItem(url: url)
                item.preferredForwardBufferDuration = 30
                item.externalMetadata = metadata()
                item.publisher(for: \.status).sink { [weak self, weak item] status in
                    guard status == .failed, let error = item?.error else { return }
                    Task { @MainActor in self?.fail(error) }
                }.store(in: &statusObservers)
                var resumeAt = resumeAt
                if resumeAt == nil, let point = await HistoryReports.resumePoint(aid: detail.aid, bvid: video.bvid, cid: cid), point.cid == cid,
                   let page = detail.pages.first(where: { $0.cid == cid }),
                   HistoryReports.shouldResume(seconds: point.seconds, duration: page.duration) {
                    resumeAt = point.seconds
                }
                guard current == generation else { return }
                declinedNext = false
                endObserver = NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] _ in MainActor.assumeIsolated { self?.playNext(after: current) } }
                player?.replaceCurrentItem(with: item)
                selectDefaultSubtitle(in: item, subtitles: subtitles)
                addChapterMarkers(to: item, aid: detail.aid, bvid: video.bvid, cid: cid)
                if let resumeAt, exact ? resumeAt > 0 : resumeAt > 5 && resumeAt < Double(detail.pages[index].duration) - 5 {
                    await item.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                }
                guard current == generation else { return }
                player?.play()
                rebuildMenu()
                proposeNext()
                tick()
            } catch is CancellationError {
            } catch {
                if current == generation { fail(error) }
            }
        }
    }

    /// 某个 CDN 节点不通时依次换备用节点。
    private func prepare(video: [URL], audio: [URL], subtitles: [SubtitleFile]) async throws -> URL {
        var lastError: Error = APIError.server(code: -1, message: "没有可用的播放地址")
        for k in 0..<min(4, max(video.count, audio.count)) {
            try Task.checkCancellation()
            do {
                return try await LocalHLSBridge.shared.prepare(
                    video: video[k % video.count], audio: audio[k % audio.count],
                    headers: Self.streamHeaders(), subtitles: subtitles)
            } catch is CancellationError { throw CancellationError() }
            catch { lastError = error }
        }
        throw lastError
    }

    /// 章节交给系统播放器：进度条上的分段标记和「章节」面板都是它自带的。先放标题，缩略图下完再换上。
    private func addChapterMarkers(to item: AVPlayerItem, aid: Int64, bvid: String, cid: Int64) {
        Task { @MainActor [weak item] in
            let chapters = await ChapterService.load(aid: aid, bvid: bvid, cid: cid)
            guard !chapters.isEmpty else { return }
            item?.navigationMarkerGroups = [Self.markerGroup(chapters, artwork: [:])]
            var artwork: [Double: Data] = [:]
            await withTaskGroup(of: (Double, Data?).self) { group in
                for chapter in chapters {
                    guard let url = chapter.imageURL else { continue }
                    group.addTask { (chapter.start, try? await URLSession.shared.data(from: url).0) }
                }
                for await (start, data) in group { artwork[start] = data }
            }
            guard !artwork.isEmpty else { return }
            item?.navigationMarkerGroups = [Self.markerGroup(chapters, artwork: artwork)]
        }
    }

    private static func markerGroup(_ chapters: [VideoChapter], artwork: [Double: Data]) -> AVNavigationMarkersGroup {
        func metadata(_ identifier: AVMetadataIdentifier, _ value: NSCopying & NSObjectProtocol) -> AVMutableMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value
            item.extendedLanguageTag = "und"
            return item
        }
        let groups = chapters.map { chapter in
            var items = [metadata(.commonIdentifierTitle, chapter.title as NSString)]
            if let data = artwork[chapter.start] { items.append(metadata(.commonIdentifierArtwork, data as NSData)) }
            return AVTimedMetadataGroup(items: items, timeRange: CMTimeRange(
                start: CMTime(seconds: chapter.start, preferredTimescale: 600),
                end: CMTime(seconds: chapter.end, preferredTimescale: 600)))
        }
        return AVNavigationMarkersGroup(title: nil, timedNavigationMarkers: groups)
    }

    /// 默认关闭字幕；有非 AI 的中文字幕时自动打开它。
    private func selectDefaultSubtitle(in item: AVPlayerItem, subtitles: [SubtitleFile]) {
        guard !subtitles.isEmpty else { return }
        let autoName = subtitles.first { !$0.isAI && $0.language.lowercased().hasPrefix("zh") }?.name
        Task { @MainActor in
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return }
            item.select(autoName.flatMap { name in group.options.first { $0.displayName == name } }, in: group)
        }
    }

    private static func streamHeaders() -> [String: String] {
        let cookies = (HTTPCookieStorage.shared.cookies ?? []).filter { $0.domain.hasSuffix("bilibili.com") }
        var headers = [
            "Referer": "https://www.bilibili.com/",
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
        ]
        let value = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        if !cookies.isEmpty, !value.contains(",") { headers["Cookie"] = value }
        return headers
    }

    private func metadata() -> [AVMetadataItem] {
        [(AVMetadataIdentifier.commonIdentifierTitle, season.flatMap { s in s.episodes.first { $0.bvid == video.bvid }?.displayName } ?? detail?.title ?? video.title),
         (.iTunesMetadataTrackSubTitle, season?.title ?? detail?.owner.name ?? video.creator),
         (.commonIdentifierDescription, detail?.desc ?? "")].map { identifier, value in
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            item.extendedLanguageTag = "und"
            return item
        }
    }

    // MARK: 自动连播

    /// 下一个播什么：下一分 P → 合集下一集 → 第一个相关推荐。
    private func nextUp() -> (title: String, cover: URL?, play: () -> Void)? {
        guard let detail else { return nil }
        if let season {
            guard let i = season.episodes.firstIndex(where: { $0.bvid == video.bvid }),
                  season.episodes.indices.contains(i + 1) else { return nil } // 最后一集不接无关视频
            let next = season.episodes[i + 1].asVideo
            return (next.title, next.thumbnailURL, { [weak self] in self?.open(next) })
        }
        if detail.pages.indices.contains(pageIndex + 1) {
            let index = pageIndex + 1
            return ("P\(index + 1) \(detail.pages[index].part)", video.thumbnailURL, { [weak self] in self?.load(page: index, resumeAt: nil) })
        }
        let episodes = detail.season?.sections.flatMap(\.episodes) ?? []
        if let i = episodes.firstIndex(where: { $0.bvid == video.bvid }), episodes.indices.contains(i + 1) {
            let episode = episodes[i + 1]
            let next = Video(id: episode.bvid, title: episode.title, creator: detail.owner.name, views: "", published: "",
                             duration: "", thumbnailURL: nil, ownerID: detail.owner.mid)
            return (episode.title, nil, { [weak self] in self?.open(next) })
        }
        guard let first = relatedVideos.first(where: { $0.bvid != video.bvid }) else { return nil }
        return (first.title, first.thumbnailURL, { [weak self] in self?.open(first) })
    }

    private func proposeNext() {
        proposalTask?.cancel()
        guard let detail, detail.pages.indices.contains(pageIndex), let item = player?.currentItem, let next = nextUp() else { return }
        let duration = Double(detail.pages[pageIndex].duration)
        guard duration > 20 else { return }
        let current = generation
        proposalTask = Task {
            var image: UIImage?
            if let cover = next.cover { image = await Thumbnails.load(cover) }
            guard current == generation, !Task.isCancelled else { return }
            let proposal = AVContentProposal(contentTimeForTransition: CMTime(seconds: duration - 10, preferredTimescale: 600),
                                             title: next.title, previewImage: image)
            item.nextContentProposal = proposal
        }
    }

    /// 播完自动切下一个。“即将播放”还在屏幕上时经由它接受，界面一起收掉。
    /// 不用系统的 `automaticAcceptanceInterval`：它从播完才开始计时，自定义界面上又没有倒计时，看着像卡住。
    private func playNext(after finished: Int) {
        guard finished == generation, !declinedNext else { return }
        if let proposal = contentProposalViewController, proposal.viewIfLoaded?.window != nil {
            proposal.dismissContentProposal(for: .accept, animated: true, completion: nil)
        } else {
            canvas.isHidden = false
            nextUp()?.play()
        }
    }

    func playerViewController(_ controller: AVPlayerViewController, shouldPresent proposal: AVContentProposal) -> Bool {
        controller.contentProposalViewController = NextUpViewController()
        canvas.isHidden = true // 弹幕层不随画面缩小，会盖住提议界面
        return true
    }

    func playerViewController(_ controller: AVPlayerViewController, didAccept proposal: AVContentProposal) {
        canvas.isHidden = false
        nextUp()?.play()
    }

    func playerViewController(_ controller: AVPlayerViewController, didReject proposal: AVContentProposal) {
        declinedNext = true
        canvas.isHidden = false
    }

    // MARK: 播放条菜单

    private func rebuildMenu() {
        var items: [UIMenuElement] = []
        items.append(UIMenu(title: "清晰度", image: UIImage(systemName: "sparkles.tv"), children: qualities.map { option in
            UIAction(title: option.title, state: option.qn == quality ? .on : .off) { [weak self] _ in self?.select(quality: option.qn) }
        }))
        items.append(DanmakuSettings.menu(for: canvas) { [weak self] in self?.rebuildMenu() })
        if let pages = detail?.pages, pages.count > 1 {
            items.append(UIMenu(title: "分 P", image: UIImage(systemName: "list.number"), children: pages.enumerated().map { index, page in
                UIAction(title: "P\(index + 1) \(page.part)", state: index == pageIndex ? .on : .off) { [weak self] _ in
                    self?.load(page: index, resumeAt: nil)
                }
            }))
        }
        transportBarCustomMenuItems = items
    }

    private func select(quality qn: Int) {
        guard qn != quality else { return }
        preferredQuality = qn
        UserDefaults.standard.set(qn, forKey: "quality")
        let time = player?.currentTime().seconds
        load(page: pageIndex, resumeAt: time.flatMap { $0.isFinite ? $0 : nil }, exact: true)
    }

    // MARK: 弹幕与播放记录

    private func tick() {
        guard let detail, detail.pages.indices.contains(pageIndex), player?.currentItem != nil else { return }
        let t = player?.currentTime().seconds ?? 0
        let time = t.isFinite ? max(0, t) : 0
        let segment = Int(time / DanmakuService.segmentDuration) + 1
        if segments.insert(segment).inserted {
            let cid = detail.pages[pageIndex].cid, current = generation
            Task {
                guard let loaded = try? await DanmakuService.shared.load(cid: cid, segment: segment) else {
                    segments.remove(segment); return
                }
                guard current == generation else { return }
                comments = (comments + loaded).sorted { $0.time < $1.time }
                canvas.messages = comments.filter { $0.mode != 7 }
                canvas.specialMessages = comments.filter { $0.mode == 7 }
            }
        }
        saveProgress()
        if player?.timeControlStatus == .playing, Date().timeIntervalSince(lastHeartbeat) >= 15 { heartbeat() }
    }

    private func saveProgress() {
        guard let season, let episode = season.episodes.first(where: { $0.bvid == video.bvid }),
              player?.currentItem != nil, let seconds = player?.currentTime().seconds,
              seconds.isFinite, seconds > 5 else { return }
        // 基本看完就指向下一集开头。
        if seconds > Double(episode.durationSeconds) - 30,
           let i = season.episodes.firstIndex(of: episode), season.episodes.indices.contains(i + 1) {
            BangumiProgress.save(seasonID: season.seasonID, epID: season.episodes[i + 1].epID, seconds: 0)
        } else {
            BangumiProgress.save(seasonID: season.seasonID, epID: episode.epID, seconds: Int(seconds))
        }
    }

    private func heartbeat() {
        guard let detail, detail.pages.indices.contains(pageIndex), player?.currentItem != nil,
              let csrf = HTTPCookieStorage.shared.cookies?
                  .first(where: { $0.name == "bili_jct" && $0.domain.hasSuffix("bilibili.com") })?.value,
              let seconds = player?.currentTime().seconds, seconds.isFinite else { return }
        lastHeartbeat = Date()
        let endpoint = HistoryHeartbeatEndpoint(
            aid: detail.aid, bvid: video.bvid, cid: detail.pages[pageIndex].cid, playedTime: Int(seconds),
            realTime: max(0, Int(Date().timeIntervalSince1970) - startTimestamp),
            startTimestamp: startTimestamp, csrf: csrf)
        HistoryReports.send(endpoint)
    }

    private func showChargeNotice(_ notice: String) {
        spinner.stopAnimating()
        let alert = UIAlertController(title: "充电专属视频", message: notice, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "返回", style: .cancel) { [weak self] _ in self?.dismiss(animated: true) })
        // 调试启动时可能早于本页出现，稍等转场结束再弹。
        Task { [weak self] in
            while let self, view.window == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
            if let self, presentedViewController == nil { present(alert, animated: true) }
        }
    }

    private func fail(_ error: Error) {
        spinner.stopAnimating()
        guard presentedViewController == nil else { return }
        if APIError.isRegionLocked(error) {
            let alert = UIAlertController(title: "无法播放", message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "返回", style: .cancel) { [weak self] _ in self?.dismiss(animated: true) })
            return present(alert, animated: true)
        }
        // 无权观看会员集时服务端只回「啥都木有」这类文案，按分集角标说明原因。
        let isMemberOnly = season?.episodes.first { $0.bvid == video.bvid }?.badge.contains("会员") == true
        let message = isMemberOnly
            ? "本集需要大会员。请用已开通大会员的账号登录后观看。" : error.localizedDescription
        let alert = UIAlertController(title: "无法播放", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "重试", style: .default) { [weak self] _ in
            guard let self else { return }
            detail == nil ? start() : load(page: pageIndex, resumeAt: nil)
        })
        alert.addAction(UIAlertAction(title: "返回", style: .cancel) { [weak self] _ in self?.dismiss(animated: true) })
        present(alert, animated: true)
    }
}
