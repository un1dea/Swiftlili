import SwiftUI
import SwiftliliKit

enum AppSection: String, CaseIterable, Identifiable {
    case home, popular, dynamic, me
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: "首页"
        case .popular: "热门"
        case .dynamic: "动态"
        case .me: "我的"
        }
    }
    var symbol: String {
        switch self {
        case .home: "house"
        case .popular: "flame"
        case .dynamic: "rectangle.stack"
        case .me: "person.crop.circle"
        }
    }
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
                ForEach(AppSection.allCases) { section in
                    SectionScreen(section: section)
                        .tabItem { Label(section.title, systemImage: section.symbol) }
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
    /// 区分程序自动改 `visibility` 与用户手动点侧栏按钮。
    @State private var isProgrammaticChange = false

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

    private func setVisibilityProgrammatically(_ target: NavigationSplitViewVisibility) {
        guard visibility != target else { return }
        isProgrammaticChange = true
        visibility = target
        DispatchQueue.main.async { isProgrammaticChange = false }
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
                        Label(section.title, systemImage: section.symbol).tag(section)
                    }
                    .navigationBarTitleDisplayMode(.inline)
                    // 侧栏只有四个短菜单项：收窄到够用即可，把宽度还给内容。
                    .navigationSplitViewColumnWidth(min: 190, ideal: 200, max: 240)
                } detail: {
                    ZStack(alignment: .topLeading) {
                        SectionScreen(section: selection, managesVideoStack: false).id(selection)
                            .environment(\.padSidebarButtonInset, visibility == .detailOnly ? 52 : 0)
                            .background(SplitBehaviorAdapter(
                                overlay: portrait,
                                hidePrimaryOnAppear: portrait
                            ))

                        if visibility == .detailOnly {
                            Button {
                                withAnimation(.snappy(duration: 0.25)) {
                                    visibility = .all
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
                            .padding(.top, 8)
                            .accessibilityLabel("显示侧边栏")
                            .transition(.opacity.combined(with: .scale(scale: 0.9)))
                        }
                    }
                }
                // 样式固定为 prominentDetail（展开时侧栏浮在内容上）；横屏并排由 `SplitBehaviorAdapter` 切到 .tile。
                // 样式本身从不切换，所以不会重建页面。
                .navigationSplitViewStyle(.prominentDetail)
                .onAppear { applyOrientation(portrait) }
                .onChange(of: portrait) { applyOrientation($0) }
                .onChange(of: visibility) { newValue in
                    // 仅在横屏且由用户主动操作时，记住用户的侧栏显隐选择。
                    guard !isProgrammaticChange, !isPortrait else { return }
                    landscapeSidebarVisible = (newValue != .detailOnly)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Video.self) { video in
                    if let room = video.liveRoomID { LiveRoomScreen(roomID: room) } else { VideoScreen(video: video) }
                }
            .navigationDestination(for: SearchRoute.self) { _ in SearchScreen() }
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
        .environment(\.openSearch) { path.append(SearchRoute()) }
    }
}

/// 找到承载 `NavigationSplitView` 的 `UISplitViewController`，直接改它的分栏行为：
/// 竖屏用 `.overlay`（侧栏浮在内容上），横屏用 `.tile`（并排）。
struct SplitBehaviorAdapter: UIViewControllerRepresentable {
    let overlay: Bool
    let hidePrimaryOnAppear: Bool

    final class Controller: UIViewController {
        var overlay = false { didSet { apply() } }
        var hidePrimaryOnAppear = false
        private var didInitialHide = false
        private var behaviorObservation: NSKeyValueObservation?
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
            let target: UISplitViewController.SplitBehavior = overlay ? .overlay : .tile
            if split.preferredSplitBehavior != target { split.preferredSplitBehavior = target }
        }
    }

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.overlay = overlay
        controller.hidePrimaryOnAppear = hidePrimaryOnAppear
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
                        if let room = video.liveRoomID { LiveRoomScreen(roomID: room) } else { VideoScreen(video: video) }
                    }
                    .environment(\.openVideo) { path.append($0) }
                    .navigationDestination(for: SearchRoute.self) { _ in SearchScreen() }
                    .environment(\.openSearch) { path.append(SearchRoute()) }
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
                if section == .home, args.contains("-debugSearch"), path.isEmpty {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { path.append(SearchRoute()) }
                }
                guard section == .home, let i = args.firstIndex(of: "-debugOpenVideo"), args.indices.contains(i + 1),
                      path.isEmpty else { return }
                let bvid = args[i + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    path.append(Video(id: bvid, title: "", creator: "", views: "", published: "",
                                      duration: "", thumbnailURL: nil, ownerID: nil))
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
        case .dynamic: DynamicScreen()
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



/// 搜索页是从首页推入的（不再是独立标签）。
struct SearchRoute: Hashable {}

private struct OpenSearchKey: EnvironmentKey {
    static let defaultValue: @Sendable () -> Void = {}
}

extension EnvironmentValues {
    var openSearch: @Sendable () -> Void {
        get { self[OpenSearchKey.self] }
        set { self[OpenSearchKey.self] = newValue }
    }
}

/// 首页：推荐视频流 + 顶部悬浮的液态玻璃搜索入口（点一下进搜索页）。
struct HomeScreen: View {
    @Environment(\.openSearch) private var openSearch
    @Environment(\.padSidebarButtonInset) private var sidebarInset

    var body: some View {
        ZStack(alignment: .top) {
            FeedScreen(title: "首页", store: DiscoveryViewModel.recommendedStore, topInset: SafeInsets.top + 66)
            TopScrim(height: SafeInsets.top + 68)
            Button { openSearch() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .medium))
                    Text("搜索视频、UP 主、直播间").font(.body)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .frame(height: 44)
                .contentShape(Capsule())
                .modifier(FloatingGlassCapsule(interactive: true))
            }
            .buttonStyle(.plain)
            .padding(.leading, max(16, 12 + sidebarInset))
            .padding(.trailing, 16)
            .padding(.top, 8 + SafeInsets.top)
            .accessibilityLabel("搜索")
        }
        // 整层忽略系统安全区，位置全由 `SafeInsets.top` 自己算：从搜索页返回后导航栏状态会变，系统安全区不可靠。
        .ignoresSafeArea()
    }
}
