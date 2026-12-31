import CoreImage.CIFilterBuiltins
import SwiftUI
import SwiftliliKit

struct MeScreen: View {
    @EnvironmentObject private var session: SessionModel
    @State private var showSettings = false
    /// iPhone Duo 竖排状态栏：设置入口放到右侧系统工具栏。
    @State private var sideBar = SafeInsets.hasSideStatusBar
    /// 调试：`-debugForceLogin` 即使已登录也显示登录页（不改动账号，只看界面）。
    private static var debugForceLogin: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-debugForceLogin")
        #else
        false
        #endif
    }

    var body: some View {
        Group {
            if let user = session.user, !Self.debugForceLogin {
                ProfileView(user: user, onSettings: { showSettings = true })
            } else if session.isRestoring {
                ProfileSkeleton()
            } else {
                LoginScreen()
                    .overlay(alignment: .topTrailing) {
                        if !sideBar {
                        Button { showSettings = true } label: {
                            Image(systemName: "gearshape").font(.system(size: 19))
                                .foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4).padding(.trailing, 8)
                        .accessibilityLabel("设置")
                        }
                    }
            }
        }
        // 登录后「关于」在右上角的更多菜单里；登录页没有这个菜单，从设置里进。
        .sheet(isPresented: $showSettings) { MobileSettingsScreen(showsAbout: session.user == nil || Self.debugForceLogin) }
        .background(SafeAreaObserver { sideBar = SafeInsets.hasSideStatusBar })
        .toolbar(sideBar ? .visible : .hidden, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            if sideBar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .tint(.primary)
                        .accessibilityLabel("设置")
                }
            }
        }
    }
}

private enum MeLibraryTab: Int, CaseIterable, Identifiable {
    case history = 0
    case watchLater = 1
    case favorites = 2
    case follows = 3
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .history: "历史记录"
        case .watchLater: "稍后再看"
        case .favorites: "我的收藏"
        case .follows: "追番"
        }
    }
}

@MainActor
private final class MobileLibraryModel: ObservableObject {
    @Published private(set) var historyVideos: [Video] = []
    @Published private(set) var watchLaterVideos: [Video] = []
    @Published private(set) var favoriteVideos: [Video] = []
    @Published private(set) var folders: [FavoriteFolder] = []
    @Published var selectedFolderID: Int64?
    /// 历史记录类型筛选：all 全部 / archive 视频 / live 直播。
    @Published private(set) var historyFilter = "all"

    @Published private(set) var loadingTabs: Set<MeLibraryTab> = []
    @Published private(set) var loadingMoreTabs: Set<MeLibraryTab> = []
    @Published private(set) var loadedTabs: Set<MeLibraryTab> = []
    @Published private(set) var hasMoreTabs: [MeLibraryTab: Bool] = [.history: true, .watchLater: false, .favorites: true]
    @Published private(set) var errors: [MeLibraryTab: String] = [:]

    private var historyMax: Int64 = 0
    private var historyViewAt = 0
    private var historyBusiness = ""
    private var favoritePage = 0

