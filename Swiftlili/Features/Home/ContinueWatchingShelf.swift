import SwiftUI
import SwiftliliKit

/// 首页「继续观看」的数据：历史记录第一页里没看完的视频。
@MainActor
final class ContinueWatching: ObservableObject {
    static let shared = ContinueWatching()
    @Published private(set) var videos: [Video] = []
    private var userID: AnyHashable?

    func load(user: AuthenticatedUser?) async {
        let id = user.map { AnyHashable($0.id) }
        if id != userID { videos = []; userID = id }
        guard user != nil else { return }
        await HistoryReports.settle()
        guard let response = try? await APIClient.shared.send(HistoryEndpoint()), response.code == 0, let data = response.data else { return }
        var seen = Set<String>()
        let next = await HistoryReports.resolvingEpisodes(data.list).compactMap { item -> Video? in
            guard item.history.business != "live", let bvid = item.history.bvid, !bvid.isEmpty, seen.insert(bvid).inserted else { return nil }
            let progress = HistoryReports.progress(bvid: bvid, server: item.progress, duration: item.duration, viewAt: item.viewAt)
            // 只留看到一半的：没开始、基本看完的都不算。
            guard progress > 0, item.duration > 0, Double(progress) / Double(item.duration) < 0.95 else { return nil }
            var video = Video(id: bvid, title: item.title, creator: item.authorName, views: "看到 \(Formatters.duration(progress))",
                              published: Formatters.relativeDate(item.viewAt), duration: Formatters.duration(item.duration),
                              thumbnailURL: URL(string: item.cover.replacingOccurrences(of: "http://", with: "https://")),
                              ownerID: item.authorMid)
            video.resumeSeconds = progress
            video.watchedFraction = Double(progress) / Double(item.duration)
            return video
        }
        guard userID == id else { return }
        videos = Array(next.prefix(13))
    }
}

/// 首页网格上方的「继续观看」：左边一张大卡片（最近看的一部），右边是几行小的；左右边线都落在下面网格的列上。
struct ContinueWatchingShelf: View {
    let videos: [Video]
    let pageWidth: CGFloat
    @EnvironmentObject private var appState: AppState

    private static let rowGap: CGFloat = 14

    var body: some View {
        // 和 `VideoGridLayout` 同一套列宽算法。
        let gap = VideoGridMetrics.spacing
        let available = max(pageWidth - VideoGridMetrics.horizontalInset * 2, 1)
        let columns = max(1, Int(((available + gap) / (VideoGridMetrics.minItemWidth + gap)).rounded(.down)))
        let column = max(floor((available - gap * CGFloat(columns - 1)) / CGFloat(columns)), 1)
        // 三列以上大卡片占两列，两列时占一列。
        let heroWidth = columns > 2 ? column * 2 + gap : column
        let heroHeight = ceil(heroWidth * 9 / 16)
        // 小行铺满大卡片的高度，封面高度在 70 上下。
        let rows = max(1, Int(((heroHeight + Self.rowGap) / (70 + Self.rowGap)).rounded()))
        let rowHeight = floor((heroHeight - Self.rowGap * CGFloat(rows - 1)) / CGFloat(rows))
        let rest = Array(videos.dropFirst())
        // 只放得满的列才分出来；不够一列时，剩下的宽度全给它。
        let lists = columns == 1 ? 0 : max(1, min(max(columns - 2, 1), rest.count / rows))
        let listWidth = floor((available - heroWidth - gap * CGFloat(lists)) / CGFloat(max(lists, 1)))

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                title("继续观看")
                Spacer()
                Button { appState.push(.history) } label: {
                    HStack(spacing: 3) {
                        Text("全部历史")
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            HStack(alignment: .top, spacing: gap) {
                if let first = videos.first {
                    ShelfHero(video: first, size: CGSize(width: heroWidth, height: heroHeight)).id(first.id)
                }
                ForEach(0..<lists, id: \.self) { list in
                    VStack(alignment: .leading, spacing: Self.rowGap) {
                        ForEach(rest.dropFirst(list * rows).prefix(rows)) { ShelfRow(video: $0, width: listWidth, height: rowHeight) }
                    }
                }
            }
            title("为你推荐").padding(.top, 16)
        }
        .padding(.horizontal, VideoGridMetrics.horizontalInset)
        .padding(.top, VideoGridMetrics.topInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: 22, weight: .bold)).accessibilityAddTraits(.isHeader)
    }
}

private extension Video {
    /// 「还剩 18 分钟」。
    var remainingText: String {
        guard let resumeSeconds, let watchedFraction, watchedFraction > 0 else { return views }
        let left = max(Int((Double(resumeSeconds) / watchedFraction).rounded()) - resumeSeconds, 1)
        if left < 60 { return "还剩 \(left) 秒" }
        let minutes = Int((Double(left) / 60).rounded(.up))
        if minutes < 60 { return "还剩 \(minutes) 分钟" }
        return minutes % 60 == 0 ? "还剩 \(minutes / 60) 小时" : "还剩 \(minutes / 60) 小时 \(minutes % 60) 分钟"
    }
}

