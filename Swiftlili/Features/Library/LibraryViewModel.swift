import Foundation
import SwiftliliKit

@MainActor
final class LibraryViewModel: ObservableObject {
    enum Mode: Equatable { case history, watchLater, favorites }
    @Published private(set) var videos: [Video] = []
    @Published private(set) var folders: [FavoriteFolder] = []
    @Published var selectedFolderID: Int64?
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published private(set) var hasMore = true
    /// 浏览记录搜索关键词：停止输入片刻后用 B 站的历史搜索接口查全部记录。
    @Published var searchText = "" { didSet { if searchText != oldValue { scheduleSearch() } } }
    private var searchTask: Task<Void, Never>?
    /// 当前列表对应的关键词（空 = 普通历史列表）。
    private var activeKeyword = ""
    private var trimmedSearchText: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func scheduleSearch() {
        searchTask?.cancel()
        let keyword = trimmedSearchText
        guard keyword != activeKeyword else { return }
        searchTask = Task { [weak self] in
            // 清空时立即恢复，打字时防抖。
            if !keyword.isEmpty { try? await Task.sleep(nanoseconds: 350_000_000) }
            guard !Task.isCancelled else { return }
            await self?.load(user: nil)
        }
    }

    /// 历史记录的类型过滤（对应接口的 `type`）。
    enum HistoryFilter: String, CaseIterable { case all, archive, live
        var title: String { switch self { case .all: return "全部"; case .archive: return "视频"; case .live: return "直播" } }
    }
    @Published var historyFilter: HistoryFilter = .all

    /// 搜索没有任何结果（空态提示用）。
    var hasNoMatches: Bool { !activeKeyword.isEmpty && videos.isEmpty }
    let mode: Mode
    private var historyMax: Int64 = 0
    private var historyViewAt = 0
    private var historyBusiness = ""
    private var page = 0
    /// 每次 `load` 自增。切换筛选 / 收藏夹会连续触发加载：上一次还在路上的请求回来时，
    /// 发现代数变了就直接丢弃，否则它会把**旧筛选**的数据追加到新列表里（表现为闪烁、内容重叠）。
    private var generation = 0
    /// 新一轮加载拿到第一页时，先清空旧列表再放新数据（旧列表在此之前一直保留，避免整页闪成空白）。
    private var replaceOnNextPage = false

    private var user: AuthenticatedUser?
    private var favoritesObserver: NSObjectProtocol?

    init(mode: Mode) {
        self.mode = mode
        guard mode == .favorites else { return }
        favoritesObserver = NotificationCenter.default.addObserver(forName: FavoriteService.didChange, object: nil, queue: .main) { [weak self] note in
            guard let change = note.userInfo?["change"] as? FavoriteChange else { return }
            Task { @MainActor in await self?.favoritesChanged(change) }
        }
    }

    /// 收藏有改动：收藏夹列表在本地直接套用；当前这个夹子只在内容变了时动。
    private func favoritesChanged(_ change: FavoriteChange) async {
        guard let user, !folders.isEmpty else { return }
        if let adjusted = folders.applying(change) {
            folders = adjusted
        } else {
            guard let list = try? await FavoriteService.folders(mid: user.id) else { return }
            folders = list
        }
        guard let selected = selectedFolderID else { selectedFolderID = folders.first?.id; return }
        if !folders.contains(where: { $0.id == selected }) {
            selectedFolderID = folders.first?.id
        } else if change.added.contains(selected) {
            await load(user: user)
        } else if change.removed.contains(selected), let aid = change.aid {
            videos.removeAll { $0.favoriteResource?.hasPrefix("\(aid):") == true }
            // 后面的条目往前挪了：下一次翻页重取当前这一页，靠去重接上。
            page = max(0, page - 1)
        }
    }

    /// 手动刷新：收藏页连收藏夹列表（名称、数量）一起重取。
    func refresh(user: AuthenticatedUser?) async {
        if mode == .favorites, let user, !folders.isEmpty, let list = try? await FavoriteService.folders(mid: user.id) {
            folders = list
            if !list.contains(where: { $0.id == selectedFolderID }) { selectedFolderID = list.first?.id; return }
        }
        await load(user: user)
    }

