import SwiftUI
import AppKit
import SwiftliliKit

/// 「动态」页：我关注的 UP 主的时间线。
///
/// 内容放在一条固定最大宽度（680pt）的阅读列里居中，窗口再宽，行也不会拉到一眼读不完；
/// 窗口标题已经是"动态"，页面里不再重复标题，刷新在工具栏和 ⌘R。
struct DynamicView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = DynamicViewModel.shared
    @State private var commentTarget: DynamicItem?
    @State private var repostTarget: DynamicItem?
    @ObservedObject private var reposts = DynamicReposts.shared

    private let columnWidth: CGFloat = 640

    var body: some View {
        Group {
            if appState.user == nil && !appState.isRestoringSession {
                signedOut
            } else {
                timeline
            }
        }
        .background(AppTheme.background)
        .task(id: appState.user?.id) {
            guard let uid = appState.user?.id else { return }
            // 从视频页回来时沿用已有数据（连同滚动位置），换账号或手动刷新才重新拉取。
            if model.loadedUserID != AnyHashable(uid) || model.items.isEmpty { await model.load(); model.loadedUserID = uid }
        }
        .onChange(of: appState.refreshTick) { _ in Task { await model.load() } }
        .sheet(item: $commentTarget) { item in
            DynamicCommentsSheet(item: item)
        }
        .sheet(item: $repostTarget) { item in DynamicRepostSheet(item: item) }
        .alert("提示", isPresented: Binding(
            get: { model.actionMessage != nil },
            set: { if !$0 { model.actionMessage = nil } }
        )) {
            Button("好", role: .cancel) { model.actionMessage = nil }
        } message: {
            Text(model.actionMessage ?? "")
        }
    }

    // MARK: 时间线

    /// 没有页头，但工具栏的底和选中某位 UP 主时一样只铺在右栏，不盖到左边的列表上面。
    private var timeline: some View {
        PinnedHeaderPage(topPadding: 0, bottomPadding: 0) {
            Color.clear.frame(height: 0)
        } content: { _, toolbarHeight, onScrolled in
            timelineContent(toolbarHeight, onScrolled)
        }
    }

    private func timelineContent(_ toolbarHeight: CGFloat, _ onScrolled: @escaping (Bool) -> Void) -> some View {
        ZStack {
            TimelineList(
                items: model.items,
                columnWidth: columnWidth,
                signature: { [model, reposts] item in
                    var h = Hasher()
                    h.combine(model.isLiked(item)); h.combine(model.likeCount(item))
                    h.combine(model.workingIDs.contains(item.id)); h.combine(reposts.count(item))
                    return h.finalize()
                },
                content: { [model, reposts] item in
                    AnyView(DynamicCard(
                        item: item,
                        isLiked: model.isLiked(item),
                        likeCount: model.likeCount(item),
                        isWorking: model.workingIDs.contains(item.id),
                        onLike: { Task { await model.toggleLike(item) } },
                        onComment: { commentTarget = item },
                        onForward: { repostTarget = item },
                        forwardCount: reposts.count(item)
                    ))
                },
                onNearEnd: { Task { await model.loadMore() } },
                restoreKey: "dynamic",
                isLoadingMore: !model.items.isEmpty && (model.isLoading || model.hasMore),
                onScrolled: onScrolled
            )
            emptyOrLoading.padding(.top, toolbarHeight)
            VStack { Spacer(); footer }.allowsHitTesting(model.errorMessage != nil && !model.items.isEmpty)
        }
    }

    @ViewBuilder private var footer: some View {
        if let error = model.errorMessage, !model.items.isEmpty {
            Button { Task { await model.loadMore() } } label: {
                Label("\(error)，点击重试", systemImage: "exclamationmark.circle")
                    .font(.system(size: 12))
                    .padding(.horizontal, 12).padding(.vertical, 8)
            }
            .buttonStyle(.plain)
            .glassSurface(.panel, in: .capsule)
            .padding(12)
        }
    }

    @ViewBuilder private var emptyOrLoading: some View {
        if model.items.isEmpty {
            if model.isLoading {
                TimelineSkeleton(columnWidth: columnWidth)
            } else if let error = model.errorMessage {
                statusMessage(symbol: "wifi.exclamationmark", title: "加载失败", detail: error) {
                    Button("重试") { Task { await model.load() } }.buttonStyle(.pillProminent)
                }
            } else {
                statusMessage(symbol: "bolt.horizontal", title: "还没有动态",
                              detail: "你关注的 UP 主发布动态后会出现在这里。") { EmptyView() }
            }
        }
    }

    // MARK: 未登录

    private var signedOut: some View {
        statusMessage(symbol: "person.crop.circle.badge.questionmark", title: "登录后查看动态",
                      detail: "这里显示你关注的 UP 主发布的动态。") {
            Button("扫码登录…") { appState.isShowingLogin = true }.buttonStyle(.pillProminent)
        }
    }

    private func statusMessage<Actions: View>(symbol: String, title: String, detail: String,
                                              @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary)
            actions().padding(.top, 4)
        }
        .multilineTextAlignment(.center)
        .padding(30)
    }
}
