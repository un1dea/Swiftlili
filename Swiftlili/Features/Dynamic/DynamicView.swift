import SwiftUI
import AppKit

/// 「动态」页：我关注的 UP 主的时间线。
///
/// 内容放在一条固定最大宽度（680pt）的阅读列里居中，窗口再宽，行也不会拉到一眼读不完；
/// 窗口标题已经是"动态"，页面里不再重复标题，刷新在工具栏和 ⌘R。
struct DynamicView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = DynamicViewModel()
    @State private var commentTarget: DynamicItem?

    private let columnWidth: CGFloat = 680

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
            guard appState.user != nil else { return }
            await model.load()
        }
        .onChange(of: appState.refreshTick) { _ in Task { await model.load() } }
        .sheet(item: $commentTarget) { item in
            DynamicCommentsSheet(item: item)
        }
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

    private var timeline: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                    DynamicCard(
                        item: item,
                        isLiked: model.isLiked(item),
                        likeCount: model.likeCount(item),
                        isWorking: model.workingIDs.contains(item.id),
                        onLike: { Task { await model.toggleLike(item) } },
                        onComment: { commentTarget = item }
                    )
                    .padding(.vertical, 18)
                    .onAppear {
                        guard item.id == model.items.last?.id else { return }
                        Task { await model.loadMoreIfNeeded(current: item) }
                    }
                    if index < model.items.count - 1 { Divider() }
                }
                footer
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .frame(maxWidth: columnWidth)
            .frame(maxWidth: .infinity)
        }
        .overlay { emptyOrLoading }
    }

    @ViewBuilder private var footer: some View {
        if model.isLoading && !model.items.isEmpty {
            ProgressView().controlSize(.small)
                .frame(maxWidth: .infinity).padding(.vertical, 20)
        }
        if let error = model.errorMessage, !model.items.isEmpty {
            Button {
                Task { await model.loadMore() }
            } label: {
                Label("\(error)，点击重试", systemImage: "exclamationmark.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 14)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private var emptyOrLoading: some View {
        if model.items.isEmpty {
            if model.isLoading {
                ProgressView()
            } else if let error = model.errorMessage {
                statusMessage(symbol: "wifi.exclamationmark", title: "加载失败", detail: error) {
                    Button("重试") { Task { await model.load() } }.buttonStyle(.borderedProminent)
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
            Button("扫码登录…") { appState.isShowingLogin = true }.buttonStyle(.borderedProminent)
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
