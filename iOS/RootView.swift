import SwiftUI
import SwiftliliKit

enum AppSection: String, CaseIterable, Identifiable {
    case home, popular, search, me
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: "首页"
        case .popular: "热门"
        case .search: "搜索"
        case .me: "我的"
        }
    }
    var symbol: String {
        switch self {
        case .home: "house"
        case .popular: "flame"
        case .search: "magnifyingglass"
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
            .tint(Color("AccentColor"))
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
    /// 记忆用户在横屏下是否显示侧栏（首次安装默认显示）。
    @AppStorage("ipad.landscapeSidebarVisible") private var landscapeSidebarVisible = true
    @State private var visibility: NavigationSplitViewVisibility = .detailOnly
    @State private var isPortrait: Bool
    @State private var hasAppliedInitialLayout = false
    /// 区分程序自动改 `visibility` 与用户手动点侧栏按钮。
    @State private var isProgrammaticChange = false
    @ObservedObject private var fullscreen = FullscreenCoordinator.shared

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
        if fullscreen.isFullscreen || fullscreen.videoPageActive || portrait {
            return .detailOnly
        }
        return landscapeSidebarVisible ? .all : .detailOnly
    }

    /// 以窗口的真实方向为准（启动时 `UIScreen` 的尺寸不一定跟着窗口方向走）。
    private func applyOrientation(_ portrait: Bool) {
        let changed = isPortrait != portrait || !hasAppliedInitialLayout
        isPortrait = portrait
        hasAppliedInitialLayout = true
        guard changed, !fullscreen.isFullscreen else { return }
        setVisibilityProgrammatically(desiredVisibility(portrait: portrait))
    }

    var body: some View {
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
                SectionScreen(section: selection).id(selection)
                    .background(SplitBehaviorAdapter(
                        overlay: portrait,
                        presentsWithGesture: !fullscreen.videoPageActive && !fullscreen.isFullscreen,
                        hidePrimaryOnAppear: portrait,
                        forceHidePrimary: fullscreen.videoPageActive || fullscreen.isFullscreen
                    ))
            }
            // 样式固定为 prominentDetail（展开时侧栏浮在内容上）；横屏并排由 `SplitBehaviorAdapter` 切到 .tile。
            // 样式本身从不切换，所以不会重建页面。
            .navigationSplitViewStyle(.prominentDetail)
            .onAppear { applyOrientation(portrait) }
            .onChange(of: portrait) { applyOrientation($0) }
            .onChange(of: visibility) { newValue in
                // 仅在横屏非视频页、非全屏且由用户主动操作时，记住用户的侧栏显隐选择。
                guard !isProgrammaticChange, !isPortrait, !fullscreen.isFullscreen, !fullscreen.videoPageActive else { return }
                landscapeSidebarVisible = (newValue != .detailOnly)
            }
            // 视频全屏时把侧栏收起，让画面真正铺满整个窗口。
            .onReceive(FullscreenCoordinator.shared.$isFullscreen) { value in
                if value {
                    setVisibilityProgrammatically(.detailOnly)
                } else {
                    setVisibilityProgrammatically(desiredVisibility(portrait: isPortrait))
                }
            }
            // 进 / 出视频页：横屏下按用户记忆收起 / 恢复并排侧栏。
            .onReceive(FullscreenCoordinator.shared.$videoPageActive) { _ in
                guard !isPortrait, !fullscreen.isFullscreen else { return }
                setVisibilityProgrammatically(desiredVisibility(portrait: false))
            }
        }
    }
}

/// 找到承载 `NavigationSplitView` 的 `UISplitViewController`，直接改它的分栏行为：
/// 竖屏 / 全屏用 `.overlay`（侧栏浮在内容上），横屏用 `.tile`（并排）。
struct SplitBehaviorAdapter: UIViewControllerRepresentable {
    let overlay: Bool
    let presentsWithGesture: Bool
    let hidePrimaryOnAppear: Bool
    let forceHidePrimary: Bool

    final class Controller: UIViewController {
        var overlay = false { didSet { apply() } }
        var presentsWithGesture = true { didSet { apply() } }
        var hidePrimaryOnAppear = false
        var forceHidePrimary = false { didSet { apply() } }
        private var didInitialHide = false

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
            let target: UISplitViewController.SplitBehavior = overlay ? .overlay : .tile
            if split.preferredSplitBehavior != target { split.preferredSplitBehavior = target }
            if split.presentsWithGesture != presentsWithGesture { split.presentsWithGesture = presentsWithGesture }
            if forceHidePrimary, split.displayMode != .secondaryOnly {
                split.hide(.primary)
            }
        }
    }

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.overlay = overlay
        controller.presentsWithGesture = presentsWithGesture
        controller.hidePrimaryOnAppear = hidePrimaryOnAppear
        controller.forceHidePrimary = forceHidePrimary
    }
}

/// 一个栏目 = 一个独立的导航栈；点开视频都推到视频页。
struct SectionScreen: View {
    let section: AppSection
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            content
                .navigationDestination(for: Video.self) { VideoScreen(video: $0) }
                .environment(\.openVideo) { path.append($0) }
        }
        #if DEBUG
        .onAppear {
            // 调试：`-debugOpenVideo BV…` 启动参数直接打开某个视频（模拟器里没法点按）。
            let args = ProcessInfo.processInfo.arguments
            guard section == .home, let i = args.firstIndex(of: "-debugOpenVideo"), args.indices.contains(i + 1),
                  path.isEmpty else { return }
            // 等分栏 / 导航栈稳定后再推（启动瞬间推会让 iPad 的详情页拿不到 task）。
            let bvid = args[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                path.append(Video(id: bvid, title: "", creator: "", views: "", published: "",
                                  duration: "", thumbnailURL: nil, ownerID: nil))
            }
        }
        #endif
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .home: FeedScreen(title: "首页", store: DiscoveryViewModel.recommendedStore)
        case .popular: FeedScreen(title: "热门", store: DiscoveryViewModel.popularStore)
        case .search: SearchScreen()
        case .me: MeScreen()
        }
    }
}
