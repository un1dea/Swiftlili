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
            NavigationSplitView {
                List(AppSection.allCases, selection: Binding<AppSection?>(
                    get: { selection }, set: { newValue in if let newValue { selection = newValue } }
                )) { section in
                    Label(section.title, systemImage: section.symbol).tag(section)
                }
                .navigationTitle("Swiftlili")
            } detail: {
                SectionScreen(section: selection).id(selection)
            }
        }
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
            path.append(Video(id: args[i + 1], title: "", creator: "", views: "", published: "",
                              duration: "", thumbnailURL: nil, ownerID: nil))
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
