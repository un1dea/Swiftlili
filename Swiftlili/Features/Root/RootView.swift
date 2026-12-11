import SwiftUI

struct RootView: View {
    @EnvironmentObject private var appState: AppState
    private let playbackSession = MPVPlaybackController.shared
    @ObservedObject private var sidePaneCenter = VideoSidePaneCenter.shared
    @State private var playbackBVID: String?
    @State private var videoIsFullscreen = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            applicationShell
            if appState.selection != .video && appState.selection != .liveRoom && playbackBVID != nil {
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

                    // 右侧卡片（视频页的评论 / 相关推荐，直播间的直播消息）。
                    //
                    // **必须画在这个 ZStack 里、压在播放器上面**：卡片收起后滑出来时会盖在画面上，
                    // 画在别的层就会被浮动的播放器挡住；顶边也要用跟播放器**同一个坐标系**（`rootGlobalFrame`）
                    // 换算，才能与画面上沿对齐 —— 在另一层里用另一个原点去换算，会差出一截。
                    if !videoIsFullscreen {
                        let top = playerGeometry.playerBounds.map { $0.minY - rootGlobalFrame.minY }
                            ?? (Metrics.toolbarHeight + Metrics.pagePadding)
                        if appState.selection == .liveRoom {
                            LiveChatDock(center: LiveChatCenter.shared)
                                .padding(.trailing, LiveChatDock.trailingMargin)
                                .padding(.top, top)
                                .padding(.bottom, Metrics.pagePadding)
                                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topTrailing)
                                .zIndex(200)
                        } else if appState.selection == .video, let sidePaneModel = sidePaneCenter.model {
                            SlidingSideDock(
                                isPinned: !appState.isCommentsCollapsed,
                                width: Metrics.videoSidePaneWidth,
                                trailingMargin: Metrics.sidePaneTrailingMargin
                            ) { VideoSidePaneView(model: sidePaneModel) }
                                .padding(.trailing, Metrics.sidePaneTrailingMargin)
                                .padding(.top, top)
                                .padding(.bottom, Metrics.pagePadding)
                                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topTrailing)
                                .zIndex(200)
                        }
                    }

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
                            isMini: appState.selection != .video && appState.selection != .liveRoom,
                            accepted: isPlayerFrameUsable
                        )
                        if isPlayerFrameUsable {
                        let isMini = appState.selection != .video && appState.selection != .liveRoom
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
                        MPVPlayerStage(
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
                        .ignoresSafeArea(edges: !isMini && videoIsFullscreen ? Edge.Set.all : Edge.Set())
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
            // 统一给内容区铺底色。首页 / 热门 / 动态自己带了 `AppTheme.background`，
            // 稍后再看 / 收藏 / 历史 / 关注 / 视频页没带，侧边栏收起时
            // 就会在内容区左缘露出一条没有背景的窄边。
            .background(AppTheme.background)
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
                    // 右侧栏（评论 / 相关推荐）两个标签共用同一个宽度，
                    // 切换标签时播放器不会跟着变宽变窄。
                    let commentsWidth: CGFloat = Metrics.videoSidePaneWidth
                    // 间距规则（与直播间一致）：播放区左边离侧栏 = 播放区右边离右侧卡片 = `pagePadding`。
                    // 侧栏展开时：视口右边预留 "间距 + 卡片 + 卡片右边距"，播放区贴左（留一份 pagePadding）
                    // 一直铺到视口右缘，右缘到卡片正好一份间距。收起后：居中，最宽 1100。
                    let isPaneOpen = !appState.isCommentsCollapsed
                    let reservedCommentsWidth: CGFloat = isPaneOpen
                        ? Metrics.pagePadding + commentsWidth + Metrics.sidePaneTrailingMargin
                        : 0
                    let detailWidth = max(0, proxy.size.width - reservedCommentsWidth)
                    let playerWidth = isPaneOpen
                        ? max(0, detailWidth - Metrics.pagePadding)
                        : max(0, min(1100, detailWidth) - Metrics.pagePadding * 2)
                    VideoDetailView(
                        bvid: bvid,
                        initialCID: appState.selectedCID,
                        initialContinuesPlayback: appState.videoContinuesPlayback,
                        playerWidth: playerWidth,
                        commentsWidth: commentsWidth
                    )
                        // `.id` 必须同时带上分P cid：同一个稿件换分P 时
                        // `videoPresentationID` 会 +1，但把它单独当身份会让
                        // "同一视频重复进入" 与 "换分P" 无法区分，模型不会重建。
                        .id("p\(appState.videoPresentationID)-\(appState.selectedCID.map(String.init) ?? "x")")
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
        case .live: LiveView()
        case .liveRoom:
            if let roomID = appState.selectedLiveRoomID {
                // 直播间是独立于视频页的页面；`.id` 带上进入次数，重复进入同一房间也会重建。
                LiveRoomView(roomID: roomID)
                    .id("live-\(appState.liveRoomPresentationID)")
            } else { PlaceholderFeatureView(destination: .liveRoom) }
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
