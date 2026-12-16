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
    let seasonID: Int64?
    @Published var episodes: [BangumiEpisode] = []
    private var endObserver: NSObjectProtocol?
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
    let danmaku = DanmakuSession()
    @Published var comments = MobileCommentsModel()
    enum SideTab: Hashable { case related, comments }
    @Published var sideTab: SideTab = .related
    @Published var related: [Video] = []
    @Published var isLoadingRelated = false
    @Published var relatedFailed = false
    @Published var errorMessage: String?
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
    @Published private(set) var shareCount = 0
    @Published var isPerformingAction = false
    private var statusObserver: AnyCancellable?

    init(bvid: String, resumeSeconds: Int? = nil, seasonID: Int64? = nil) {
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
            detail = data
            likeCount = data.stat.like
            coinCount = data.stat.coin
            favoriteCount = data.stat.favorite
            shareCount = data.stat.share
            Task { await loadInteractionState() }
            if seasonID == nil { Task { await loadRelated() } }
            if let seasonID, episodes.isEmpty {
                Task { [weak self] in
                    if let season = try? await APIClient.shared.send(BangumiSeasonEndpoint(seasonID: seasonID)).result {
                        self?.episodes = season.episodes
                    }
                }
            }
            await play(pageIndex: 0)
        } catch is CancellationError {
            // 切标签 / 离开页面会取消正在进行的取流：不是错误，回来时 `load()` 会重新开始。
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            errorMessage = error.localizedDescription
        }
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
        await play(pageIndex: pageIndex, resumeAt: playback.currentTime, keepPlaying: playback.isPlaying, rate: playback.rate)
    }

    /// 听视频 ⇄ 看视频：重新取流（听视频只拉音频），位置、播放状态、倍速不变。
    func setAudioOnly(_ on: Bool) async {
        guard on != isAudioOnly, !isPreparing, let playback else { return }
        // 听视频没有倍速入口：进入时回到 1×（记住原倍速），回到看视频时恢复，免得停在一个看不见也改不了的倍速上。
        let rate: Float
        if on { rateBeforeAudio = playback.rate; rate = 1 } else { rate = rateBeforeAudio ?? playback.rate; rateBeforeAudio = nil }
        if on { playback.isFullscreen = false }       // 听视频没有全屏
        isAudioOnly = on
        await play(pageIndex: pageIndex, resumeAt: playback.currentTime, keepPlaying: playback.isPlaying, rate: rate)
    }

    func play(pageIndex index: Int, resumeAt: Double? = nil, keepPlaying: Bool? = nil, rate keepRate: Float? = nil) async {
        guard let detail, detail.pages.indices.contains(index) else { return }
        pageIndex = index
        isPreparing = true; errorMessage = nil
        defer { isPreparing = false }
        do {
            let cid = detail.pages[index].cid
            let streams = try await PlaybackService.shared.streamCandidates(bvid: bvid, cid: cid, quality: qualityOverride ?? MobileSettings.shared.defaultQuality)
            guard let (video, audio) = streams.first else {
                throw APIError.server(code: -1, message: "没有可用的播放地址")
            }
            // 换清晰度 / 换集：旧流没下完的分片作废，起播阶段不预取（开始播放后由播放器打开），别和新流抢带宽。
            LocalHLSBridge.shared.setPrefetchEnabled(false)
            LocalHLSBridge.shared.cancelAllPending()
            qualities = Self.qualityOptions(from: streams.payload)
            let chosen = CodecSelector.video(from: streams.payload.dash.video, quality: streams.payload.quality)
            // 实际播放的档位以选中的视频流为准：接口回报的 quality 可能不在可选列表里（如请求 4K 却只有 1080P），底栏会因此找不到名称。
            currentQuality = chosen?.id ?? streams.payload.quality
            if let stream = chosen,
               let w = stream.width, let h = stream.height, w > 0, h > 0 {
                aspectRatio = min(max(CGFloat(w) / CGFloat(h), 1.0), 2.4)
                isPortraitVideo = h > w
                if UIDevice.current.userInterfaceIdiom == .phone { OrientationPolicy.shared.setPortraitLocked(isPortraitVideo) }
            }
            // 某个 CDN 节点域名解析失败 / 被拒时，依次换备用节点重试（最多 4 次），别直接报错。
            var master: URL?
            var lastError: Error?
            let attempts = min(4, max(streams.video.count, streams.audio.count))
            for k in 0..<max(1, attempts) {
                try Task.checkCancellation()
                let v = k == 0 ? video : streams.video[k % streams.video.count]
                let a = k == 0 ? audio : streams.audio[k % streams.audio.count]
                do {
                    master = isAudioOnly
                        ? try await LocalHLSBridge.shared.prepareAudioOnly(audio: a, headers: Self.streamHeaders())
                        : try await LocalHLSBridge.shared.prepare(video: v, audio: a, headers: Self.streamHeaders())
                    break
                } catch is CancellationError { throw CancellationError() }
                catch let e as URLError where e.code == .cancelled { throw e }
                catch { lastError = error }
            }
            guard let master else { throw lastError ?? APIError.server(code: -1, message: "没有可用的播放地址") }
            let wasFullscreen = playback?.isFullscreen ?? false
            let item = AVPlayerItem(asset: AVURLAsset(url: master))
            item.preferredForwardBufferDuration = 30      // 只往前缓冲约 30 秒，随播放往后推（默认策略会把低码率视频整个缓冲完）
            statusObserver = item.publisher(for: \.status).sink { [weak self] status in
                guard status == .failed else { return }
                Task { @MainActor in self?.errorMessage = item.error?.localizedDescription ?? "播放失败" }
            }
            playback?.pause()
            playback?.tearDown()
            if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
            if seasonID != nil {
                // 番剧：一集播完接下一集。
                endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.playNextEpisode() }
                }
            }
            let next = AVPlayer(playerItem: item)
            let state = PlaybackState(player: next, fallbackDuration: TimeInterval(detail.pages[index].duration))
            playback = state
            state.fastStart = true          // 点播：快速起播（见 PlaybackState.fastStart）
            state.onFullscreenChange = { [weak self] fullscreen in self?.setFullscreen(fullscreen) }
            if wasFullscreen || (wantsFullscreen && !isPortraitVideo) { state.isFullscreen = true }
            reporter?.stop()
            reporter = PlaybackReporter(aid: detail.aid, bvid: bvid, cid: cid, playback: state, reportsProgress: MobileSettings.shared.rememberProgress)
            // 从历史记录进入：按接口给的上次位置续播（不到开头 / 结尾 5 秒才续播；-1 表示已看完）。
            let saved = TimeInterval(resumeSeconds ?? 0)
            if let resumeAt { state.seek(to: resumeAt) }
            else if MobileSettings.shared.rememberProgress, index == 0, saved > 5, saved < TimeInterval(detail.pages[index].duration) - 5 { state.seek(to: saved) }
            danmaku.start(bvid: bvid, cid: cid, duration: TimeInterval(detail.pages[index].duration), player: next)
            state.configureNowPlaying(title: detail.title, artist: detail.owner.name, artworkURL: URL(string: detail.pic.hasPrefix("//") ? "https:\(detail.pic)" : detail.pic.replacingOccurrences(of: "http://", with: "https://")))
            state.applyInitialRate(keepRate ?? Float(MobileSettings.shared.defaultSpeed))
            if keepPlaying ?? MobileSettings.shared.autoplay { state.playAfterBuffering(seconds: MobileSettings.shared.bufferSeconds) }
        } catch is CancellationError {
            // 切标签 / 离开页面会取消正在进行的取流：不是错误，回来时 `load()` 会重新开始。
        } catch let error as URLError where error.code == .cancelled {
        } catch {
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
        let real = list.filter { present.contains($0.qn) }
        return real.isEmpty ? list : real
    }

    var currentEpisodeIndex: Int? { episodes.firstIndex { $0.bvid == bvid } }

    private func playNextEpisode() {
        guard let i = currentEpisodeIndex, episodes.indices.contains(i + 1) else { return }
        Task { await switchEpisode(episodes[i + 1]) }
    }

    /// 番剧选集：就地换集（同一个视频页，不再往导航栈里压新页面）。
    func switchEpisode(_ episode: BangumiEpisode) async {
        guard episode.bvid != bvid else { return }
        reporter?.stop(); reporter = nil
        danmaku.stop()
        playback?.pause()
        playback?.tearDown()
        playback = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
        bvid = episode.bvid
        resumeSeconds = nil
        detail = nil
        related = []
        pageIndex = 0
        errorMessage = nil
        comments = MobileCommentsModel()
        isLiked = false; isFavorited = false
        await load()
    }

    /// 离开页面（切标签、被盖住）：暂停并记住"刚才在播"，回来时自动接着播。
    func pause() {
        // 进全屏会让下面的页面触发 onDisappear：那不是离开页面，不能暂停。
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

    private func applyDeviceOrientation() {
        switch UIDevice.current.orientation {
        case .landscapeLeft, .landscapeRight: setAutoFullscreen(true)
        case .portrait: setAutoFullscreen(false)
        default: break      // 倒置 / 平放 / 未知：保持现状
        }
    }

    private func setAutoFullscreen(_ value: Bool) {
        wantsFullscreen = value
        // 竖屏视频：横握手机也不自动全屏（画面本来就是竖的，转过去只会缩成一条）。
        if isPortraitVideo, value { return }
        if let playback { if playback.isFullscreen != value { playback.isFullscreen = value } }
    }

    private func setFullscreen(_ fullscreen: Bool) {
        if UIDevice.current.userInterfaceIdiom == .pad || isPortraitVideo {
            // 竖屏视频手动全屏不转屏：没有系统转屏动画，自己做"原位置 → 铺满"的布局动画。
            withAnimation(.easeInOut(duration: 0.35)) { isFullscreen = fullscreen }
        } else {
            // iPhone 进 / 出全屏会同时转屏：转屏本身就是系统给的动画，这里不能再叠一层布局动画，
            // 否则两层动画同时插值，画面会在旋转途中被拉扯变形。直接切到目标布局，让它随系统转屏一起转过去。
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { isFullscreen = fullscreen }
        }
        FullscreenCoordinator.shared.isFullscreen = fullscreen
        StatusBarStyleCenter.shared.setHidden(fullscreen)
        // 竖屏视频手动全屏：只放大画面、不转屏。
        if fullscreen { if !isPortraitVideo { OrientationRequest.landscape() } } else { OrientationRequest.portrait() }
    }

    func resume() {
        // 从别的视频页返回：按本页视频重新设定是否锁竖屏。
        if UIDevice.current.userInterfaceIdiom == .phone, playback != nil { OrientationPolicy.shared.setPortraitLocked(isPortraitVideo) }
        guard shouldResume else { return }
        shouldResume = false
        playback?.play()
    }

    func stop() {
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

    func toggleFavorite(user: AuthenticatedUser) async throws -> Bool {
        guard let aid = detail?.aid else { throw APIError.invalidResponse }
        let csrf = try await AuthService.shared.authenticatedCSRFToken()
        let foldersResponse = try await APIClient.shared.send(FavoriteFoldersEndpoint(mid: user.id, rid: aid))
        guard foldersResponse.code == 0, let folders = foldersResponse.data?.list else {
            throw APIError.server(code: foldersResponse.code, message: foldersResponse.message)
        }
        let selectedFolderIDs = folders.filter { $0.favState == 1 }.map(\.id)
        if !selectedFolderIDs.isEmpty {
            let response = try await APIClient.shared.send(
                RemoveFromFavoriteFoldersEndpoint(aid: aid, folderIDs: selectedFolderIDs, csrf: csrf)
            )
            guard response.code == 0 else { throw APIError.server(code: response.code, message: response.message) }
            isFavorited = false
            favoriteCount = max(0, favoriteCount - 1)
        } else {
            guard let folder = folders.first else {
                throw APIError.server(code: -1, message: "没有可用的收藏夹")
            }
            let response = try await APIClient.shared.send(
                AddToFavoriteEndpoint(aid: aid, folderID: folder.id, csrf: csrf)
            )
            guard response.code == 0 else { throw APIError.server(code: response.code, message: response.message) }
            isFavorited = true
            favoriteCount += 1
        }
        return isFavorited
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
                _ = try await toggleFavorite(user: user)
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

    init(video: Video) {
        self.video = video
        _model = StateObject(wrappedValue: VideoPageModel(bvid: video.bvid, resumeSeconds: video.resumeSeconds, seasonID: video.seasonID))
    }

    /// iPad 横屏：像 Mac 一样，推荐 / 评论放在右侧栏；其余（iPhone、iPad 竖屏）放在播放器下方。
    /// 按**可用宽度**决定（layout.md：依据可用空间，而不是设备或方向）：够宽才放右栏，
    /// 否则右栏会把画面挤得很窄。iPad 横屏时视频页会收起侧栏，腾出整块窗口宽度。
    private static let sidePaneMinWidth: CGFloat = 960

    @State private var safeTop: CGFloat = 0
    @Environment(\.openVideo) private var openVideo
    @State private var safeBottom: CGFloat = 0
    @State private var showCoinDialog = false
    @State private var showsAllEpisodes = false
    /// 长按三连的蓄力进度（0…1）：点赞 / 投币 / 收藏三个按钮外的虚线圆环共用。
    @State private var tripleProgress: CGFloat = 0
    @State private var toastText: String?
    @State private var toastTask: Task<Void, Never>?

    /// 播放器、详情、右栏是**同一棵视图里的几层**，各自按"普通 / 全屏"两套矩形摆放：
    /// 进出全屏时只有矩形在变，播放器从原位置放大并位移到整个屏幕（系统相册 / 视频类 App 的做法），
    /// 而不是换一棵视图树。
    var body: some View {
        GeometryReader { geo in
            let full = model.isFullscreen
            let W = geo.size.width, H = geo.size.height
            let side = UIDevice.current.userInterfaceIdiom == .pad && W >= Self.sidePaneMinWidth
            let paneW = side ? min(420, max(340, W * 0.32)) : 0
            let top = full ? 0 : safeTop
            let pw = full ? W : W - paneW
            // 听视频：播放器区域是方形（iPad 限制一个上限，免得把下面的内容挤没）。
            let audioSide = UIDevice.current.userInterfaceIdiom == .pad ? min(pw, 560) : pw
            let ph = full ? H : (model.isAudioOnly ? audioSide : pw / max(model.aspectRatio, 0.1))
            let phoneTabBar: CGFloat = UIDevice.current.userInterfaceIdiom == .phone ? 76 : 0
            let belowH = max(0, H - top - ph)

            ZStack(alignment: .topLeading) {
                Color(.systemBackground)

                // 状态栏（刘海 / 灵动岛）那一条也涂黑：播放器顶在它的下沿。
                Color.black.frame(width: pw, height: top + ph)

                // 微光（参考 YouTube）：画面平均色，每 2 秒取一次，渐变过渡；顶部状态栏一条染色，并向下溢出到播放器下方。
                if let playback = model.playback, !full, !model.isAudioOnly {
                    AmbientGlow(playback: playback, width: pw, top: top, playerHeight: ph)
                }

                // 详情 / 评论：全屏时淡出。
                Group {
                    if side {
                        ScrollView { infoBlock.padding(16).frame(maxWidth: .infinity, alignment: .leading) }
                            .frame(width: pw, height: belowH)
                            .offset(y: top + ph)
                        (model.seasonID != nil ? AnyView(commentsOnly(bottomInset: safeBottom)) : AnyView(pagedTabs()))
                        .padding(.top, safeTop)
                        .frame(width: paneW, height: H)
                        .background(Color(.secondarySystemGroupedBackground))
                        .offset(x: pw)
                    } else {
                        Group {
                            if model.seasonID != nil {
                                ScrollView {
                                    infoBlock
                                        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    commentsOnly(bottomInset: (UIDevice.current.userInterfaceIdiom == .phone ? 76 : 0) + safeBottom)
                                }
                            } else {
                                stickyPagedTabs
                            }
                        }
                            .frame(maxWidth: 820)
                            .frame(width: W, height: belowH)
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
            .transaction { t in if UIDevice.current.userInterfaceIdiom == .phone && !model.isPortraitVideo { t.animation = nil } }
            .animation(UIDevice.current.userInterfaceIdiom == .pad || model.isPortraitVideo ? .easeInOut(duration: 0.35) : nil, value: full)
            .animation(.easeOut(duration: 0.2), value: model.aspectRatio)
            .animation(.easeInOut(duration: 0.2), value: toastText)
            .onAppear { refreshInsets() }
            .onChange(of: geo.size) { _ in refreshInsets() }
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
        .toolbar(model.isFullscreen ? .hidden : .automatic, for: .tabBar)
        .persistentSystemOverlays(model.isFullscreen ? .hidden : .automatic)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .background(LightStatusBar())
        .task { await model.load() }
        #if DEBUG
        .onAppear {
            // 调试：`-debugSwipeTab` —— 8 秒后用与滑动手势相同的入口切到评论，再 4 秒后切回。
            guard ProcessInfo.processInfo.arguments.contains("-debugSwipeTab") else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { model.sideTab = .comments }
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { model.sideTab = .related }
        }
        #endif
        .sheet(isPresented: $showsAllEpisodes) {
            BangumiEpisodeSheet(episodes: model.episodes, currentBVID: model.bvid) { ep in
                showsAllEpisodes = false
                Task { await model.switchEpisode(ep) }
            }
        }
        .onAppear { model.resume(); model.startOrientationTracking() }
        .onDisappear { model.pause(); if !model.isFullscreen { model.stopOrientationTracking() } }
    }

    private var infoBlock: some View {
        VStack(alignment: .leading, spacing: 14) {
            info
            actionBar
            if !model.episodes.isEmpty { bangumiEpisodes }
            else if let detail = model.detail, detail.pages.count > 1 { pages(detail) }
        }
    }

    private var shareURL: URL {
        URL(string: "https://www.bilibili.com/video/\(model.bvid)")!
    }

    private var actionBar: some View {
        HStack(spacing: 0) {
            LikeTripleButton(
                isLiked: model.isLiked,
                countText: model.likeCount > 0 ? Formatters.count(model.likeCount) : "点赞",
                isDisabled: model.isPerformingAction || model.detail == nil,
                progress: $tripleProgress,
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
            .frame(maxWidth: .infinity)

            actionItem(
                icon: "",
                asset: model.userCoinCount > 0 ? "IconActionCoinFill" : "IconActionCoin",
                ring: tripleProgress,
                label: model.coinCount > 0 ? Formatters.count(model.coinCount) : "投币",
                active: model.userCoinCount > 0
            ) {
                guard session.user != nil else {
                    showToast("请先登录后再投币")
                    return
                }
                showCoinDialog = true
            }

            actionItem(
                icon: model.isFavorited ? "star.fill" : "star",
                ring: tripleProgress,
                label: model.favoriteCount > 0 ? Formatters.count(model.favoriteCount) : "收藏",
                active: model.isFavorited
            ) {
                performAction { user in
                    let favorited = try await model.toggleFavorite(user: user)
                    return favorited ? "已添加到收藏" : "已取消收藏"
                }
            }

            ShareLink(
                item: shareURL,
                subject: Text(model.detail?.title ?? video.title),
                message: Text(model.detail?.title ?? video.title)
            ) {
                VStack(spacing: 4) {
                    Image(systemName: "arrowshape.turn.up.right")
                        .font(.system(size: 19, weight: .medium))
                        .frame(height: 24)
                    Text(model.shareCount > 0 ? Formatters.count(model.shareCount) : "转发")
                        .font(.caption2.monospacedDigit())
                        .lineLimit(1)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            actionItem(
                icon: (model.isLiked && model.userCoinCount > 0 && model.isFavorited) ? "sparkles" : "sparkles",
                label: "三连",
                active: model.isLiked && model.userCoinCount > 0 && model.isFavorited
            ) {
                performAction { user in
                    try await model.tripleAction(user: user)
                }
            }
        }
        .padding(.vertical, 4)
        .disabled(model.detail == nil)
    }

    private func actionItem(icon: String, asset: String? = nil, ring: CGFloat = 0, label: String, active: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Group {
                    if let asset {
                        Image(asset).renderingMode(.template).resizable().scaledToFit().frame(width: 22, height: 22)
                    } else {
                        Image(systemName: icon).font(.system(size: 19, weight: .medium))
                    }
                }
                .frame(height: 24)
                .overlay { TripleRing(progress: ring) }
                Text(label)
                    .font(.caption2.monospacedDigit())
                    .lineLimit(1)
            }
            .foregroundStyle(active ? Color("AccentColor") : .secondary)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isPerformingAction)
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
    private func commentsOnly(bottomInset: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(commentsTitle).font(.headline).padding(.horizontal, 16).padding(.top, 8)
            if let aid = model.detail?.aid {
                CommentsList(model: model.comments, subject: .video(aid: aid), currentUserID: session.user?.id)
            } else {
                CommentsSkeleton()
            }
            Color.clear.frame(height: bottomInset)
        }
        .tint(Color("AccentColor"))
    }

    /// iPad 横屏右栏：相关推荐 / 评论，可跟手左右拖动，顶部液态玻璃切换器悬浮在内容上方。
    private func pagedTabs() -> some View {
        let bottomInset: CGFloat = safeBottom
        let openVideo = openVideo
        return PagedTabs(titles: ["相关推荐", commentsTitle], selection: tabIndex) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Color.clear.frame(height: 50)
                    RelatedList(videos: model.related, isLoading: model.isLoadingRelated || model.detail == nil,
                                failed: model.relatedFailed, retry: { Task { await model.loadRelated() } },
                                open: openVideo)
                    Color.clear.frame(height: bottomInset)
                }
            }
            .tint(Color("AccentColor"))
        } second: {
            ScrollView {
                Color.clear.frame(height: 50)
                Group {
                    if let aid = model.detail?.aid {
                        CommentsList(model: model.comments, subject: .video(aid: aid), currentUserID: session.user?.id)
                    } else {
                        CommentsSkeleton()
                    }
                }
                Color.clear.frame(height: bottomInset)
            }
            .tint(Color("AccentColor"))
        }
    }

    /// iPhone / iPad 竖屏：标题、UP主、选集、简介与下方两页整体滚动，液态玻璃标签切换器吸附在视频画面底部。
    private var stickyPagedTabs: some View {
        let bottomInset: CGFloat = (UIDevice.current.userInterfaceIdiom == .phone ? 76 : 0) + safeBottom
        let openVideo = openVideo
        return StickyPagedTabs(titles: ["相关推荐", commentsTitle], selection: tabIndex) {
            infoBlock
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
        } first: {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Color.clear.frame(height: 50)
                    RelatedList(videos: model.related, isLoading: model.isLoadingRelated || model.detail == nil,
                                failed: model.relatedFailed, retry: { Task { await model.loadRelated() } },
                                open: openVideo)
                    Color.clear.frame(height: bottomInset)
                }
            }
            .tint(Color("AccentColor"))
        } second: {
            ScrollView {
                Color.clear.frame(height: 50)
                Group {
                    if let aid = model.detail?.aid {
                        CommentsList(model: model.comments, subject: .video(aid: aid), currentUserID: session.user?.id)
                    } else {
                        CommentsSkeleton()
                    }
                }
                Color.clear.frame(height: bottomInset)
            }
            .tint(Color("AccentColor"))
        }
    }

    /// 进全屏后状态栏隐藏，窗口的安全区会变成 0：只在非全屏时更新缓存。
    private func refreshInsets() {
        guard !model.isFullscreen,
              let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.keyWindow else { return }
        safeTop = window.safeAreaInsets.top
        safeBottom = window.safeAreaInsets.bottom
    }

    /// 点播清晰度菜单（只列这个视频真正有的档位）。
    private var qualityMenu: AnyView? {
        guard model.qualities.count > 1 else { return nil }
        let current = model.qualities.first { $0.qn == model.currentQuality }?.title ?? "清晰度"
        // 底栏上只放档位关键字（如「1080P」），完整名称在菜单里。
        let short = current.split(separator: " ").first { $0.uppercased().contains("P") || $0.uppercased().contains("K") }.map(String.init) ?? current
        return AnyView(
            Menu {
                Picker("清晰度", selection: Binding(get: { model.currentQuality }, set: { qn in Task { await model.changeQuality(qn) } })) {
                    ForEach(model.qualities) { Text($0.title).tag($0.qn) }
                }
            } label: {
                Text(short).font(.footnote.weight(.semibold)).lineLimit(1)
                    .frame(minWidth: 44, minHeight: 36).contentShape(Rectangle())
            }
            .accessibilityLabel("清晰度")
        )
    }

    private var playerContent: some View {
        ZStack {
            Color.black
            if let playback = model.playback {
                PlayerHost(playback: playback, danmaku: model.danmaku, onBack: { model.stop(); dismiss() },
                           qualityMenu: qualityMenu, isAudioOnly: model.isAudioOnly, audioTopInset: model.isAudioOnly && !model.isFullscreen ? safeTop : 0,
                           coverURL: model.detail.flatMap { URL(string: $0.pic.hasPrefix("//") ? "https:\($0.pic)" : $0.pic.replacingOccurrences(of: "http://", with: "https://")) },
                           onToggleAudio: { Task { await model.setAudioOnly(!model.isAudioOnly) } })
            }
            // 播放器一旦存在，加载 / 缓冲就由播放器自己的控制层表现（占用播放按钮的位置），这里不再叠第二个指示。
            if model.playback == nil, model.errorMessage == nil {
                PlayerStatusView(kind: .loading(model.isPreparing ? "正在准备播放…" : "正在加载…"))
            }
            if let message = model.errorMessage {
                PlayerStatusView(kind: .message(symbol: "exclamationmark.circle", text: message,
                                                action: (title: "重试", run: { Task { await model.play(pageIndex: model.pageIndex) } })))
            }
        }
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.detail?.title ?? video.title).font(.title3.weight(.semibold))
            // 简介：标题下面只占一行，放不下才出现折叠箭头；没有简介就不显示。
            if let desc = model.detail?.desc.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty, desc != "-" {
                ExpandableText(text: desc)
            }
            HStack(spacing: 8) {
                if let face = model.detail.flatMap({ URL(string: $0.owner.face.replacingOccurrences(of: "http://", with: "https://")) }) {
                    CachedImage(url: face, placeholder: Color.secondary.opacity(0.2))
                        .frame(width: 28, height: 28).clipShape(Circle())
                }
                Text(model.detail?.owner.name ?? video.creator).font(.subheadline)
            }
            .opensUserPage(model.detail?.owner.mid ?? video.ownerID)
            if let stat = model.detail?.stat {
                Text("\(Formatters.count(stat.view))播放 · \(Formatters.count(stat.danmaku))弹幕 · \(Formatters.count(stat.reply))评论")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(video.statsLine).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// 番剧选集：一排「第 N 话」小胶囊（滚动到当前集），当前集高亮。
    private var bangumiEpisodes: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("选集").font(.headline)
                Text("共 \(model.episodes.count) 集").font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button { showsAllEpisodes = true } label: {
                    HStack(spacing: 2) { Text("全部"); Image(systemName: "chevron.right").font(.caption2.weight(.bold)) }
                        .font(.subheadline)
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(model.episodes) { ep in
                            let current = ep.bvid == model.bvid
                            Button { Task { await model.switchEpisode(ep) } } label: {
                                Text(ep.number.isEmpty ? ep.showTitle : ep.number)
                                    .font(.footnote.weight(.medium).monospacedDigit()).lineLimit(1)
                                    .frame(minWidth: 40)
                                    .padding(.horizontal, 12).padding(.vertical, 7)
                                    .background(current ? Color("AccentColor") : Color.secondary.opacity(0.15), in: Capsule())
                                    .foregroundStyle(current ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain).id(ep.id)
                        }
                    }
                }
                .onAppear { if let ep = model.episodes.first(where: { $0.bvid == model.bvid }) { proxy.scrollTo(ep.id, anchor: .center) } }
                .onChange(of: model.bvid) { bvid in
                    if let ep = model.episodes.first(where: { $0.bvid == bvid }) { withAnimation { proxy.scrollTo(ep.id, anchor: .center) } }
                }
            }
            if let i = model.currentEpisodeIndex {
                let ep = model.episodes[i]
                Text(ep.showTitle.isEmpty ? ep.longTitle : ep.showTitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private func pages(_ detail: VideoDetailPayload) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("选集").font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(detail.pages.indices, id: \.self) { index in
                        Button { Task { await model.play(pageIndex: index) } } label: {
                            Text("P\(detail.pages[index].page) \(detail.pages[index].part)")
                                .font(.footnote).lineLimit(1)
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(index == model.pageIndex ? Color("AccentColor") : Color.secondary.opacity(0.15), in: Capsule())
                                .foregroundStyle(index == model.pageIndex ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

/// 弹幕开关与外观。系统播放器（iOS）的控制栏没有可挂自定义按钮的位置，所以放在画面右上角。
struct DanmakuMenu: View {
    @ObservedObject var danmaku: DanmakuSession

    var body: some View {
        Menu {
            Toggle("显示弹幕", isOn: $danmaku.isEnabled)
            Picker("不透明度", selection: $danmaku.opacity) {
                Text("50%").tag(0.5); Text("75%").tag(0.75); Text("90%").tag(0.9); Text("100%").tag(1.0)
            }
            Picker("字号", selection: $danmaku.fontScale) {
                Text("小").tag(0.8); Text("标准").tag(1.0); Text("大").tag(1.25)
            }
        } label: {
            // 弹幕图标（自定义矢量）；关闭时变淡并加一道斜杠。
            ZStack {
                Image("IconDanmaku").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 23, height: 23)
                    .opacity(danmaku.isEnabled ? 1 : 0.55)
                if !danmaku.isEnabled {
                    Capsule().frame(width: 2, height: 26).rotationEffect(.degrees(45))
                }
            }
            .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("弹幕设置")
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
                AudioStage(playback: playback, coverURL: coverURL, isFullscreen: playback.isFullscreen, topInset: audioTopInset, onLeading: {
                    if playback.isFullscreen { playback.isFullscreen = false } else { onBack() }
                }, onToggleAudio: { onToggleAudio?() })
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
            } else {
                ZStack {
                    PlayerSurface(playback: playback, overlay: danmaku.canvas, attachesPiP: true)
                    PlayerControlsView(playback: playback, danmaku: danmaku, isFullscreen: playback.isFullscreen, onLeading: {
                        if playback.isFullscreen { playback.isFullscreen = false } else { onBack() }
                    }, qualityMenu: qualityMenu, isAudioOnly: false, onToggleAudio: onToggleAudio)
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
/// 做法见 `StatusBarStyleCenter`：进入页面时要求浅色状态栏，离开时还原。
struct LightStatusBar: UIViewControllerRepresentable {
    final class Controller: UIViewController {
        private var holdingImmersive = false

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            StatusBarStyleCenter.shared.set(.lightContent)
            if !holdingImmersive {
                holdingImmersive = true
                FullscreenCoordinator.shared.retainImmersive()
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            StatusBarStyleCenter.shared.set(.default)
            if holdingImmersive {
                holdingImmersive = false
                FullscreenCoordinator.shared.releaseImmersive()
            }
        }
    }

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}
}

/// SwiftUI 没有"这一页的状态栏用浅色文字、页面外观不变"的接口。
/// 这里把窗口的根控制器包进一层容器，由容器提供 `preferredStatusBarStyle`。
@MainActor
final class StatusBarStyleCenter {
    static let shared = StatusBarStyleCenter()
    private weak var container: StatusBarContainer?
    private var style: UIStatusBarStyle = .default
    private var hidden = false

    func orientationPolicyChanged() {
        container?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }

    func setHidden(_ value: Bool) {
        hidden = value
        container?.isStatusBarHidden = value
    }

    func set(_ newStyle: UIStatusBarStyle) {
        style = newStyle
        container?.style = newStyle
    }

    /// 把窗口当前的根控制器（SwiftUI 的 hosting controller）装进容器；只做一次。
    func install(in window: UIWindow?) {
        guard let window, container == nil, let hosting = window.rootViewController,
              !(hosting is StatusBarContainer) else { return }
        let box = StatusBarContainer(child: hosting)
        box.style = style
        box.isStatusBarHidden = hidden
        container = box
        window.rootViewController = box
    }
}

final class StatusBarContainer: UIViewController {
    var style: UIStatusBarStyle = .default { didSet { setNeedsStatusBarAppearanceUpdate() } }
    private let child: UIViewController

    init(child: UIViewController) {
        self.child = child
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(child)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(child.view)
        child.didMove(toParent: self)
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { style }
    var isStatusBarHidden = false { didSet { setNeedsStatusBarAppearanceUpdate() } }
    override var prefersStatusBarHidden: Bool { isStatusBarHidden }
    // 根控制器必须明确放行横屏，否则全屏播放时请求横屏会被它拒绝。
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

/// 全屏状态的全局旗标：iPad 的分栏在全屏时要把侧栏收起。
@MainActor
final class FullscreenCoordinator: ObservableObject {
    static let shared = FullscreenCoordinator()
    @Published var isFullscreen = false
    /// 视频页是否在前台（可叠着推入多个）：iPad 据此在横屏时收起侧栏，把整块宽度让给播放器。
    @Published private(set) var videoPageActive = false
    private var immersiveHolders = 0
    func retainImmersive() { immersiveHolders += 1; videoPageActive = true }
    func releaseImmersive() { immersiveHolders = max(0, immersiveHolders - 1); videoPageActive = immersiveHolders > 0 }
}

/// 简介：默认最多 `lineLimit` 行，超出时末尾给"展开"，展开后可"收起"。
/// 是否被截断用一份不限行数的隐藏文本量高度来判断（`Text` 不直接告诉你"是否被截断"）。
struct ExpandableText: View {
    let text: String
    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var oneLineHeight: CGFloat = 0

    /// 一行放不下 = 需要折叠。用一份不限行数 / 一份限一行的隐藏文本比高度（`Text` 不直接告诉你是否被截断）。
    private var isTruncated: Bool { fullHeight > oneLineHeight + 1 }

    var body: some View {
        Button {
            guard isTruncated else { return }
            // 文字本身不做 SwiftUI 动画：高度的过渡由外层 UIKit 的头部高度动画统一负责（只向下推）。
            withAnimation(nil) { expanded.toggle() }
        } label: {
            HStack(alignment: .top, spacing: 6) {
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(expanded ? nil : 1)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isTruncated {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .animation(.easeInOut(duration: 0.22), value: expanded)
                        .frame(width: 22, height: 18)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(measure)
        .accessibilityLabel(expanded ? "收起简介" : "展开简介")
        .accessibilityValue(text)
        .accessibilityHint(isTruncated ? "双击切换" : "")
    }

    /// 测量用（不可见）：整段高度 vs 一行高度，宽度和正文一致（扣掉箭头位置）。
    private var measure: some View {
        ZStack {
            Text(text).font(.footnote).fixedSize(horizontal: false, vertical: true)
                .background(GeometryReader { Color.clear.preference(key: HeightKey.self, value: [0: $0.size.height]) })
            Text(text).font(.footnote).lineLimit(1)
                .background(GeometryReader { Color.clear.preference(key: HeightKey.self, value: [1: $0.size.height]) })
        }
        .padding(.trailing, 28)
        .hidden()
        .onPreferenceChange(HeightKey.self) { values in
            fullHeight = values[0] ?? 0
            oneLineHeight = values[1] ?? 0
        }
    }

    private struct HeightKey: PreferenceKey {
        static let defaultValue: [Int: CGFloat] = [:]
        static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) { value.merge(nextValue()) { $1 } }
    }
}

/// 长按三连时点赞 / 投币 / 收藏三个按钮外的虚线圆环：随按住的时间无级变满。
/// 画在按钮图标的 overlay 里，不参与布局，图标本身不会有任何位移或缩放。
private struct TripleRing: View {
    let progress: CGFloat
    private let style = StrokeStyle(lineWidth: 2, lineCap: .round, dash: [0.5, 5.2])

    var body: some View {
        // 圆环必须一直在视图树里：若用 `if progress > 0` 现建，它出现时 `trim` 已经是终值，就不会从 0 增长。
        ZStack {
            Circle().stroke(Color("AccentColor").opacity(progress > 0 ? 0.22 : 0), style: style)
            Circle().trim(from: 0, to: progress)
                .stroke(Color("AccentColor"), style: style)
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 38, height: 38)
        .allowsHitTesting(false)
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

/// 点赞按钮：短按点赞/取消点赞；长按 1 秒触发一键三连。
/// 按住期间三个按钮外的虚线圆环随时间变满（`progress` 由外层共享），满时点赞上喷彩带并强烈震动。图标本身不动。
private struct LikeTripleButton: View {
    let isLiked: Bool
    let countText: String
    let isDisabled: Bool
    @Binding var progress: CGFloat
    let onTap: () -> Void
    let onTriple: () -> Void

    @State private var triggeredTriple = false
    @State private var burst = 0

    private let holdDuration: Double = 1.0

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                .font(.system(size: 19, weight: .medium))
                .frame(height: 24)
                .overlay { TripleRing(progress: progress) }
                .overlay {
                    if burst > 0 { ConfettiBurst().id(burst) }
                }
            Text(countText)
                .font(.caption2.monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(isLiked ? Color("AccentColor") : .secondary)
        .contentShape(Rectangle())
        .opacity(isDisabled ? 0.5 : 1)
        .onLongPressGesture(minimumDuration: holdDuration, maximumDistance: 30, pressing: { pressing in
            guard !isDisabled else { return }
            if pressing {
                triggeredTriple = false
                withAnimation(.linear(duration: holdDuration)) { progress = 1 }
            } else {
                // 松手：没蓄满就退回去；蓄满触发的那次由 `perform` 收尾。
                withAnimation(.easeOut(duration: 0.18)) { progress = 0 }
            }
        }, perform: {
            guard !isDisabled else { return }
            triggeredTriple = true
            burst += 1
            let haptic = UIImpactFeedbackGenerator(style: .heavy)
            haptic.prepare()
            haptic.impactOccurred(intensity: 1.0)
            withAnimation(.easeOut(duration: 0.25)) { progress = 0 }
            onTriple()
        })
        .simultaneousGesture(
            TapGesture().onEnded {
                guard !isDisabled, !triggeredTriple else { return }
                onTap()
            }
        )
        .accessibilityLabel(isLiked ? "取消点赞，长按一键三连" : "点赞，长按一键三连")
    }
}


/// 微光：只观察 `ambientColors`，不让整页跟着刷新。
/// 状态栏那一条直接延续视频顶部一行的颜色（取自视频像素本身）；控制层出现时视频顶部被压暗，这一条同步压暗同样的程度，接缝不会露出来。
private struct AmbientGlow: View {
    @ObservedObject var playback: PlaybackState
    let width: CGFloat, top: CGFloat, playerHeight: CGFloat

    var body: some View {
        let colors = playback.ambientColors
        let dimmed = playback.controlsVisible || playback.isScrubbing
        ZStack {
            LinearGradient(colors: colors ?? [.black, .black, .black], startPoint: .leading, endPoint: .trailing)
            PlayerTheme.scrimTop.opacity(dimmed ? 1 : 0)
        }
        .frame(width: width, height: top)
        // 第一帧出来时淡入；之后每次取样的颜色变化也是渐变。
        .opacity(colors == nil ? 0 : 1)
        .animation(.easeInOut(duration: 0.8), value: colors)
        .animation(.easeInOut(duration: 0.25), value: dimmed)
        .allowsHitTesting(false)
    }
}
