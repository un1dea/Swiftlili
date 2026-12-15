import SwiftUI
import SwiftliliKit

/// 网格页面共用的状态层：首次加载转圈、空态、出错（可重试）、翻页时底部小转圈。
/// 不抢占网格的点击（只有按钮可点）。
struct GridStatus: View {
    var isEmpty: Bool
    var isLoading: Bool
    var errorMessage: String?
    var emptySymbol = "tray"
    var emptyText = "这里暂时没有内容"
    /// 首次加载占位的版式。
    var skeleton: Skeleton = .cards
    var headerInset: CGFloat = 0
    var retry: () -> Void

    enum Skeleton { case cards, rows, timeline, users, none }

    var body: some View {
        ZStack {
            if isEmpty {
                if isLoading {
                    switch skeleton {
                    case .cards: VideoGridSkeleton(headerInset: headerInset)
                    case .rows: VideoGridSkeleton(rows: true)
                    case .timeline: TimelineSkeleton()
                    case .users: UserRowsSkeleton()
                    case .none: ProgressView()
                    }
                } else if let errorMessage {
                    message(symbol: "wifi.exclamationmark", title: "加载失败", detail: errorMessage, showsRetry: true)
                } else {
                    message(symbol: emptySymbol, title: emptyText, detail: nil, showsRetry: false)
                }
            }
            // 翻页加载中不在这里转圈：列表末尾会追加骨架卡片（见 `VideoGrid.isLoadingMore`）。
        }
    }

    private func message(symbol: String, title: String, detail: String?, showsRetry: Bool) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            if let detail { Text(detail).font(.callout).foregroundStyle(.secondary) }
            if showsRetry { Button("重试", action: retry).buttonStyle(.borderedProminent) }
        }
        .multilineTextAlignment(.center)
        .padding(30)
    }
}
