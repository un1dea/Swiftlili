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

    private let spacing: CGFloat = 16

    var body: some View {
        let columnCount = max(2, min(4, Int((width + spacing) / 236)))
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
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: columnCount),
                          alignment: .leading, spacing: 18) {
                    ForEach(shown) { card($0, width: (width - spacing * CGFloat(columnCount - 1)) / CGFloat(columnCount)) }
                }
            }
        }
    }

    private func card(_ video: Video, width: CGFloat) -> some View {
        Button { appState.openVideo(video.id) } label: {
            VStack(alignment: .leading, spacing: 6) {
                CachedAsyncImage(url: video.thumbnailURL.flatMap { URL(string: $0.absoluteString + "@480w_270h_1c.webp") },
                                 maximumPixelSize: 480)
                    .frame(width: width, height: width * 9 / 16)
                    .clipped()
                    .overlay(alignment: .bottomTrailing) {
                        Text(video.duration).font(.system(size: 11, weight: .medium).monospacedDigit())
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                            .foregroundStyle(.white).padding(6)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(video.title).font(.system(size: 13)).lineLimit(2).multilineTextAlignment(.leading)
                Text("\(video.views) · \(video.published)").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(video.title)
    }
}