/// 大卡片：标题、进度和「继续播放」压在封面底部的深色渐变上（渐变取封面主色，和其它封面一致）。整张都可以点。
private struct ShelfHero: View {
    let video: Video
    let size: CGSize
    @State private var luma: ImageLuma?
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var compact: Bool { size.height < 260 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        CachedAsyncImage(url: video.thumbnailURL, maximumPixelSize: 1440, onLuma: { luma = $0 })
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .bottom) {
                // 比列表封面的渐变更深更高：标题压在封面自带的大字上也要看得清。
                let base = Color(nsColor: CoverStyle.scrim(luma).last ?? .black).opacity(1)
                LinearGradient(stops: [.init(color: base.opacity(0), location: 0), .init(color: base.opacity(0.8), location: 0.34),
                                       .init(color: base.opacity(0.96), location: 0.6), .init(color: base, location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: size.height * (compact ? 0.92 : 0.8))
            }
            .overlay(alignment: .bottomLeading) { info }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color(nsColor: CoverStyle.edge), lineWidth: 0.5))
            .background(shape.fill(AppTheme.background)
                .shadow(color: .black.opacity(hovering ? 0.35 : 0.18), radius: hovering ? 18 : 6, y: hovering ? 10 : 2))
            // 和网格卡片一样整张放大；卡片大，比例小一点，长出来的宽度才相近。
            .scaleEffect(hovering ? 1.03 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: hovering)
            .shelfInteraction(video, hovering: $hovering)
            .zIndex(hovering ? 1 : 0)
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(video.title)
                .font(.system(size: compact ? 15 : 20, weight: .bold)).lineLimit(compact ? 1 : 2)
            Text("\(video.creator) · \(video.remainingText)")
                .font(.system(size: compact ? 12 : 13)).lineLimit(1).opacity(0.85)
                .padding(.top, 4)
            HStack(spacing: 6) {
                Image(systemName: "play.fill").font(.system(size: compact ? 10 : 11))
                Text("继续播放")
            }
            .font(.system(size: compact ? 12 : 13, weight: .semibold))
            .foregroundStyle(.black)
            .padding(.horizontal, compact ? 12 : 16).frame(height: compact ? 26 : 32)
            .background(.white, in: Capsule())
            .padding(.top, compact ? 8 : 12)
            ShelfProgress(fraction: video.watchedFraction ?? 0, height: 4).padding(.top, compact ? 10 : 14)
        }
        .foregroundStyle(.white)
        .padding(compact ? 12 : 18)
    }
}

private struct ShelfRow: View {
    let video: Video
    let width: CGFloat
    let height: CGFloat
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            let cover = floor(height * 16 / 9)
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            CachedAsyncImage(url: video.thumbnailURL, maximumPixelSize: 400)
                .frame(width: cover, height: height)
                .overlay(alignment: .bottom) {
                    // 封面底部很亮时细条也看得清。
                    LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom).frame(height: 24)
                }
                .overlay(alignment: .bottom) { ShelfProgress(fraction: video.watchedFraction ?? 0, height: 3).padding(6) }
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color(nsColor: CoverStyle.edge), lineWidth: 0.5))
                .scaleEffect(hovering ? CoverStyle.hoverScale : 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(video.title).font(.system(size: 13, weight: .medium)).lineLimit(2)
                    .foregroundStyle(hovering ? Color.accentColor : Color.primary)
                Text(video.remainingText).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(width: width, height: height)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: hovering)
        .shelfInteraction(video, hovering: $hovering)
    }
}

private struct ShelfProgress: View {
    let fraction: Double
    let height: CGFloat
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.4))
                Capsule().fill(Color(nsColor: CoverStyle.accentTag)).frame(width: max(height, proxy.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: height)
    }
}

private extension View {
    /// 点击、右键菜单、手型和悬停。加在放大效果外面，响应范围不跟着卡片变大。
    func shelfInteraction(_ video: Video, hovering: Binding<Bool>) -> some View {
        overlay(ShelfHitArea(video: video))
            .pointerCursor { inside in
                let settings = SettingsStore.shared
                hovering.wrappedValue = inside && !settings.disableCardHover && !settings.reduceAnimations && !settings.lowPowerMode
            }
    }
}

private struct ShelfHitArea: NSViewRepresentable {
    let video: Video
    func makeNSView(context: Context) -> ShelfHitView { ShelfHitView() }
    func updateNSView(_ view: ShelfHitView, context: Context) { view.video = video }
}

private final class ShelfHitView: NSView {
    var video: Video?

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { open() }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        for (title, icon, action) in [("打开", MenuIcon.open, #selector(open)), ("打开 UP 主主页", .user, #selector(openOwner))] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.setIcon(icon)
        }
        return menu
    }

    @objc private func open() { if let video { AppState.shared.open(video) } }
    @objc private func openOwner() { if let owner = video?.ownerID { AppState.shared.openUser(owner) } }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { video.map { "继续播放 \($0.title)，\($0.creator)，\($0.remainingText)" } }
    override func accessibilityPerformPress() -> Bool { open(); return true }
}
