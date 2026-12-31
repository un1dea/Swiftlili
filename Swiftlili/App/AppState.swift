import SwiftUI
import SwiftliliKit

enum SearchKind: String, CaseIterable, Identifiable {
    case video
    case user
    case live
    case bangumi
    case film

    var id: String { rawValue }
    var title: String {
        switch self { case .video: return "视频"; case .user: return "UP主"; case .live: return "直播间"; case .bangumi: return "番剧"; case .film: return "影视" }
    }
}

enum AppDestination: String, CaseIterable, Identifiable {
    case home, popular, search, video, user, dynamic, live, liveRoom, bangumi, bangumiDetail, profile, watchLater, favorites, history, following, fans, follows, messages, article

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "首页"
        case .popular: "榜单"
        case .search: "搜索"
        case .video: "视频"
        case .user: "UP主"
        case .dynamic: "动态"
        case .live: "直播"
        case .liveRoom: "直播间"
        case .bangumi: "番剧"
        case .bangumiDetail: "番剧详情"
        case .watchLater: "稍后再看"
        case .favorites: "收藏"
        case .follows: "追番"
        case .history: "历史"
        case .following: "关注"
        case .fans: "我的粉丝"
        case .profile: "个人中心"
        case .messages: "消息"
        case .article: "专栏"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .popular: "flame"
        case .search: "magnifyingglass"
        case .video: "play.rectangle"
        case .user: "person.crop.circle"
        case .dynamic: "bolt.horizontal"
        case .live: "dot.radiowaves.left.and.right"
        case .liveRoom: "play.tv"
        case .bangumi, .bangumiDetail: "tv"
        case .watchLater: "clock"
        case .favorites: "star"
        case .follows: "heart"
        case .history: "clock.arrow.circlepath"
        case .following, .fans: "person.2"
        case .profile: "person.crop.circle"
        case .messages: "envelope"
        case .article: "doc.richtext"
        }
    }

    /// 侧栏用的自绘 SVG 图标（Assets 里的 Sidebar*），统一 24 格、1.7 线宽、圆头圆角。
    var sidebarIcon: String? {
        switch self {
        case .home: "SidebarHome"
        case .popular: "SidebarPopular"
        case .dynamic: "SidebarDynamic"
        case .live: "SidebarLive"
        case .bangumi: "SidebarBangumi"
        case .profile: "SidebarProfile"
        case .watchLater: "SidebarWatchLater"
        case .favorites: "SidebarFavorites"
        case .follows: "SidebarFollowBangumi"
        case .history: "SidebarHistory"
        case .following: "SidebarFollowing"
        case .messages: "SidebarMessages"
        default: nil
        }
    }

    var appearsInSidebar: Bool {
        switch self {
        case .home, .popular, .live, .bangumi, .profile, .watchLater, .favorites, .follows, .history, .following, .messages:
            true
        // 「动态」已并入「关注」页。
        case .search, .video, .user, .liveRoom, .bangumiDetail, .dynamic, .fans, .article:
            false
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()
    /// 换页时立刻调用（早于新页面第一次排版），窗口外壳用它把右侧栏先摆好。
    var onSelectionChange: (() -> Void)?
    @Published var selection: AppDestination = .home {
        didSet {
            // 进页面时记下它放的是哪一条，离开后保留，进出小窗的动画据此判断。
            if selection == .video { PlaybackController.shared.pageMediaID = selectedBVID }
            if selection == .liveRoom { PlaybackController.shared.pageMediaID = selectedLiveRoomID.map { "live:\($0)" } }
            if selection != oldValue { onSelectionChange?() }
        }
    }
    /// 视频播放页右侧卡片是否收起（躲到窗口边缘）。记在本机，重启 App 依然生效。
    /// 与直播间的卡片（`LiveChatCenter.isPinned`）分开记，两个页面各自一份。
    @Published var isInspectorOpen: Bool = {
        UserDefaults.standard.object(forKey: "inspectorOpen") as? Bool ?? true
    }() {
        didSet { UserDefaults.standard.set(isInspectorOpen, forKey: "inspectorOpen") }
    }
    /// 视频页右侧栏当前的标签。放在这里是因为栏宽取决于它（相关推荐窄、评论宽），
    /// 而播放器宽度由 `RootView` 按栏宽算出来。
    enum VideoSidePaneTab: Hashable { case comments, related, episodes }
    /// 评论 / 相关推荐的选择长期记住（重启后仍在）；「选集」不记，有选集的视频默认就显示它。
    @Published var videoSidePaneTab: VideoSidePaneTab = UserDefaults.standard.string(forKey: "videoSidePaneTab") == "comments" ? .comments : .related {
        didSet {
            if videoSidePaneTab != .episodes {
                UserDefaults.standard.set(videoSidePaneTab == .comments ? "comments" : "related", forKey: "videoSidePaneTab")
            }
        }
    }
    /// 看某个合集 / 分 P 时手动切走了选集：同一套选集内切集保持所选，换别的视频又优先显示选集。
    @Published var episodePaneChoice: (key: String, tab: VideoSidePaneTab)?
    @Published var searchText = ""
    /// 评论配图等的窗口内浏览层（`ImageLightbox`）。非 nil 时显示。
    @Published var lightbox: LightboxState?
    /// 页面想用的窗口标题（例如 UP 主主页显示 TA 的名字）。离开页面时由页面清掉。
    @Published var titleOverride: String?
    /// 工具栏 / ⌘R 的「刷新」。当前页面（首页、热门……）监听它。
    @Published private(set) var refreshTick = 0
    func requestRefresh() { refreshTick += 1 }
    @Published var searchKind: SearchKind = .video
    @Published var searchFocusRequest = 0
    @Published var isTextInputFocused = false
    @Published private(set) var submittedSearchText = ""
    @Published private(set) var submittedSearchKind: SearchKind = .video
    @Published private(set) var searchSubmissionID = 0
    @Published private(set) var searchHistory: [String]
    @Published var user: AuthenticatedUser?
    @Published var isRestoringSession = true
    @Published var isShowingLogin = false
    @Published var selectedBVID: String?
    /// 要打开的分P cid。多分P 稿件必须带它，否则只能播第一个分P。
    @Published var selectedCID: Int64?
    /// 从历史记录进入时的上次位置（秒）；其它入口为空。
    private(set) var selectedResumeSeconds: Int?
    @Published private(set) var videoPresentationID = 0
    @Published var selectedUserMID: Int64?
    /// 当前直播间。直播间是**独立于视频页**的一个页面（`.liveRoom`）。
    @Published var selectedLiveRoomID: Int64?
    /// 当前阅读的专栏 / 图文（`.article`）。
    @Published var selectedArticle: ArticleRef?
    /// 当前番剧详情页的 season_id（`.bangumiDetail`）。
    @Published var selectedBangumiSeasonID: Int64?
    /// 当前视频页播放的是哪一部番剧（决定右侧"选集"用番剧的分集）。普通视频为 nil。
    private(set) var selectedSeasonID: Int64?
    /// 打开过的番剧分集 bvid → season_id。小窗返回、自动连播、点选集时没有显式传 seasonID，靠它找回。
    private var bangumiSeasonOf: [String: Int64] = [:]
    func rememberBangumiEpisodes(_ bvids: [String], seasonID: Int64) {
        for b in bvids { bangumiSeasonOf[b] = seasonID }
    }
    /// 每次进入直播间都 +1，作为页面的 `.id`：同一个直播间重复进入、或从历史退回来时视图会重建。
    @Published private(set) var liveRoomPresentationID = 0
    /// 一步可回退的导航状态。
    ///
    /// **必须连"是哪个视频 / 哪个 UP"一起存。** 早先只存 `AppDestination`：
    /// 在视频页里点开另一个视频会把 `.video` 压栈，而 `goBack()` 只是把
    /// `selection` 再设成 `.video` —— 视频标识（`selectedBVID`）没变，
    /// 于是按返回**界面毫无反应**，用户得连按与跳转次数相同的次数把栈弹空。
    /// 对外开放只是因为 `navigationHistory` 的 `.isEmpty` 被工具栏读；
    /// 字段本身不打算给外部用。
    struct NavigationEntry {
        var selection: AppDestination
        var bvid: String?
        var cid: Int64?
        var userMID: Int64?
        var liveRoomID: Int64?
        var bangumiSeasonID: Int64?
        var seasonID: Int64?
        var article: ArticleRef?
        var sidebarUser: SidebarUser?
    }

    /// 从侧栏「关注」分组打开的 UP 主：在直播就进直播间，否则进主页。侧栏据此高亮那一行。
    struct SidebarUser: Equatable {
        var mid: Int64
        var roomID: Int64?
    }
    private var sidebarUser: SidebarUser?
    /// 当前这一屏还是不是从侧栏打开的那一屏。
    private var currentSidebarUser: SidebarUser? {
        guard let sidebarUser else { return nil }
        if let room = sidebarUser.roomID { return selection == .liveRoom && selectedLiveRoomID == room ? sidebarUser : nil }
        return selection == .user && selectedUserMID == sidebarUser.mid ? sidebarUser : nil
    }

    func openFromSidebar(_ user: SidebarUser) {
        guard currentSidebarUser != user else { return }
        sidebarUser = user
        if let room = user.roomID {
            selectedLiveRoomID = room
            liveRoomPresentationID += 1
            selection = .liveRoom
        } else {
            selectedUserMID = user.mid
            selection = .user
        }
    }

    private(set) var navigationHistory: [NavigationEntry] = []

    /// 记录"当前这一屏"的完整状态。
    private func snapshot() -> NavigationEntry {
        NavigationEntry(
            selection: selection,
            bvid: selectedBVID,
            cid: selectedCID,
            userMID: selectedUserMID,
            liveRoomID: selectedLiveRoomID,
            bangumiSeasonID: selectedBangumiSeasonID,
            seasonID: selectedSeasonID,
            article: selectedArticle,
            sidebarUser: currentSidebarUser
        )
    }

    /// 恢复到某一屏。视频要 bump `videoPresentationID` —— 详情页的 `.id` 由
    /// `videoPresentationID` + `cid` 组成（**不含 bvid**），不 bump 的话
    /// 回到"同 cid 不同 bvid"的历史条目时视图不会重建。
    private func restore(_ entry: NavigationEntry) {
        selectedBVID = entry.bvid
        selectedCID = entry.cid
        selectedResumeSeconds = nil
        selectedUserMID = entry.userMID
        selectedLiveRoomID = entry.liveRoomID
        selectedBangumiSeasonID = entry.bangumiSeasonID
        selectedSeasonID = entry.seasonID
        selectedArticle = entry.article
        sidebarUser = entry.sidebarUser
        if entry.selection == .video { videoPresentationID += 1 }
        if entry.selection == .liveRoom { liveRoomPresentationID += 1 }
        selection = entry.selection
    }

    init() {
        searchHistory = Array(
            (UserDefaults.standard.stringArray(forKey: "searchHistory") ?? []).prefix(15)
        )
    }

    enum SidebarSelection: Equatable { case page(AppDestination), user(Int64) }
    /// 侧栏高亮哪一行：当前页不在侧栏里时，取最近一个在侧栏里的页面。
    var sidebarSelection: SidebarSelection? {
        for entry in [snapshot()] + navigationHistory.reversed() {
            if let user = entry.sidebarUser { return .user(user.mid) }
            if entry.selection.appearsInSidebar { return .page(entry.selection) }
        }
        return nil
    }

    func focusSearch() { searchFocusRequest += 1 }

    func submitSearch() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        searchText = query
        recordSearchHistory(query)
        submittedSearchText = query
        submittedSearchKind = searchKind
        searchSubmissionID += 1
        selection = .search
    }

    func removeSearchHistory(_ query: String) {
        searchHistory.removeAll { $0 == query }
        UserDefaults.standard.set(searchHistory, forKey: "searchHistory")
    }

    private func recordSearchHistory(_ query: String) {
        searchHistory.removeAll { $0 == query }
        searchHistory.insert(query, at: 0)
        searchHistory = Array(searchHistory.prefix(15))
        UserDefaults.standard.set(searchHistory, forKey: "searchHistory")
    }

    /// 打开视频页。
    ///
    /// - Parameter rememberHistory: 是否往导航历史里压一条。**自动连播必须传
    ///   false**：合集连看 60 集会在历史里堆 60 条，用户按一次返回只退一集，
    ///   而且再也回不到进入合集之前的那个页面。
    /// 这次打开视频是否属于"**续播**"（自动连播到下一集 / 用户点队列里另一集）。
    ///
    /// 续播必须**无视"打开视频自动播放"开关**直接起播。否则一旦用户关掉了自动播放
    /// （或历史上被存成了 `false`），连播会变成"换集但停着" —— 表现为"播完就停、
    /// 连播不生效"，而且很容易误判成连播逻辑坏了。
    private(set) var videoContinuesPlayback = false

    func openVideo(_ bvid: String, cid: Int64? = nil, rememberHistory: Bool = true,
                   continuesPlayback: Bool = false, resumeSeconds: Int? = nil, seasonID: Int64? = nil, cover: URL? = nil, aspect: Double? = nil) {
        if rememberHistory { navigationHistory.append(snapshot()) }
        PlaybackTrace.log("openVideo bvid=\(bvid) rememberHistory=\(rememberHistory) 历史=\(navigationHistory.count) 栈顶=\(navigationHistory.last.map { "\($0.selection)" } ?? "-")")
        selectedBVID = bvid
        selectedCID = cid
        selectedSeasonID = seasonID ?? bangumiSeasonOf[bvid]
        selectedResumeSeconds = resumeSeconds
        // 在视频页画第一帧之前就设好：列表里的封面还在内存里，进页面即可显示。
        PlaybackController.shared.loadingCover = cover
        // 列表带了尺寸就直接用；没带且换了视频则回到默认，等详情回来再定。
        if bvid != PlaybackController.shared.bvid { PlaybackController.shared.videoAspect = aspect.map { CGFloat($0) } }
        videoContinuesPlayback = continuesPlayback
        videoPresentationID += 1
        selection = .video
    }

    /// 打开列表里的一项：直播记录进直播间，其余进视频页。
    func open(_ video: Video) {
        if let room = video.liveRoomID { openLiveRoom(room) } else { openVideo(video.bvid, resumeSeconds: video.resumeSeconds, seasonID: video.seasonID, cover: video.thumbnailURL, aspect: video.aspect) }
    }

    func openLiveRoom(_ roomID: Int64) {
        navigationHistory.append(snapshot())
        selectedLiveRoomID = roomID
        liveRoomPresentationID += 1
        selection = .liveRoom
    }

    func openArticle(_ ref: ArticleRef) {
        guard selection != .article || selectedArticle != ref else { return }
        navigationHistory.append(snapshot())
        selectedArticle = ref
        selection = .article
    }

    func openBangumi(_ seasonID: Int64) {
        navigationHistory.append(snapshot())
        selectedBangumiSeasonID = seasonID
        selection = .bangumiDetail
    }

    /// 从弹层等处跳到某个页面，并能用返回键回来。
    func push(_ destination: AppDestination) {
        guard selection != destination else { return }
        navigationHistory.append(snapshot())
        selection = destination
    }

    func openUser(_ mid: Int64) {
        navigationHistory.append(snapshot())
        selectedUserMID = mid
        selection = .user
    }

    func goBack() {
        guard let previous = navigationHistory.popLast() else {
            PlaybackTrace.log("goBack 被调用但历史为空")
            return
        }
        PlaybackTrace.log("goBack 弹出 \(previous.selection) bvid=\(previous.bvid ?? "-")，剩余历史=\(navigationHistory.count)")
        restore(previous)
    }

    /// 关闭视频，直接回到"进入第一个视频之前的那一页"。
    ///
    /// 导航历史里压的是**离开**的那一屏，所以第一个视频是从哪一页点进来的，
    /// 就是历史里第一个 `.video` 条目的前一条；历史里还没有视频条目时
    /// （当前这个就是第一个视频），就是栈顶那条。
    /// 回去之后把这一条及之后的历史都清掉，再按"返回"会接着退到更早的页面，
    /// 不会又退回视频里。调用方负责先停掉播放器（关闭不进入小窗）。
    func closeVideoToOrigin() {
        let origin: Int?
        if let firstVideo = navigationHistory.firstIndex(where: { $0.selection == .video }) {
            origin = firstVideo > 0 ? firstVideo - 1 : nil
        } else {
            origin = navigationHistory.indices.last
        }
        videoContinuesPlayback = false
        if let origin {
            let entry = navigationHistory[origin]
            navigationHistory.removeSubrange(origin...)
            PlaybackTrace.log("closeVideo -> \(entry.selection)，剩余历史=\(navigationHistory.count)")
            restore(entry)
        } else {
            navigationHistory.removeAll()
            selectedBVID = nil
            selectedCID = nil
            selection = .home
        }
    }

    func restoreSession() async {
        defer { isRestoringSession = false }
        user = try? await AuthService.shared.restoreSession()
    }

    func logout() async {
        try? await AuthService.shared.logout()
        user = nil
    }
}
