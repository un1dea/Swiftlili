import SwiftUI
import SwiftliliKit

/// 直播列表页。点一个房间进入**独立的直播间页面**（`LiveRoomView`）。
/// 用与视频相同的网格；直播间被映射成一张"视频卡"（时长位置显示「直播」，副信息是人气和分区）。
struct LiveView: View {
    @StateObject private var model = LiveViewModel.shared
    @EnvironmentObject private var appState: AppState

    var body: some View {
        ZStack {
            VideoGrid(
                videos: model.rooms.map(Self.card(for:)),
                header: AnyView(areaPicker),
                onOpen: { video in
                    if let id = Self.roomID(of: video) { AppState.shared.openLiveRoom(id) }
                },
                menu: { video in
                    guard let id = Self.roomID(of: video) else { return [] }
                    return [
                        GridAction(title: "打开直播间") { AppState.shared.openLiveRoom(id) },
                        GridAction(title: "复制直播间链接") {
                            let board = NSPasteboard.general
                            board.clearContents()
                            board.setString("https://live.bilibili.com/\(id)", forType: .string)
                        }
                    ]
                },
                onNearEnd: { Task { await model.loadMore() } },
                restoreKey: "live",
                isLoadingMore: !model.rooms.isEmpty && (model.isLoading || model.hasMore)
            )
            .ignoresSafeArea(.container, edges: .top)
            GridStatus(
                isEmpty: model.rooms.isEmpty, isLoading: model.isLoading, errorMessage: model.errorMessage,
                emptySymbol: "dot.radiowaves.left.and.right", emptyText: "这个分区现在没有直播", headerInset: 44,
                retry: { Task { await model.loadMore() } }
            )
        }
        .background(AppTheme.background)
        .task { await model.loadInitialIfNeeded() }
        .onChange(of: appState.refreshTick) { _ in Task { await model.refresh() } }
    }

    // MARK: 直播间 ⇄ 卡片

    private static func card(for room: LiveRoomSummary) -> Video {
        var video = Video(
            id: "live-\(room.roomID)",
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

    private static func roomID(of video: Video) -> Int64? {
        video.id.hasPrefix("live-") ? Int64(video.id.dropFirst(5)) : nil
    }

    // MARK: 分区

    /// 一级分区切换。选中态用系统强调色；选中底色在各项之间滑动（和个人中心的分段控件同一种弹簧）。
    @Namespace private var areaNS
    private var areaPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(LiveParentArea.all) { area in
                    let isSelected = model.area == area
                    Button { Task { await model.select(area) } } label: {
                        Text(area.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(isSelected ? Color.white : Color.secondary)
                            .padding(.horizontal, 14)
                            .frame(height: 28)
                            .background {
                                if isSelected {
                                    Capsule().fill(Color.accentColor)
                                        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                                        .matchedGeometryEffect(id: "area-pill", in: areaNS)
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(3)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .animation(.interpolatingSpring(stiffness: 420, damping: 30), value: model.area)
            .padding(.horizontal, VideoGridMetrics.horizontalInset)
            .padding(.top, 6)
        }
        .frame(height: 44)
    }
}
