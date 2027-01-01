import SwiftUI
import SwiftliliKit

enum AppSection: String, CaseIterable, Identifiable {
    case home, popular, bangumi, following, me
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: "首页"
        case .popular: "榜单"
        case .bangumi: "番剧"
        case .following: "关注"
        case .me: "我的"
        }
    }
    /// 与 macOS 侧栏共用同一套自绘 SVG（Assets 里的 Sidebar*）。
    var icon: String {
        switch self {
        case .home: "SidebarHome"
        case .popular: "SidebarPopular"
        case .bangumi: "SidebarBangumi"
        case .following: "SidebarFollowing"
        case .me: "SidebarProfile"
        }
    }
    /// 选中态的实心版本（`icon` 是线框）：标签栏 / 侧栏选中时换成它，高亮更明确，和系统自带的 .fill 符号一致。
    var iconFill: String { icon + "Fill" }
}

/// 外壳：iPhone 用系统标签栏；iPad 用自绘的右侧竖排标签栏（`PadShell.swift`）。
struct RootView: View {
    // （状态栏容器的安装见 `StatusBarContainerInstaller`）
    @State private var selection: AppSection = {
        #if DEBUG
        // 调试：`-debugTab me` 直接进某个栏目。
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-debugTab"), args.indices.contains(i + 1),
           let section = AppSection(rawValue: args[i + 1]) { return section }
        #endif
        return .home
    }()

    var body: some View {
        content.background(StatusBarContainerInstaller())
            #if DEBUG
            .onAppear {
                guard ProcessInfo.processInfo.arguments.contains("-debugLightbox") else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    ImageLightbox.present(urls: ["https://i0.hdslb.com/bfs/archive/aa4ddb4348489af7043fc479d2dd55ac2539d062.jpg", "https://i1.hdslb.com/bfs/archive/fb7ee7e5ee36b0d411e501c23895f35774145774.jpg"].compactMap(URL.init(string:)), index: 0)
                }
            }
            #endif
            .tint(Color("AccentColor"))
            .environment(\.switchSection) { selection = $0 }
            #if DEBUG
            .onAppear {
                // 调试：`-debugSwitchTab` —— 8 秒后切到「热门」，再过 3 秒切回来（复现"切标签后回来一直 loading"）。
                guard ProcessInfo.processInfo.arguments.contains("-debugSwitchTab") else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { selection = .popular }
                DispatchQueue.main.asyncAfter(deadline: .now() + 11) { selection = .home }
            }
            #endif
    }

    @ViewBuilder private var content: some View {
        // 用设备类型而不是尺寸类选外壳：iPhone 横屏（Max / Plus 会变成常规宽度）时若换成 iPad 外壳，
        // 整棵视图树会重建，页面回到初始状态并重新加载。
        if UIDevice.current.userInterfaceIdiom == .phone {
            TabView(selection: $selection) {
                // 「关注」= 原来的动态页 + 关注页：窄屏是顶部头像条，宽屏是左右分栏。
                ForEach(AppSection.allCases) { section in
                    SectionScreen(section: section)
                        .tabItem { Label(section.title, image: selection == section ? section.iconFill : section.icon) }
                        .tag(section)
                }
            }
        } else {
            PadRoot(selection: $selection)
        }
    }
}

/// 栏目的导航栈。iPad 的右侧竖栏要知道有没有二级页面，所以放在页面外面。
@MainActor final class SectionRouter: ObservableObject {
    @Published var path = NavigationPath()
    let activity = SectionActivity()
}

/// 一个栏目，各有自己的导航栈，切走再回来二级页面还在。
struct SectionScreen: View {
    let section: AppSection
    @StateObject private var router: SectionRouter

    init(section: AppSection, router: @autoclosure @escaping () -> SectionRouter = SectionRouter()) {
        self.section = section
        _router = StateObject(wrappedValue: router())
    }

    private var path: NavigationPath {
        get { router.path }
        nonmutating set { router.path = newValue }
    }

    /// 打开其它页面的几个入口：栏目页和推入的页面都要挂。`clearsTabBar`：给 iPad 的标签栏让位（自己让位的页面传 false）。
    private func routed(_ content: some View, clearsTabBar: Bool = true) -> some View {
        content
            .background { if clearsTabBar, UIDevice.current.userInterfaceIdiom == .pad { PadPageInsets() } }
            .environment(\.openVideo) { path.append($0) }
            .environment(\.openBangumi) { path.append(BangumiRoute(seasonID: $0)) }
            .environment(\.openBangumiList) { path.append($0) }
            .environment(\.openUser) { path.append(UserRoute(mid: $0)) }
            .environment(\.openSearch) { path.append(SearchRoute(query: $0)) }
            .environment(\.openCollection) { path.append($0) }
            .environment(\.openArticle) { path.append(ArticleRoute(ref: $0)) }
            .environment(\.openMessages) { path.append(MessagesRoute()) }
    }