    func videos(for tab: MeLibraryTab) -> [Video] {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-debugFakeUser") {   // DBGFAKE
            return (0..<60).map {
                var v = Video(id: "BVfake\($0)", title: "调试视频标题 \($0) 一二三四五六七八九十", creator: "UP主", views: $0 % 2 == 0 ? ($0 % 6 == 4 ? "已看完" : "看到 02:15") : "1万播放", published: "1小时前", duration: "10:00", thumbnailURL: nil, ownerID: nil)
                v.historyKey = "archive_0"   // 调试：让长按菜单出现「删除记录」
                if $0 % 2 == 0 { v.watchedFraction = $0 % 6 == 4 ? 1 : [0.02, 0.4][$0 / 2 % 2] }   // 调试：带观看进度的卡片
                return v
            }
        }
        #endif
        switch tab {
        case .history: return historyVideos
        case .watchLater: return watchLaterVideos
        case .favorites: return favoriteVideos
        case .follows: return []       // 海报列表，数据在 `BangumiFollowListModel`。
        }
    }

    private var user: AuthenticatedUser?
    private var favoritesObserver: NSObjectProtocol?

    init() {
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
        if !folders.contains(where: { $0.id == selectedFolderID }) {
            selectedFolderID = folders.first?.id
            await reload(.favorites, user: user, keepFolders: true)
        } else if let selected = selectedFolderID {
            if change.added.contains(selected) {
                await reload(.favorites, user: user, keepFolders: true, isRefresh: true)
            } else if change.removed.contains(selected), let aid = change.aid {
                favoriteVideos.removeAll { $0.favoriteResource?.hasPrefix("\(aid):") == true }
                // 后面的条目往前挪了：下一次翻页重取当前这一页，靠去重接上。
                favoritePage = max(0, favoritePage - 1)
            }
        }
    }

    func ensureLoaded(_ tab: MeLibraryTab, user: AuthenticatedUser) async {
        guard !loadedTabs.contains(tab), !loadingTabs.contains(tab) else { return }
        await reload(tab, user: user)
    }

    private var lastRefreshed: [MeLibraryTab: Date] = [:]

    /// 进入某个标签：没加载过就正常加载；**再次进入**（第 2 次起）静默刷新——旧列表原样留在屏幕上，
    /// 新数据回来后原地换：没有骨架、没有转圈、不回到顶部，也不丢掉已经翻出来的后续页。
    func enter(_ tab: MeLibraryTab, user: AuthenticatedUser) async {
        self.user = user
        if tab == .follows { await BangumiFollowListModel.shared.appear(mid: user.id); return }
        guard !loadingTabs.contains(tab) else { return }
        guard loadedTabs.contains(tab) else { await reload(tab, user: user); return }
        if let last = lastRefreshed[tab], Date().timeIntervalSince(last) < 3 { return }
        await silentRefresh(tab, user: user)
    }

    private func silentRefresh(_ tab: MeLibraryTab, user: AuthenticatedUser) async {
        lastRefreshed[tab] = Date()
        switch tab {
        case .history: await silentRefreshHistory()
        case .follows: break
        case .watchLater, .favorites:
            // 稍后再看 / 收藏夹：整页替换式刷新（reload 在 isRefresh 下本来就保留旧内容到新数据回来）。
            await reload(tab, user: user, keepFolders: tab == .favorites, isRefresh: true)
        }
    }

    /// 历史：只取第一页，和已有列表合并——新的第一页在前，旧列表里没出现在第一页的条目接在后面，
    /// 翻页游标保持不变（已经翻出来的后续页、"加载更多"都不受影响）。
    private func silentRefreshHistory() async {
        let old = historyVideos
        let cursor = (historyMax, historyViewAt, historyBusiness)
        let hadMore = hasMoreTabs[.history] ?? true
        guard !old.isEmpty else { return }
        do {
            historyMax = 0; historyViewAt = 0; historyBusiness = ""
            try await fetchHistoryPage(replacing: false)
            let fresh = silentHistoryPage
            var seen = Set(fresh.map(\.id))
            let merged = fresh + old.filter { seen.insert($0.id).inserted }
            if old.count > fresh.count {
                // 已经翻出了后续页：游标回到刷新前，"加载更多"接着原来的位置。
                (historyMax, historyViewAt, historyBusiness) = cursor
                hasMoreTabs[.history] = hadMore
            }
            if merged != old { historyVideos = merged }
        } catch {
            // 静默刷新失败就当什么也没发生：保留旧列表，不弹错误、不改游标。
            (historyMax, historyViewAt, historyBusiness) = cursor
            hasMoreTabs[.history] = hadMore
        }
    }

    func removeHistory(_ video: Video) { historyVideos.removeAll { $0.id == video.id } }

    func selectHistoryFilter(_ filter: String, user: AuthenticatedUser) async {
        guard historyFilter != filter else { return }
        historyFilter = filter
        await reload(.history, user: user)
    }

    func selectFolder(_ folderID: Int64, user: AuthenticatedUser) async {
        guard selectedFolderID != folderID else { return }
        selectedFolderID = folderID
        await reload(.favorites, user: user, keepFolders: true)
    }

    /// `isRefresh`：下拉刷新时保留旧内容直到新的第一页回来（不先清空列表，避免闪一下空白 / 触发取消）。
    func reload(_ tab: MeLibraryTab, user: AuthenticatedUser, keepFolders: Bool = false, isRefresh: Bool = false) async {
        self.user = user
        if tab == .follows { await BangumiFollowListModel.shared.reload(); return }
        guard !loadingTabs.contains(tab) else { return }
        loadingTabs.insert(tab)
        errors.removeValue(forKey: tab)
        defer { loadingTabs.remove(tab) }

        do {
            switch tab {
            case .history:
                historyMax = 0; historyViewAt = 0; historyBusiness = ""
                if !isRefresh { historyVideos = [] }
                hasMoreTabs[.history] = true
                try await fetchHistoryPage()
            case .watchLater:
                if !isRefresh { watchLaterVideos = [] }
                let resp = try await APIClient.shared.send(WatchLaterEndpoint())
                guard resp.code == 0, let data = resp.data else {
                    throw APIError.server(code: resp.code, message: resp.message)
                }
                watchLaterVideos = data.list.map { item in
                    var video = Video(
                        id: item.bvid,
                        title: item.title,
                        creator: item.owner.name,
                        views: "\(Formatters.count(item.stat.view))播放",
                        published: "",
                        duration: Formatters.duration(item.duration),
                        thumbnailURL: secureURL(item.pic),
                        ownerID: item.owner.mid,
                        danmaku: item.stat.danmaku,
                        comments: item.stat.reply
                    )
                    video.aspect = item.dimension?.aspect
                    return video
                }
                hasMoreTabs[.watchLater] = false
            case .favorites:
                if !keepFolders || folders.isEmpty {
                    let resp = try await APIClient.shared.send(FavoriteFoldersEndpoint(mid: user.id))
                    guard resp.code == 0, let data = resp.data else {
                        throw APIError.server(code: resp.code, message: resp.message)
                    }
                    folders = data.list ?? []
                    if selectedFolderID == nil || !folders.contains(where: { $0.id == selectedFolderID }) {
                        selectedFolderID = folders.first?.id
                    }
                }
                favoritePage = 0
                if !isRefresh { favoriteVideos = [] }
                hasMoreTabs[.favorites] = true
                try await fetchFavoritesPage()
            case .follows: break
            }
            loadedTabs.insert(tab)
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            errors[tab] = error.localizedDescription
        }
    }

    func loadMoreIfNeeded(_ tab: MeLibraryTab, current: Video) async {
        let list = videos(for: tab)
        guard current.id == list.last?.id,
              hasMoreTabs[tab] == true,
              !loadingTabs.contains(tab),
              !loadingMoreTabs.contains(tab) else { return }
        loadingMoreTabs.insert(tab)
        defer { loadingMoreTabs.remove(tab) }
        do {
            switch tab {
            case .history: try await fetchHistoryPage()
            case .favorites: try await fetchFavoritesPage()
            case .watchLater: hasMoreTabs[.watchLater] = false
            case .follows: break
            }
        } catch {
            hasMoreTabs[tab] = false
        }
    }

    /// 静默刷新取到的第一页（不直接写进 `historyVideos`，由调用方合并后一次性替换）。
    private var silentHistoryPage: [Video] = []

    private func fetchHistoryPage(replacing: Bool = true) async throws {
        let oldMax = historyMax, oldViewAt = historyViewAt, oldBiz = historyBusiness
        await HistoryReports.settle()
        let resp = try await APIClient.shared.send(HistoryEndpoint(
            max: historyMax, viewAt: historyViewAt, business: historyBusiness, type: historyFilter
        ))
        guard resp.code == 0, let data = resp.data else {
            throw APIError.server(code: resp.code, message: resp.message)
        }
        let mapped = await HistoryReports.resolvingEpisodes(data.list).compactMap { item -> Video? in
            // 直播记录：点开进直播间。
            if item.history.business == "live", let room = item.history.oid {
                var live = Video(
                    id: "live:\(room)", title: item.title, creator: item.authorName,
                    views: item.liveStatus == 1 ? "直播中" : "未开播",
                    published: Formatters.relativeDate(item.viewAt), duration: "直播",
                    thumbnailURL: secureURL(item.cover), ownerID: item.authorMid)
                live.historyKey = item.deleteKey
                live.liveRoomID = room
                live.liveOffline = item.liveStatus != 1
                return live
            }
            guard let bvid = item.history.bvid, !bvid.isEmpty else { return nil }
            let progress = HistoryReports.progress(bvid: item.history.bvid, server: item.progress, duration: item.duration, viewAt: item.viewAt)
            let progressText = progress < 0 ? "已看完" : (progress > 0 ? "看到 \(Formatters.duration(progress))" : "")
            var video = Video(
                id: bvid,
                title: item.title,
                creator: item.authorName,
                views: progressText,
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
        if replacing {
            // 第一页（游标为空）整个替换；后续页追加。
            if oldMax == 0, oldViewAt == 0, oldBiz.isEmpty { historyVideos = [] }
            var known = Set(historyVideos.map(\.id))
            historyVideos.append(contentsOf: mapped.filter { known.insert($0.id).inserted })
        } else {
            var known = Set<String>()
            silentHistoryPage = mapped.filter { known.insert($0.id).inserted }
        }
        historyMax = data.cursor.max
        historyViewAt = data.cursor.viewAt
        historyBusiness = data.cursor.business
        let advanced = historyMax != oldMax || historyViewAt != oldViewAt || historyBusiness != oldBiz
        hasMoreTabs[.history] = !data.list.isEmpty && advanced
    }

    private func fetchFavoritesPage() async throws {
        guard let folderID = selectedFolderID else { hasMoreTabs[.favorites] = false; return }
        let nextPage = favoritePage + 1
        let resp = try await APIClient.shared.send(FavoriteResourcesEndpoint(folderID: folderID, page: nextPage))
        guard resp.code == 0, let data = resp.data else {
            throw APIError.server(code: resp.code, message: resp.message)
        }
        let medias = data.medias ?? []
        let mapped = medias.map { item in
            var video = Video(
                id: item.bvid,
                title: item.title,
                creator: item.upper.name,
                views: "\(Formatters.count(item.cntInfo.play))播放",
                published: "",
                duration: Formatters.duration(item.duration),
                thumbnailURL: secureURL(item.cover),
                ownerID: item.upper.mid,
                danmaku: item.cntInfo.danmaku
            )
            video.favoriteResource = "\(item.id):\(item.type)"
            return video
        }
        if nextPage == 1 { favoriteVideos = [] }
        var known = Set(favoriteVideos.map(\.id))
        favoriteVideos.append(contentsOf: mapped.filter { known.insert($0.id).inserted })
        favoritePage = nextPage
        hasMoreTabs[.favorites] = data.hasMore && !medias.isEmpty
    }

    private func secureURL(_ raw: String) -> URL? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("//") { return URL(string: "https:\(s)") }
        return URL(string: s.replacingOccurrences(of: "http://", with: "https://"))
    }
}

