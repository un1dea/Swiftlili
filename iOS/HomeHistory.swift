import SwiftUI
import SwiftliliKit

/// 首页顶部和自己有关的内容：正在直播的关注，和历史记录第一页里没看完的视频。
@MainActor
final class HomeHistory: ObservableObject {
    @Published private(set) var videos: [Video] = []

    @Published private(set) var lives: [FollowPortalPayload.Live] = []

    func load(loggedIn: Bool) async {
        guard loggedIn else { videos = []; lives = []; return }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-debugFakeUser") {   // DBGFAKE
            videos = (0..<5).map {
                var v = Video(id: "BVshelf\($0)", title: "调试继续观看 \($0) 一二三四五六", creator: "UP主", views: "看到 02:15", published: "1小时前", duration: "10:00", thumbnailURL: nil, ownerID: nil)
                v.watchedFraction = 0.2 + Double($0) * 0.15
                return v
            }
            lives = (0..<6).compactMap {
                let json = #"{"mid":\#($0 + 1),"uname":"调试主播 \#($0)","face":"","room_id":\#($0 + 100)}"#
                return try? JSONDecoder().decode(FollowPortalPayload.Live.self, from: Data(json.utf8))
            }
            return
        }
        #endif
        await loadLives()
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

    /// 请求失败时保留上一次的结果。
    private func loadLives() async {
        guard let resp = try? await APIClient.shared.send(FollowPortalEndpoint()), resp.code == 0, let data = resp.data else { return }
        lives = data.lives
    }
}

/// 「正在直播」：关注的人里开播的那几位，点头像进直播间。没人开播时整排不出现。
struct HomeLiveStrip: View {
    let lives: [FollowPortalPayload.Live]
    let onSelect: (FollowPortalPayload.Live) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HomeSectionTitle(title: "正在直播").padding(.horizontal, VideoGridMetrics.margin)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(lives, id: \.mid) { live in
                        Button { onSelect(live) } label: { avatar(live) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(live.uname)，正在直播")
                    }
                }
                .padding(.horizontal, VideoGridMetrics.margin)
                .frame(height: 82)
            }
        }
        .padding(.top, 16)
    }

    private func avatar(_ live: FollowPortalPayload.Live) -> some View {
        let url = URL(string: live.face.replacingOccurrences(of: "http://", with: "https://") + "@120w_120h_1c.webp")
        return VStack(spacing: 6) {
            CachedImage(url: live.face.isEmpty ? nil : url, shimmers: true)
                .frame(width: 54, height: 54)
                .clipShape(Circle())
                .padding(3)
                .overlay(Circle().strokeBorder(Color("AccentColor"), lineWidth: 2))
            Text(live.uname).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: 64)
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