    var body: some View {
        NavigationStack(path: $router.path) {
            routed(content)
                .modifier(HidesNavigationBarOnPad())
                .navigationDestination(for: Video.self) { video in
                    routed(Group { if let room = video.liveRoomID { LiveRoomScreen(roomID: room) } else { VideoScreen(video: video) } }, clearsTabBar: false)
                }
                .navigationDestination(for: BangumiListRoute.self) { routed(BangumiListScreen(route: $0)) }
                .navigationDestination(for: BangumiRoute.self) { routed(BangumiDetailScreen(seasonID: $0.seasonID)) }
                .navigationDestination(for: UserRoute.self) { routed(UserScreen(mid: $0.mid)) }
                .navigationDestination(for: CollectionRoute.self) { routed(UserCollectionScreen(route: $0)) }
                .navigationDestination(for: SearchRoute.self) { routed(SearchScreen(initialQuery: $0.query)) }
                .navigationDestination(for: ArticleRoute.self) { routed(ArticleScreen(ref: $0.ref)) }
                .navigationDestination(for: MessagesRoute.self) { _ in routed(MessagesScreen()) }
                #if DEBUG
                .navigationDestination(for: BlockListRoute.self) { _ in routed(DanmakuBlockScreen()) }
                #endif
        }
        #if DEBUG
        .onAppear {
            // 调试：`-debugOpenVideo BV…` 启动参数直接打开某个视频（模拟器里没法点按）。
            let args = ProcessInfo.processInfo.arguments
            if section == .home, let i = args.firstIndex(of: "-debugOpenLive"), args.indices.contains(i + 1), path.isEmpty,
               let room = Int64(args[i + 1]) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    var v = Video(id: "live:\(room)", title: "", creator: "", views: "", published: "", duration: "", thumbnailURL: nil, ownerID: nil)
                    v.liveRoomID = room
                    path.append(v)
                }
            }
            if section == .home, let i = args.firstIndex(of: "-debugOpenBangumi"), args.indices.contains(i + 1), path.isEmpty,
               let id = Int64(args[i + 1]) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { path.append(BangumiRoute(seasonID: id)) }
            }
            // 调试：`-debugOpenUser UID` 打开 UP 主主页；`-debugBangumiList index|rank|timeline` 打开番剧二级列表。
            if section == .home, let i = args.firstIndex(of: "-debugOpenUser"), args.indices.contains(i + 1), path.isEmpty,
               let mid = Int64(args[i + 1]) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { path.append(UserRoute(mid: mid)) }
            }
            if section == .home, let i = args.firstIndex(of: "-debugBangumiList"), args.indices.contains(i + 1), path.isEmpty {
                let route: BangumiListRoute = switch args[i + 1] {
                case "rank": .rank
                case "timeline": .timeline
                default: .index(order: "3", style: nil)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { path.append(route) }
            }
            if section == .home, args.contains("-debugSearch"), path.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { path.append(SearchRoute(query: "x")) }
            }
            // 调试：`-debugMessages` 消息中心；`-debugArticle opus:动态ID|cv:专栏号` 专栏页；`-debugBlockList` 屏蔽词页。
            if section == .home, args.contains("-debugMessages"), path.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { path.append(MessagesRoute()) }
            }
            if section == .home, let i = args.firstIndex(of: "-debugArticle"), args.indices.contains(i + 1), path.isEmpty {
                let parts = args[i + 1].split(separator: ":").map(String.init)
                if parts.count == 2, let ref: ArticleRef = parts[0] == "cv" ? Int64(parts[1]).map(ArticleRef.cv) : .opus(parts[1]) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { path.append(ArticleRoute(ref: ref)) }
                }
            }
            if section == .home, args.contains("-debugBlockList"), path.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { path.append(BlockListRoute()) }
            }
            guard section == .home, let i = args.firstIndex(of: "-debugOpenVideo"), args.indices.contains(i + 1),
                  path.isEmpty else { return }
            let bvid = args[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                var v = Video(id: bvid, title: "", creator: "", views: "", published: "",
                              duration: "", thumbnailURL: nil, ownerID: nil)
                // 调试：再加 `-debugSeason 番剧ID` 就按番剧分集打开。
                if let s = args.firstIndex(of: "-debugSeason"), args.indices.contains(s + 1) { v.seasonID = Int64(args[s + 1]) }
                // 调试：`-debugHistoryEpisode 分集号` 走历史记录的路径（只给分集号，不带番剧信息）。
                if let e = args.firstIndex(of: "-debugHistoryEpisode"), args.indices.contains(e + 1), let ep = Int64(args[e + 1]) {
                    let json = #"{"title":"调试历史","cover":"","author_name":"","author_mid":0,"duration":600,"progress":60,"view_at":0,"history":{"bvid":"","business":"pgc","epid":\#(ep)}}"#
                    Task {
                        guard let item = try? JSONDecoder().decode(HistoryItem.self, from: Data(json.utf8)),
                              let found = await HistoryReports.resolvingEpisodes([item]).first?.history.bvid else { return }
                        path.append(Video(id: found, title: "调试历史", creator: "", views: "", published: "", duration: "", thumbnailURL: nil, ownerID: nil))
                    }
                } else { path.append(v) }
            }
        }
        #endif
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .home: HomeScreen()
        case .popular: PopularLiveScreen()
        case .bangumi: BangumiScreen()
        case .following: FollowingScreen()
        case .me: MeScreen()
        }
    }
}

/// iPad 的栏目页都是自绘顶栏；iPhone 由各页面自己决定（Duo 的首页要用系统工具栏）。
private struct HidesNavigationBarOnPad: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad { content.toolbar(.hidden, for: .navigationBar) } else { content }
    }
}

private struct SwitchSectionKey: EnvironmentKey {
    static let defaultValue: @Sendable (AppSection) -> Void = { _ in }
}

extension EnvironmentValues {
    var switchSection: @Sendable (AppSection) -> Void {
        get { self[SwitchSectionKey.self] }
        set { self[SwitchSectionKey.self] = newValue }
    }
}

/// 搜索页是从首页推入的（不再是独立标签）。
struct SearchRoute: Hashable { var query = "" }

private struct OpenSearchKey: EnvironmentKey {
    static let defaultValue: @Sendable (String) -> Void = { _ in }
}

extension EnvironmentValues {
    var openSearch: @Sendable (String) -> Void {
        get { self[OpenSearchKey.self] }
        set { self[OpenSearchKey.self] = newValue }
    }
}

