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
    }

    private var footer: VideoCollectionFooter {
        if let message = model.errorMessage { return .message(message, retryable: true) }
        if model.isLoading { return .loading }
        if model.rooms.isEmpty { return .message("这个分区现在没有直播", retryable: false) }
        return .none
    }

    private var areaStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(LiveParentArea.all) { area in
                    let selected = model.area == area
                    Button { Task { await model.select(area) } } label: {
                        Text(area.title)
                            .font(.footnote.weight(selected ? .semibold : .regular))
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(selected ? Color("AccentColor") : Color(.secondarySystemFill), in: Capsule())
                            .foregroundStyle(selected ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 14)
        }
        // 分区行到网格：网格第一行自带行间距（20pt），再补 2pt，与其它页面的顶部间距一致。
        .padding(.bottom, 2)
    }
}

/// 热门 + 直播：顶部液态玻璃切换器，两页可跟手左右滑动。
struct PopularLiveScreen: View {
    @ObservedObject var popular: DiscoveryViewModel
    @StateObject private var live = MobileLiveModel.shared
    @Environment(\.openVideo) private var openVideo
    @Environment(\.padSidebarButtonInset) private var sidebarInset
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
                    AnyView(FeedScreen(title: "热门", store: popular, topInset: inset).environment(\.openVideo, openVideo)),
                    AnyView(LiveListScreen(model: live, topInset: inset + 14).environment(\.openVideo, openVideo))
                ],
                selection: $tabIndex, progress: progress
            )
            .ignoresSafeArea()

            TopBlurBar(height: SafeInsets.barTop(height: TabSwitcherView.height) + TabSwitcherView.height + 16)

            if UIDevice.current.userInterfaceIdiom == .pad {
                // iPad（`toolbars.md`）：与侧栏按钮同一中线的工具栏式一行——左标题、右定宽分段。
                ZStack(alignment: .top) {
                    Text("热门")
                        .font(.title2.weight(.bold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, max(16, 12 + sidebarInset))
                        .frame(height: TabSwitcherView.height)
                    TabSwitcher(titles: ["视频", "直播"], progress: progress) { tabIndex = $0 }
                        .frame(width: 200)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.trailing, 16)
                }
                .padding(.top, SafeInsets.barTop(height: TabSwitcherView.height))
            } else {
                TabSwitcher(titles: ["热门", "直播"], progress: progress) { tabIndex = $0 }
                    .padding(.leading, max(14, 12 + sidebarInset))
                    .padding(.trailing, 14)
                    .padding(.top, SafeInsets.barTop(height: TabSwitcherView.height))
            }
        }
        .ignoresSafeArea(edges: .top)
    }
}