private struct ProfileView: View {
    let user: AuthenticatedUser
    var onSettings: () -> Void = {}
    @EnvironmentObject private var session: SessionModel
    @Environment(\.openVideo) private var openVideo
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// 宽屏（iPad、Duo 展开）；iPad 分屏变窄后按手机排。
    private var isWide: Bool { sizeClass == .regular }
    @StateObject private var library = MobileLibraryModel()
    @State private var tabIndex = 0
    @StateObject private var tabProgress = PagerProgress()
    @State private var showLogoutConfirm = false
    @State private var showFollowings = false
    @State private var showAbout = false
    @State private var showEditProfile = false
    @State private var showFans = false
    @State private var showDynamics = false
    @State private var nav: CurrentUserPayload?
    @State private var stat: NavStatPayload?
    @State private var statsLoading = true

    private var currentTab: MeLibraryTab {
        MeLibraryTab(rawValue: tabIndex) ?? .history
    }

    var body: some View {
        // 头像昵称一行和标签切换器一起吸顶（都在状态栏下方，无通栏背景），三页可跟手左右滑动。
        ZStack(alignment: .top) {
            PagerRepresentable(
                pages: MeLibraryTab.allCases.map { tab in
                    AnyView(tabPage(tab).environment(\.openVideo, openVideo))
                },
                selection: $tabIndex,
                progress: tabProgress
            )
            .ignoresSafeArea()

            VStack(spacing: 10) {
                profileHeader
                ProfileStatsRow(stat: stat, nav: nav, isLoading: statsLoading,
                                following: { showFollowings = true }, fans: { showFans = true }, dynamics: { showDynamics = true })
                    .padding(.horizontal, 14)
                if !isWide {
                    TabSwitcher(titles: MeLibraryTab.allCases.map(\.title), progress: tabProgress) { tabIndex = $0 }
                        .padding(.horizontal, 14)
                }
            }
            // iPad：头像一行与其它页面的顶栏同一条水平中线。
            .padding(.top, isWide ? SafeInsets.barTop(height: 44) : SafeInsets.top)
        }
        .ignoresSafeArea(edges: .top)
        .background(Color(.systemBackground))
        .task { await library.enter(currentTab, user: user) }
        .task(id: user.id) { await loadStats() }
        .onSectionChange { if $0 { Task { await library.enter(currentTab, user: user) }; Task { await loadStats() } } }
        .sheet(isPresented: $showFans, onDismiss: { Task { await loadStats() } }) { FansScreen(mid: user.id) }
        .sheet(isPresented: $showDynamics) { MyDynamicsScreen(mid: user.id) }
        .onChange(of: tabIndex) { next in
            if let tab = MeLibraryTab(rawValue: next) {
                Task { await library.enter(tab, user: user) }
            }
        }
        .sheet(isPresented: $showFollowings, onDismiss: { Task { await loadStats() } }) { FollowingsScreen(mid: user.id) }
        .sheet(isPresented: $showEditProfile) { EditProfileScreen().environmentObject(session) }
        .sheet(isPresented: $showAbout) { AboutSheet() }
        .confirmationDialog("确定要退出当前账号吗？", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { session.logOut() }
            Button("取消", role: .cancel) {}
        }
    }