    /// 每个模式一份常驻数据：进视频页再回来时列表（连同滚动位置）原样还在，不重新拉取。
    static let historyStore = LibraryViewModel(mode: .history)
    static let watchLaterStore = LibraryViewModel(mode: .watchLater)
    static let favoritesStore = LibraryViewModel(mode: .favorites)
    static func store(for mode: Mode) -> LibraryViewModel {
        switch mode { case .history: historyStore; case .watchLater: watchLaterStore; case .favorites: favoritesStore }
    }
    /// 这份数据属于哪个账号；换账号要重新加载。
    var loadedUserID: AnyHashable?

    func load(user: AuthenticatedUser?) async {
        generation += 1
        let gen = generation
        if let user, user.id != self.user?.id { folders = []; selectedFolderID = nil }
        self.user = user ?? self.user
        resetPagination()
        activeKeyword = mode == .history ? trimmedSearchText : ""
        replaceOnNextPage = true
        isLoading = true; errorMessage = nil
        defer { if gen == generation { isLoading = false } }
        do {
            if mode == .favorites {
                guard let user else { throw APIError.server(code: -1, message: "请先登录") }
                if folders.isEmpty {
                    let response = try await APIClient.shared.send(FavoriteFoldersEndpoint(mid: user.id))
                    guard gen == generation else { return }
                    guard response.code == 0, let data = response.data else { throw APIError.server(code: response.code, message: response.message) }
                    folders = data.list ?? []; selectedFolderID = folders.first?.id
                }
            }
            try await fetchNextPage(user: user, generation: gen)
        } catch {
            if gen == generation {
                errorMessage = error.localizedDescription
                if replaceOnNextPage { videos = []; replaceOnNextPage = false }
            }
        }
    }

    /// 切回页面时静默刷新：只取第一页并到前面，不清空、不转圈，失败就保持原样。
    func silentRefresh(user: AuthenticatedUser?) async {
        guard !isLoading, !videos.isEmpty else { return }
        generation += 1
        let gen = generation
        let old = videos
        let saved = (historyMax, historyViewAt, historyBusiness, page, hasMore)
        func restorePaging() { (historyMax, historyViewAt, historyBusiness, page, hasMore) = saved }
        isLoading = true
        defer { if gen == generation { isLoading = false } }
        resetPagination()
        replaceOnNextPage = true
        do {
            try await fetchNextPage(user: user, generation: gen)
            guard gen == generation else { return }
            // 已经翻出了后续页：旧条目接在后面，翻页位置回到刷新前。稍后再看是整表，直接替换。
            if mode != .watchLater, old.count > videos.count {
                appendUnique(old)
                restorePaging()
            }
        } catch {
            if gen == generation { replaceOnNextPage = false; restorePaging() }
        }
    }

    func loadMoreIfNeeded(current: Video? = nil, user: AuthenticatedUser?) async {
        if let current, current.id != videos.last?.id { return }
        guard !isLoading, hasMore else { return }
        let gen = generation
        isLoading = true; errorMessage = nil
        defer { if gen == generation { isLoading = false } }
        do { try await fetchNextPage(user: user, generation: gen) }
        catch { if gen == generation { errorMessage = error.localizedDescription } }
    }

    func remove(_ video: Video) { videos.removeAll { $0.id == video.id } }

