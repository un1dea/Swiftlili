import SwiftUI
import SwiftliliKit

/// 右侧栏的内容。窗口的第三个分栏项（见 `MainWindowController`），不是悬浮的卡片：
/// 可以拖分隔线调宽、可以折叠（工具栏按钮 / ⌥⌘I），宽度会记住。
/// 视频页：评论 / 相关推荐 / 选集（分P、合集）。直播间：直播消息。
struct InspectorRoot: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var center = VideoSidePaneCenter.shared

    var body: some View {
        Group {
            if appState.selection == .liveRoom {
                LiveInspector()
            } else if let model = center.model {
                // 视频在小窗里播时也留着（此时右侧栏是收起的）：回来不用重建评论，滚动位置也还在。
                VideoInspector(model: model)
            } else if appState.selection == .video {
                CommentsSkeleton().padding(.top, 44)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 页面把当前视频的 view model 放在这里，右侧栏观察它。
/// 只传数据对象，不传视图（`AnyView` 无法比较是否变化，每次都算"变了"）。
@MainActor
final class VideoSidePaneCenter: ObservableObject {
    static let shared = VideoSidePaneCenter()
    @Published var model: VideoDetailViewModel? {
        didSet { if let playlist = model?.playlist { lastPlaylist = playlist } }
    }
    /// 旧页面先消失、新页面后出现时 `model` 会短暂为 nil，队列单独留一份。
    var lastPlaylist: PlaybackPlaylist?
    private init() {}
}

// MARK: - 视频

private struct VideoInspector: View {
    @ObservedObject var model: VideoDetailViewModel
    @EnvironmentObject private var appState: AppState

    private typealias Tab = AppState.VideoSidePaneTab

    private var isBangumi: Bool { model.seasonID != nil }
    private var hasEpisodes: Bool { model.playlist?.isPresentable == true }

    /// 当前要显示的标签。有选集时优先选集（除非在这套选集里手动切走过）；否则用记住的评论 / 相关推荐。
    private var tab: Tab {
        if let key = episodesKey {
            if let choice = appState.episodePaneChoice, choice.key == key { return available(choice.tab) }
            return .episodes
        }
        return available(appState.videoSidePaneTab == .episodes ? .comments : appState.videoSidePaneTab)
    }

    private var episodesKey: String? {
        guard hasEpisodes, let playlist = model.playlist else { return nil }
        return "\(playlist.panelTitle)|\(playlist.entries.first?.bvid ?? "")"
    }

    private func available(_ tab: Tab) -> Tab { tab == .related && isBangumi ? .comments : tab }

    private func select(_ tab: Tab) {
        if let key = episodesKey { appState.episodePaneChoice = (key, tab) }
        if tab != .episodes { appState.videoSidePaneTab = tab }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            // 三块内容都常驻在视图树里，只切换显隐：评论带着自己的数据和滚动位置，
            // 切走再切回来如果重建，会重新请求并丢掉位置。
            ZStack {
                comments.paneVisibility(tab == .comments)
                related.paneVisibility(tab == .related)
                if hasEpisodes, let playlist = model.playlist {
                    EpisodesList(model: model, playlist: playlist).paneVisibility(tab == .episodes)
                }
            }
        }
        .background(.clear)
    }

    private var header: some View {
        var options: [(title: String, value: Tab)] = [(commentsTitle, .comments)]
        if !isBangumi { options.append(("相关推荐", .related)) }
        if hasEpisodes { options.append(("选集", .episodes)) }
        // 撑满宽度，左右边距与下面的内容（评论 14pt）对齐。
        return FullWidthSegmented(options: options, selection: Binding(
            get: { tab }, set: { select($0) }
        ))
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .accessibilityLabel("右侧栏内容")
    }

    private var commentsTitle: String {
        guard let reply = model.detail?.stat.reply, reply > 0 else { return "评论" }
        return "评论 \(Formatters.count(reply))"
    }

    @ViewBuilder private var comments: some View {
        if let detail = model.detail {
            CommentsView(subject: .video(aid: detail.aid), model: model.comments, ownerMID: detail.owner.mid)
                .id(detail.aid)
        } else if model.errorMessage != nil {
            // 视频没打开，不会再有评论，别一直停在骨架屏。
            Text("视频无法打开，暂无评论").font(.system(size: 13)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            CommentsSkeleton()
        }
    }

    private var related: some View {
        ZStack {
            VideoGrid(style: .rows, videos: model.relatedVideos)
            GridStatus(
                isEmpty: model.relatedVideos.isEmpty,
                isLoading: model.isLoadingRelatedVideos,
                errorMessage: model.relatedVideosFailed ? "相关推荐加载失败" : nil,
                emptySymbol: "rectangle.stack",
                emptyText: "暂无相关推荐",
                skeleton: .rows,
                retry: { Task { await model.loadRelatedVideos() } }
            )
        }
    }
}

private extension View {
    /// 切换标签时只改显隐与可交互性，视图本身保留。
    func paneVisibility(_ visible: Bool) -> some View {
        opacity(visible ? 1 : 0)
            // 只变透明的话，评论里可选中文字的"工"字光标仍会盖在选集列表上；移出可见区域。
            .offset(x: visible ? 0 : 10_000)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
    }
}

// MARK: - 选集（分P / 合集）

private struct EpisodesList: View {
    @ObservedObject var model: VideoDetailViewModel
    let playlist: PlaybackPlaylist
    @EnvironmentObject private var appState: AppState

    private var currentIndex: Int {
        guard let cid = model.currentPartCID,
              let index = playlist.position(ofBVID: model.bvid, cid: cid) else { return 1 }
        return index + 1
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(playlist.panelTitle).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 8)
                Text("第 \(currentIndex) / \(playlist.count) 集").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            Divider()
            RowList<EpisodeRowView>(
                items: playlist.entries.map {
                    EpisodeRow(entry: $0, isCurrent: $0.bvid == model.bvid && $0.cid == model.currentPartCID)
                },
                // 打开时把正在播的那一集滚到中间。
                initialID: playlist.entries.first { $0.bvid == model.bvid && $0.cid == model.currentPartCID }?.id,
                onSelect: { row in
                    guard !row.isCurrent else { return }
                    // 用户主动点某一集：算一次明确的跳转，记进导航历史（与自动连播不同）。
                    appState.openVideo(row.entry.bvid, cid: row.entry.cid, continuesPlayback: true)
                })
        }
    }
}

// MARK: - 直播间

private struct LiveInspector: View {
    @ObservedObject private var center = LiveChatCenter.shared
    var body: some View {
        LiveChatCard(chat: center.chat)
    }
}
