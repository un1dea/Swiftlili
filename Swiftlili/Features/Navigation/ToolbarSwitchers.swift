import SwiftUI
import SwiftliliKit

/// 工具栏里留给页面切换器的宽度，由 `MainWindowController` 按窗口和侧栏宽度更新；切换器放不下时据此收起后面几项。
@MainActor
final class ToolbarSpace: ObservableObject {
    static let shared = ToolbarSpace()
    @Published var switcherWidth: CGFloat = 600
}

/// 榜单的六个栏目。
struct PopularToolbarTabs: View {
    @ObservedObject private var model = PopularHubViewModel.shared
    @ObservedObject private var space = ToolbarSpace.shared

    var body: some View {
        ToolbarSegments(options: PopularHubViewModel.Section.allCases.map { ($0.title, $0) },
                        selection: $model.section, maxWidth: space.switcherWidth)
    }
}

/// 消息分类：有未读时在名字后面带数量。
struct MessagesToolbarTabs: View {
    @ObservedObject private var model = MessageCenterModel.shared
    @ObservedObject private var space = ToolbarSpace.shared

    var body: some View {
        ToolbarSegments(options: MessageKind.allCases.map { kind in
                            let count = model.unread[kind] ?? 0
                            return (count > 0 ? "\(kind.title) \(count)" : kind.title, kind)
                        },
                        selection: $model.kind, maxWidth: space.switcherWidth)
    }
}

/// 直播分区。
struct LiveToolbarTabs: View {
    @ObservedObject private var model = LiveViewModel.shared
    @ObservedObject private var space = ToolbarSpace.shared

    var body: some View {
        ToolbarSegments(options: LiveParentArea.all.map { ($0.title, $0) },
                        selection: Binding(get: { model.area }, set: { select($0) }),
                        maxWidth: space.switcherWidth)
    }

    private func select(_ area: LiveParentArea) {
        Task { await model.select(area) }
    }
}

/// 历史记录的类型过滤。
struct HistoryToolbarTabs: View {
    @ObservedObject private var model = LibraryViewModel.store(for: .history)
    @ObservedObject private var space = ToolbarSpace.shared

    var body: some View {
        ToolbarSegments(options: LibraryViewModel.HistoryFilter.allCases.map { ($0.title, $0) },
                        selection: $model.historyFilter, maxWidth: space.switcherWidth)
    }
}

/// 收藏夹选择：名字长、数量不定，用下拉而不是分段。
struct FavoriteFolderToolbarMenu: View {
    @ObservedObject private var model = LibraryViewModel.store(for: .favorites)

    var body: some View {
        if #available(macOS 26.0, *) {
            HStack(spacing: 4) {
                menu(height: 32)
                manage.padding(.trailing, 2)
            }
        } else {
            HStack(spacing: 8) {
                menu(height: 28).glassSurface(.control, in: .control(height: 28))
                manage.glassSurface(.control, in: .control(height: 32))
            }
        }
    }

    /// 收藏夹本身的管理。默认收藏夹不能改名、删除。
    /// 用按钮弹系统菜单，不用 SwiftUI 的 `Menu`：macOS 12 上它是下拉按钮控件，箭头藏了还占着位置，图标偏左。
    private var manage: some View {
        Button { showManageMenu() } label: {
            Image(systemName: "ellipsis").foregroundStyle(Color.glassPrimary)
                .frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("管理收藏夹")
        .accessibilityLabel("管理收藏夹")
    }

    private func showManageMenu() {
        let model = model
        let current = model.folders.first { $0.id == model.selectedFolderID }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ClosureMenuItem(title: "新建收藏夹…") { FavoriteSheets.edit(nil) { model.selectedFolderID = $0.id } })
        let edit = ClosureMenuItem(title: "编辑当前收藏夹…") { if let current { FavoriteSheets.edit(current) } }
        let delete = ClosureMenuItem(title: "删除当前收藏夹…") {
            if let current { FavoriteSheets.confirmDelete(current) { model.errorMessage = $0 } }
        }
        for item in [edit, delete] {
            item.isEnabled = !(current?.isDefault ?? true)
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    /// 和分段切换器一样：外面的胶囊比里面的高亮四边各多 2pt，悬停底色才是贴着玻璃边的一圈。
    private func menu(height: CGFloat) -> some View {
        FilterMenu(name: "收藏夹", options: model.folders.map { ("\($0.title)（\($0.mediaCount)）", Optional($0.id)) },
                   selection: $model.selectedFolderID, symbol: "folder", showsTrack: false, height: height)
            .padding(2)
    }
}

private struct ToolbarSegments<Value: Hashable>: View {
    let options: [(title: String, value: Value)]
    @Binding var selection: Value
    let maxWidth: CGFloat

    var body: some View {
        // macOS 26+ 的工具栏自己给控件铺玻璃，再铺一层会出现双圈；旧系统才用自己的表面。
        // 表面本身就是轨道：分段控件不再垫灰底，否则会把毛玻璃盖成纯灰。
        if #available(macOS 26.0, *) {
            segments(height: 32)
        } else {
            segments(height: 28).glassSurface(.control, in: .control(height: 32))
        }
    }

    private func segments(height: CGFloat) -> some View {
        FullWidthSegmented(options: options, selection: $selection, height: height, showsTrack: false,
                           fitsContent: true, maxWidth: maxWidth)
    }
}