/// 首页：推荐视频流 + 顶部悬浮的液态玻璃搜索框。
/// 点搜索框就地进入输入状态（不跳页）：键盘升起，出现"搜索历史 / 实时联想"，回车后推入结果页。
/// - iPhone：搜索框占满宽度，右边出现「取消」，搜索历史 / 联想是一整页实底列表，盖住首页。
///   往下滚时搜索框收成右上角的圆钮，用力往上一甩或回到顶部再展开（`HomeSearchMorph`）。
/// - iPad 和 iPhone Duo 展开：搜索框占右边两列封面宽，候选是同宽的弹出卡片，点卡片外收起；
///   收起时 Duo 飞进系统竖栏的搜索按钮；iPad 缩成圆钮平移到右侧竖栏那一列，高度不变。iPad 分屏变窄后和 iPhone 一样。
struct HomeScreen: View {
    @Environment(\.openSearch) private var openSearch
    @StateObject private var model = SearchModel()
    @StateObject private var history = HomeHistory()
    @ObservedObject private var updates = UpdateReminder.shared
    /// 点开提示卡后弹层里显示的版本。
    @State private var shownRelease: AppRelease?
    @EnvironmentObject private var session: SessionModel
    @Environment(\.switchSection) private var switchSection
    @State private var text = ""
    @State private var isSearching = false
    /// 搜索框有没有收起。故意不观察它：只让搜索框自己刷新，首页不跟着重算。
    @State private var morph = HomeSearchMorph()
    /// 刚提交了搜索，等结果页盖上来再收起输入状态，免得推页时首页闪一下。
    @State private var isLeaving = false
    @State private var keyboardHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sideBar = SafeInsets.hasSideStatusBar
    /// 收起后圆钮要去的地方（窗口坐标）。Duo 是系统工具栏里的搜索按钮：飞进去、从里面出来；
    /// iPad 是右侧竖栏那一列（只用横坐标）：平移过去，自己就是按钮。
    @State private var barItems = BarItemLocator.Box()
    @State private var dockCenter: CGPoint?
    @FocusState private var focused: Bool
    @State private var focusTask: Task<Void, Never>?

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    @Environment(\.openVideo) private var openVideo

    /// 手机版面（含 Duo 合上）在搜索框上面多一行大标题。
    private func titleHeight(_ width: CGFloat) -> CGFloat { !isPad && !isWide(width) ? 52 : 0 }

    /// 列表最上面：新版本提示卡，然后是「正在直播」。
    private func listHeader(_ width: CGFloat) -> AnyView? {
        let lives = liveStrip(width)
        guard let release = updates.release else { return lives }
        return AnyView(VStack(spacing: 0) {
            UpdateBanner(release: release, onOpen: { shownRelease = release }, onDismiss: { updates.skip() })
            lives
        })
    }

    private func liveStrip(_ width: CGFloat) -> AnyView? {
        guard titleHeight(width) > 0, !history.lives.isEmpty else { return nil }
        return AnyView(HomeLiveStrip(lives: history.lives) { live in
            var video = Video(id: "live:\(live.roomID)", title: live.uname, creator: live.uname, views: "",
                              published: "", duration: "直播", thumbnailURL: nil, ownerID: live.mid)
            video.liveRoomID = live.roomID
            openVideo(video)
        })
    }

