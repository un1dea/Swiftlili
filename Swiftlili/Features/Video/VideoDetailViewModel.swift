import Foundation
import Combine

@MainActor
final class VideoDetailViewModel: ObservableObject {
    @Published private(set) var detail: VideoDetailPayload?
    @Published private(set) var availableQualities: [(Int, String)] = []
    @Published var selectedQuality = 80
    @Published var isLoading = true
    @Published var errorMessage: String?
    @Published private(set) var isLiked = false
    @Published private(set) var isFavorited = false
    @Published private(set) var userCoinCount = 0
    @Published private(set) var likeCount = 0
    @Published private(set) var coinCount = 0
    @Published private(set) var favoriteCount = 0
    @Published private(set) var relatedVideos: [Video] = []
    @Published private(set) var isLoadingRelatedVideos = false
    let vlcController = VLCPlaybackController.shared
    @Published private(set) var danmaku: [DanmakuMessage] = []
    let bvid: String
    private var qualityRequestGeneration = 0
    private var danmakuCID: Int64?
    private var danmakuDuration = 0
    private var loadedDanmakuSegments: Set<Int> = []
    private var loadingDanmakuSegments: Set<Int> = []
    private var danmakuRetryAfter: [Int: Date] = [:]
    private var playbackTimeObservation: AnyCancellable?
    private let danmakuPrefetchLeadTime: TimeInterval = 90

    init(bvid: String) {
        self.bvid = bvid
        vlcController.qualityChangeHandler = { [weak self] quality in
            guard let self else { return }
            Task { await self.changeQuality(quality) }
        }
        playbackTimeObservation = vlcController.$timeSeconds
            .sink { [weak self] time in
                Task { @MainActor [weak self] in
                    self?.loadDanmakuIfNeeded(at: time)
                }
            }
    }