    /// 整块毛玻璃的下沿：头像行（44）、数据栏，手机上再加一行切换器，行距 10，下面留 10；各页一样高。
    private var frostedBottom: CGFloat {
        SafeInsets.barTop(height: 44) + 44 + 10 + ProfileStatsRow.height + (isWide ? 0 : 10 + TabSwitcherView.height) + 10
    }

    @ViewBuilder private func tabPage(_ tab: MeLibraryTab) -> some View {
        if tab == .follows {
            BangumiFollowList(topInset: ProfileStatsRow.height + 10 + SafeInsets.top + (isWide ? 60 : Self.stripTopInset),
                              frostedBottom: frostedBottom)
        } else {
            videoPage(tab)
        }
    }

    private func videoPage(_ tab: MeLibraryTab) -> some View {
        let videos = library.videos(for: tab)
        let isLoading = library.loadingTabs.contains(tab)
        let isLoadingMore = library.loadingMoreTabs.contains(tab)
        let hasMore = library.hasMoreTabs[tab] ?? false
        let error = library.errors[tab]

        let footer: VideoCollectionFooter = {
            if videos.isEmpty {
                // 还没开始加载的那一帧也算"加载中"（否则会先闪一下"列表为空"）→ 显示骨架屏。
                if isLoading || (!library.loadedTabs.contains(tab) && error == nil) { return .loading }
                if let error { return .message(error, retryable: true) }
                return .message(emptyText(for: tab), retryable: false)
            }
            if isLoadingMore { return .loading }
            return hasMore ? .none : .end("没有更多了")
        }()
        // 收藏夹下拉在文件夹列表回来之前用骨架占位（不然列表头从无到有，整个列表会被顶下去一截）。
        var favoritesPending = tab == .favorites && library.folders.isEmpty
            && (isLoading || (!library.loadedTabs.contains(tab) && error == nil))
        #if DEBUG
        // 调试：`-debugFavSkeleton` 让收藏页一直停在"文件夹还没回来"的状态，用来看骨架。
        if tab == .favorites, ProcessInfo.processInfo.arguments.contains("-debugFavSkeleton") { favoritesPending = true }
        #endif
        let strip: AnyView? = tab == .favorites
            ? (!library.folders.isEmpty ? AnyView(folderStrip) : (favoritesPending ? AnyView(folderStripSkeleton) : nil))
            : (tab == .history ? AnyView(historyFilterStrip) : nil)
        return VideoCollection(
            videos: videos,
            topInset: ProfileStatsRow.height + 10 + SafeInsets.top
                + (isWide ? 60 : (strip == nil ? 98 : Self.stripTopInset)),
            header: strip,
            headerHeight: strip == nil ? nil : Self.listHeaderHeight,
            footer: footer,
            onNearEnd: { video in Task { await library.loadMoreIfNeeded(tab, current: video) } },
            onSelect: { openVideo($0) },
            onRetry: { Task { await library.reload(tab, user: user) } },
            onRefresh: { await library.reload(tab, user: user, isRefresh: true) },
            context: tab == .watchLater ? .watchLater
                : (tab == .favorites ? (library.selectedFolderID.map { .favorites(folderID: $0) } ?? .normal) : .history),
            // 历史记录只从列表里拿掉这一条：整页刷新会丢掉已经翻出来的后续页。
            onRemoved: { video in
                if tab == .history { library.removeHistory(video) }
                // 收藏页由 `FavoriteService.didChange` 处理；这里再整页重取会拿到旧的数量盖回来。
                else if tab != .favorites { Task { await library.reload(tab, user: user, isRefresh: true) } }
            },
            frostedBottom: frostedBottom
        )
        .ignoresSafeArea()
    }

