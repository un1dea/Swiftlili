import SwiftUI
import SwiftliliKit

/// 首页「继续观看」：历史记录第一页里没看完的视频。
@MainActor
final class HomeHistory: ObservableObject {
    @Published private(set) var videos: [Video] = []

    func load(loggedIn: Bool) async {
        guard loggedIn else { videos = []; return }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-debugFakeUser") {   // DBGFAKE
            videos = (0..<5).map {
                var v = Video(id: "BVshelf\($0)", title: "调试继续观看 \($0) 一二三四五六", creator: "UP主", views: "看到 02:15", published: "1小时前", duration: "10:00", thumbnailURL: nil, ownerID: nil)
                v.watchedFraction = 0.2 + Double($0) * 0.15
                return v
            }
            return
        }
        #endif
        await HistoryReports.settle()
        guard let resp = try? await APIClient.shared.send(HistoryEndpoint()), resp.code == 0, let data = resp.data else { return }
        var seen = Set<String>()
        videos = Array(await HistoryReports.resolvingEpisodes(data.list).compactMap { item -> Video? in
            guard item.history.business != "live", let bvid = item.history.bvid, !bvid.isEmpty, seen.insert(bvid).inserted else { return nil }
            let progress = HistoryReports.progress(bvid: bvid, server: item.progress, duration: item.duration, viewAt: item.viewAt)
            // 只留看到一半的：没开始、基本看完的都不算。
            guard progress > 0, item.duration > 0, Double(progress) / Double(item.duration) < 0.95 else { return nil }
            let raw = item.cover.hasPrefix("//") ? "https:" + item.cover : item.cover.replacingOccurrences(of: "http://", with: "https://")
            var video = Video(id: bvid, title: item.title, creator: item.authorName, views: "看到 \(Formatters.duration(progress))",
                              published: Formatters.relativeDate(item.viewAt), duration: Formatters.duration(item.duration),
                              thumbnailURL: URL(string: raw), ownerID: item.authorMid)
            video.resumeSeconds = progress
            video.watchedFraction = Double(progress) / Double(item.duration)
            return video
        }.prefix(10))
    }
}

/// 首页分区标题，右侧可带「全部」。
struct HomeSectionTitle: View {
    let title: String
    var action: (() -> Void)?

    var body: some View {
        HStack {
            Text(title).font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
            Spacer()
            if let action {
                Button(action: action) {
                    HStack(spacing: 3) {
                        Text("全部")
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}
