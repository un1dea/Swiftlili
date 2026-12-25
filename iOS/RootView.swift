import SwiftUI
import SwiftliliKit

enum AppSection: String, CaseIterable, Identifiable {
    case home, popular, bangumi, following, me
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: "首页"
        case .popular: "热门"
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

/// 外壳：iPhone（紧凑宽度）用底部标签栏；iPad（常规宽度）用侧栏 + 详情，
/// 与 macOS 版的"侧栏 / 内容"结构一致。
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
                // 「关注」= 原来的动态页 + 关注页：iPhone 是顶部头像条，iPad 是左右分栏。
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

/// iPad：系统的分栏（`NavigationSplitView`）——侧栏样式、液态玻璃、显隐动画都由系统负责。
/// 与系统应用一致：横屏时侧栏与内容并排；竖屏时侧栏默认收起，唤出后**浮在内容上方**，不推着内容走。
///
/// 横竖屏切换**不能**靠换 `.navigationSplitViewStyle(...)`：换样式会让系统把整个分栏重建，页面回到初始状态并重新加载。
/// 所以样式保持不变，只在底层的 `UISplitViewController` 上改 `preferredSplitBehavior`（见 `SplitBehaviorAdapter`）。
struct PadRoot: View {
    @Binding var selection: AppSection
    /// 视频详情页推在分栏外层的根导航栈上：进出视频页不改动 `NavigationSplitView`，
    /// 彻底避免隐藏/恢复侧栏时的白底占位、二次挤压动画、侧栏卡死和左滑返回冲突。
    @State private var path = NavigationPath()
    /// 记忆用户在横屏下是否显示侧栏（首次安装默认显示）。
    @AppStorage("ipad.landscapeSidebarVisible") private var landscapeSidebarVisible = true
    @State private var visibility: NavigationSplitViewVisibility = .detailOnly
    @State private var isPortrait: Bool
    @State private var hasAppliedInitialLayout = false
    /// 启动窗口：SwiftUI 在 App 刚出现后会把可见性自己改成 `.all`（常规宽度的默认行为），覆盖我们设的初始值。
    /// 这个窗口内（用户不可能已经点过按钮）出现的竖屏 `.all` 一律当作系统默认值，在布局之前立刻改回去，侧栏就不会闪。
    @State private var appearedAt: CFTimeInterval = 0
    /// 冷启动遮罩：竖屏时系统会先把侧栏浮出来一瞬再被收回，用同色遮罩盖住这段，收起确认后淡去。
    @State private var launchCoverVisible = true
    /// 区分程序自动改 `visibility` 与用户手动点侧栏按钮。
    @State private var isProgrammaticChange = false
    /// 详情区被侧栏占掉的左侧宽度（并排时 ≈ 侧栏宽度；侧栏收起或浮在上面时为 0）。
    @State private var detailLeading: CGFloat = 0
    /// 系统分栏控制器报告的真实状态：侧栏是否已收起（`displayMode == .secondaryOnly`）。
    @State private var systemSidebarHidden = false

    init(selection: Binding<AppSection>) {
        _selection = selection
        let size = UIScreen.main.bounds.size
        let portrait = size.width < size.height
        _isPortrait = State(initialValue: portrait)
        let savedLandscape = UserDefaults.standard.object(forKey: "ipad.landscapeSidebarVisible") as? Bool ?? true
        var initial: NavigationSplitViewVisibility = portrait ? .detailOnly : (savedLandscape ? .all : .detailOnly)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-debugSidebar") { initial = .all }
        #endif
        _visibility = State(initialValue: initial)
    }

    /// 侧栏当前是否收起。除了绑定值 `.detailOnly`，还看 `UISplitViewController` 真实的 `displayMode`：
    /// iPadOS 17 上用户自己收起侧栏时绑定值不会更新，只看绑定会让"展开侧栏"按钮一直不出现。
    private var sidebarHidden: Bool {
        visibility == .detailOnly || systemSidebarHidden
    }

