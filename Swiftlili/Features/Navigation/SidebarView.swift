import SwiftUI
import SwiftliliKit

/// 侧栏：系统 `List(.sidebar)`。选中态、悬停、折叠动画、玻璃材质（macOS 26+）都由系统提供，
/// 这里只描述有哪些页面。底部固定一个设置入口（同 App 菜单里的 ⌘,）。
///
/// 登录后多一个「关注」分组（`SidebarFollows`）；没登录时「关注」只是「发现」里的一项。
struct SidebarView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var follows = SidebarFollows.shared
    @ObservedObject private var messages = MessageCenterModel.shared
    @AppStorage("sidebarFollowsExpanded") private var followsExpanded = true
    /// 「关注」里放得下几位 UP 主，随窗口高度变。
    @State private var capacity = 6
    /// 窗口再矮也留几位，列表自己滚动。
    private static let minimumFollows = 3

    private enum Row: Hashable { case page(AppDestination), allDynamics, user(Int64) }

    private var shownFollows: [SidebarFollows.Item] { Array(follows.items.prefix(capacity)) }

    private var showsFollows: Bool { appState.user != nil || appState.isRestoringSession }

    private var current: Row? {
        switch appState.sidebarSelection {
        case .page(.following): showsFollows && follows.showsAllDynamics ? .allDynamics : .page(.following)
        case .page(let page): .page(page)
        case .user(let mid): .user(mid)
        case nil: nil
        }
    }

    /// 点到列表空白处系统会把选中置为 nil：忽略它，保持原来的页面。
    private var selection: Binding<Row?> {
        Binding(get: { current }, set: { if let row = $0 { open(row) } })
    }

    private func open(_ row: Row) {
        switch row {
        case .page(let page):
            if page == .following {
                appState.selectedUserMID = nil
                if let id = appState.user?.id { FollowingsViewModel.model(for: id).showUsers() }
            }
            if appState.selection != page { appState.selection = page }
        case .allDynamics:
            if let id = appState.user?.id { FollowingsViewModel.model(for: id).select(FollowingsViewModel.allID) }
            if appState.selection != .following { appState.selection = .following }
        case .user(let mid):
            guard let item = follows.items.first(where: { $0.mid == mid }) else { return }
            appState.openFromSidebar(.init(mid: mid, roomID: item.roomID))
            if item.roomID == nil { follows.markViewed(mid) }
        }
    }

    var body: some View {
        // 设置在列表外面：窗口矮、列表要滚动时，行不会滚到它底下叠在一起。
        VStack(spacing: 0) {
            list
            SidebarUpdateButton()
            SidebarSettingsButton()
        }
        .task(id: appState.user?.id) {
            messages.setUser(appState.user?.id)
            await follows.setUser(appState.user?.id)
        }
        .task { await follows.keepBadgesFresh() }
        // 未读消息数：和关注名单一样，前台每 3 分钟看一次。
        .task(id: appState.user?.id) {
            while !Task.isCancelled {
                if NSApp.isActive { await messages.refreshUnread() }
                try? await Task.sleep(nanoseconds: 180_000_000_000)
            }
        }
        .onChange(of: appState.refreshTick) { _ in Task { await follows.reload(); await messages.refreshUnread() } }
    }

    private var discoverPages: [AppDestination] { [.home, .popular] + (showsFollows ? [] : [.following]) + [.live, .bangumi] }
    private static let myPages: [AppDestination] = [.profile, .messages, .watchLater, .favorites, .follows, .history]

    private var list: some View {
        List(selection: selection) {
            Section("发现") { pages(discoverPages) }
            Section("我的") { pages(Self.myPages) }
            if showsFollows {
                // 折叠状态要记住；更早的系统没有这个参数，由系统自己折叠、不记。
                if #available(macOS 14.0, *) {
                    Section("关注", isExpanded: $followsExpanded) { followRows }
                } else {
                    Section("关注") { followRows }
                }
            }
        }
        .listStyle(.sidebar)
        .background {
            if showsFollows {
                // 三个分组标题 + 各页面 + 「全部动态」「查看全部」+ UP 主。
                SidebarCapacityReader(expectedRows: 3 + discoverPages.count + Self.myPages.count + 2 + shownFollows.count,
                                      flexibleRows: shownFollows.count) { rows in
                    let next = max(rows, Self.minimumFollows)
                    if next != capacity { capacity = next }
                }
            }
        }
    }

    private func pages(_ items: [AppDestination]) -> some View {
        ForEach(items) { item in
            label(item.title, icon: item.sidebarIcon ?? "")
                .badge(item == .messages ? messages.unreadTotal : 0)
                .tag(Row.page(item))
        }
    }

    // 固定常规字重：系统侧栏的选中 / 失焦状态切换时，旧选中行偶尔会残留「加粗」样式，
    // 显式指定后不再依赖 AppKit 的行样式，文字始终是常规字重。
    private func label(_ title: String, icon: String) -> some View {
        Label { Text(title).fontWeight(.regular) } icon: {
            if #available(macOS 14.0, *) { SidebarIcon(name: icon) } else { sidebarImage(icon) }
        }
    }

    @ViewBuilder private var followRows: some View {
        label("全部动态", icon: "SidebarDynamic").tag(Row.allDynamics)
        ForEach(shownFollows) { item in
            SidebarUserRow(item: item, isSelected: current == .user(item.mid)).tag(Row.user(item.mid))
                .contextMenu {
                    Group {
                        if let room = item.roomID {
                            Button { appState.openLiveRoom(room) } label: { Label("打开直播间", systemImage: MenuIcon.live.symbol) }
                        }
                        Button { appState.openUser(item.mid) } label: { Label("打开主页", systemImage: MenuIcon.user.symbol) }
                    }
                    .labelStyle(.titleAndIcon)
                }
        }
        label(follows.total > 0 ? "查看全部 \(follows.total) 位" : "查看全部", icon: "SidebarFollowing").tag(Row.page(.following))
    }
}

