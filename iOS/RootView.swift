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
    @Environment(\.horizontalSizeClass) private var sizeClass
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
                // 调试：`-debugSwitchTab` —— 8 秒后切到「热门」，再过 3 秒切回来（复现"切标签后回来一直 loading"）。
                guard ProcessInfo.processInfo.arguments.contains("-debugSwitchTab") else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { selection = .popular }
                DispatchQueue.main.asyncAfter(deadline: .now() + 11) { selection = .home }
            }
            #endif
    }

    @ViewBuilder private var content: some View {
        if sizeClass == .compact {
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

/// iPad：与系统应用一致——横屏时侧栏与内容并排；竖屏时侧栏默认收起，唤出后**浮在内容上方**，不推着内容走。
struct PadRoot: View {
    @Binding var selection: AppSection
    @State private var visibility: NavigationSplitViewVisibility
    @State private var isPortrait: Bool

    init(selection: Binding<AppSection>) {
        _selection = selection
        // 一开始就按当前方向给初值：事后再改，系统会忽略第一次的可见性变更。
        let size = UIScreen.main.bounds.size     // 启动时窗口还没建好，用屏幕尺寸（iPad 的方向与窗口一致）
        let portrait = size.width < size.height
        _isPortrait = State(initialValue: portrait)
        var initial: NavigationSplitViewVisibility = portrait ? .detailOnly : .all
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-debugSidebar") { initial = .all }
        #endif
        _visibility = State(initialValue: initial)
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
                        // 竖屏下选完栏目就把浮着的侧栏收回去。
                        if portrait { visibility = .detailOnly }
                    }
                )) { section in
                    Label(section.title, systemImage: section.symbol).tag(section)
                }
                .navigationTitle("Swiftlili")
            } detail: {
                SectionScreen(section: selection).id(selection)
            }
            .splitViewStyle(portrait: portrait)
            .onChange(of: portrait) { applyOrientation($0) }
            // 视频全屏时把侧栏收起，让画面真正铺满整个窗口。
            .onReceive(FullscreenCoordinator.shared.$isFullscreen) { fullscreen in
                if fullscreen { visibility = .detailOnly } else { visibility = isPortrait ? .detailOnly : .all }
            }
        }
    }

    private func applyOrientation(_ portrait: Bool) {
        guard isPortrait != portrait else { return }
        isPortrait = portrait
        visibility = portrait ? .detailOnly : .all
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

private extension View {
    /// 竖屏：侧栏浮在内容上方（内容不动，`.prominentDetail`）；横屏：并排（内容让出位置，`.balanced`）。
    @ViewBuilder func splitViewStyle(portrait: Bool) -> some View {
        if portrait {
            navigationSplitViewStyle(.prominentDetail)
        } else {
            navigationSplitViewStyle(.balanced)
        }
    }
}