    private func setVisibilityProgrammatically(_ target: NavigationSplitViewVisibility) {
        guard visibility != target else { return }
        isProgrammaticChange = true
        visibility = target
        DispatchQueue.main.async { isProgrammaticChange = false }
    }

    private func dismissLaunchCover() {
        guard launchCoverVisible else { return }
        withAnimation(.easeOut(duration: 0.18)) { launchCoverVisible = false }
    }

    private func desiredVisibility(portrait: Bool) -> NavigationSplitViewVisibility {
        if portrait { return .detailOnly }
        return landscapeSidebarVisible ? .all : .detailOnly
    }

    /// 以窗口的真实方向为准（启动时 `UIScreen` 的尺寸不一定跟着窗口方向走）。
    private func applyOrientation(_ portrait: Bool) {
        let changed = isPortrait != portrait || !hasAppliedInitialLayout
        isPortrait = portrait
        hasAppliedInitialLayout = true
        guard changed else { return }
        setVisibilityProgrammatically(desiredVisibility(portrait: portrait))
    }

    var body: some View {
        NavigationStack(path: $path) {
            GeometryReader { geo in
                let portrait = geo.size.width < geo.size.height
                NavigationSplitView(columnVisibility: $visibility) {
                    List(AppSection.allCases, selection: Binding<AppSection?>(
                        get: { selection },
                        set: { newValue in
                            guard let newValue else { return }
                            selection = newValue
                            if portrait { setVisibilityProgrammatically(.detailOnly) }     // 竖屏下选完栏目就把浮着的侧栏收回去
                        }
                    )) { section in
                        Label(section.title, image: selection == section ? section.iconFill : section.icon).tag(section)
                    }
                    .navigationBarTitleDisplayMode(.inline)
                    // 侧栏只有四个短菜单项：收窄到够用即可，把宽度还给内容。
                    .navigationSplitViewColumnWidth(min: 190, ideal: 200, max: 240)
                } detail: {
                    ZStack(alignment: .topLeading) {
                        SectionScreen(section: selection, managesVideoStack: false).id(selection)
                            .environment(\.padSidebarButtonInset, sidebarHidden ? 52 : 0)
                            .environment(\.padDetailLeading, detailLeading)

                        if sidebarHidden {
                            Button {
                                // 我们正在把侧栏展开：先清掉"系统报告已收起"，不然展开后这颗按钮会一直留着
                                // （系统分栏只在布局时才重新报告，展开动画期间不会马上更新）。
                                systemSidebarHidden = false
                                if visibility == .detailOnly {
                                    withAnimation(.snappy(duration: 0.25)) { visibility = .all }
                                } else {
                                    // iPadOS 17：用户用系统手势 / 按钮收起侧栏后，绑定里的值没跟着变（仍是 .all），
                                    // 直接赋 .all 等于没赋。先落到 .detailOnly 再展开，才会真的触发。
                                    visibility = .detailOnly
                                    DispatchQueue.main.async {
                                        withAnimation(.snappy(duration: 0.25)) { visibility = .all }
                                    }
                                }
                            } label: {
                                Image(systemName: "sidebar.left")
                                    .font(.system(size: 17, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .frame(width: 44, height: 44)
                                    .modifier(FloatingGlassCircle())
                            }
                            .buttonStyle(.plain)
                            .padding(.leading, 12)
                            .padding(.top, SafeInsets.barTop(height: 44))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .ignoresSafeArea(edges: .top)
                            .accessibilityLabel("显示侧边栏")
                            .transition(.opacity.combined(with: .scale(scale: 0.9)))
                        }
                    }
                    .background(GeometryReader { g in
                        Color.clear
                            .onAppear { detailLeading = g.safeAreaInsets.leading }
                            .onChange(of: g.safeAreaInsets.leading) { detailLeading = $0 }
                    })
                    // 适配器放在不随栏目重建的外层：切换栏目（`.id(selection)`）时不会丢掉对分栏行为的监听，
                    // 否则切栏目后系统把行为重置回 `.overlay`，横屏也变成侧栏遮罩。
                    .background(SplitBehaviorAdapter(
                        overlay: portrait,
                        hidePrimaryOnAppear: portrait,
                        onSettled: { dismissLaunchCover() },
                        onSidebarHidden: { systemSidebarHidden = $0 }
                    ))
                }
                // 样式固定为 prominentDetail（展开时侧栏浮在内容上）；横屏并排由 `SplitBehaviorAdapter` 切到 .tile。
                // 样式本身从不切换，所以不会重建页面。
                .navigationSplitViewStyle(.prominentDetail)
                .onAppear {
                    if appearedAt == 0 { appearedAt = CACurrentMediaTime() }
                    applyOrientation(portrait)
                }
                .onChange(of: portrait) { applyOrientation($0) }
                .onChange(of: visibility) { newValue in
                    // 仅在横屏且由用户主动操作时，记住用户的侧栏显隐选择。
                    if isPortrait, newValue != .detailOnly, appearedAt > 0, CACurrentMediaTime() - appearedAt < 1.2, !isProgrammaticChange {
                        setVisibilityProgrammatically(.detailOnly)
                        return
                    }
                    guard !isProgrammaticChange, !isPortrait else { return }
                    landscapeSidebarVisible = (newValue != .detailOnly)
                }
            }
            .overlay {
                if launchCoverVisible { Color(.systemBackground).ignoresSafeArea().allowsHitTesting(false).transition(.opacity) }
            }
            .onAppear {
                // 兜底：无论如何 1.2 秒后撤掉遮罩。
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { dismissLaunchCover() }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Video.self) { video in
                    Group { if let room = video.liveRoomID { LiveRoomScreen(roomID: room) } else { VideoScreen(video: video) } }
                        .environment(\.openVideo) { path.append($0) }
                        .environment(\.openBangumi) { path.append(BangumiRoute(seasonID: $0)) }
                        .environment(\.openUser) { path.append(UserRoute(mid: $0)) }
                        .environment(\.openSearch) { path.append(SearchRoute(query: $0)) }
                }
            .navigationDestination(for: BangumiRoute.self) { route in
                BangumiDetailScreen(seasonID: route.seasonID)
                    .environment(\.openVideo) { path.append($0) }
                    .environment(\.openBangumi) { path.append(BangumiRoute(seasonID: $0)) }
                    .environment(\.openUser) { path.append(UserRoute(mid: $0)) }
            }
            .navigationDestination(for: UserRoute.self) { route in
                UserScreen(mid: route.mid)
                    .environment(\.openVideo) { path.append($0) }
                    .environment(\.openBangumi) { path.append(BangumiRoute(seasonID: $0)) }
                    .environment(\.openUser) { path.append(UserRoute(mid: $0)) }
            }
            .navigationDestination(for: SearchRoute.self) { route in
                SearchScreen(initialQuery: route.query)
                    .environment(\.openVideo) { path.append($0) }
                    .environment(\.openBangumi) { path.append(BangumiRoute(seasonID: $0)) }
                    .environment(\.openUser) { path.append(UserRoute(mid: $0)) }
            }
            #if DEBUG
            .onAppear {
                let args = ProcessInfo.processInfo.arguments
                guard let i = args.firstIndex(of: "-debugOpenVideo"), args.indices.contains(i + 1),
                      path.isEmpty else { return }
                let bvid = args[i + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    path.append(Video(id: bvid, title: "", creator: "", views: "", published: "",
                                      duration: "", thumbnailURL: nil, ownerID: nil))
                }
            }
            #endif
        }
        .environment(\.openVideo) { path.append($0) }
        .environment(\.openBangumi) { path.append(BangumiRoute(seasonID: $0)) }
        .environment(\.openUser) { path.append(UserRoute(mid: $0)) }
        .environment(\.openSearch) { path.append(SearchRoute(query: $0)) }
    }
}

/// 找到承载 `NavigationSplitView` 的 `UISplitViewController`，直接改它的分栏行为：
/// 竖屏用 `.overlay`（侧栏浮在内容上），横屏用 `.tile`（并排）。
struct SplitBehaviorAdapter: UIViewControllerRepresentable {
    let overlay: Bool
    let hidePrimaryOnAppear: Bool
    var onSettled: () -> Void = {}
    var onSidebarHidden: (Bool) -> Void = { _ in }

    final class Controller: UIViewController {
        var overlay = false { didSet { apply() } }
        var hidePrimaryOnAppear = false
        private var didInitialHide = false
        private var behaviorObservation: NSKeyValueObservation?
        /// 侧栏确认处于收起状态后调一次（用来撤掉冷启动时的遮罩）。
        var onSettled: (() -> Void)?
        var onSidebarHidden: ((Bool) -> Void)?
        private var lastReportedHidden: Bool?
        private var didSettle = false
        private weak var observedSplit: UISplitViewController?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            apply()
            if hidePrimaryOnAppear, !didInitialHide, let split = findSplit() {
                didInitialHide = true
                if split.displayMode != .secondaryOnly {
                    UIView.performWithoutAnimation { split.hide(.primary) }
                }
            }
        }
        override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); apply() }