/// 侧栏图标：自己上主题色。交给系统上色会带一层和身后画面混合的效果，窗口被系统拿去做动画时
/// （调度中心、重新打开窗口）取不到身后画面，图标会整个消失几次。
@available(macOS 14.0, *)
private struct SidebarIcon: View {
    let name: String
    /// 选中行铺满主题色时为 `.increased`，图标跟着文字变白。
    @Environment(\.backgroundProminence) private var prominence

    /// 窗口不在前台时和旁边的文字一样变灰（系统侧栏的样子）。
    @Environment(\.controlActiveState) private var activeState

    private var color: Color {
        if prominence == .increased { return .white }
        return activeState == .inactive ? Color(nsColor: .secondaryLabelColor) : .accentColor
    }

    var body: some View { sidebarImage(name).foregroundStyle(color) }
}

@MainActor private func sidebarImage(_ name: String) -> some View {
    Image(name).renderingMode(.template).resizable().scaledToFit().frame(width: 17, height: 17)
}

private struct SidebarUserRow: View {
    let item: SidebarFollows.Item
    let isSelected: Bool

    var body: some View {
        Label {
            HStack(spacing: 5) {
                Text(item.name).fontWeight(.regular).lineLimit(1)
                Spacer(minLength: 4)
                if item.roomID != nil {
                    dot
                    Text("直播中").font(.system(size: 11)).foregroundStyle(isSelected ? .primary : .secondary).fixedSize()
                } else if item.hasUpdate {
                    dot
                }
            }
        } icon: {
            CachedAsyncImage.avatar(url: item.face, pointSize: 20)
                .frame(width: 20, height: 20).clipShape(Circle())
        }
        .help(item.name)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.name + (item.roomID != nil ? "，直播中" : item.hasUpdate ? "，有更新" : ""))
    }

    /// 选中行的底是主题粉，圆点跟着文字颜色走。
    private var dot: some View {
        Circle().fill(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.accentColor)).frame(width: 6, height: 6)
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
