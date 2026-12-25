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
        videos = Array(next.prefix(8))
    }
}

/// 首页网格上方的历史快捷入口：和下面网格完全相同的卡片（同一个 `VideoCardView`、同样的列宽），只放一排。
struct ContinueWatchingShelf: View {
    let videos: [Video]
    let pageWidth: CGFloat
    @EnvironmentObject private var appState: AppState

    var body: some View {
        // 和 `VideoGridLayout` 同一套列宽算法。
        let gap = VideoGridMetrics.spacing
        let available = max(pageWidth - VideoGridMetrics.horizontalInset * 2, 1)
        let columns = max(1, Int(((available + gap) / (VideoGridMetrics.minItemWidth + gap)).rounded(.down)))
        let width = max(floor((available - gap * CGFloat(columns - 1)) / CGFloat(columns)), 1)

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
            HStack(spacing: gap) {
                ForEach(videos.prefix(columns)) { video in
                    let room = ShelfCardHost.room
                    ShelfCard(video: video)
                        // 宿主视图比卡片大一圈，悬停放大和投影画在里面，不依赖系统是否裁切；负边距让版面不变。
                        .frame(width: width + room.left + room.right,
                               height: ceil(width * 9 / 16) + VideoGridMetrics.textBlockHeight + room.top + room.bottom)
                        .padding(EdgeInsets(top: -room.top, leading: -room.left, bottom: -room.bottom, trailing: -room.right))
                }
            }
            Divider().padding(.top, 2)
            title("为你推荐").padding(.top, 4)
        }
        .padding(.horizontal, VideoGridMetrics.horizontalInset)
        .padding(.top, VideoGridMetrics.topInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: 17, weight: .bold)).accessibilityAddTraits(.isHeader)
    }
}

private struct ShelfCard: NSViewRepresentable {
    let video: Video
    func makeNSView(context: Context) -> ShelfCardHost { ShelfCardHost() }
    func updateNSView(_ view: ShelfCardHost, context: Context) { view.show(video) }
}

/// 给网格卡片补上点击、悬停和右键菜单（网格里这些由 `NSCollectionView` 统一处理）。
private final class ShelfCardHost: NSView {
    /// 卡片四周给悬停效果留的空间。上方不超过标题行与卡片的间距，免得盖住「全部历史」。
    static let room = NSEdgeInsets(top: 12, left: 20, bottom: 36, right: 20)
    private let card = VideoCardView()
    private var cardFrame: NSRect {
        let room = Self.room
        return NSRect(x: room.left, y: room.bottom,
                      width: max(bounds.width - room.left - room.right, 0), height: max(bounds.height - room.top - room.bottom, 0))
    }
    private var tracking: NSTrackingArea?
    private var video: Video?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(card)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ video: Video) {
        guard video != self.video else { return }
        self.video = video
        card.configure(with: video)
    }

    override func layout() {
        super.layout()
        layer?.masksToBounds = false
        card.frame = cardFrame
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: cardFrame, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
        updateTrackingAreas()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { cardFrame.contains(convert(point, from: superview)) ? self : nil }
    // 移动时持续设置手型（和网格一致）：只在进入时设一次，会被系统改回箭头。
    override func mouseMoved(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseEntered(with event: NSEvent) {
        NSCursor.pointingHand.set()
        let settings = SettingsStore.shared
        card.setHovered(!settings.disableCardHover && !settings.reduceAnimations && !settings.lowPowerMode)
    }
    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
        card.setHovered(false)
    }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if cardFrame.contains(convert(event.locationInWindow, from: nil)) { open() }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        for (title, action) in [("打开", #selector(open)), ("打开 UP 主主页", #selector(openOwner))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        return menu
    }

    @objc private func open() { if let video { AppState.shared.open(video) } }
    @objc private func openOwner() { if let owner = video?.ownerID { AppState.shared.openUser(owner) } }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { video.map { "\($0.title)，\($0.creator)" } }
    override func accessibilityPerformPress() -> Bool { open(); return true }
}