    private func loadStats() async {
        async let navResponse = try? APIClient.shared.send(CurrentUserEndpoint())
        async let statResponse = try? APIClient.shared.send(NavStatEndpoint())
        let (n, s) = await (navResponse, statResponse)
        nav = n?.data ?? nav
        stat = s?.data ?? stat
        statsLoading = false
    }

    private var profileHeader: some View {
        HStack(spacing: 12) {
            CachedImage(url: user.avatarURL, placeholder: Color.secondary.opacity(0.2))
                .frame(width: 44, height: 44)
                .clipShape(Circle())
                .contentShape(Circle())
                .onTapGesture { showEditProfile = true }
                .accessibilityLabel("编辑资料")
                .accessibilityAddTraits(.isButton)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(user.name)
                        .font(.headline)
                        .lineLimit(1)
                    if let level = nav?.levelInfo?.currentLevel {
                        LevelBadge(level: level, isSeniorMember: nav?.isSeniorMember == true, height: 14)
                    }
                }
                // 会员：粉底胶囊（与 Mac 端一致）；普通用户仍是灰字。
                HStack(spacing: 6) {
                if user.isVIP {
                    Text(user.vipTitle)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Color("AccentColor"), in: Capsule())
                } else {
                    Text(user.vipTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("UID \(String(user.id))").font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { showEditProfile = true }

            Spacer(minLength: 0)

            if isWide {
                // iPad（`toolbars.md`）：头像昵称在左、标签切换在右，同一行，省下一整行竖向空间给内容。
                TabSwitcher(titles: MeLibraryTab.allCases.map(\.title), progress: tabProgress) { tabIndex = $0 }
                    .fixedSize()
            }

            // 两个图标挨在一起，窄屏上给昵称留出位置。
            HStack(spacing: 0) {
                MessagesButton()

                Menu {
                    Button {
                        Task { await library.reload(currentTab, user: user) }
                    } label: {
                        Label("刷新列表", systemImage: "arrow.clockwise")
                    }
                    Button { showEditProfile = true } label: {
                        Label("编辑资料", systemImage: "square.and.pencil")
                    }
                    Button { showFollowings = true } label: {
                        Label("我的关注", systemImage: "person.2")
                    }
                    Button { onSettings() } label: {
                        Label("设置", systemImage: "gearshape")
                    }
                    Button { showAbout = true } label: {
                        Label("关于", systemImage: "info.circle")
                    }
                    Divider()
                    Button(role: .destructive) {
                        showLogoutConfirm = true
                    } label: {
                        Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(Color.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                // 菜单默认按强调色（粉）着色，叠在 secondary 上就发淡；顶栏控件保持单色、对比足够（`liquid-glass.md`：标签保持单色）。
                .tint(.primary)
                .accessibilityLabel("账号操作")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.top, isWide ? 0 : 6)
    }

    /// 列表头：左边一行安静的说明文字，右边一个下拉菜单按钮（`pull-down-buttons.md`：用菜单承载"同一列表的筛选"，
    /// 而不是再摆一排胶囊——那样会和上面的标签切换器抢同一种视觉形式）。
    private func listHeader<Option: Hashable>(
        caption: String, current: String, options: [(Option, String)], selected: Option, accessory: AnyView? = nil,
        choose: @escaping (Option) -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Text(caption).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            Menu {
                Picker(selection: Binding(get: { selected }, set: { choose($0) })) {
                    ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
                } label: { EmptyView() }
            } label: {
                HStack(spacing: 4) {
                    Text(current).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.primary)
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("筛选")
            if let accessory { accessory }
        }
        .padding(.horizontal, 14)
        // 列表头高度固定为 `listHeaderHeight`（比 36 的内容矮 7pt，让行内文字上下各约 10pt）。
        // 以前用负的 bottom padding 抵掉，列表头是自适应高度的格子，负边距会让它的测量高度来回变，
        // 滑到它挪出顶栏的位置时整个列表被一上一下地推——所以改成固定高度、不再自适应。
        .frame(height: Self.listHeaderHeight, alignment: .top)
    }

    static let listHeaderHeight = ProfileListHeader.height
    /// 列表头文字上方（到标签切换器）的空隙要和文字下方（到第一行封面）一样大：
    /// 下方 ≈ 24pt、上方原本 ≈ 12pt，所以整体下移 12pt（列表头和封面一起下移，下方空隙不变）。
    static let stripTopInset: CGFloat = 96 + 12

    private var historyFilterStrip: some View {
        let options = [("all", "全部"), ("archive", "视频"), ("live", "直播")]
        let current = options.first { $0.0 == library.historyFilter }?.1 ?? "全部"
        return listHeader(caption: "观看记录", current: current, options: options, selected: library.historyFilter) { value in
            Task { await library.selectHistoryFilter(value, user: user) }
        }
    }

    /// 收藏夹下拉的骨架：左边说明文字照常显示，右边用灰块占住下拉按钮的位置（尺寸与真实按钮一致）。
    private var folderStripSkeleton: some View {
        HStack(spacing: 8) {
            Text("收藏夹").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            SkeletonBar(width: 118, height: 18, radius: 6).skeleton().frame(height: 36)
        }
        .padding(.horizontal, 14)
        .frame(height: Self.listHeaderHeight, alignment: .top)
    }

    private var folderStrip: some View {
        let options = library.folders.map { ($0.id, "\($0.title)（\($0.mediaCount)）") }
        let current = options.first { $0.0 == library.selectedFolderID }?.1 ?? "选择收藏夹"
        return listHeader(caption: "收藏夹", current: current, options: options, selected: library.selectedFolderID ?? 0,
                          accessory: AnyView(folderMenu)) { value in
            Task { await library.selectFolder(value, user: user) }
        }
    }

    /// 收藏夹本身的管理。默认收藏夹不能改名、删除。
    private var folderMenu: some View {
        let current = library.folders.first { $0.id == library.selectedFolderID }
        let locked = current?.isDefault ?? true
        return Menu {
            Button {
                FavoriteSheets.edit(nil) { folder in Task { await library.selectFolder(folder.id, user: user) } }
            } label: { Label("新建收藏夹…", systemImage: "folder.badge.plus") }
            Button { if let current { FavoriteSheets.edit(current) } } label: { Label("编辑当前收藏夹…", systemImage: "pencil") }
                .disabled(locked)
            Button(role: .destructive) { if let current { FavoriteSheets.confirmDelete(current) } } label: {
                Label("删除当前收藏夹…", systemImage: "trash")
            }
            .disabled(locked)
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.primary)
                .frame(width: 32, height: 36)
                .contentShape(Rectangle())
        }
        .tint(.primary)
        .accessibilityLabel("管理收藏夹")
    }

    private func emptyIcon(for tab: MeLibraryTab) -> String {
        switch tab {
        case .history: return "clock"
        case .watchLater: return "play.square.stack"
        case .favorites: return "star"
        case .follows: return "heart"
        }
    }

    private func emptyText(for tab: MeLibraryTab) -> String {
        switch tab {
        case .history: return "还没有观看记录"
        case .watchLater: return "稍后再看列表为空"
        case .favorites: return "这个收藏夹还没有视频"
        case .follows: return ""
        }
    }
}

/// 登录恢复期间的占位：版面与 `ProfileView`（历史记录页）一致。
private struct ProfileSkeleton: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @StateObject private var progress = PagerProgress()
    private var isWide: Bool { sizeClass == .regular }

    var body: some View {
        ZStack(alignment: .top) {
            VideoCollection(videos: [],
                            topInset: ProfileStatsRow.height + 10 + SafeInsets.top + (isWide ? 60 : ProfileView.stripTopInset),
                            header: AnyView(strip), headerHeight: ProfileView.listHeaderHeight, footer: .loading)
                .ignoresSafeArea()
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    SkeletonCircle(size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        SkeletonLine(.headline, width: 110)
                        SkeletonLine(.caption, width: 150)
                    }
                    Spacer()
                    if isWide { switcher.fixedSize().padding(.trailing, 56) }
                }
                .skeleton()
                .frame(height: 44)
                .padding(.leading, 14).padding(.trailing, 12).padding(.top, isWide ? 0 : 6)
                ProfileStatsRow(stat: nil, nav: nil, isLoading: true, following: {}, fans: {}, dynamics: {})
                    .padding(.horizontal, 14)
                if !isWide { switcher.padding(.horizontal, 14) }
            }
            .padding(.top, isWide ? SafeInsets.barTop(height: 44) : SafeInsets.top)
        }
        .ignoresSafeArea(edges: .top)
        .background(Color(.systemBackground))
        .allowsHitTesting(false)
    }

    private var switcher: some View {
        TabSwitcher(titles: MeLibraryTab.allCases.map(\.title), progress: progress) { _ in }
    }

    private var strip: some View {
        HStack {
            Text("观看记录").font(.footnote).foregroundStyle(.secondary)
            Spacer()
            SkeletonLine(.subheadline, width: 48).skeleton().frame(height: 36)
        }
        .padding(.horizontal, 14)
        .frame(height: ProfileView.listHeaderHeight, alignment: .top)
    }
}

/// 登录：短信验证码（手机本机就能完成）+ 扫码（给 iPad 用另一台手机扫）。
private struct LoginScreen: View {
    enum Mode: String, CaseIterable, Identifiable {
        case sms = "短信登录", qr = "扫码登录"
        var id: String { rawValue }
    }