    var body: some View {
        searchLayer
        // 每次回到首页 / 登录状态变化都更新「继续观看」。
        .task(id: session.user?.id) { await history.load(loggedIn: session.user != nil) }
        .onAppear { Task { await history.load(loggedIn: session.user != nil) } }
        .onSectionChange { if $0 { Task { await history.load(loggedIn: session.user != nil) } } }
        .task { await updates.check() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in Task { await updates.check() } }
        .sheet(item: $shownRelease) { UpdateSheet(release: $0) }
        #if DEBUG
        // 调试：`-debugUpdateOpen YES` 查到新版本就直接打开弹层。
        .onReceive(updates.$release) { if UserDefaults.standard.bool(forKey: "debugUpdateOpen"), let release = $0 { shownRelease = release } }
        #endif
        .onDisappear { if isLeaving { isLeaving = false; resetSearch() } }
        // iPhone Duo 状态栏在侧边时，右侧系统竖栏里多给一个搜索入口；顶部搜索框照常保留。
        .background(SafeAreaObserver { sideBar = SafeInsets.hasSideStatusBar })
        // 开合、旋转后重新对准按钮：收起的搜索框要跟着它换位置。
        .background(BarItemLocator(box: barItems, onLayout: locateDockButton))
        .onAppear { sideBar = SafeInsets.hasSideStatusBar }
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if sideBar {
                    Button { beginSearching() } label: { Label("搜索", systemImage: "magnifyingglass") }
                        .tint(.primary)
                }
            }
        }
        #if DEBUG
        .onAppear {
            // 调试：`-debugHomeSearch [关键词]` —— 2 秒后进入搜索输入态（可带输入内容）。
            let args = ProcessInfo.processInfo.arguments
            guard let i = args.firstIndex(of: "-debugHomeSearch") else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                beginSearching()
                if args.indices.contains(i + 1) { text = args[i + 1] }
                if args.contains("-debugHomeSubmit") { DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { submit(text) } }
            }
        }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            keyboardHeight = frame.height
        }
        .onChange(of: text) { new in
            if new.trimmingCharacters(in: .whitespaces).isEmpty { model.suggestions = [] } else { model.updateSuggestions(for: new) }
        }
    }

    /// 搜索状态切换用同一条曲线：没有回弹，中途可以打断。
    private var searchAnimation: Animation { reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.36, dampingFraction: 1) }

    /// 进入搜索到弹出键盘的间隔：要等动画完全停下。改了下面这些弹簧要跟着改。
    private var focusDelay: Double {
        if reduceMotion { return 0.25 }
        // 本来就是整条：上移、「取消」淡入（`searchAnimation`）。
        guard morph.isCollapsed else { return 0.45 }
        // 从圆钮展开（含 iPad 从竖栏那一列移回来）要等回弹停下；从系统按钮飞出来还多一段。
        return dockCenter == nil || isPad ? 0.62 : 0.88
    }

    /// 系统按钮的位置会随开合、旋转变化，用之前现读；没变就不触发刷新。
    private func locateDockButton() {
        let center = isPad ? PadTabBar.columnCenterX.map { CGPoint(x: $0, y: 0) } : sideBar ? barItems.trailingItemCenter : nil
        if center != dockCenter { dockCenter = center }
    }

    /// iPad、iPhone Duo 展开：页面很宽，搜索框靠右、与下面右边两列封面同宽，历史 / 联想是它下面的弹出卡片。
    private func isWide(_ width: CGFloat) -> Bool { width >= 600 }

    private var searchLayer: some View {
        ZStack(alignment: .top) {
            GeometryReader { geo in
                ZStack(alignment: .top) {
                    FeedScreen(title: "首页", store: DiscoveryViewModel.recommendedStore,
                               topInset: SafeInsets.top + 54 + titleHeight(geo.size.width),
                               onScroll: { event in
                                   morph.track(event, titleHeight: titleHeight(geo.size.width))
                                   // 打开了「减弱动态效果」：搜索框常驻，不收起。
                                   guard !reduceMotion else { return morph.reset() }
                                   guard !isSearching else { return }
                                   locateDockButton()
                                   morph.handle(event)
                               },
                               showsNavigationBar: sideBar,
                               home: VideoCollectionHome(continueWatching: history.videos, onShowHistory: { switchSection(.me) }, morph: morph,
                                                         titleHeight: titleHeight(geo.size.width)),
                               header: listHeader(geo.size.width),
                               onExtraRefresh: { await history.load(loggedIn: session.user != nil) })
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            }
            .ignoresSafeArea(edges: .vertical)
            .accessibilityHidden(isSearching)

            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    if isPad, isWide(geo.size.width) { HomeTitle(morph: morph, isSearching: isSearching) }
                    if titleHeight(geo.size.width) > 0 {
                        HomeLargeTitle(morph: morph, height: titleHeight(geo.size.width), isSearching: isSearching,
                                       face: session.user?.avatarURL, onAvatar: { switchSection(.me) })
                    }
                    if isWide(geo.size.width) { searchCard(geo) } else { searchPage(geo) }
                    searchBar(geo)
                }
            }
            // 只铺满上下：左右的安全区要让开（iPhone Duo 和 iPad 右侧是竖排的标签栏）。
            .ignoresSafeArea(edges: .vertical)
        }
    }

    // MARK: 搜索框和候选的摆放

    /// 屏幕宽时正好两列封面宽，左右都和下面的封面对齐。
    private func barWidth(_ geo: GeometryProxy) -> CGFloat {
        isWide(geo.size.width) ? VideoGridMetrics.width(ofColumns: 2, in: geo.size.width) : geo.size.width - 28
    }

    /// iPad、Duo 展开：首页留在下面，点卡片外收起；卡片不伸到键盘下面。
    private func searchCard(_ geo: GeometryProxy) -> some View {
        let top = SafeInsets.barTop(height: 44) + 44 + 8
        return ZStack(alignment: .topTrailing) {
            if isSearching {
                Color.clear.contentShape(Rectangle()).onTapGesture { endSearching() }
            }
            panel(width: barWidth(geo), maxHeight: max(160, geo.size.height - keyboardHeight - top - 12))
                .scaleEffect(isSearching || reduceMotion ? 1 : 0.96, anchor: .top)
                .opacity(isSearching ? 1 : 0)
                .allowsHitTesting(isSearching)
                .accessibilityHidden(!isSearching)
                .padding(.trailing, 14)
                .padding(.top, top)
        }
        .frame(width: geo.size.width, height: geo.size.height, alignment: .topTrailing)
    }

    /// 搜索框（和「取消」）。收起时靠右：右上角是工具栏放搜索的位置，也更好够到。
    private func searchBar(_ geo: GeometryProxy) -> some View {
        let total = barWidth(geo)
        let top = SafeInsets.barTop(height: 44)
        let isCard = isWide(geo.size.width)
        let origin = geo.frame(in: .global).origin
        // 收起后的圆钮默认停在右上角；Duo 挪到系统搜索按钮上，iPad 只横向挪进竖栏那一列。
        let dock = dockCenter.map {
            CGSize(width: $0.x - (origin.x + geo.size.width - 14 - 22), height: isPad ? 0 : $0.y - (origin.y + top + 22))
        }
        return ZStack(alignment: .trailing) {
            // 给「取消」让位由搜索框自己平移，排版位置不变：飞进、飞出按钮时起点和终点才对得准。
            HomeSearchBar(morph: morph, fullWidth: isSearching ? total - 72 : total, trailingInset: isSearching ? 72 : 0,
                          isSearching: isSearching, isCard: isCard, docks: !isPad && dockCenter != nil, slides: isPad && dockCenter != nil,
                          dockOffset: dock ?? .zero, titleHeight: titleHeight(geo.size.width), onOpen: beginSearching) { searchField }
            if isSearching {
                Button("取消") { endSearching() }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width: 62, height: 44)
                    .background {
                        if isCard {
                            SearchMaterial(shape: Capsule())
                        } else {
                            Color.clear.modifier(FloatingGlassCapsule(interactive: false))
                        }
                    }
                    .buttonStyle(.plain)
                    // 圆钮从系统按钮飞出来会经过这里：等它到位再出现，取消时先让开。
                    .transition(dockCenter != nil && morph.isCollapsed
                        ? .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.36)),
                                      removal: .opacity.animation(.easeOut(duration: 0.12)))
                        : .opacity)
            }
        }
        .frame(width: total, alignment: .trailing)
        .padding(.trailing, 14)
        .frame(width: geo.size.width, alignment: .trailing)
        .padding(.top, top)
        .background(alignment: .top) { keyboardShortcuts }
    }

    /// 搜索历史 / 联想：一整页实底列表。文字多的内容不放在玻璃上，也不让封面透上来。
    /// 和搜索框放在同一个忽略安全区的容器里，不跟着键盘变高变矮；键盘的高度只留在内容末尾。
    private func searchPage(_ geo: GeometryProxy) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if trimmed.isEmpty { historySection } else { suggestionSection }
            }
            .padding(.bottom, keyboardHeight + 12)
            .frame(width: geo.size.width)
        }
        .scrollDismissesKeyboard(.interactively)
        .padding(.top, SafeInsets.barTop(height: 44) + 44 + 8)
        .frame(width: geo.size.width, height: geo.size.height)
        .background { Color(.systemBackground).ignoresSafeArea() }
        .opacity(isSearching ? 1 : 0)
        .allowsHitTesting(isSearching)
        .accessibilityHidden(!isSearching)
    }

    // MARK: 搜索框内容

    private var searchPrompt: LocalizedStringKey { "视频、番剧、UP 主、直播间" }

    private var searchField: some View {
        HStack(spacing: 8) {
            ZStack(alignment: .leading) {
                // 占位文字一直是同一个视图：进出搜索时跟着搜索框移动。换成另一个视图的话，新插入的那个直接出现在终点。
                Text(searchPrompt)
                    .font(.body)
                    .foregroundStyle(Color(.placeholderText))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(focused || !text.isEmpty ? 0 : 1)
                    .accessibilityHidden(isSearching)
                // 只有搜索时才有真正的输入框：旋转、开合屏幕时系统会把键盘还给上次的输入框（禁用了也会），
                // 平时没有输入框，就不会自己弹出来。聚焦（已经停稳）后占位交给它，输入法选字时由系统隐藏。
                if isSearching {
                    TextField("", text: $text, prompt: focused ? Text(searchPrompt) : nil)
                        .font(.body)
                        .focused($focused)
                        .submitLabel(.search)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { submit(text) }
                        .accessibilityLabel("搜索")
                        .transition(.identity)
                }
            }
            if !text.isEmpty {
                Button { text = ""; focused = true } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 16)).foregroundStyle(.tertiary)
                        .frame(width: 28, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除")
                // 取消时直接拿掉：淡出的话它停在原地，不跟着搜索框走。
                .transition(.identity)
            }
        }
    }

    /// 外接键盘：⌘F 聚焦搜索框，Esc 收起。
    private var keyboardShortcuts: some View {
        ZStack {
            Button("") { beginSearching() }.keyboardShortcut("f", modifiers: .command)
            Button("") { if isSearching { endSearching() } }.keyboardShortcut(.escape, modifiers: [])
        }
        .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
    }

    // MARK: 面板：搜索历史 + 实时联想

    /// iPad 和 Duo 展开时的候选卡片。
    private func panel(width: CGFloat, maxHeight: CGFloat = 400) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if trimmed.isEmpty { historySection } else { suggestionSection }
            }
            .padding(.vertical, 6)
        }
        .scrollDismissesKeyboard(.interactively)
        .frame(width: width)
        .frame(height: min(estimatedPanelHeight, maxHeight, 400))
        .modifier(FloatingGlassPanel())
        .animation(.spring(response: 0.34, dampingFraction: 1), value: estimatedPanelHeight)
    }

    /// 卡片高度随条数变化（行高固定 46，上下内边距各 6）：条数少就矮，条数多才撑到上限。
    private var estimatedPanelHeight: CGFloat {
        let rowHeight: CGFloat = 46, padding: CGFloat = 12
        if trimmed.isEmpty {
            if model.history.isEmpty { return 160 }
            return padding + 44 + CGFloat(min(model.history.count, 8)) * rowHeight      // 44 = "搜索历史 / 清空"标题行
        }
        return padding + CGFloat(1 + suggestions.count) * rowHeight                 // 第一行永远是"搜索 xxx"
    }

    @ViewBuilder private var historySection: some View {
        if model.history.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 30, weight: .light)).foregroundStyle(.tertiary)
                Text("搜索视频、UP 主和直播间").font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 40)
        } else {
            HStack {
                Text("搜索历史").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Button("清空") { withAnimation(.easeOut(duration: 0.2)) { model.clearHistory() } }
                    .font(.footnote).foregroundStyle(.secondary).buttonStyle(.plain)
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(Rectangle())
            }
            .padding(.horizontal, 16)
            ForEach(model.history, id: \.self) { item in
                row(symbol: "clock.arrow.circlepath", title: item, trailing: "xmark") {
                    submit(item)
                } onTrailing: {
                    withAnimation(.easeOut(duration: 0.2)) { model.removeHistory(item) }
                }
            }
        }
    }

    /// 第一行已经是用户输入的词，联想里相同的那条不再重复。
    private var suggestions: [String] { model.suggestions.filter { $0 != trimmed } }

    @ViewBuilder private var suggestionSection: some View {
        // 第一行永远是"搜索 xxx"：没有联想结果时也能直接回车搜。
        row(symbol: "magnifyingglass", title: trimmed, trailing: nil) { submit(trimmed) } onTrailing: {}
        ForEach(suggestions, id: \.self) { item in
            row(symbol: "magnifyingglass", title: item, trailing: "arrow.up.left") {
                submit(item)
            } onTrailing: {
                text = item      // 只填入输入框继续编辑
            }
        }
    }

    private func row(symbol: String, title: String, trailing: String?, action: @escaping () -> Void,
                     onTrailing: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 12) {
                    Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(.secondary).frame(width: 22)
                    Text(title).font(.body).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 16).frame(minHeight: 46).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let trailing {
                Button(action: onTrailing) {
                    Image(systemName: trailing).font(.system(size: 13, weight: .medium)).foregroundStyle(.tertiary)
                        .frame(width: 46, height: 46).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(trailing == "xmark" ? "删除这条记录" : "填入搜索框")
            } else {
                Color.clear.frame(width: 16)
            }
        }
    }

    // MARK: 行为

    private func beginSearching() {
        guard !isSearching else { focused = true; return }
        locateDockButton()
        model.reloadHistory()
        withAnimation(searchAnimation) { isSearching = true }
        // 弹出键盘会占住主线程约 0.1 秒，和展开动画一起做就会卡住前半段，所以等搜索框展开、停稳再给焦点。
        let delay = focusDelay
        focusTask?.cancel()
        focusTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if !Task.isCancelled { focused = true }
        }
    }

    private func endSearching() {
        focused = false
        withAnimation(searchAnimation) { resetSearch() }
    }

    private func resetSearch() {
        focusTask?.cancel()
        isSearching = false
        text = ""
        model.suggestions = []
    }

    private func submit(_ keyword: String) {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        model.record(q)
        focused = false
        isLeaving = true
        openSearch(q)
    }
}

