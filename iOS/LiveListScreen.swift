import SwiftUI
import SwiftliliKit

/// 直播列表（按一级分区浏览，按人气排序）。数据逻辑与 macOS 版一致。
@MainActor
final class MobileLiveModel: ObservableObject {
    static let shared = MobileLiveModel()
    @Published private(set) var rooms: [LiveRoomSummary] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var area = LiveParentArea.all[0]
    private var page = 0
    private var hasMore = true

    func loadInitialIfNeeded() async {
        guard rooms.isEmpty, !isLoading else { return }
        await loadMore()
    }

    func select(_ area: LiveParentArea) async {
        guard area != self.area else { return }
        self.area = area
        await reset()
    }

    func refresh() async { await reset() }

    private func reset() async {
        rooms = []; page = 0; hasMore = true; errorMessage = nil
        await loadMore()
    }

    func loadMoreIfNeeded(current room: LiveRoomSummary) async {
        guard room.id == rooms.last?.id else { return }
        await loadMore()
    }

    func loadMore() async {
        guard !isLoading, hasMore else { return }
        isLoading = true; errorMessage = nil
        defer { isLoading = false }
        let requested = area
        do {
            let next = page + 1
            let response = try await APIClient.shared.send(LiveRoomListEndpoint(parentAreaID: requested.id, page: next))
            guard requested == area else { return }
            guard response.code == 0, let items = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            page = next
            var known = Set(rooms.map(\.id))
            rooms.append(contentsOf: items.filter { known.insert($0.id).inserted })
            hasMore = !items.isEmpty
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 直播间 → 视频卡（时长位置显示「直播」，副信息是人气和分区）。
    static func card(for room: LiveRoomSummary) -> Video {
        var video = Video(
            id: "live:\(room.roomID)",
            title: room.title.isEmpty ? "（无标题）" : room.title,
            creator: room.anchorName,
            views: "\(Formatters.count(room.online))人气",
            published: room.areaName,
            duration: "直播",
            thumbnailURL: room.coverURL,
            ownerID: room.uid)
        video.liveRoomID = room.roomID
        return video
    }
}

struct LiveListScreen: View {
    @ObservedObject var model: MobileLiveModel
    let topInset: CGFloat

    @Environment(\.openVideo) private var openVideo

    var body: some View {
        VideoCollection(
            videos: model.rooms.map(MobileLiveModel.card(for:)),
            topInset: topInset,
            header: AnyView(areaStrip),
            footer: footer,
            onNearEnd: { video in
                if let room = model.rooms.first(where: { $0.roomID == video.liveRoomID }) {
                    Task { await model.loadMoreIfNeeded(current: room) }
                }
            },
            onSelect: { openVideo($0) },
            onRetry: { Task { await model.refresh() } },
            onRefresh: { await model.refresh() }
        )
        .ignoresSafeArea()
        .task { await model.loadInitialIfNeeded() }
        .onSectionChange { if $0 { Task { await model.loadInitialIfNeeded() } } }
    }

    private var footer: VideoCollectionFooter {
        if let message = model.errorMessage { return .message(message, retryable: true) }
        if model.isLoading { return .loading }
        if model.rooms.isEmpty { return .message("这个分区现在没有直播", retryable: false) }
        return .none
    }

    private var areaStrip: some View {
        ChipStrip(items: LiveParentArea.all.map { ($0.title, $0) }, selection: model.area) { area in
            Task { await model.select(area) }
        }
        // 分区行到网格：网格第一行自带行间距（20pt），标签条自己的下边距已经够了。
        .padding(.bottom, -4)
    }
}

/// 榜单 + 直播：顶部液态玻璃切换器，两页可跟手左右滑动。
struct PopularLiveScreen: View {
    @StateObject private var live = MobileLiveModel.shared
    @Environment(\.openVideo) private var openVideo
    @Environment(\.openBangumi) private var openBangumi
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var tabIndex: Int = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-debugLiveTab") ? 1 : 0
        #else
        0
        #endif
    }()
    @StateObject private var progress = PagerProgress()

    var body: some View {
        let inset = SafeInsets.top + 46
        ZStack(alignment: .top) {
            PagerRepresentable(
                pages: [
                    AnyView(ChartScreen(switcherBottom: SafeInsets.barBottom(height: TabSwitcherView.height), categoryInHeader: isWide)
                        .environment(\.openVideo, openVideo).environment(\.openBangumi, openBangumi)),
                    AnyView(LiveListScreen(model: live, topInset: inset + 2).environment(\.openVideo, openVideo))
                ],
                selection: $tabIndex, progress: progress
            )
            .ignoresSafeArea()

            if isWide {
                // 宽屏（iPad、Duo 展开；`toolbars.md`）：与其它页面的顶栏同一条水平中线的工具栏式一行——左标题、右分段。
                ZStack(alignment: .top) {
                    Text("榜单")
                        .font(.title2.weight(.bold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 16)
                        .frame(height: TabSwitcherView.height)
                    TabSwitcher(titles: ["榜单", "直播"], progress: progress) { tabIndex = $0 }
                        .fixedSize()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.trailing, 16)
                }
                .padding(.top, SafeInsets.barTop(height: TabSwitcherView.height))
            } else {
                // 手机：两个大号文字标题就是切换器，右侧放当前栏目的菜单。
                HStack(spacing: 16) {
                    pageTitle("榜单", 0)
                    pageTitle("直播", 1)
                    Spacer(minLength: 0)
                    if tabIndex == 0 { RankCategoryMenu(onlyOnRank: true) }
                }
                .frame(height: TabSwitcherView.height)
                .padding(.horizontal, 16)
                .padding(.top, SafeInsets.barTop(height: TabSwitcherView.height))
            }
        }
        .ignoresSafeArea(edges: .top)
    }

    private var isWide: Bool { UIDevice.current.userInterfaceIdiom == .pad || sizeClass == .regular }

    private func pageTitle(_ title: String, _ index: Int) -> some View {
        Button { tabIndex = index } label: {
            Text(title)
                .font(.title.weight(.bold))
                .foregroundStyle(tabIndex == index ? Color.primary : Color(.tertiaryLabel))
                .animation(.easeOut(duration: 0.2), value: tabIndex)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(tabIndex == index ? [.isHeader, .isSelected] : [])
    }
}