    private func fetchNextPage(user: AuthenticatedUser?, generation gen: Int) async throws {
        switch mode {
        case .history where !activeKeyword.isEmpty:
            let nextPage = page + 1
            let response = try await APIClient.shared.send(HistorySearchEndpoint(
                keyword: activeKeyword, page: nextPage, business: historyFilter.rawValue))
            guard gen == generation else { return }
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            let next = await HistoryReports.resolvingEpisodes(data.list ?? []).compactMap(historyVideo)
            guard gen == generation else { return }
            appendUnique(next)
            page = nextPage
            hasMore = data.hasMore && !(data.list ?? []).isEmpty

        case .history:
            let oldMax = historyMax
            let oldViewAt = historyViewAt
            let oldBusiness = historyBusiness
            await HistoryReports.settle()
            let response = try await APIClient.shared.send(HistoryEndpoint(
                max: historyMax,
                viewAt: historyViewAt,
                business: historyBusiness,
                type: historyFilter.rawValue
            ))
            guard gen == generation else { return }
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            let next = await HistoryReports.resolvingEpisodes(data.list).compactMap(historyVideo)
            guard gen == generation else { return }
            appendUnique(next)
            historyMax = data.cursor.max
            historyViewAt = data.cursor.viewAt
            historyBusiness = data.cursor.business
            let cursorAdvanced = historyMax != oldMax || historyViewAt != oldViewAt || historyBusiness != oldBusiness
            hasMore = !data.list.isEmpty && cursorAdvanced

        case .watchLater:
            guard page == 0 else { hasMore = false; return }
            let response = try await APIClient.shared.send(WatchLaterEndpoint())
            guard gen == generation else { return }
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            appendUnique(data.list.map { item in
                var video = Video(id: item.bvid, title: item.title, creator: item.owner.name,
                      views: "\(Formatters.count(item.stat.view))播放", published: "",
                      duration: Formatters.duration(item.duration), thumbnailURL: secureURL(item.pic),
                      ownerID: item.owner.mid, danmaku: item.stat.danmaku, comments: item.stat.reply)
                video.aspect = item.dimension?.aspect
                return video
            })
            page = 1
            hasMore = false

        case .favorites:
            guard user != nil else { throw APIError.server(code: -1, message: "请先登录") }
            guard let selectedFolderID else { hasMore = false; return }
            let nextPage = page + 1
            let response = try await APIClient.shared.send(FavoriteResourcesEndpoint(
                folderID: selectedFolderID,
                page: nextPage
            ))
            guard gen == generation else { return }
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            let medias = data.medias ?? []
            appendUnique(medias.map { item in
                var video = Video(id: item.bvid, title: item.title, creator: item.upper.name,
                      views: "\(Formatters.count(item.cntInfo.play))播放", published: "",
                      duration: Formatters.duration(item.duration), thumbnailURL: secureURL(item.cover),
                      ownerID: item.upper.mid, danmaku: item.cntInfo.danmaku)
                video.favoriteResource = "\(item.id):\(item.type)"
                return video
            })
            page = nextPage
            hasMore = data.hasMore && !medias.isEmpty
        }
    }

    private func resetPagination() {
        errorMessage = nil
        hasMore = true
        historyMax = 0
        historyViewAt = 0
        historyBusiness = ""
        page = 0
    }

    private func appendUnique(_ newVideos: [Video]) {
        if replaceOnNextPage { videos = []; replaceOnNextPage = false }
        var existing = Set(videos.map(\.id))
        videos.append(contentsOf: newVideos.filter { existing.insert($0.id).inserted })
    }

    private func historyVideo(_ item: HistoryItem) -> Video? {
        if item.history.business == "live", let room = item.history.oid {
            var live = Video(
                id: "live:\(room)", title: item.title, creator: item.authorName,
                views: item.liveStatus == 1 ? "直播中" : "未开播",
                published: Formatters.relativeDate(item.viewAt), duration: "直播",
                thumbnailURL: secureURL(item.cover), ownerID: item.authorMid
            )
            live.historyKey = item.deleteKey
            live.liveRoomID = room
            live.liveOffline = item.liveStatus != 1
            return live
        }
        guard ["archive", "pgc"].contains(item.history.business), let bvid = item.history.bvid, !bvid.isEmpty else { return nil }
        let progress = HistoryReports.progress(bvid: item.history.bvid, server: item.progress, duration: item.duration, viewAt: item.viewAt)
        var video = Video(
            id: bvid,
            title: item.title,
            creator: item.authorName,
            views: progress > 0 ? "看到 \(Formatters.duration(progress))" : (progress < 0 ? "已看完" : ""),
            published: Formatters.relativeDate(item.viewAt),
            duration: Formatters.duration(item.duration),
            thumbnailURL: secureURL(item.cover),
            ownerID: item.authorMid
        )
        video.historyKey = item.deleteKey
        if progress > 0 { video.resumeSeconds = progress }
        if progress < 0 { video.watchedFraction = 1 }
        else if progress > 0, item.duration > 0 { video.watchedFraction = min(1, Double(progress) / Double(item.duration)) }
        return video
    }

    private func secureURL(_ value: String) -> URL? { URL(string: value.replacingOccurrences(of: "http://", with: "https://")) }
}