/// 首页搜索框的收起状态。滚动只负责触发，动画按固定节奏播完，不受手指快慢影响。
/// - 收起：连续往下滚一小段。
/// - 展开：用力往上一甩，或者回到顶部；慢慢往回看不会打扰。
@MainActor
final class HomeSearchMorph: ObservableObject {
    @Published private(set) var isCollapsed = false
    /// 大标题行已经滚走多少（0 = 在列表顶部）。
    @Published private(set) var titleScrolled: CGFloat = 0

    func track(_ event: VideoCollectionScroll, titleHeight: CGFloat) {
        guard case .moved(_, let y) = event else { return }
        let value = min(max(y, 0), titleHeight)
        if value != titleScrolled { titleScrolled = value }
    }
    /// 连续往下滚的距离，一往回滚就清零。
    private var downRun: CGFloat = 0
    private static let collapseDistance: CGFloat = 28
    /// 松手前最快超过这个速度才算「用力一甩」：慢滑约 450，普通翻看约 900–1150，猛滑在 2500 以上。
    private static let flickSpeed: CGFloat = 1300

    func handle(_ event: VideoCollectionScroll) {
        switch event {
        case .moved(let delta, let y):
            if y <= 8 {
                downRun = 0
                set(false)
            } else {
                downRun = delta > 0 ? downRun + delta : (delta < 0 ? 0 : downRun)
                if downRun > Self.collapseDistance, y > 60 { set(true) }
            }
        case .released(let velocity):
            if velocity < -Self.flickSpeed { set(false) }
        }
    }

