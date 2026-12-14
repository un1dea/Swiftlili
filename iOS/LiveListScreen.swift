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

    var body: some View {
        ScrollView {
            Color.clear.frame(height: topInset)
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
            // 与全局规则一致：上一层悬浮控件到这一行 10pt，这一行到网格 10pt（网格自带 8pt，再补 2pt）。
            .padding(.top, 8).padding(.bottom, -6)
            VideoGridView(videos: model.rooms.map(MobileLiveModel.card(for:))) { video in
                if let room = model.rooms.first(where: { $0.roomID == video.liveRoomID }) {
                    Task { await model.loadMoreIfNeeded(current: room) }
                }
            }
            if let message = model.errorMessage {
                VStack(spacing: 8) {
                    Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("重试") { Task { await model.refresh() } }.buttonStyle(.bordered)
                }.padding()
            } else if model.isLoading {
                ProgressView().padding()
            } else if model.rooms.isEmpty {
                Text("这个分区现在没有直播").font(.callout).foregroundStyle(.secondary).padding(40)
            }
            Color.clear.frame(height: UIDevice.current.userInterfaceIdiom == .phone ? 84 : 20)
        }
        .shieldedRefreshable { await model.refresh() }
        .task { await model.loadInitialIfNeeded() }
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
        let inset = SafeInsets.top + 38
        ZStack(alignment: .top) {
            PagerRepresentable(
                pages: [
                    AnyView(FeedScreen(title: "热门", store: popular, topInset: inset).environment(\.openVideo, openVideo)),
                    AnyView(LiveListScreen(model: live, topInset: inset).environment(\.openVideo, openVideo))
                ],
                selection: $tabIndex, progress: progress
            )
            .ignoresSafeArea()

            TopScrim(height: SafeInsets.top + 64)

            TabSwitcher(titles: ["热门", "直播"], progress: progress) { tabIndex = $0 }
                .padding(.leading, max(14, 12 + sidebarInset))
                .padding(.trailing, 14)
                .padding(.top, 8 + SafeInsets.top)
        }
        .ignoresSafeArea(edges: .top)
    }
}
