import SwiftUI
import AppKit

struct DynamicView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = DynamicViewModel()
    @State private var commentTarget: DynamicItem?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                pageHeader

                ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                    DynamicCard(
                        item: item,
                        isLiked: model.isLiked(item),
                        likeCount: model.likeCount(item),
                        isWorking: model.workingIDs.contains(item.id),
                        onLike: { Task { await model.toggleLike(item) } },
                        onComment: { commentTarget = item },
                        // 转发（发布一条引用原动态的新动态）的接口形状仍未核实到 ——
                        // 试过 7 个候选路径全是 404。宁可明说"待接入"，也不静默失败。
                        onRepost: { model.actionMessage = "转发功能仍在核实接口，暂未接入" }
                    )
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onAppear {
                        guard item.id == model.items.last?.id else { return }
                        Task { await model.loadMoreIfNeeded(current: item) }
                    }
                    if index < model.items.count - 1 {
                        Divider().padding(.leading, 60)
                    }
                }

                if model.isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                }
                if let error = model.errorMessage {
                    Button {
                        Task {
                            if model.items.isEmpty { await model.load() }
                            else { await model.loadMore() }
                        }
                    } label: {
                        Label("\(error)，点击重试", systemImage: "exclamationmark.circle.fill")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.red)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                .pointerCursor()
                }
            }
            .padding(Metrics.pagePadding)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .background(AppTheme.background)
        .task { await model.load() }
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

    private var pageHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("动态")
                    .font(.system(size: 26, weight: .semibold))
                Text("来自你关注的 UP 主")
                    .font(.system(size: 13))
                    .foregroundStyle(AppTheme.secondaryText)
            }
            Spacer()
            Button { Task { await model.load() } } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AppTheme.secondaryText)
                    .frame(width: 34, height: 34)
                    .background(AppTheme.hover, in: Circle())
            }
            .buttonStyle(.plain)
                .pointerCursor()
            .disabled(model.isLoading)
            .help("刷新动态")
        }
        .padding(.bottom, 12)
    }
}
