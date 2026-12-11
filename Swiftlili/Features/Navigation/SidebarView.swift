import SwiftUI

struct SidebarView: View {
    @EnvironmentObject private var appState: AppState
    var showsBrand = true
    var reservesWindowControlsArea = false

    private let groups: [[AppDestination]] = [
        [.home, .popular, .dynamic, .live],
        [.search],
        [.watchLater, .favorites, .history],
        [.following]
    ]

    var body: some View {
        VStack(spacing: 0) {
            if reservesWindowControlsArea {
                Color.clear
                    // 展开时在红绿灯下面多出一整行放字标，导航列表整体跟着往下推；
                    // 收起时没有这一行，保持原来的高度。
                    .frame(height: Metrics.windowControlsInset
                           + (appState.isSidebarCollapsed ? 0 : Metrics.sidebarLogoRowHeight))
                    .overlay(alignment: .topLeading) { logo }
            }
            if showsBrand { brand }
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                        VStack(spacing: 4) {
                            ForEach(group) { item in navigationButton(item) }
                        }
                        if group != groups.last { Divider().padding(.horizontal, 12) }
                    }
                }
                .padding(.vertical, 8)
            }
            navigationButton(.settings)
                .padding(8)
        }
        .background(SidebarWindowMaterial())
    }

    /// 侧边栏顶部的 bilibili Logo，画在红绿灯所在的那一条里。
    ///
    /// 展开时：字标居中放在红绿灯下面专门多出来的一行里（字标自带品牌粉，原样显示）。
    /// 收起时：侧边栏只有 72pt 宽，改用小电视图标，放在红绿灯下面，着成品牌粉。
    /// SVG 源文件在 `Design/Logo/`。
    @ViewBuilder
    private var logo: some View {
        if appState.isSidebarCollapsed {
            Image("BilibiliLogo-tv")
                .resizable()
                .scaledToFit()
                .frame(width: 22, height: 22)
                .foregroundStyle(Color.biliPink)
                .frame(maxWidth: .infinity)
                // 红绿灯底边约在 20pt，第一个菜单项顶边在 60pt（窗口控件区 52 + 列表内边距 8），
                // 中间 40pt 放 22pt 的图标，上下各留 9pt，两边间距一致。
                .padding(.top, 29)
                .accessibilityLabel("bilibili")
        } else {
            Image("BilibiliLogo-wordmark")
                .resizable()
                .scaledToFit()
                .frame(height: 44)
                .frame(maxWidth: .infinity)
                .padding(.top, 36)
                .accessibilityLabel("bilibili")
        }
    }

    private var brand: some View {
        HStack(spacing: 10) {
            Image(systemName: "play.rectangle.fill")
                .font(.title2).foregroundStyle(Color.accentColor)
            if !appState.isSidebarCollapsed {
                Text(AppEnvironment.displayName)
                    .font(.headline)
                    .transition(.opacity.combined(with: .move(edge: .leading)))
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, appState.isSidebarCollapsed ? 24 : 78)
        .padding(.trailing, 18)
        .frame(height: Metrics.toolbarHeight)
    }

    private func navigationButton(_ item: AppDestination) -> some View {
        let isSelected = appState.sidebarSelection == item
        return Button {
            if item == .following { appState.selectedUserMID = nil }
            appState.selection = item
            if item == .search { appState.focusSearch() }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: item.symbol).frame(width: 22)
                if !appState.isSidebarCollapsed {
                    Text(item.title)
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                    Spacer()
                }
            }
            .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
            .foregroundStyle(isSelected ? Color.accentColor : AppTheme.primaryText)
            .padding(.horizontal, appState.isSidebarCollapsed ? 17 : 16)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .background(isSelected ? Color.accentColor.opacity(0.12) : .clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .help(item.title)
        .padding(.horizontal, 8)
    }
}

private struct SidebarWindowMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .sidebar
        nsView.blendingMode = .behindWindow
        nsView.state = .active
    }
}