    @EnvironmentObject private var session: SessionModel
    @StateObject private var sms = SMSLoginViewModel()
    @StateObject private var qr = LoginViewModel()
    @State private var mode: Mode = .sms
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // 扫码要用"另一台设备"的哔哩哔哩 App 扫：手机（含展开的 iPhone Duo）本机用不上，只在 iPad 上提供。
                if UIDevice.current.userInterfaceIdiom == .pad {
                    BiliSegmentedPicker(items: Mode.allCases, title: \.rawValue, selection: $mode, fillsWidth: true)
                        .frame(height: 32)
                }
                switch mode {
                case .sms: SMSLoginFlow(sms: sms) { session.user = $0 }
                case .qr:
                    Text("登录哔哩哔哩").font(.title2.weight(.semibold)).frame(maxWidth: .infinity).padding(.top, 24)
                    qrCode.frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 24)
            // iPhone Duo 竖排状态栏时顶部安全区为 0：和其它页面一样自己留出顶部边距。
            .padding(.top, SafeInsets.hasSideStatusBar ? 8 + SafeInsets.top : 8)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .onTapGesture { dismissKeyboard() }
        .onChange(of: mode) { value in
            if value == .qr { qr.start { session.user = $0 } } else { qr.stop() }
        }
        .onDisappear { qr.stop(); sms.stop() }
        .onSectionChange { if !$0 { qr.stop(); sms.stop() } else if mode == .qr { qr.start { session.user = $0 } } }
        .sheet(isPresented: Binding(get: { sms.captcha != nil }, set: { if !$0 { sms.captchaFinished(nil) } })) {
            if let captcha = sms.captcha {
                NavigationStack {
                    GeetestView(captcha: captcha) { sms.captchaFinished($0) }
                        .navigationTitle("安全验证")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { sms.captchaFinished(nil) } } }
                }
                .presentationDetents([.large])
            }
        }
    }

    private var qrCode: some View {
        VStack(spacing: 14) {
            Group {
                if let content = qr.qrContent, let image = qrImage(content) {
                    Image(uiImage: image).interpolation(.none).resizable().padding(14).background(Color.white)
                } else {
                    ProgressView()
                }
            }
            .frame(width: 220, height: 220)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
            Text(qr.state.message).font(.callout).foregroundStyle(.secondary)
            switch qr.state {
            case .expired, .failure:
                Button("刷新二维码") { qr.start { session.user = $0 } }.buttonStyle(.borderedProminent)
            default: EmptyView()
            }
        }
        .onAppear { if qr.qrContent == nil { qr.start { session.user = $0 } } }
    }

    private func qrImage(_ content: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}


