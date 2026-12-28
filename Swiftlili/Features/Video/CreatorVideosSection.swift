import SwiftUI
import SwiftliliKit

/// 视频页下方：同一位 UP 主的其他投稿（右栏是算法推荐，这里是「TA 还发过什么」）。
/// 请求失败或没有别的投稿时整块不显示。
struct CreatorVideosSection: View {
    @ObservedObject var model: UserViewModel
    let name: String
    let currentBVID: String
    let width: CGFloat
    @EnvironmentObject private var appState: AppState

    /// 首次加载还没结束：先放骨架。
    var isLoading = false
    /// 右键菜单操作的结果提示。
    let onMessage: (String) -> Void

    static let spacing: CGFloat = 16
    static func columnCount(width: CGFloat) -> Int { max(2, min(4, Int((width + spacing) / 236))) }

    var body: some View {
        let columnCount = Self.columnCount(width: width)
        // 排满整行，最多三行。
        let others = model.videos.filter { $0.id != currentBVID }
        let count = min(others.count, columnCount * 3)
        let shown = Array(others.prefix(count >= columnCount ? count - count % columnCount : count))
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("\(name) 的更多视频").font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 12)
                    Button { appState.openUser(model.mid) } label: {
                        HStack(spacing: 3) { Text("查看全部"); Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)) }
                            .font(.system(size: 13)).foregroundStyle(.secondary).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                CreatorVideosGrid(videos: shown, columns: columnCount, width: width, onMessage: onMessage)
                    .frame(width: width, height: CreatorVideosGrid.height(shown, columns: columnCount, width: width))
            }
        } else if isLoading {
            CreatorVideosSkeleton(width: width).skeletonShimmer().allowsHitTesting(false)
        }
    }
}