    func reset() { if isCollapsed { isCollapsed = false } }

    private func set(_ collapsed: Bool) {
        guard collapsed != isCollapsed else { return }
        downRun = 0
        isCollapsed = collapsed   // 弹簧由 `HomeSearchBar` 按段给
    }
}

/// iPad 首页标题：和搜索框同一条中线，搜索框收起时一起让开，不压在滚动的封面上。
private struct HomeTitle: View {
    @ObservedObject var morph: HomeSearchMorph
    let isSearching: Bool

    var body: some View {
        let hidden = isSearching || morph.isCollapsed
        Text("首页")
            .font(.title2.weight(.bold))
            .accessibilityAddTraits(.isHeader)
            .frame(height: 44)
            .padding(.leading, 16)
            .padding(.top, SafeInsets.barTop(height: 44))
            .opacity(hidden ? 0 : 1)
            .animation(.easeOut(duration: 0.2), value: hidden)
            .allowsHitTesting(false)
    }
}

/// 手机首页的大标题行：标题和头像，随内容滚走。
private struct HomeLargeTitle: View {
    @ObservedObject var morph: HomeSearchMorph
    let height: CGFloat
    let isSearching: Bool
    let face: URL?
    let onAvatar: () -> Void

    var body: some View {
        let visible = isSearching ? 0 : max(0, 1 - morph.titleScrolled / height * 1.6)
        HStack {
            Text("首页")
                .font(.title.weight(.bold))
                .accessibilityAddTraits(.isHeader)
                .allowsHitTesting(false)
            Spacer()
            Button(action: onAvatar) {
                Group {
                    if let face {
                        CachedImage(url: face, shimmers: true).frame(width: 34, height: 34).clipShape(Circle())
                    } else {
                        Image(systemName: "person.crop.circle").font(.system(size: 30, weight: .light)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("我的")
        }
        .frame(height: 44)
        .padding(.leading, 16)
        .padding(.trailing, 11)
        .padding(.top, SafeInsets.barTop(height: 44))
        .offset(y: -morph.titleScrolled)
        .opacity(visible)
        .allowsHitTesting(visible > 0.5)
        .accessibilityHidden(visible == 0)
    }
}

/// 问出本页放在系统工具栏里的按钮（SwiftUI 会转成 `UIBarButtonItem`）在窗口里的位置。
struct BarItemLocator: UIViewRepresentable {
    final class Box {
        weak var view: UIView?

        @MainActor var trailingItemCenter: CGPoint? {
            guard #available(iOS 17.0, *), let view, let window = view.window else { return nil }
            var responder: UIResponder? = view
            while let current = responder {
                if let controller = current as? UIViewController, controller.navigationController != nil,
                   let frame = Self.trailingItem(of: controller.navigationItem)?.frame(in: window), frame.width > 0 {
                    return CGPoint(x: frame.midX, y: frame.midY)
                }
                responder = current.next
            }
            return nil
        }

        @MainActor private static func trailingItem(of item: UINavigationItem) -> UIBarButtonItem? {
            item.trailingItemGroups.flatMap(\.barButtonItems).first ?? item.rightBarButtonItems?.first
        }
    }
    /// 页面尺寸或安全区变了，并且系统工具栏也排好之后。
    final class Probe: UIView {
        var onLayout: () -> Void = {}
        override func layoutSubviews() { super.layoutSubviews(); report() }
        override func safeAreaInsetsDidChange() { super.safeAreaInsetsDidChange(); report() }

        private func report() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                onLayout()
                window?.rootViewController?.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] _ in self?.onLayout() }
            }
        }
    }
    let box: Box
    var onLayout: () -> Void = {}

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        view.onLayout = onLayout
        box.view = view
        return view
    }
    func updateUIView(_ view: Probe, context: Context) { view.onLayout = onLayout; box.view = view }
}

/// 候选是弹出卡片时，输入中的搜索框和「取消」的表面：和候选卡片（`FloatingGlassPanel`）同一种毛玻璃。
/// 不用液态玻璃：它在形状变化途中会提亮，停稳时颜色跳一下，下面的封面也会透进输入的文字里。
private struct SearchMaterial<S: Shape>: View {
    let shape: S
    var material: Material = .thickMaterial

