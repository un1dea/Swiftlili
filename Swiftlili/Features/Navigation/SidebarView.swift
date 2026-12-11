import SwiftUI

/// 侧栏：系统 `List(.sidebar)`。选中态、悬停、折叠动画、玻璃材质（macOS 26+）都由系统提供，
/// 这里只描述有哪些页面。设置不在侧栏里 —— 它在 App 菜单（⌘,）。
struct SidebarView: View {
    @EnvironmentObject private var appState: AppState

    private let sections: [(title: String, items: [AppDestination])] = [
        ("发现", [.home, .popular, .dynamic, .live]),
        ("我的", [.watchLater, .favorites, .history, .following])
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

    var body: some View {
        List(selection: selection) {
            ForEach(sections, id: \.title) { section in
                Section(section.title) {
                    ForEach(section.items) { item in
                        Label(item.title, systemImage: item.symbol).tag(item)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }
}