// MARK: - 短信登录：两步（手机号 → 验证码）

/// 步骤切换的整屏位移：前进时新页从右侧滑入、旧页向左滑出，返回时反向；键盘全程不收起。
private struct StepShift: ViewModifier {
    let x: CGFloat
    let opacity: Double
    func body(content: Content) -> some View { content.offset(x: x).opacity(opacity) }
}

private struct Shake: GeometryEffect {
    var shakes: CGFloat
    var animatableData: CGFloat { get { shakes } set { shakes = newValue } }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 8 * sin(shakes * .pi * 4), y: 0))
    }
}

private struct SMSLoginFlow: View {
    @ObservedObject var sms: SMSLoginViewModel
    let onSuccess: (AuthenticatedUser) -> Void

    private enum Field { case phone, code }
    @FocusState private var focus: Field?
    @State private var forward = true
    @State private var shakes: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var step: Int { sms.codeSent ? 1 : 0 }
    /// 推入式换页：新页从边缘整屏滑入、旧页整屏滑出（不淡入淡出），返回时方向相反。
    private var transition: AnyTransition {
        if reduceMotion { return .opacity }
        let d = DeviceLayout.window?.bounds.width ?? 0
        return .asymmetric(
            insertion: .modifier(active: StepShift(x: forward ? d : -d, opacity: 1), identity: StepShift(x: 0, opacity: 1)),
            removal: .modifier(active: StepShift(x: forward ? -d : d, opacity: 1), identity: StepShift(x: 0, opacity: 1)))
    }
    private var maskedPhone: String {
        let p = sms.phone
        guard p.count > 7 else { return p }
        return String(p.prefix(3)) + String(repeating: "•", count: p.count - 7) + String(p.suffix(4))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if step == 0 { phoneStep.transition(transition) } else { codeStep.transition(transition) }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.5, dampingFraction: 0.9), value: step)
        .onAppear {
            if step == 0 { focus = .phone }
            #if DEBUG
            // 调试：`-debugSMSFlow` —— 预填手机号，3 秒后进验证码页，6 秒后返回（验证转场动画，不走真实发短信）。
            if ProcessInfo.processInfo.arguments.contains("-debugSMSFlow") {
                sms.phone = "13812345678"
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { sms.codeSent = true }
                if !ProcessInfo.processInfo.arguments.contains("-debugSMSHold") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 6) { forward = false; sms.backToPhone() }
                }
            }
            #endif
        }
        .onChange(of: sms.codeSent) { sent in
            focus = sent ? .code : .phone
            // 方向要在换页那一帧之前定好：前进是默认值，返回键里先置 false，这里等动画结束再复位。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { forward = true }
        }
        .onChange(of: sms.message) { _ in
            // 验证码错了：清空、抖一下、重新聚焦，随时可以再输。
            guard step == 1, sms.messageIsError, sms.message != nil else { return }
            sms.code = ""
            withAnimation(.linear(duration: 0.4)) { shakes += 1 }
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            focus = .code
        }
        .overlay(alignment: .topLeading) {
            if step == 1 {
                Button {
                    forward = false
                    sms.backToPhone()
                } label: {
                    Image(systemName: "chevron.left").font(.system(size: 19, weight: .semibold))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("修改手机号")
                .offset(x: -12, y: -4)           // 占用每页顶部预留的一行（见 headerRow），不会压到 iPad 上的模式切换器
                .transition(.opacity)
            }
        }
    }

    // 第一步：只问手机号。
    /// 每页顶部预留一行给返回键：两页标题位置一致，也不会和 iPad 上方的模式切换器重叠。
    private var headerRow: some View { Color.clear.frame(height: 36) }

    private var phoneStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            headerRow
            VStack(alignment: .leading, spacing: 8) {
                Text("登录哔哩哔哩").font(.largeTitle.weight(.bold))
                Text("输入手机号，我们会发送一条验证码。未注册的手机号验证后将自动创建账号。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Menu {
                    ForEach(SMSLoginViewModel.countryCodes, id: \.code) { item in
                        Button {
                            sms.cid = item.code
                        } label: {
                            if sms.cid == item.code {
                                Label("\(item.name)  +\(item.code)", systemImage: "checkmark")
                            } else {
                                Text("\(item.name)  +\(item.code)")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text("+\(sms.cid)").monospacedDigit()
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
                    }
                }
                Divider().frame(height: 22)
                TextField("手机号", text: $sms.phone)
                    .font(.title3).monospacedDigit()
                    .keyboardType(.numberPad).textContentType(.telephoneNumber)
                    .focused($focus, equals: .phone)
                    .onChange(of: sms.phone) { sms.phone = String($0.filter(\.isNumber).prefix(15)) }
            }
            .padding(.horizontal, 16).frame(height: 56)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Button { sms.requestCode() } label: {
                HStack(spacing: 8) {
                    if sms.isBusy { ProgressView().tint(.white) }
                    Text("获取验证码").frame(maxWidth: .infinity)
                }
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(!sms.canRequestCode)

            if sms.messageIsError, let message = sms.message {
                Text(message).font(.callout).foregroundStyle(.red)
            }
        }
    }

    // 第二步：只输入验证码；输满 6 位自动提交。
    private var codeStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            headerRow
            VStack(alignment: .leading, spacing: 8) {
                Text("输入验证码").font(.largeTitle.weight(.bold))
                Text("已发送至 +\(sms.cid) \(maskedPhone)").font(.subheadline).foregroundStyle(.secondary)
            }
            ZStack {
                // 真实输入框藏在格子下面：保留系统数字键盘、短信自动填充（oneTimeCode）与粘贴。
                TextField("", text: $sms.code)
                    .keyboardType(.numberPad).textContentType(.oneTimeCode)
                    .focused($focus, equals: .code)
                    .foregroundStyle(.clear).tint(.clear)
                    .onChange(of: sms.code) { value in
                        let digits = String(value.filter(\.isNumber).prefix(6))
                        if digits != value { sms.code = digits }
                        if digits.count == 6, !sms.isBusy { sms.login(onSuccess: onSuccess) }
                    }
                    .accessibilityLabel("验证码")
                codeBoxes.allowsHitTesting(false)
            }
            .frame(height: 58)
            .contentShape(Rectangle())
            .onTapGesture { focus = .code }
            .modifier(Shake(shakes: shakes))

            HStack(spacing: 8) {
                if sms.isBusy { ProgressView() }
                if sms.messageIsError, let message = sms.message {
                    Text(message).font(.callout).foregroundStyle(.red)
                } else if sms.isBusy {
                    Text("正在登录…").font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button(sms.countdown > 0 ? "\(sms.countdown) 秒后可重新获取" : "重新获取验证码") { sms.requestCode() }
                    .font(.callout).monospacedDigit()
                    .disabled(!sms.canRequestCode)
            }
        }
    }

    private var codeBoxes: some View {
        HStack(spacing: 10) {
            ForEach(0..<6, id: \.self) { i in
                let chars = Array(sms.code)
                let active = focus == .code && i == min(chars.count, 5)
                Text(i < chars.count ? String(chars[i]) : "")
                    .font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                    .frame(maxWidth: .infinity).frame(height: 58)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(active ? Color.accentColor : .clear, lineWidth: 2))
            }
        }
        .animation(.easeOut(duration: 0.12), value: sms.code)
    }
}

/// 「我的」页头上的消息入口，有未读时带数字。
private struct MessagesButton: View {
    @ObservedObject private var model = MessageCenterModel.shared
    @Environment(\.openMessages) private var openMessages
    @EnvironmentObject private var session: SessionModel

    var body: some View {
        Button { openMessages() } label: {
            Image(systemName: "envelope")
                .font(.system(size: 20))
                .foregroundStyle(.primary)
                .frame(width: 40, height: 44)
                .overlay(alignment: .topTrailing) {
                    if model.unreadTotal > 0 {
                        Text(model.unreadTotal > 99 ? "99+" : "\(model.unreadTotal)")
                            .font(.system(size: 11, weight: .bold)).monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5).frame(minWidth: 17, minHeight: 17)
                            .background(Color("AccentColor"), in: Capsule())
                            .offset(x: 2, y: 3)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("消息")
        .accessibilityValue(model.unreadTotal > 0 ? "\(model.unreadTotal) 条未读" : "")
        .task(id: session.user?.id) { model.setUser(session.user?.id); await model.refreshUnread() }
        .onAppear { Task { await model.refreshUnread() } }
        .onSectionChange { if $0 { Task { await model.refreshUnread() } } }
    }
}