    var body: some View {
        shape.fill(material)
            .overlay(shape.stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
            .overlay {
                // 阴影只留外圈，并且盖在上面：垫在下面会被毛玻璃模糊进去，整块发灰。
                shape.fill(.black)
                    .shadow(color: .black.opacity(0.14), radius: 10, y: 3)
                    .overlay(shape.fill(.black).blendMode(.destinationOut))
                    .compositingGroup()
            }
    }
}

/// 首页搜索框。只有它观察收起状态，滚动触发时首页不跟着重算。
private struct HomeSearchBar<Field: View>: View {
    @ObservedObject var morph: HomeSearchMorph
    let fullWidth: CGFloat
    /// 右边让出的宽度。
    var trailingInset: CGFloat = 0
    let isSearching: Bool
    /// 候选是弹出卡片（iPad、Duo 展开）：输入时下面还露着封面，换成和卡片一样的毛玻璃。
    /// 候选是整页白底时没有东西可透，毛玻璃只会是一块浅灰，所以一直用液态玻璃。
    let isCard: Bool
    /// 收起时并入右侧竖栏里的搜索按钮（`dockOffset` = 从右上角圆钮到那个按钮的位移）。
    var docks = false
    /// 收起时边缩成圆钮边平移到 `dockOffset`（iPad 右侧竖栏那一列），圆钮留着可点。
    var slides = false
    var dockOffset: CGSize = .zero
    /// 上面的大标题行高度：展开的搜索框停在它下面，跟着它一起上移到顶。
    var titleHeight: CGFloat = 0
    let onOpen: () -> Void
    @ViewBuilder let field: Field

    /// 取消后收回去的途中仍然是毛玻璃，停稳了（并入系统按钮时是看不见了）再换回液态玻璃。
    @State private var staysMaterial = false

    var body: some View {
        // 输入时总是整条；取消后回到滚动位置对应的样子。
        let collapsed = morph.isCollapsed && !isSearching
        let isDocked = collapsed && docks
        let moves = collapsed && (docks || slides)
        let usesMaterial = isCard && (isSearching || staysMaterial)
        HomeSearchCapsule(shrink: collapsed ? 1 : 0, fullWidth: fullWidth,
                          isSearching: isSearching, onOpen: onOpen) { field }
            .animation(shrinkSpring(collapsed), value: collapsed)
            .modifier(DockFlight(fly: moves ? 1 : 0, inset: trailingInset, offset: dockOffset, absorbs: docks, usesMaterial: usesMaterial))
            .offset(y: collapsed || isSearching ? 0 : max(0, titleHeight - morph.titleScrolled))
            .animation(flySpring(collapsed), value: collapsed)
            .frame(height: 44)
            .allowsHitTesting(!isDocked)
            .accessibilityHidden(isDocked)
            .task(id: isSearching) {
                if isSearching {
                    staysMaterial = true
                } else if staysMaterial {
                    try? await Task.sleep(nanoseconds: isDocked ? 1_000_000_000 : 380_000_000)
                    if !Task.isCancelled { withAnimation(.easeOut(duration: 0.2)) { staysMaterial = false } }
                }
            }
    }

    /// 并入系统按钮时分两段，各是一条有回弹的弹簧，第二段在第一段快到位时接上：
    /// 收起先缩成圆钮再飞进去，展开先飞出来再展开。没有系统按钮时只有伸缩这一段。
    private func shrinkSpring(_ collapsed: Bool) -> Animation {
        if slides { return slideSpring(collapsed) }
        return collapsed ? .spring(response: 0.36, dampingFraction: 0.74)
                  : .spring(response: 0.46, dampingFraction: 0.72).delay(docks ? 0.24 : 0)
    }

    /// iPad：缩放和平移是同一个动作，用同一条弹簧。
    private func slideSpring(_ collapsed: Bool) -> Animation {
        .spring(response: collapsed ? 0.42 : 0.46, dampingFraction: collapsed ? 0.82 : 0.78)
    }

    private func flySpring(_ collapsed: Bool) -> Animation {
        if slides { return slideSpring(collapsed) }
        return collapsed ? .spring(response: 0.62, dampingFraction: 0.86).delay(0.2)
                  : .spring(response: 0.56, dampingFraction: 0.66)
    }
}

/// 搜索框的背景和收起时的位移。`fly`：0 = 自己的位置，1 = 在 `offset` 处。
/// `absorbs`（Duo）：那里是系统按钮，圆钮并进去后藏起来；否则（iPad）只是挪过去。
/// 靠近时像水滴一样融进去，离开时拉长再断开。系统按钮的玻璃不归我们管，所以在它正下方垫一滴同位置的，
/// 让圆钮和这一滴融合，系统按钮盖在上面；这一滴随圆钮离开缩没。
private struct DockFlight: ViewModifier, Animatable {
    var fly: CGFloat
    /// 停在自己位置时，离右边让出多少。
    var inset: CGFloat
    let offset: CGSize
    var absorbs = true
    /// 毛玻璃（`SearchMaterial`）还是液态玻璃，见 `HomeSearchBar.isCard`。
    let usesMaterial: Bool

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(fly, inset) }
        set { fly = newValue.first; inset = newValue.second }
    }

    func body(content: Content) -> some View {
        let position = CGSize(width: offset.width * fly - inset, height: offset.height * fly)
        content
            .opacity(iconOpacity)
            .offset(position)
            .background {
                ZStack {
                    // 两种背景整个插入、移除，不在同一块玻璃上切换 `.identity`：
                    // 切换过一次之后，融合容器里的玻璃就不再跟着位移走了。
                    if usesMaterial {
                        SearchMaterial(shape: DropletShape(position: position, target: offset, drop: drop))
                            .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.12)),
                                                    removal: .opacity.animation(.easeOut(duration: 0.2).delay(0.12))))
                    } else {
                        glass(position)
                            .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2)),
                                                    removal: .opacity.animation(.easeOut(duration: 0.12).delay(0.1))))
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            // 完全到位后藏起来，只剩系统按钮。
            .opacity(absorbs ? 1 - min(1, max(0, (fly - 0.94) / 0.06)) : 1)
    }

    /// 按钮上有自己的放大镜：快到时把圆钮里的淡出，免得两个叠在一起。按剩下的距离算，路程长短都合适。
    private var iconOpacity: CGFloat {
        absorbs && fly > 0 ? min(1, max(0, hypot(offset.width, offset.height) * (1 - fly) - 12) / 48) : 1
    }

    /// 按钮下面那一滴的直径：圆钮离开三分之二的路程后完全缩没。
    private var drop: CGFloat { absorbs && fly > 0.02 ? 44 * min(1, fly * 1.5) : 0 }

    @ViewBuilder private func glass(_ position: CGSize) -> some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 72) {
                Color.clear
                    .glassEffect(.regular, in: Capsule())
                    .offset(position)
                    .background(alignment: .trailing) {
                        if drop > 0 {
                            Color.clear
                                .frame(width: drop, height: drop)
                                .glassEffect(.regular, in: Circle())
                                .frame(width: 44, height: 44)
                                .offset(offset)
                        }
                    }
            }
        } else {
            // 没有液态玻璃的系统：同样的水滴外形，用毛玻璃画。
            SearchMaterial(shape: DropletShape(position: position, target: offset, drop: drop), material: .ultraThinMaterial)
        }
    }
}

