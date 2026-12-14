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

/// iPad 侧栏的显隐状态（自己管，不用 `NavigationSplitView`：它换样式 / 显隐时会重建详情页，
/// 旋转一下页面就回到初始状态并重新加载；全屏时详情区也收不满整个窗口）。
@MainActor
final class PadSidebarState: ObservableObject {
    /// 横屏：侧栏是否并排显示（默认显示）。
    @Published var dockedVisible = true
    /// 竖屏：侧栏是否浮在内容上方（默认收起）。
    @Published var overlayOpen = false
    @Published var isPortrait = false

    func toggle() {
        withAnimation(.easeInOut(duration: 0.25)) {
            if isPortrait { overlayOpen.toggle() } else { dockedVisible.toggle() }
        }
    }

    func closeOverlay() {
        guard overlayOpen else { return }
        withAnimation(.easeInOut(duration: 0.25)) { overlayOpen = false }
    }
}

/// iPad：与系统应用一致——横屏时侧栏与内容并排；竖屏时侧栏默认收起，唤出后**浮在内容上方**，不推着内容走。
struct PadRoot: View {
    @Binding var selection: AppSection
    @StateObject private var sidebar = PadSidebarState()
    @ObservedObject private var fullscreen = FullscreenCoordinator.shared

    private let sidebarWidth: CGFloat = 320

    var body: some View {
        GeometryReader { geo in
            let portrait = geo.size.width < geo.size.height
            let docked = !portrait && sidebar.dockedVisible && !fullscreen.isFullscreen
            let floating = portrait && sidebar.overlayOpen && !fullscreen.isFullscreen
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    if docked {
                        sidebarPanel.frame(width: sidebarWidth + 8).transition(.move(edge: .leading))
                    }
                    SectionScreen(section: selection).id(selection)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if floating {
                    Color.black.opacity(0.001).ignoresSafeArea()
                        .onTapGesture { sidebar.closeOverlay() }
                    sidebarPanel
                        .frame(width: sidebarWidth + 8)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
            .environmentObject(sidebar)
            .onAppear {
                sidebar.isPortrait = portrait
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-debugSidebar") { sidebar.overlayOpen = true }
                #endif
            }
            .onChange(of: portrait) { newValue in
                sidebar.isPortrait = newValue
                sidebar.overlayOpen = false
            }
            .animation(.easeInOut(duration: 0.25), value: docked)
        }
    }

    /// 液态玻璃侧栏：浮在窗口边缘的圆角玻璃面板（四周留边），整行胶囊高亮，图标着强调色。
    /// 面板里自带侧栏按钮（盖住了导航栏上的那个）。
    private var sidebarPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Spacer(minLength: 0)
                Button { sidebar.toggle() } label: {
                    Image(systemName: "sidebar.leading")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Color.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起侧栏")
            }
            .padding(.bottom, 4)
            ForEach(AppSection.allCases) { section in
                let selected = section == selection
                Button {
                    selection = section
                    sidebar.closeOverlay()      // 竖屏下选完栏目就把浮着的侧栏收回去
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: section.symbol)
                            .font(.system(size: 19))
                            .frame(width: 28)
                            .foregroundStyle(selected ? Color.white : Color.accentColor)
                        Text(section.title)
                            .font(.system(size: 18))
                            .foregroundStyle(selected ? Color.white : Color.primary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16).frame(height: 54)
                    .background(Capsule().fill(selected ? Color.accentColor : .clear))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 12)
        .glassPanel()
        .padding(.leading, 8).padding(.vertical, 8)
    }
}

private extension View {
    /// iOS 26+：系统液态玻璃；更早的系统退回到超薄材质。
    @ViewBuilder func glassPanel() -> some View {
        let shape = RoundedRectangle(cornerRadius: 34, style: .continuous)
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.08)))
        }
    }
}

/// 导航栏左上角的侧栏按钮（只在 iPad 上有）。
struct PadSidebarToggle: ToolbarContent {
    @EnvironmentObject private var sidebar: PadSidebarState

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            // 侧栏并排显示时，面板里自带按钮，这里就不再重复。
            if sidebar.isPortrait || !sidebar.dockedVisible {
                Button { sidebar.toggle() } label: { Image(systemName: "sidebar.leading") }
                    .accessibilityLabel("侧栏")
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
                .modifier(PadToolbarModifier())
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

/// iPad 才有侧栏按钮；iPhone 用底部标签栏。
private struct PadToolbarModifier: ViewModifier {
    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            content.toolbar { PadSidebarToggle() }
        } else {
            content
        }
    }
}
