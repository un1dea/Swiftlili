import SwiftUI
import SwiftliliKit

struct DetailRoot: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var controller = PlaybackController.shared

    /// 离开视频页 / 直播间后，正在播放的内容缩成右下角的小窗继续播。
    private var showsMiniPlayer: Bool {
        controller.bvid != nil
            && appState.selection != .video && appState.selection != .liveRoom
            && !controller.isVideoFullscreen
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            destinationContent
            if showsMiniPlayer {
                MiniPlayerView().padding(16)
            }
            if controller.isVideoFullscreen {
                // 全屏：播放器铺满整个内容区（侧栏、右侧栏、工具栏由 `MainWindowController` 收起）。
                PlayerStage(controller: controller, isMini: false)
                    .background(Color.black)
                    .ignoresSafeArea()
                    .zIndex(10)
            }
        }
        .background(AppTheme.background)
        .installsPlayerKeyMonitor()
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { notification in
            controller.nativeFullscreenDidExit(notification.object as? NSWindow)
        }
    }

    private var destinationContent: some View {
        destinationView
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // 统一给内容区铺底色。首页 / 热门 / 动态自己带了 `AppTheme.background`，
            // 稍后再看 / 收藏 / 历史 / 关注 / 视频页没带，侧边栏收起时
            // 就会在内容区左缘露出一条没有背景的窄边。
            .background(AppTheme.background)
            .contentShape(Rectangle())
            .overlay(alignment: .top) {
                // 番剧页自己固定页头，渐隐会把页头冲淡。
                if appState.selection != .bangumi { ToolbarFade(page: "\(appState.selection)-\(appState.videoPresentationID)") }
            }
            .simultaneousGesture(TapGesture().onEnded {
                resignTextInputIfClickWasOutside()
            })
    }

    private func resignTextInputIfClickWasOutside() {
        guard let window = NSApp.keyWindow,
              let event = NSApp.currentEvent,
              event.window === window,
              let contentView = window.contentView else { return }

        // SwiftUI's gesture hosting view can sit above an NSViewRepresentable
        // during hit testing. Check the active field's actual AppKit bounds
        // first, otherwise a click inside the editor would immediately clear
        // the first responder again.
        if let textView = window.firstResponder as? NSTextView {
            if let scrollView = textView.enclosingScrollView {
                let point = scrollView.convert(event.locationInWindow, from: nil)
                if scrollView.bounds.contains(point) { return }
            }
            if let textField = textView.delegate as? NSTextField {
                let point = textField.convert(event.locationInWindow, from: nil)
                if textField.bounds.contains(point) { return }
            }
            let point = textView.convert(event.locationInWindow, from: nil)
            if textView.bounds.contains(point) { return }
        }

        let location = contentView.convert(event.locationInWindow, from: nil)
        var hitView: NSView? = contentView.hitTest(location)
        while let view = hitView {
            if view is NSTextView || view is NSTextField || view is NSSearchField {
                return
            }
            hitView = view.superview
        }
        window.makeFirstResponder(nil)
    }

    @ViewBuilder private var destinationView: some View {
        switch appState.selection {
        case .home: HomeView()
        case .popular: HomeView(mode: .popular, title: "热门")
        case .search: SearchView()
        case .video:
            if let bvid = appState.selectedBVID {
                VideoDetailView(
                    bvid: bvid,
                    initialCID: appState.selectedCID,
                    initialContinuesPlayback: appState.videoContinuesPlayback,
                    initialResumeSeconds: appState.selectedResumeSeconds,
                    seasonID: appState.selectedSeasonID
                )
                // `.id` 必须同时带上分P cid：同一个稿件换分P 时 `videoPresentationID` 会 +1，
                // 但把它单独当身份会让"同一视频重复进入"与"换分P"无法区分，模型不会重建。
                .id("p\(appState.videoPresentationID)-\(appState.selectedCID.map(String.init) ?? "x")")
            }
            else { PlaceholderFeatureView(destination: .video) }
        case .user:
            if let mid = appState.selectedUserMID { UserView(mid: mid) }
            else { PlaceholderFeatureView(destination: .user) }
        case .profile: ProfileView()
        case .history: LibraryView(mode: .history, title: "历史记录")
        case .watchLater: LibraryView(mode: .watchLater, title: "稍后再看")
        case .favorites: LibraryView(mode: .favorites, title: "收藏")
        case .following:
            if let mid = appState.user?.id { FollowingsView(mid: mid) }
            else { PlaceholderFeatureView(destination: .following) }
        // 「动态」已并入「关注」页：旧入口一律落到关注页。
        case .dynamic:
            if let mid = appState.user?.id { FollowingsView(mid: mid) }
            else { PlaceholderFeatureView(destination: .following) }
        case .fans:
            if let mid = appState.user?.id { FansView(mid: mid).id(mid) }
            else { PlaceholderFeatureView(destination: .fans) }
        case .live: LiveView()
        case .bangumi: BangumiView()
        case .bangumiDetail:
            if let id = appState.selectedBangumiSeasonID { BangumiDetailView(seasonID: id).id(id) }
            else { PlaceholderFeatureView(destination: .bangumi) }
        case .liveRoom:
            if let roomID = appState.selectedLiveRoomID {
                // 直播间是独立于视频页的页面；`.id` 带上进入次数，重复进入同一房间也会重建。
                LiveRoomView(roomID: roomID)
                    .id("live-\(appState.liveRoomPresentationID)")
            } else { PlaceholderFeatureView(destination: .liveRoom) }
        }
    }
}

