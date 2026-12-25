import AppKit
import SwiftUI
import SwiftliliKit

/// 「我的粉丝」：自适应多列列表。整行点开 TA 的主页，行尾是回关 / 关系状态。
/// 列表是 `NSCollectionView` + 纯 AppKit 单元格（见 AGENTS.md 的列表规范）。
struct FansView: View {
    @StateObject private var model: FansModel
    @EnvironmentObject private var appState: AppState

    init(mid: Int64) { _model = StateObject(wrappedValue: FansModel(mid: mid)) }

    var body: some View {
        FansList(fans: model.fans, total: model.total, following: model.following, busy: model.busy,
                 open: { appState.openUser($0) },
                 setFollow: { id, on in Task { await model.setFollow(id, on) } },
                 onNearEnd: { Task { await model.loadMore() } })
        .overlay {
            if model.fans.isEmpty {
                if model.isLoading {
                    ProgressView()
                } else if let error = model.error {
                    VStack(spacing: 10) {
                        Text(error).foregroundStyle(.secondary)
                        Button("重试") { Task { await model.loadMore() } }.buttonStyle(.pillProminent)
                    }
                } else {
                    Text("还没有粉丝").foregroundStyle(.secondary)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if !model.fans.isEmpty {
                if model.isLoading { ProgressView().controlSize(.small).padding(10) }
                else if model.error != nil { Button("加载失败，重试") { Task { await model.loadMore() } }.buttonStyle(.pill).padding(10) }
            }
        }
        .task { if model.fans.isEmpty { await model.loadMore() } }
        .alert("提示", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(model.message ?? "") }
    }
}