/// 搜索框、按钮下面那一滴，以及两者之间的水颈，合成一整块形状。离得越远颈越细，超过 `reach` 断开。
/// `rect` 是搜索框没有位移时的位置；水颈从它右端的半圆长出来。
private struct DropletShape: Shape {
    let position: CGSize
    let target: CGSize
    let drop: CGFloat
    private let reach: CGFloat = 128

    func path(in rect: CGRect) -> Path {
        let bar = Path(roundedRect: rect.offsetBy(dx: position.width, dy: position.height), cornerRadius: rect.height / 2)
        let r1 = rect.height / 2, r2 = drop / 2
        guard r2 > 1 else { return bar }
        let home = CGPoint(x: rect.maxX - 22, y: rect.midY)
        let a = CGPoint(x: home.x + position.width, y: home.y + position.height)
        let b = CGPoint(x: home.x + target.width, y: home.y + target.height)
        var path = bar.cgPath.union(CGPath(ellipseIn: CGRect(x: b.x - r2, y: b.y - r2, width: r2 * 2, height: r2 * 2), transform: nil))
        let distance = hypot(b.x - a.x, b.y - a.y)
        guard distance > abs(r1 - r2) + 0.5, distance < reach else { return Path(path) }

        // 两圆相交时，颈从交点外侧开始。
        var u1: CGFloat = 0, u2: CGFloat = 0
        if distance < r1 + r2 {
            u1 = acos((r1 * r1 + distance * distance - r2 * r2) / (2 * r1 * distance))
            u2 = acos((r2 * r2 + distance * distance - r1 * r1) / (2 * r2 * distance))
        }
        let spread = 0.62 * (1 - distance / reach)
        // 太细就断开，不留一根细线。
        guard spread > 0.3 else { return Path(path) }
        let axis = atan2(b.y - a.y, b.x - a.x)
        let tangent = acos((r1 - r2) / distance)
        let angle1 = u1 + (tangent - u1) * spread
        let angle2 = .pi - u2 - (.pi - u2 - tangent) * spread
        func point(_ c: CGPoint, _ angle: CGFloat, _ r: CGFloat) -> CGPoint {
            CGPoint(x: c.x + cos(angle) * r, y: c.y + sin(angle) * r)
        }
        let p1 = point(a, axis + angle1, r1), q1 = point(a, axis - angle1, r1)
        let p2 = point(b, axis + angle2, r2), q2 = point(b, axis - angle2, r2)
        let handle = min(spread * 2.4, hypot(p1.x - p2.x, p1.y - p2.y) / (r1 + r2)) * min(1, distance * 2 / (r1 + r2))
        // 两端经过圆心，和两个圆真正重叠，合并后没有缝。
        let neck = CGMutablePath()
        neck.move(to: a)
        neck.addLine(to: p1)
        neck.addCurve(to: p2, control1: point(p1, axis + angle1 - .pi / 2, r1 * handle),
                      control2: point(p2, axis + angle2 + .pi / 2, r2 * handle))
        neck.addLine(to: b)
        neck.addLine(to: q2)
        neck.addCurve(to: q1, control1: point(q2, axis - angle2 - .pi / 2, r2 * handle),
                      control2: point(q1, axis - angle1 + .pi / 2, r1 * handle))
        neck.closeSubpath()
        path = path.union(neck)
        return Path(path)
    }
}

/// 搜索框的外形。`shrink`：0 = 整条，1 = 圆钮；弹簧冲过头时，整条会略宽一点，圆钮会略小一点再弹回。
private struct HomeSearchCapsule<Field: View>: View, Animatable {
    var shrink: CGFloat
    var fullWidth: CGFloat
    let isSearching: Bool
    let onOpen: () -> Void
    @ViewBuilder let field: Field

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(shrink, fullWidth) }
        set { shrink = newValue.first; fullWidth = newValue.second }
    }

    var body: some View {
        let isButton = shrink > 0.5
        let opensSearch = isButton || !isSearching
        // 冲过头时圆钮略小一点；背景（`DockFlight`）按这个尺寸画。
        let height = 44 * (1 - max(0, shrink - 1) * 3)
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17, weight: .medium))
                // 固定颜色：层级色跟着玻璃走，换背景的那一下图标会消失。
                .foregroundStyle(Color(isButton ? .label : .secondaryLabel))
                .frame(width: 18)
            // 文字按整条的宽度排好，收起时只是被裁掉并淡出，不会一路变成省略号。
            field
                .opacity(1 - min(1, shrink * 2.5))
                .allowsHitTesting(!isButton)
                .accessibilityHidden(isButton)
        }
        .padding(.horizontal, 13)
        .frame(width: fullWidth, height: 44, alignment: .leading)
        .frame(width: max(height, fullWidth + (44 - fullWidth) * shrink), height: height, alignment: .leading)
        .clipShape(Capsule())
        .contentShape(Capsule())
        .onTapGesture(perform: onOpen)
        .accessibilityElement(children: opensSearch ? .ignore : .contain)
        .accessibilityLabel(opensSearch ? "搜索" : "")
        .accessibilityAddTraits(opensSearch ? .isButton : [])
        .accessibilityAction { onOpen() }
    }
}

/// iPad、Duo 展开的搜索候选面板：临时弹出的内容层（popover 形态），用标准材质而不是玻璃——
/// 玻璃只给控件（`liquid-glass.md › Don't use Liquid Glass in the content layer`），否则下面的封面会透进文字里。
struct FloatingGlassPanel: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        content
            .background(.thickMaterial, in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.16), radius: 24, y: 8)
    }
}