        private func findSplit() -> UISplitViewController? {
            var parent: UIViewController? = self
            while let current = parent, !(current is UISplitViewController) { parent = current.parent }
            return parent as? UISplitViewController
        }

        func apply() {
            guard let split = findSplit() else { return }
            if observedSplit !== split {
                observedSplit = split
                // SwiftUI 的 `.prominentDetail` 在每次切换 `columnVisibility` 时会把 `preferredSplitBehavior`
                // 重置回 `.overlay`；通过 KVO 在重置发生的瞬间同步改回 `.tile`，确保横屏展开始终并排。
                behaviorObservation = split.observe(\.preferredSplitBehavior, options: [.new]) { [weak self] split, _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        let target: UISplitViewController.SplitBehavior = self.overlay ? .overlay : .tile
                        if split.preferredSplitBehavior != target {
                            split.preferredSplitBehavior = target
                        }
                    }
                }
            }
            // iPadOS 17 上 `displayMode` 的 KVO 不可靠（展开后仍报旧值），改成每次布局时直接读。
            let hidden = split.displayMode == .secondaryOnly
            if hidden != lastReportedHidden {
                lastReportedHidden = hidden
                DispatchQueue.main.async { [weak self] in self?.onSidebarHidden?(hidden) }
            }
            let target: UISplitViewController.SplitBehavior = overlay ? .overlay : .tile
            if split.preferredSplitBehavior != target { split.preferredSplitBehavior = target }
            // iPadOS 17：横屏冷启动时系统先按 overlay 摆好侧栏（浮在内容上、内容变暗），之后我们把行为改成 .tile，
            // 它却不会重新计算显示模式，于是一直是"浮着"。行为已是 .tile 但模式还是 overlay 时，明确要求并排。
            if !overlay, split.preferredSplitBehavior == .tile,
               split.displayMode == .oneOverSecondary || split.displayMode == .twoOverSecondary {
                split.preferredDisplayMode = .oneBesideSecondary
                // 只是"推一下"让它重算；不能一直留着，否则之后旋转到竖屏（要 overlay）时
                // 这个固定的显示模式会跟 SwiftUI 的 columnVisibility 打架，侧栏弹一下就消失、再也出不来。
                DispatchQueue.main.async { split.preferredDisplayMode = .automatic }
            } else if overlay, split.preferredDisplayMode != .automatic {
                split.preferredDisplayMode = .automatic
            }
            // 竖屏：初始收起完成（displayMode 回到 secondaryOnly）；横屏：不需要遮罩，直接算就绪。
            if !didSettle, (!hidePrimaryOnAppear) || (didInitialHide && split.displayMode == .secondaryOnly) {
                didSettle = true
                DispatchQueue.main.async { [weak self] in self?.onSettled?() }
            }
        }
    }

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.overlay = overlay
        controller.hidePrimaryOnAppear = hidePrimaryOnAppear
        controller.onSettled = onSettled
        controller.onSidebarHidden = onSidebarHidden
        controller.apply()
    }
}