/// 个人中心：就是自己的 UP 主主页。未登录时给一个登录入口。
private struct ProfileView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        if let mid = appState.user?.id {
            UserView(mid: mid).id(mid)
        } else if appState.isRestoringSession {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "person.crop.circle.badge.questionmark")
                    .font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
                Text("登录后查看个人中心").font(.headline)
                Text("这里显示你自己的主页：投稿、动态与关注数据。").font(.callout).foregroundStyle(.secondary)
                Button("登录…") { appState.isShowingLogin = true }
                    .buttonStyle(.pillProminent).padding(.top, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct PlaceholderFeatureView: View {
    let destination: AppDestination
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: destination.symbol)
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(.secondary)
            Text(destination.title)
                .font(.title2.weight(.semibold))
            Text("此功能将在后续 MVP 阶段接入。")
                .foregroundStyle(.secondary)
        }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 工具栏下面的柔和淡出：内容滚到工具栏下面时渐渐融进背景，而不是被切断或盖一条实色条。
/// 标题栏本身是透明的（`MainWindowController`），工具栏按钮浮在这层渐变之上。
/// 只是一个静态渐变，不含实时模糊，滚动时没有额外开销。
///
/// 透明度曲线用 smoothstep、过渡区拉得较长：两端斜率为 0 没有折角，中段也不陡。
/// （早先用三个停点的折线，落差集中在工具栏下沿一小段里，封面上就会出现一道台阶。）
private struct ToolbarFade: View {
    /// 换页标记：页面切换时不一定有滚动事件，靠它重新判断一次。
    let page: String
    /// 0 = 页面停在顶部（不显示），1 = 内容已经滚到工具栏下面。
    @State private var strength: Double = 0
    /// 工具栏下沿之下，渐隐用掉的高度。
    private let fadeLength: CGFloat = 56
    /// 工具栏内最深的遮罩。
    private let peak: Double = 0.96
    private let steps = 24

    var body: some View {
        GeometryReader { proxy in
            let bar = proxy.safeAreaInsets.top
            let height = bar + fadeLength
            // 在工具栏高度的 25% 处开始变淡，到整条渐变的底部为 0。
            let start = (bar * 0.25) / max(height, 1)
            LinearGradient(
                stops: (0...steps).map { i in
                    let t = Double(i) / Double(steps)
                    let x = min(max((t - start) / (1 - start), 0), 1)
                    let eased = x * x * (3 - 2 * x)       // smoothstep
                    return .init(color: AppTheme.background.opacity(peak * (1 - eased)), location: t)
                },
                startPoint: .top, endPoint: .bottom)
                .frame(height: height)
                .opacity(strength)
                .ignoresSafeArea(.container, edges: .top)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(ScrollOffsetProbe(page: page, strength: $strength))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 监听本窗口里伸到工具栏下面的纵向滚动区域，把它离顶部的距离换算成渐变强度。
/// 首页网格、SwiftUI 的 `ScrollView` 底下都是 `NSScrollView`，所以不用每个页面各接一次。
private struct ScrollOffsetProbe: NSViewRepresentable {
    let page: String
    @Binding var strength: Double

    func makeNSView(context: Context) -> ProbeView { ProbeView() }
    func updateNSView(_ view: ProbeView, context: Context) {
        view.onChange = { value in if value != strength { strength = value } }
        guard view.page != page else { return }
        view.page = page
        view.setNeedsMeasure()
        // 新页面的滚动区域要等布局完成才在视图树里。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak view] in view?.setNeedsMeasure() }
    }

    final class ProbeView: NSView {
        /// 滚过这么多点时渐变完全显现。
        private static let rampDistance: CGFloat = 32
        var page = ""
        var onChange: (Double) -> Void = { _ in }
        private var isPending = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
            guard window != nil else { return }
            NotificationCenter.default.addObserver(
                self, selector: #selector(boundsDidChange(_:)), name: NSView.boundsDidChangeNotification, object: nil)
            setNeedsMeasure()
        }

        @objc private func boundsDidChange(_ note: Notification) {
            guard let clip = note.object as? NSClipView, clip.window === window else { return }
            setNeedsMeasure()
        }

        override func layout() {
            super.layout()
            setNeedsMeasure()
        }

        /// 同一轮事件里只量一次。
        func setNeedsMeasure() {
            guard !isPending else { return }
            isPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isPending = false
                self.measure()
            }
        }

        private func measure() {
            guard let window, let root = window.contentView else { return }
            let offset = maxOffset(in: root, area: convert(bounds, to: nil), barBottom: window.contentLayoutRect.maxY)
            let value = min(1, max(0, offset / Self.rampDistance))
            onChange((Double(value) * 20).rounded() / 20)
        }

        private func maxOffset(in view: NSView, area: NSRect, barBottom: CGFloat) -> CGFloat {
            if view.isHidden { return 0 }
            if let scroll = view as? NSScrollView, let document = scroll.documentView {
                let frame = scroll.convert(scroll.bounds, to: nil)
                let overlap = min(frame.maxX, area.maxX) - max(frame.minX, area.minX)
                guard frame.maxY > barBottom + 4, overlap > 100 else { return 0 }
                let clip = scroll.contentView.bounds
                return document.isFlipped ? clip.minY + scroll.contentInsets.top
                                          : document.frame.maxY + scroll.contentInsets.top - clip.maxY
            }
            return view.subviews.reduce(0) { max($0, maxOffset(in: $1, area: area, barBottom: barBottom)) }
        }
    }
}