    func load(quality: Int = 80, autoplay: Bool = true, rememberProgress: Bool = false) async {
        Task { [weak self] in
            await self?.loadRelatedVideos()
        }
        let needsPlayerLoadingOverlay = vlcController.bvid != bvid || vlcController.player.media == nil
        if needsPlayerLoadingOverlay { vlcController.setVideoLoading(true) }
        isLoading = true; errorMessage = nil
        selectedQuality = quality == 0 ? 80 : quality
        do {
            let envelope = try await APIClient.shared.send(VideoDetailEndpoint(bvid: bvid))
            guard envelope.code == 0, let detail = envelope.data, let page = detail.pages.first else {
                throw APIError.server(code: envelope.code, message: envelope.message)
            }
            self.detail = detail
            likeCount = detail.stat.like
            coinCount = detail.stat.coin
            favoriteCount = detail.stat.favorite
            if vlcController.bvid == bvid, vlcController.player.media != nil {
                // Returning from the mini player recreates this view model, but
                // playback belongs to the shared session and must not reload.
                selectedQuality = vlcController.selectedQuality
                availableQualities = vlcController.qualityOptions
                isLoading = false
            } else {
                try await replacePlayerItem(cid: page.cid, quality: selectedQuality,
                                            preservingTime: false, autoplay: autoplay,
                                            resumeTime: rememberProgress ? vlcController.savedProgress(for: bvid) : nil)
            }
            configureDanmakuLoading(cid: page.cid, duration: page.duration)
        } catch {
            if needsPlayerLoadingOverlay { vlcController.setVideoLoading(false) }
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    func loadRelatedVideos() async {
        guard !isLoadingRelatedVideos, relatedVideos.isEmpty else { return }
        isLoadingRelatedVideos = true
        defer { isLoadingRelatedVideos = false }
        do {
            let response = try await APIClient.shared.send(RelatedVideosEndpoint(bvid: bvid))
            guard response.code == 0 else { return }
            relatedVideos = response.data
                .filter { $0.bvid != bvid }
                .prefix(12)
                .map(Video.init)
        } catch {
            // Recommendations are supplementary. A transient failure must not
            // replace the detail/player error state or interrupt playback.
        }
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

    private func loadDanmakuIfNeeded(at playbackTime: TimeInterval) {
        guard let cid = danmakuCID, playbackTime.isFinite else { return }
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
                self.loadedDanmakuSegments.insert(segment)
                self.danmakuRetryAfter.removeValue(forKey: segment)

                var messagesByID = Dictionary(uniqueKeysWithValues: self.danmaku.map { ($0.id, $0) })
                for message in messages { messagesByID[message.id] = message }
                self.danmaku = messagesByID.values.sorted { $0.time < $1.time }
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
        guard let cid = detail?.pages.first?.cid,
              quality != vlcController.selectedQuality else { return }
        guard vlcController.hasVIPAccess || !vlcController.vipRequiredQualities.contains(quality) else {
            return
        }
        qualityRequestGeneration += 1
        let requestGeneration = qualityRequestGeneration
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
                qualityRequestGeneration: requestGeneration
            )
        } catch {
            guard requestGeneration == qualityRequestGeneration else { return }
            vlcController.setVideoLoading(false)
            errorMessage = error.localizedDescription
        }
    }

    private func replacePlayerItem(cid: Int64, quality: Int, preservingTime: Bool,
                                   autoplay: Bool, resumeTime: Double? = nil,
                                   showsLoadingIndicator: Bool = true,
                                   qualityRequestGeneration: Int? = nil) async throws {
        if showsLoadingIndicator { isLoading = true }
        let requestedQuality = quality == 0 ? 80 : quality
        let (videoURL, audioURL, payload) = try await PlaybackService.shared.dashStreams(
            bvid: bvid, cid: cid, quality: requestedQuality
        )
        if let qualityRequestGeneration,
           qualityRequestGeneration != self.qualityRequestGeneration { return }
        // The old stream keeps playing while the replacement URL is fetched.
        // Capture its latest state immediately before swapping media so the
        // quality change does not jump back by the request duration.
        let oldTime = vlcController.timeSeconds
        let wasPlaying = vlcController.isPlaying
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
        let serverVIPQualities = payload.supportFormats?
            .filter { $0.needVIP == true }
            .map(\.quality) ?? []
        // Some playurl responses omit need_vip for 4K even though the account
        // is not entitled to request it. Keep the known 4K tier protected too.
        vlcController.vipRequiredQualities = Set(serverVIPQualities).union([120])
        selectedQuality = payload.quality
        vlcController.qualityOptions = availableQualities
        vlcController.selectedQuality = selectedQuality
        let startTime = preservingTime && oldTime > 0 ? oldTime : resumeTime
        vlcController.load(videoURL: videoURL, audioURL: audioURL, bvid: bvid,
                           title: detail?.title ?? "", aid: detail?.aid ?? 0, cid: cid,
                           duration: detail?.pages.first?.duration ?? 0,
                           autoplay: wasPlaying || (!preservingTime && autoplay), startTime: startTime)
        vlcController.setRate(currentRate)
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
        let response = try await APIClient.shared.send(CoinVideoEndpoint(
            aid: aid,
            count: count,
            csrf: try requireCSRFToken()
        ))
        try validate(response)
        userCoinCount += count
        coinCount += count
    }

    func toggleFavorite(user: AuthenticatedUser) async throws -> Bool {
        guard let aid = detail?.aid else { throw APIError.invalidResponse }
        let csrf = try requireCSRFToken()
        let foldersResponse = try await APIClient.shared.send(FavoriteFoldersEndpoint(mid: user.id, rid: aid))
        guard foldersResponse.code == 0, let folders = foldersResponse.data?.list else {
            throw APIError.server(code: foldersResponse.code, message: foldersResponse.message)
        }
        let selectedFolderIDs = folders.filter { $0.favState == 1 }.map(\.id)

        if !selectedFolderIDs.isEmpty {
            let response = try await APIClient.shared.send(RemoveFromFavoriteFoldersEndpoint(
                aid: aid,
                folderIDs: selectedFolderIDs,
                csrf: csrf
            ))
            try validate(response)
            isFavorited = false
            favoriteCount = max(0, favoriteCount - 1)
        } else {
            guard let folder = folders.first else {
                throw APIError.server(code: -1, message: "没有可用的收藏夹")
            }
            let response = try await APIClient.shared.send(AddToFavoriteEndpoint(
                aid: aid,
                folderID: folder.id,
                csrf: csrf
            ))
            try validate(response)
            isFavorited = true
            favoriteCount += 1
        }
        return isFavorited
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
    // Playback belongs to the shared session and continues in the mini player.
    func stop() {}
}