/// 一个栏目 = 一个独立的导航栈；iPhone 点开视频推到各自标签的栈，iPad 推到外层根栈。
struct SectionScreen: View {
    let section: AppSection
    var managesVideoStack: Bool = true
    @State private var path = NavigationPath()

    var body: some View {
        if managesVideoStack {
            NavigationStack(path: $path) {
                content
                    .navigationDestination(for: Video.self) { video in
                        Group { if let room = video.liveRoomID { LiveRoomScreen(roomID: room) } else { VideoScreen(video: video) } }
                        .environment(\.openVideo) { path.append($0) }
                        .environment(\.openBangumi) { path.append(BangumiRoute(seasonID: $0)) }
                        .environment(\.openUser) { path.append(UserRoute(mid: $0)) }
                        .environment(\.openSearch) { path.append(SearchRoute(query: $0)) }
                    }
                    .environment(\.openVideo) { path.append($0) }
                    .environment(\.openBangumi) { path.append(BangumiRoute(seasonID: $0)) }
                    .environment(\.openUser) { path.append(UserRoute(mid: $0)) }
                    .navigationDestination(for: BangumiRoute.self) { route in
                        BangumiDetailScreen(seasonID: route.seasonID)
                            .environment(\.openVideo) { path.append($0) }
                            .environment(\.openBangumi) { path.append(BangumiRoute(seasonID: $0)) }
                            .environment(\.openUser) { path.append(UserRoute(mid: $0)) }
                    }
            .navigationDestination(for: UserRoute.self) { route in
                UserScreen(mid: route.mid)
                    .environment(\.openVideo) { path.append($0) }
                    .environment(\.openBangumi) { path.append(BangumiRoute(seasonID: $0)) }
                    .environment(\.openUser) { path.append(UserRoute(mid: $0)) }
            }
            .navigationDestination(for: SearchRoute.self) { route in
                SearchScreen(initialQuery: route.query)
                    .environment(\.openVideo) { path.append($0) }
                    .environment(\.openBangumi) { path.append(BangumiRoute(seasonID: $0)) }
                    .environment(\.openUser) { path.append(UserRoute(mid: $0)) }
            }
                    .environment(\.openSearch) { path.append(SearchRoute(query: $0)) }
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
                if section == .home, args.contains("-debugSearch"), path.isEmpty {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { path.append(SearchRoute(query: "x")) }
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
        } else {
            NavigationStack {
                content
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .home: HomeScreen()
        case .popular: PopularLiveScreen(popular: DiscoveryViewModel.popularStore)
        case .bangumi: BangumiScreen()
        case .following: FollowingScreen()
        case .me: MeScreen()
        }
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

private struct PadSidebarButtonInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// iPad 侧栏收起时，左上角悬浮玻璃按钮占用的前导安全留白（供搜索栏等顶栏控件避让）。
    var padSidebarButtonInset: CGFloat {
        get { self[PadSidebarButtonInsetKey.self] }
        set { self[PadSidebarButtonInsetKey.self] = newValue }
    }
}



private struct PadDetailLeadingKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// iPad 并排时，侧栏占掉的详情区左侧宽度（详情区自己忽略了安全区，要靠它避开侧栏）。
    var padDetailLeading: CGFloat {
        get { self[PadDetailLeadingKey.self] }
        set { self[PadDetailLeadingKey.self] = newValue }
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
/// 点搜索框就地进入输入状态（不跳页）：键盘升起、列表下面淡入"搜索历史 / 实时联想"，回车后推入结果页。
/// - iPhone：搜索框占满宽度，右边出现「取消」，面板铺满搜索框下方整个区域。
/// - iPad：搜索框是居中的定宽胶囊（不撑满整屏），面板是同宽的悬浮玻璃卡片（像 Mac 的下拉候选），点卡片外收起。
struct HomeScreen: View {
    @Environment(\.openSearch) private var openSearch
    @Environment(\.padSidebarButtonInset) private var sidebarInset
    @Environment(\.padDetailLeading) private var detailLeading
    @StateObject private var model = SearchModel()
    @StateObject private var history = HomeHistory()
    @StateObject private var edgeLink = ScrollEdgeLink()
    @EnvironmentObject private var session: SessionModel
    @Environment(\.switchSection) private var switchSection
    @State private var text = ""
    @State private var isSearching = false
    /// 列表向下滚动时搜索框缩成只剩图标的圆钮；点它 / 快速上滑 / 回到顶部再展开。
    @State private var isCollapsed = false
    @State private var sideBar = SafeInsets.hasSideStatusBar
    @FocusState private var focused: Bool

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        searchLayer
        // 每次回到首页 / 登录状态变化都更新「继续观看」。
        .task(id: session.user?.id) { await history.load(loggedIn: session.user != nil) }
        .onAppear { Task { await history.load(loggedIn: session.user != nil) } }
        .animation(.easeOut(duration: 0.22), value: isSearching)
        // iPhone Duo 状态栏在侧边时，右侧系统竖栏里多给一个搜索入口；顶部搜索框照常保留。
        .background(SafeAreaObserver { sideBar = SafeInsets.hasSideStatusBar })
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
            if args.contains("-debugHomeFocusOnly") {
                // 只给输入框焦点（等价于用户点到文字区域）：面板必须由焦点变化驱动出现。
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { focused = true }
                return
            }
            guard let i = args.firstIndex(of: "-debugHomeSearch") else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                beginSearching()
                if args.indices.contains(i + 1) { text = args[i + 1] }
                if args.contains("-debugHomeSubmit") { DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { submit(text) } }
            }
        }
        #endif
        .onChange(of: focused) { isFocused in
            // 只要输入框拿到焦点（点哪儿、怎么点的都算）就进入搜索态；面板由 isSearching 驱动。
            if isFocused, !isSearching { beginSearching() }
        }
        .onChange(of: text) { new in
            if new.trimmingCharacters(in: .whitespaces).isEmpty { model.suggestions = [] } else { model.updateSuggestions(for: new) }
        }
    }

    private var searchLayer: some View {
        GeometryReader { geo in
            // iPad（`search-fields.md › Tablet and desktop`：搜索框放在工具栏尾端，与 Mac 版一致）：
            // 搜索框靠右、固定宽度，聚焦时向左加宽；候选是同宽的弹出卡片（popover 的形态）。
            // iPhone Duo 展开：屏幕很宽，搜索框靠左、只占一半宽度（面板同宽）。
            let halfWidth = !isPad && geo.size.width >= 600
            let barWidth: CGFloat = halfWidth ? geo.size.width / 2 : isPad ? min(isSearching ? 460 : 300, geo.size.width - 2 * max(16, 12 + sidebarInset) - 120) : geo.size.width
            ZStack(alignment: .top) {
                FeedScreen(title: "首页", store: DiscoveryViewModel.recommendedStore, topInset: SafeInsets.top + 54,
                           onScrollIntent: { intent in
                               // iPad 横向空间充裕：搜索框常驻，不缩成圆钮（跳动的控件对指针 / 键盘操作也不友好）。
                               guard !isPad else { return }
                               let target = (intent == .collapse)
                               guard !isSearching, isCollapsed != target else { return }
                               withAnimation(Self.barSpring(collapsing: target)) { isCollapsed = target }
                           },
                           showsNavigationBar: sideBar,
                           home: VideoCollectionHome(continueWatching: history.videos, onShowHistory: { switchSection(.me) }, edgeLink: edgeLink),
                           onExtraRefresh: { await history.load(loggedIn: session.user != nil) })
                if #available(iOS 26.0, *) {
                    ScrollEdgeElement(link: edgeLink)
                        .frame(height: SafeInsets.top + 60)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .ignoresSafeArea(edges: .top)
                        .allowsHitTesting(false)
                } else {
                    TopScrim(height: SafeInsets.top + 68)
                }

                ZStack(alignment: .top) {
                    // iPad：点面板外收起；iPhone：面板本身盖住下面，这里只负责压暗。
                    // 不压暗背景：候选区本身是一层玻璃。这一层只是透明的点击接收层（点卡片外面收起）。
                    Color.clear
                        .padding(.top, SafeInsets.top + 8 + 44 + 8)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { endSearching() }
                    // Q 弹：出现时从搜索框下沿"弹"出来（略过冲再回落），消失时更利落地收回去。
                    panel(width: halfWidth ? barWidth - 28 : isPad ? barWidth : geo.size.width - 32)
                        .frame(maxWidth: .infinity, alignment: isPad ? .trailing : halfWidth ? .leading : .center)
                        .padding(.trailing, isPad ? 16 : 0)
                        .padding(.leading, halfWidth ? max(14, 12 + sidebarInset) : 0)
                        .scaleEffect(isSearching ? 1 : 0.82, anchor: .top)
                        .offset(y: isSearching ? 0 : -18)
                        .animation(isSearching
                                   ? .spring(response: 0.46, dampingFraction: 0.62)
                                   : .spring(response: 0.3, dampingFraction: 0.86), value: isSearching)
                        .padding(.top, SafeInsets.top + 8 + 44 + 8)
                }
                .opacity(isSearching ? 1 : 0)
                .allowsHitTesting(isSearching)
                .zIndex(1)

                if isPad {
                    // 工具栏左侧：页面标题（与侧栏按钮、搜索框同一条水平中线）。
                    Text("首页")
                        .font(.title2.weight(.bold))
                        .padding(.leading, max(16, 12 + sidebarInset) + detailLeading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 44)
                        .padding(.top, SafeInsets.barTop(height: 44))
                        .frame(maxHeight: .infinity, alignment: .top)
                        .opacity(isSearching ? 0 : 1)
                        .allowsHitTesting(false)
                }
                searchBar(width: barWidth, fixedWidth: isPad || halfWidth)
                    .padding(.top, SafeInsets.barTop(height: 44))
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        // 只铺满上下：左右的安全区要让开（iPhone Duo 右侧是状态栏和标签栏）。
        .ignoresSafeArea(edges: isPad ? .all : .vertical)
    }

    // MARK: 搜索框

    /// 收起 / 展开的弹簧：展开时明显过冲再回落；收起时过冲小一些，否则 44pt 的圆钮会被挤扁。
    private static func barSpring(collapsing: Bool) -> Animation {
        collapsing ? .spring(response: 0.38, dampingFraction: 0.72) : .spring(response: 0.46, dampingFraction: 0.62)
    }

    private func searchBar(width: CGFloat, fixedWidth: Bool) -> some View {
        let collapsed = isCollapsed && !isSearching && !isPad
        return HStack(spacing: 10) {
            HStack(spacing: collapsed ? 0 : 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .medium)).foregroundStyle(.secondary)
                TextField(isPad && !isSearching ? "搜索" : "搜索视频、番剧、UP 主、直播间", text: $text)
                    .font(.body)
                    .focused($focused)
                    .submitLabel(.search)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { submit(text) }
                    .frame(width: collapsed ? 0 : nil)
                    .opacity(collapsed ? 0 : 1)
                if !text.isEmpty && !collapsed {
                    Button { text = ""; focused = true } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 16)).foregroundStyle(.tertiary)
                            .frame(width: 28, height: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            // 收起时只剩 44×44 的圆钮（图标居中）；展开时占满可用宽度。宽度变化由外层动画驱动。
            .frame(maxWidth: collapsed ? 44 : .infinity)
            .contentShape(Capsule())
            .onTapGesture {
                if isCollapsed {
                    withAnimation(Self.barSpring(collapsing: false)) { isCollapsed = false }
                }
                beginSearching()
            }
            .modifier(FloatingGlassCapsule(interactive: true))
            .accessibilityLabel(collapsed ? "搜索" : "")
            .background {
                // 外接键盘：⌘F 聚焦搜索框，Esc 收起。
                ZStack {
                    Button("") { beginSearching() }.keyboardShortcut("f", modifiers: .command)
                    Button("") { if isSearching { endSearching() } }.keyboardShortcut(.escape, modifiers: [])
                }
                .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
            }

            if isSearching && !isPad {
                Button("取消") { endSearching() }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color("AccentColor"))
                    .fixedSize()
                    .padding(.horizontal, 14).frame(height: 44)
                    .modifier(FloatingGlassCapsule(interactive: true))
                    .buttonStyle(.plain)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .padding(.leading, isPad ? 0 : max(14, 12 + sidebarInset))
        .padding(.trailing, isPad ? 0 : 14)
        .frame(width: fixedWidth ? width : nil, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: isPad ? .trailing : .leading)
        .padding(.trailing, isPad ? 16 : 0)
        .animation(.easeOut(duration: 0.22), value: isSearching)
    }

    // MARK: 面板：搜索历史 + 实时联想

    @ViewBuilder private func panel(width: CGFloat) -> some View {
        let maxHeight: CGFloat = isPad ? 400 : 380
        let content = ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if trimmed.isEmpty { historySection } else { suggestionSection }
            }
            .padding(.vertical, 6)
        }
        .scrollDismissesKeyboard(.interactively)

        // iPhone 与 iPad 同一种形式：悬浮的圆角玻璃卡片（高度随条数变化，最高约半屏），卡片外是压暗的首页，点一下收起。
        content
            .frame(width: width)
            .frame(height: min(estimatedPanelHeight, maxHeight))
            .modifier(FloatingGlassPanel())
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: estimatedPanelHeight)
    }

