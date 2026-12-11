import SwiftUI

/// 视频页右侧卡片要画在浮动播放器**上面**（收起后滑出来会盖在画面上），
/// 而页面里的视图都在播放器下面，所以这张卡片由 `RootView` 在更高一层画出来。
/// 这里只存"当前视频页的 view model"，卡片自己观察它；不传视图，只传数据对象。
///
/// 为什么不用 SwiftUI 的 preference 把整张卡片的视图传上去：`AnyView` 无法比较是否变化，
/// 每次都算"变了"，而卡片里又会改 `appState`，容易形成反复更新，把播放器位置的计算搅乱
/// （实际现象：画面变黑、卡片顶边错位）。
@MainActor
final class VideoSidePaneCenter: ObservableObject {
    static let shared = VideoSidePaneCenter()
    @Published var model: VideoDetailViewModel?
    private init() {}
}

/// 右侧卡片里的内容：顶部一排标签（评论 / 相关推荐），下面是对应的列表。
/// 外壳（圆角、投影、滑出 / 躲藏）由 `SlidingSideDock` 提供。
struct VideoSidePaneView: View {
    @ObservedObject var model: VideoDetailViewModel
    @EnvironmentObject private var appState: AppState

    private let commentsWidth = Metrics.videoSidePaneWidth

    var body: some View {
        if let detail = model.detail {
            sidePane(detail)
        } else {
            ProgressView("正在加载…")
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func svgIcon(_ name: String, size: CGFloat) -> some View {
        Image(name)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
    }

    private typealias SidePaneTab = AppState.VideoSidePaneTab

    private var sidePaneTab: SidePaneTab { appState.videoSidePaneTab }

    /// 右侧栏只有导航栏那么宽（两个标签一样宽），标签排得紧凑一些。
    private var isSidePaneNarrow: Bool { true }

    /// 右侧栏：顶部一排标签，下面是评论或相关推荐。
    ///
    /// 两块内容都常驻在视图树里，只切换显隐。评论列表带着自己的数据模型，
    /// 切走再切回来如果重建，会重新请求并丢掉滚动位置。
    private func sidePane(_ detail: VideoDetailPayload) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: isSidePaneNarrow ? 14 : 24) {
                sidePaneTabButton(
                    .comments, "IconTabComments", "评论",
                    badge: isSidePaneNarrow ? nil : Formatters.count(detail.stat.reply)
                )
                sidePaneTabButton(.related, "IconTabRelated", "相关推荐", badge: nil)
                Spacer(minLength: 0)
                // 收起到窗口边缘 / 固定在右侧（与直播间卡片同一个按钮、同一种交互）。
                Button {
                    appState.isCommentsCollapsed.toggle()
                } label: {
                    Image(systemName: appState.isCommentsCollapsed ? "pin" : "arrow.right.to.line")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AppTheme.secondaryText)
                        .frame(width: 26, height: 26)
                        .background(AppTheme.hover, in: Circle())
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help(appState.isCommentsCollapsed ? "固定在右侧" : "收起到窗口边缘")
            }
            .padding(.horizontal, isSidePaneNarrow ? 12 : 18)
            .frame(height: 46)

            Divider()

            ZStack {
                CommentsView(subject: .video(aid: detail.aid), paneWidth: commentsWidth, embeddedInCard: true)
                    .opacity(sidePaneTab == .comments ? 1 : 0)
                    .allowsHitTesting(sidePaneTab == .comments)
                    .accessibilityHidden(sidePaneTab != .comments)
                relatedPane
                    .opacity(sidePaneTab == .related ? 1 : 0)
                    .allowsHitTesting(sidePaneTab == .related)
                    .accessibilityHidden(sidePaneTab != .related)
            }
        }
    }

    private func sidePaneTabButton(
        _ tab: SidePaneTab,
        _ icon: String,
        _ title: String,
        badge: String?
    ) -> some View {
        let isSelected = sidePaneTab == tab
        return Button {
            guard !isSelected else { return }
            // 不加动画：栏宽一变，播放器的预留矩形和浮动画面要跟着重排，动画会让它们逐帧抖。
            appState.videoSidePaneTab = tab
        } label: {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    svgIcon(icon, size: isSidePaneNarrow ? 14 : 16)
                    Text(title)
                        .font(.system(size: isSidePaneNarrow ? 13 : 14, weight: isSelected ? .semibold : .medium))
                    if let badge {
                        Text(badge)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                }
                .foregroundStyle(isSelected ? AppTheme.primaryText : AppTheme.secondaryText)
                Spacer(minLength: 0)
                Capsule()
                    .fill(isSelected ? Color.accentColor : Color.clear)
                    .frame(height: 3)
                    .padding(.horizontal, 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .fixedSize(horizontal: true, vertical: false)
    }

    /// 相关推荐：栏宽只有导航栏那么宽（200pt），用"上图下文"的竖卡片。
    @ViewBuilder
    private var relatedPane: some View {
        if model.relatedVideos.isEmpty {
            if model.isLoadingRelatedVideos {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // 旧行为是整块直接消失：用户既不知道失败了、也没法重试，
                // 而这个请求每个视频页只跑一次，一次瞬时失败就永远看不到。
                VStack(spacing: 10) {
                    Text(model.relatedVideosFailed ? "相关推荐加载失败" : "暂无相关推荐")
                        .font(.system(size: 13))
                        .foregroundStyle(AppTheme.secondaryText)
                    if model.relatedVideosFailed {
                        Button {
                            Task { await model.loadRelatedVideos() }
                        } label: {
                            Label("重试", systemImage: "arrow.clockwise")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .buttonStyle(.plain)
                        .pointerCursor()
                        .foregroundStyle(Color.accentColor)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(model.relatedVideos) { video in
                        RelatedVideoCard(video: video)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 12)
            }
        }
    }
}
