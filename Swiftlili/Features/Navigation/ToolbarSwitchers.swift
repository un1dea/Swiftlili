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
            menu(height: 32)
        } else {
            menu(height: 28).glassSurface(.control, in: .capsule)
        }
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
        if #available(macOS 26.0, *) {
            segments(height: 32, showsTrack: false)
        } else {
            segments(height: 28, showsTrack: true).glassSurface(.control, in: .capsule)
        }
    }

    private func segments(height: CGFloat, showsTrack: Bool) -> some View {
        FullWidthSegmented(options: options, selection: $selection, height: height, showsTrack: showsTrack,
                           fitsContent: true, maxWidth: maxWidth)
    }
}
