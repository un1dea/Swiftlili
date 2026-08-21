import SwiftUI

struct RootView: View {
    @EnvironmentObject private var appState: AppState
    private let playbackSession = VLCPlaybackController.shared
    @State private var playbackBVID: String?
    @State private var videoIsFullscreen = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            applicationShell
            if appState.selection != .video && playbackBVID != nil {
                MiniPlayerView().padding(18)
            }
        }
        .background(AppTheme.background)
        .ignoresSafeArea(.container, edges: .top)
        .overlayPreferenceValue(PlayerBoundsPreferenceKey.self) { playerGeometry in
            GeometryReader { proxy in
                let rootGlobalFrame = proxy.frame(in: .global)
                ZStack {
                    Color.black
                        .opacity(videoIsFullscreen ? 1 : 0)
                        .ignoresSafeArea(.all)
                        .allowsHitTesting(videoIsFullscreen)
                        .zIndex(99)

                    if playbackBVID != nil,
                       let globalFrame = playerGeometry.playerBounds {
                        // SINGLE SOURCE OF TRUTH.
                        //
                        // The page reserves a rect for the player and reports
                        // it through `playerBounds`. The floating AppKit/VLC
                        // surface is placed on exactly that rect - origin and
                        // size, verbatim.
                        //
                        // Deriving any part of the rect from a second source
                        // (a separate scroll-top anchor for the origin, a
                        // re-computed 16:9 height) is what produced the
                        // Monterey "black strip under the picture" bug: the two
                        // sources agree on SwiftUI 7 but drift apart by a few
                        // points on SwiftUI 3, and because the reserved area is
                        // painted black, the drift is invisible until VLC has a
                        // picture to draw over it. It is not a video sizing
                        // problem, so do not reintroduce a second source here.
                        let localFrame = CGRect(
                            x: globalFrame.minX - rootGlobalFrame.minX,
                            y: globalFrame.minY - rootGlobalFrame.minY,
                            width: globalFrame.width,
                            height: globalFrame.height
                        )
                        let isPlayerFrameUsable = isUsablePlayerFrame(localFrame, in: proxy.size)
                        let _ = PlayerGeometryDebug.logLayout(
                            local: localFrame,
                            placeholderGlobal: globalFrame,
                            viewportGlobal: playerGeometry.viewportBounds,
                            rootGlobal: rootGlobalFrame,
                            isMini: appState.selection != .video,
                            accepted: isPlayerFrameUsable
                        )
                        if isPlayerFrameUsable {
                        let isMini = appState.selection != .video
                        let normalWidth = localFrame.width
                        let normalHeight = localFrame.height
                        let normalCenterY = localFrame.midY
                        // Monterey VLC 裁切暂时停用，用于验证顶部工具栏改为全局最上层后，
                        // NSView 视频画面是否还会越过滚动视口或遮挡工具栏。
                        // 如果 macOS 12 测试再次出现穿透，把下面的计算取消注释，
                        // 并删除当前的 `montereyTopOcclusion = 0` 即可恢复原行为。
                        let montereyTopOcclusion: CGFloat = 0
                        /*
                        let montereyTopOcclusion: CGFloat = {
                            guard !isMini, !videoIsFullscreen else { return 0 }
                            if #available(macOS 13.0, *) { return 0 }
                            guard let viewportGlobalFrame = playerGeometry.viewportBounds else { return 0 }
                            let viewportTop = viewportGlobalFrame.minY - rootGlobalFrame.minY
                            return min(normalHeight, max(0, viewportTop - localFrame.minY))
                        }()
                        */

                        // `.equatable()` matters here: this closure re-runs on
                        // every scroll frame, because the page republishes the
                        // player's rect as it moves. Without it, the stage's
                        // whole body - including three `updateNSView` calls -
                        // is rebuilt 60+ times a second while you scroll.
                        // Only `.frame` and `.position` below need to change.
                        VLCPlayerStage(
                            controller: playbackSession,
                            isMini: isMini,
                            montereyTopOcclusion: montereyTopOcclusion
                        )
                        .equatable()
                        .frame(
                            width: !isMini && videoIsFullscreen ? proxy.size.width : normalWidth,
                            height: !isMini && videoIsFullscreen ? proxy.size.height : normalHeight
                        )
                        .position(
                            x: !isMini && videoIsFullscreen ? proxy.size.width / 2 : localFrame.midX,
                            y: !isMini && videoIsFullscreen ? proxy.size.height / 2 : normalCenterY
                        )
                        .ignoresSafeArea(edges: !isMini && videoIsFullscreen ? .all : [])
                        .zIndex(100)
                        }
                    }
                }
            }
        }
        .overlay {
            if !videoIsFullscreen {
                GeometryReader { proxy in
                    HStack(alignment: .top, spacing: 0) {
                        Color.clear
                            .frame(width: appState.isSidebarCollapsed ? Metrics.sidebarCollapsed + 1 : Metrics.sidebarExpanded + 1)
                        ZStack(alignment: .top) {
                            LinearGradient(
                                stops: [
                                    .init(color: AppTheme.background.opacity(0.82), location: 0),
                                    .init(color: AppTheme.background.opacity(0.48), location: 0.58),
                                    .init(color: AppTheme.background.opacity(0), location: 1)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: Metrics.toolbarHeight + 30)
                            .allowsHitTesting(false)

                            TopToolbarView()
                        }
                    }
                    .frame(width: proxy.size.width, height: Metrics.toolbarHeight + 30, alignment: .top)
                    .position(x: proxy.size.width / 2, y: (Metrics.toolbarHeight + 30) / 2)
                }
                .ignoresSafeArea(.container, edges: .top)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { notification in
            playbackSession.nativeFullscreenDidExit(notification.object as? NSWindow)
        }
        .onReceive(playbackSession.$bvid) { playbackBVID = $0 }
        .onReceive(playbackSession.$isVideoFullscreen) { isFullscreen in
            videoIsFullscreen = isFullscreen
        }
        .task { await appState.restoreSession() }
        .sheet(isPresented: $appState.isShowingLogin) {
            LoginView { user in
                appState.user = user
                appState.isShowingLogin = false
            }
        }
    }

    private var applicationShell: some View {
        HStack(spacing: 0) {
            SidebarView(showsBrand: false, reservesWindowControlsArea: true)
                .frame(width: appState.isSidebarCollapsed ? Metrics.sidebarCollapsed : Metrics.sidebarExpanded)
            Divider()
            destinationContent
                .safeAreaInset(edge: .top, spacing: 0) {
                    Color.clear.frame(height: Metrics.toolbarHeight + 1)
                }
                .ignoresSafeArea(.container, edges: .top)
        }
    }

    private func isUsablePlayerFrame(_ frame: CGRect, in rootSize: CGSize) -> Bool {
        let sidebarWidth = appState.isSidebarCollapsed
            ? Metrics.sidebarCollapsed
            : Metrics.sidebarExpanded

        // On Monterey, changing the player subtree for a loading overlay can
        // emit one transient preference in the overlay's local coordinates.
        // Never let the floating AppKit/VLC surface follow that frame to the
        // window origin; wait for the next valid layout preference instead.
        return frame.width >= 160
            && frame.height >= 90
            && frame.minX >= sidebarWidth - 1
            && frame.maxX <= rootSize.width + 1
            && frame.minY.isFinite
            && frame.maxY.isFinite
    }

    private var destinationContent: some View {
        destinationView
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .contentShape(Rectangle())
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
                GeometryReader { proxy in
                    // Size the player from the left column's stable viewport.
                    // The comments List owns the right column and scrolls
                    // independently, so its row heights never change the video
                    // detail ScrollView's document geometry.
                    let commentsWidth = min(480, max(360, proxy.size.width * 0.36))
                    let reservedCommentsWidth = appState.isCommentsCollapsed
                        ? 0
                        : commentsWidth + 1
                    let detailWidth = max(0, proxy.size.width - reservedCommentsWidth)
                    let playerWidth = max(
                        0,
                        min(1100, detailWidth) - Metrics.pagePadding * 2
                    )
                    VideoDetailView(
                        bvid: bvid,
                        playerWidth: playerWidth,
                        commentsWidth: commentsWidth
                    )
                        .id(appState.videoPresentationID)
                }
            }
            else { PlaceholderFeatureView(destination: .video) }
        case .user:
            if let mid = appState.selectedUserMID { UserView(mid: mid) }
            else { PlaceholderFeatureView(destination: .user) }
        case .history: LibraryView(mode: .history, title: "历史记录")
        case .watchLater: LibraryView(mode: .watchLater, title: "稍后再看")
        case .favorites: LibraryView(mode: .favorites, title: "收藏")
        case .following:
            if let mid = appState.user?.id { FollowingsView(mid: mid) }
            else { PlaceholderFeatureView(destination: .following) }
        case .settings: SettingsView()
        case .dynamic: DynamicView()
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