    /// 卡片高度随条数变化（行高固定 46，上下内边距各 6）：条数少就矮，条数多才撑到上限。
    private var estimatedPanelHeight: CGFloat {
        let rowHeight: CGFloat = 46, padding: CGFloat = 12
        if trimmed.isEmpty {
            if model.history.isEmpty { return 160 }
            return padding + 40 + CGFloat(min(model.history.count, 8)) * rowHeight      // 40 = "搜索历史 / 清空"标题行
        }
        return padding + CGFloat(1 + model.suggestions.count) * rowHeight                 // 第一行永远是"搜索 xxx"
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
                    .font(.footnote).foregroundStyle(.secondary).frame(minHeight: 28)
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 4)
            ForEach(model.history, id: \.self) { item in
                row(symbol: "clock.arrow.circlepath", title: item, trailing: "xmark") {
                    submit(item)
                } onTrailing: {
                    withAnimation(.easeOut(duration: 0.2)) { model.removeHistory(item) }
                }
            }
        }
    }

    @ViewBuilder private var suggestionSection: some View {
        // 第一行永远是"搜索 xxx"：没有联想结果时也能直接回车搜。
        row(symbol: "magnifyingglass", title: trimmed, trailing: nil) { submit(trimmed) } onTrailing: {}
        ForEach(model.suggestions, id: \.self) { item in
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
        if isSearching { focused = true; return }
        guard !isSearching else { focused = true; return }
        model.reloadHistory()
        isSearching = true
        focused = true
    }

    private func endSearching() {
        focused = false
        isSearching = false
        text = ""
        model.suggestions = []
    }

    private func submit(_ keyword: String) {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        model.record(q)
        focused = false
        isSearching = false
        text = ""
        model.suggestions = []
        openSearch(q)
    }
}

/// iPad 搜索候选面板：悬浮的圆角玻璃卡片。
struct FloatingGlassPanel: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        if UIDevice.current.userInterfaceIdiom == .pad {
            // iPad：候选是临时弹出的内容层（popover 形态），用标准材质而不是玻璃——
            // 玻璃只给控件（`liquid-glass.md › Don't use Liquid Glass in the content layer`），
            // 否则下面五颜六色的封面会透进文字里。
            content
                .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.16), radius: 24, y: 8)
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.08)))
                .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
        }
    }
}
