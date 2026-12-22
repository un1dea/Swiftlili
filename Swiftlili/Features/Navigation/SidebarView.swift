import SwiftUI
import SwiftliliKit

/// 侧栏：系统 `List(.sidebar)`。选中态、悬停、折叠动画、玻璃材质（macOS 26+）都由系统提供，
/// 这里只描述有哪些页面。底部固定一个设置入口（同 App 菜单里的 ⌘,）。
struct SidebarView: View {
    @EnvironmentObject private var appState: AppState

    private let sections: [(title: String, items: [AppDestination])] = [
        ("发现", [.home, .popular, .following, .live, .bangumi]),
        ("我的", [.profile, .watchLater, .favorites, .history])
    ]

    /// 点到列表空白处系统会把选中置为 nil：忽略它，保持原来的页面。
    private var selection: Binding<AppDestination?> {
        Binding(
            get: { appState.sidebarSelection },
            set: { new in
                guard let new else { return }
                if new == .following { appState.selectedUserMID = nil }
                if appState.selection != new { appState.selection = new }
            }
        )
    }

    var body: some View { list }

    private var list: some View {
        List(selection: selection) {
            ForEach(sections, id: \.title) { section in
                Section(section.title) {
                    ForEach(section.items) { item in
                        Label {
                            // 固定常规字重：系统侧栏的选中 / 失焦状态切换时，旧选中行偶尔会残留「加粗」样式，
                            // 显式指定后不再依赖 AppKit 的行样式，文字始终是常规字重。
                            Text(item.title).fontWeight(.regular)
                        } icon: {
                            if let icon = item.sidebarIcon {
                                Image(icon).renderingMode(.template).resizable().scaledToFit().frame(width: 17, height: 17)
                            } else {
                                Image(systemName: item.symbol)
                            }
                        }
                        .tag(item)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) { SidebarSettingsButton() }
    }
}

/// 侧栏底部的设置入口：不参与选中（打开的是独立的设置窗口），悬停时有淡底。
private struct SidebarSettingsButton: View {
    @State private var hovering = false

    var body: some View {
        Button { MainWindowController.shared?.showSettings() } label: {
            HStack(spacing: 8) {
                Image(systemName: "gearshape").frame(width: 20)
                Text("设置")
                Spacer(minLength: 0)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .help("设置（⌘,）")
    }
}
