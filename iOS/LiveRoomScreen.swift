import AVFoundation
import Combine
import SwiftUI
import SwiftliliKit

/// 直播间的数据与播放：房间信息 / 主播 / 取流（依次尝试候选地址）/ 聊天连接 / 弹幕。
@MainActor
final class LiveRoomModel: ObservableObject {
    let roomID: Int64
    let chat = LiveChatModel()
    let danmaku = DanmakuSession()

    @Published private(set) var info: LiveRoomInfo?
    @Published private(set) var anchor: LiveAnchorPayload?
    @Published private(set) var playback: PlaybackState?
    @Published private(set) var errorMessage: String?
    @Published private(set) var isLoading = true
    @Published private(set) var qualities: [LiveQuality] = []
    @Published private(set) var currentQN = 0
    @Published var isFullscreen = false
    /// 竖屏直播（宽 < 高）：不自动全屏，手动全屏也不旋转。先按接口标记，画面出来后以实际尺寸为准。
    private(set) var isPortraitVideo = false
    private var sizeObserver: AnyCancellable?

    private var desiredQN = 10000
    private var isStarting = false
    private var shouldResume = false
    private var loadedOnce = false
    private var orientationObserver: NSObjectProtocol?
    private var wantsFullscreen = false

    init(roomID: Int64) { self.roomID = roomID }

    var isOffline: Bool { info.map { !$0.isLive } ?? false }

    // MARK: 加载

    func load(uid: Int64) async {
        guard !loadedOnce || playback == nil else { return }
        loadedOnce = true
        isLoading = true; errorMessage = nil
        defer { isLoading = false }
        do {
            let response = try await APIClient.shared.send(LiveRoomInfoEndpoint(roomID: roomID))
            guard response.code == 0, let info = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            self.info = info
            LiveRoomEntryEndpoint.reportEntry(roomID: roomID)
            if info.uid > 0 {
                Task { [weak self] in
                    let r = try? await APIClient.shared.send(LiveAnchorEndpoint(uid: info.uid))
                    guard let self, r?.code == 0 else { return }
                    self.anchor = r?.data
                }
            }
            guard info.isLive else { return }
            chat.onDanmaku = { [weak self] messages in self?.danmaku.appendLive(messages) }
            chat.onRoomStatusChange = { [weak self] live in
                guard let self else { return }
                if live, self.isOffline { Task { await self.reconnect(uid: uid) } }
            }
            chat.start(roomID: info.roomID, uid: uid)
            await startStream()
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reconnect(uid: Int64) async {
        loadedOnce = false
        playback?.tearDown(); playback = nil
        await load(uid: uid)
    }

    func changeQuality(_ qn: Int) async {
        guard qn != currentQN, !isStarting else { return }
        desiredQN = qn
        await startStream()
    }

    /// `quietly`：断网后的自动重连。连不上就什么都不改，下一轮再试。
    private func startStream(quietly: Bool = false) async {
        guard !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        do {
            let response = try await APIClient.shared.send(LivePlayInfoEndpoint(roomID: roomID, qn: desiredQN))
            guard response.code == 0, let payload = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            let play = payload.makePlayInfo()
            guard play.isLive, !play.candidateURLs.isEmpty else {
                errorMessage = "主播暂时没有可用的直播流"
                return
            }
            qualities = play.qualities
            currentQN = play.currentQN
            if playback == nil, let portrait = payload.isPortrait { setPortraitVideo(portrait) }
            errorMessage = nil
            // AVFoundation 只认 HLS：依次试每个候选地址，第一个能起播的就用。
            for url in play.candidateURLs where url.pathExtension != "flv" {
                if let player = await makePlayer(for: url) {
                    attach(player)
                    return
                }
            }
            if !quietly { errorMessage = "直播流暂时无法播放" }
        } catch is CancellationError {
        } catch {
            if !quietly { errorMessage = error.localizedDescription }
        }
    }

    private func headers() -> [String: String] {
        var h = [
            "Referer": "https://live.bilibili.com/",
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
        ]
        let cookies = (HTTPCookieStorage.shared.cookies ?? []).filter { $0.domain.hasSuffix("bilibili.com") }
        let value = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        if !cookies.isEmpty, !value.contains(",") { h["Cookie"] = value }
        return h
    }

    /// 建播放器并等它进入 readyToPlay（最多 8 秒）；失败返回 nil 让调用方换下一个地址。
    private func makePlayer(for url: URL) async -> AVPlayer? {
        let headers = headers()
        var assetURL = url
        if url.pathExtension == "m3u8", url.query != nil {
            // 直播 HLS 的分片是相对路径、不带签名参数：经本机桥转一道补上（与 macOS 版同一份实现）。
            guard let local = try? await LocalHLSBridge.shared.registerLive(url: url, headers: headers) else { return nil }
            assetURL = local
        }
        let asset = AVURLAsset(url: assetURL, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        return await withCheckedContinuation { (continuation: CheckedContinuation<AVPlayer?, Never>) in
            var finished = false
            var cancellable: AnyCancellable?
            func finish(_ result: AVPlayer?) {
                guard !finished else { return }
                finished = true
                cancellable?.cancel()
                continuation.resume(returning: result)
            }
            cancellable = item.publisher(for: \.status).sink { status in
                if status == .readyToPlay { finish(player) }
                if status == .failed { finish(nil) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { finish(nil) }
        }
    }

    private func attach(_ player: AVPlayer) {
        // 换清晰度会重建播放器：原来在全屏就留在全屏。加载中页面自己进的全屏也由新播放器接过去。
        let wasFullscreen = playback?.isFullscreen ?? isFullscreen
        playback?.pause(); playback?.tearDown()
        let state = PlaybackState(player: player, fallbackDuration: 0)
        state.onFullscreenChange = { [weak self] full in self?.setFullscreen(full) }
        playback = state
        state.watchStream(live: true) { [weak self] in await self?.startStream(quietly: true) }
        danmaku.startLive(player: player, chat: chat)
        // 连麦、换推流设备会在直播途中改变画面方向，所以一直观察。
        sizeObserver = player.currentItem?.publisher(for: \.presentationSize)
            .filter { $0.width > 0 && $0.height > 0 }
            .map { $0.width < $0.height }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] portrait in MainActor.assumeIsolated { self?.setPortraitVideo(portrait) } }
        if wasFullscreen || (wantsFullscreen && !isPortraitVideo) { state.isFullscreen = true }
        state.play()
    }

    private func setPortraitVideo(_ portrait: Bool) {
        guard portrait != isPortraitVideo else { return }
        isPortraitVideo = portrait
        guard orientationObserver != nil else { return }
        OrientationPolicy.shared.setPortraitLocked(portrait)
        // 画面还没好就横握着进了全屏，拿到竖屏标记：退出来。
        if playback == nil, isFullscreen, portrait { heldLandscape = false; setFullscreen(false); return }
        guard let playback, playback.isFullscreen else {
            // 横握着等到的是横屏画面：补上自动全屏。
            if !portrait, wantsFullscreen, playback != nil { setAuto(true) }
            return
        }
        // 变成竖屏：横握带来的全屏退出来，手动全屏的转回竖屏。
        // 变成横屏：保持现在的方向，手机横过来时系统自己会转（中途强行转屏很突兀）。
        guard portrait else { return }
        if heldLandscape { heldLandscape = false; playback.isFullscreen = false } else { OrientationRequest.portrait() }
    }

    // MARK: 离开 / 回来

    func pause() {
        guard let playback, !playback.isFullscreen else { return }
        shouldResume = playback.isPlaying
        playback.pause()
    }

    func resume() {
        // 从别的页面返回：按本页画面重新设定是否锁竖屏。
        if UIDevice.current.userInterfaceIdiom == .phone, playback != nil { OrientationPolicy.shared.setPortraitLocked(isPortraitVideo) }
        guard shouldResume else { return }
        shouldResume = false
        playback?.play()
    }

    func stop() {
        chat.onDanmaku = nil; chat.onRoomStatusChange = nil
        chat.stop()
        sizeObserver = nil
        danmaku.stop()
        playback?.pause()
        if isFullscreen { setFullscreen(false) }
        stopOrientationTracking()
        playback?.tearDown(); playback = nil
    }

    // MARK: 全屏 / 方向（与视频页同一套策略）

    func startOrientationTracking() {
        guard UIDevice.current.userInterfaceIdiom == .phone, orientationObserver == nil else { return }
        OrientationPolicy.shared.retainLandscape()
        OrientationPolicy.shared.setPortraitLocked(isPortraitVideo)
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        orientationObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.applyDeviceOrientation() } }
        applyDeviceOrientation()
    }

    func stopOrientationTracking() {
        guard let token = orientationObserver else { return }
        NotificationCenter.default.removeObserver(token)
        orientationObserver = nil
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
        OrientationPolicy.shared.setPortraitLocked(false)
        if OrientationPolicy.shared.releaseLandscape() { OrientationRequest.portrait() }
    }

    /// iPhone Duo 开合：合上后按直板 iPhone（横握自动全屏，全屏即横屏），展开后按 iPad（不强制方向、不自动全屏）。
    func screenSizeChanged() {
        guard orientationObserver != nil, DeviceLayout.isSmallPhone else { return }
        applyDeviceOrientation()
        // 在内屏进的全屏没有转过屏：合上后补上横屏。等根控制器按小屏更新完方向限制再请求。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.isFullscreen, !self.isPortraitVideo else { return }
            OrientationRequest.landscape()
        }
    }

    /// 直板 iPhone 的规则：界面是横的就全屏。只靠设备转动通知会漏掉"本来就横着"的情况
    /// （横着打开视频页、横着合上 iPhone Duo）。
    func matchInterfaceShape() {
        guard orientationObserver != nil, DeviceLayout.isSmallPhone, !isPortraitVideo,
              let size = DeviceLayout.window?.bounds.size, size.width > size.height, !isFullscreen else { return }
        setAuto(true)
    }

    private func applyDeviceOrientation() {
        guard DeviceLayout.isSmallPhone else { return }
        OrientationRequest.relaxIfSatisfied()
        switch UIDevice.current.orientation {
        case .landscapeLeft, .landscapeRight: setAuto(true)
        // 只撤销"横握"带来的全屏：手动全屏时手机本来就是竖着的，晃一下不该退出。
        case .portrait: if heldLandscape { setAuto(false) } else { wantsFullscreen = false }
        default: break
        }
    }

    private var heldLandscape = false

    private func setAuto(_ value: Bool) {
        wantsFullscreen = value
        // 竖屏画面：横握手机也不自动全屏。
        if isPortraitVideo, value { return }
        heldLandscape = value
        if let playback { if playback.isFullscreen != value { playback.isFullscreen = value } }
        // 播放器还没建好（加载中 / 失败）：页面自己先进 / 出全屏，建好后在 `attach` 里接过去。
        else if isFullscreen != value { setFullscreen(value) }
    }

    func exitLoadingFullscreen() { setAuto(false) }

    private func setFullscreen(_ full: Bool) {
        if !DeviceLayout.isSmallPhone || isPortraitVideo {
            // 竖屏画面全屏不转屏，没有系统转屏动画：自己做"原位置 → 铺满"的布局动画。
            withAnimation(.easeInOut(duration: 0.35)) { isFullscreen = full }
        } else {
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { isFullscreen = full }
        }
        FullscreenCoordinator.shared.isFullscreen = full
        StatusBarStyleCenter.shared.setFullscreen(full)
        if full { if !isPortraitVideo { OrientationRequest.landscape() } } else { OrientationRequest.portrait() }
    }
}

struct LiveRoomScreen: View {
    let roomID: Int64
    @StateObject private var model: LiveRoomModel
    @EnvironmentObject private var session: SessionModel
    @Environment(\.dismiss) private var dismiss
    @State private var safeTop: CGFloat = 0
    @State private var safeRight: CGFloat = 0
    @State private var sideBar = SafeInsets.hasSideStatusBar
    @State private var composing = false
    /// Duo 笔记本姿态时铰链占的区域。
    @State private var fold: CGRect?

    init(roomID: Int64) {
        self.roomID = roomID
        _model = StateObject(wrappedValue: LiveRoomModel(roomID: roomID))
    }

    var body: some View {
        GeometryReader { geo in
            let full = model.isFullscreen
            let W = geo.size.width, H = geo.size.height
            let duo = UIDevice.current.userInterfaceIdiom == .phone
            let usable = duo ? W : W - safeRight
            let side = min(W, H) >= 600 && usable >= 900
            let paneW = side ? (duo ? W / 2 : min(400, max(340, usable * 0.32)) + safeRight) : 0
            let bleed = SafeInsets.hasSideStatusBar
            let top = full || bleed ? 0 : safeTop
            let right = full ? 0 : safeRight
            // iPad 竖着：画面在右侧竖栏上方就铺满宽度，会碰到才让开。
            let clearsBar = !duo && safeTop + W * 9 / 16 <= H - PadTabBar.columnHeight
            let pw = full ? W : (side ? W - paneW : (bleed || clearsBar ? W : W - right))
            let ph = full ? H : pw * 9 / 16
            ZStack(alignment: .topLeading) {
                Color(.systemBackground)
                Color.black.frame(width: side ? pw : W, height: top + ph)

                Group {
                    if side {
                        VStack(spacing: 0) {
                            header.padding(16)
                            Spacer(minLength: 0)
                        }
                        .frame(width: pw, height: max(0, H - top - ph), alignment: .top)
                        .offset(y: top + ph)
                        VStack(spacing: 0) {
                            chatList
                        }
                        .padding(.top, safeTop)
                        .padding(.trailing, duo ? right : 0)
                        .frame(width: paneW, height: H)
                        .background(Color(.secondarySystemGroupedBackground))
                        .offset(x: pw)
                    } else {
                        VStack(spacing: 0) {
                            header.padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 8).padding(.trailing, listTrailing)
                            Divider().padding(.trailing, listTrailing)
                            chatList
                        }
                        .frame(width: duo ? W - right : W, height: max(0, H - top - ph), alignment: .top)
                        .offset(y: top + ph)
                    }
                }
                .opacity(full ? 0 : 1)
                .allowsHitTesting(!full)

                playerContent
                    .frame(width: pw, height: ph)
                    .clipped()
                    .offset(y: top)
            }
            .frame(width: W, height: H, alignment: .topLeading)
            .transaction { t in if DeviceLayout.isSmallPhone && !model.isPortraitVideo { t.animation = nil } }
            .animation(!DeviceLayout.isSmallPhone || model.isPortraitVideo ? .easeInOut(duration: 0.35) : nil, value: full)
            .onAppear { refreshInsets() }
            .onChange(of: geo.size) { _ in refreshInsets(); model.matchInterfaceShape() }
            .onChange(of: min(geo.size.width, geo.size.height) >= 600) { _ in model.screenSizeChanged() }
            .background(LightStatusBar(light: !side || full))
            // 旋转时尺寸先变、安全区后变：安全区一变就重读，否则沿用旧值会错位。
            .background(SafeAreaObserver { refreshInsets() })
        }
        .ignoresSafeArea()
        .toolbar(model.isFullscreen || fold != nil ? .hidden : .automatic, for: .tabBar)
        .persistentSystemOverlays(model.isFullscreen ? .hidden : .automatic)
        .background(LaptopFoldReader(fold: $fold))
        .overlay {
            if let fold, let playback = model.playback {
                LaptopStage(playback: playback, danmaku: model.danmaku, fold: fold,
                            title: model.info?.title ?? "直播间", subtitle: model.anchor?.info.name ?? "",
                            isLive: true, qualityMenu: AnyView(qualityMenu),
                            shelf: AnyView(LiveChatList(chat: model.chat, composeTitle: session.user == nil ? "登录后发弹幕" : "发个弹幕…",
                                                        onCompose: { composing = true }, hidesTabBar: true))) { leave() }
                    .background { LightStatusBar() }
            }
        }
        .sideControls($sideBar, isFullscreen: model.isFullscreen, isFolded: fold != nil, playback: model.playback) { leave() }
        .sheet(isPresented: $composing) {
            if let playback = model.playback { DanmakuComposer(danmaku: model.danmaku, playback: playback) }
        }
        .task { await model.load(uid: session.user?.id ?? 0) }
        #if DEBUG
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-debugCompose") else { return }
            try? await Task.sleep(for: .seconds(10)); composing = true
        }
        #endif
        .onAppear { model.resume(); model.startOrientationTracking(); model.matchInterfaceShape() }
        .onDisappear { model.pause(); if !model.isFullscreen { model.stopOrientationTracking() } }
        .onSectionChange { if $0 { model.resume() } else { model.pause() } }
    }

    private func refreshInsets() {
        guard !model.isFullscreen,
              let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.keyWindow else { return }
        safeTop = SafeInsets.top
        safeRight = SafeInsets.right
    }

    // MARK: 播放器

    private var playerContent: some View {
        ZStack {
            Color.black
            if let playback = model.playback, fold == nil {
                ZStack {
                    PlayerSurface(playback: playback, overlay: model.danmaku.canvas, attachesPiP: true)
                    PlayerControlsView(playback: playback, danmaku: model.danmaku, isFullscreen: playback.isFullscreen,
                                       onLeading: { if playback.isFullscreen { playback.isFullscreen = false } else { leave() } },
                                       isLive: true, onCompose: { composing = true }, qualityMenu: AnyView(qualityMenu))
                        .withSideStatusInsets(fullscreen: playback.isFullscreen)
                        .hidingBackButton(!playback.isFullscreen && SafeInsets.hasSideBack)
                }
            } else if fold == nil {
                stateOverlay
            }
        }
    }

    private func leave() { model.stop(); dismiss() }

    @ViewBuilder private var stateOverlay: some View {
        ZStack(alignment: .topLeading) {
            Group {
                if model.isLoading {
                    PlayerStatusView(kind: .loading("正在进入直播间…"))
                } else if model.isOffline {
                    PlayerStatusView(kind: .message(symbol: "moon.zzz", text: "主播还没有开播",
                                                    action: (title: "刷新", run: { Task { await model.reconnect(uid: session.user?.id ?? 0) } })))
                } else {
                    PlayerStatusView(kind: .message(symbol: "exclamationmark.circle", text: model.errorMessage ?? "直播流暂时无法播放",
                                                    action: (title: "重试", run: { Task { await model.reconnect(uid: session.user?.id ?? 0) } })))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // 横屏全屏时先退回竖屏，和播放中的收起按钮一致。
            Button { if model.isFullscreen { model.exitLoadingFullscreen() } else { leave() } } label: {
                Image(systemName: model.isFullscreen ? "chevron.down" : "chevron.left")
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 44, height: 44)
            }
            .padding(6)
            .padding(.leading, model.isFullscreen ? DeviceLayout.window?.safeAreaInsets.left ?? 0 : 0)
            .accessibilityLabel(model.isFullscreen ? "退出全屏" : "返回")
            .opacity(SafeInsets.hasSideBack ? 0 : 1)
            .disabled(SafeInsets.hasSideBack)
        }
    }

    private var qualityMenu: some View {
        Menu {
            Picker("清晰度", selection: Binding(get: { model.currentQN }, set: { qn in Task { await model.changeQuality(qn) } })) {
                ForEach(model.qualities) { Text($0.title).tag($0.qn) }
            }
        } label: {
            Text(model.qualities.first(where: { $0.qn == model.currentQN })?.title ?? "清晰度")
                .font(.footnote.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("清晰度")
    }

    // MARK: 标题 / 主播

    private var isPending: Bool { model.info == nil && model.isLoading }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isPending { SkeletonLine(.title3, width: 220).skeleton() }
            else { PageTitle(model.info?.title ?? "直播间", lines: 2) }
            HStack(spacing: 8) {
                CachedImage(url: model.anchor?.info.faceURL, placeholder: Color.secondary.opacity(0.2))
                    .frame(width: 28, height: 28).clipShape(Circle())
                if model.anchor == nil, model.isLoading { SkeletonLine(.subheadline, width: 90).skeleton() }
                else { Text(model.anchor?.info.name ?? "").font(.subheadline) }
                Spacer(minLength: 0)
                if let info = model.info {
                    Text(info.areaName).font(.caption.weight(.medium))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                } else if isPending {
                    SkeletonLine(.caption, width: 56).padding(.vertical, 3).skeleton()
                }
            }
            HStack(spacing: 12) {
                if isPending { SkeletonLine(.caption, width: 150).skeleton() }
                if let online = model.chat.onlineCount ?? model.info?.online, online > 0 {
                    Label("\(Formatters.count(online)) 在线", systemImage: "person.2")
                }
                if let watched = model.chat.watchedText { Text(watched) }
                if let fans = model.anchor?.followerCount { Text("\(Formatters.count(fans)) 粉丝") }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: 聊天

    private var chatList: some View {
        LiveChatList(chat: model.chat, trailingInset: listTrailing,
                     composeTitle: session.user == nil ? "登录后发弹幕" : "发个弹幕…",
                     onCompose: model.playback == nil ? nil : { composing = true })
    }

    /// iPad：列表铺到屏幕右边缘（滚动条贴边），只有内容让开标签栏。Duo 由外层整体让开。
    private var listTrailing: CGFloat { UIDevice.current.userInterfaceIdiom == .pad ? safeRight : 0 }
}

/// 直播间互动消息：弹幕、礼物、醒目留言、进场 / 关注 / 舰长提示。新消息自动滚到底；手动上滑查看时暂停自动滚动。
struct LiveChatList: View {
    @ObservedObject var chat: LiveChatModel
    var trailingInset: CGFloat = 0
    var composeTitle = ""
    /// nil = 现在不能发，不显示发送条。
    var onCompose: (() -> Void)?
    /// 标签栏已经收起（笔记本姿态下屏）。
    var hidesTabBar = false
    @State private var stickToBottom = true
    /// 加一就滚到最新一条。
    @State private var jump = 0
    private var hasBottomBar: Bool { !hidesTabBar && SafeInsets.bottomBar > 0 }
    /// 列表底部被标签栏和发送条占掉的高度。
    private var barClearance: CGFloat { hasBottomBar ? 86 : 0 }
    private var composeHeight: CGFloat { onCompose == nil ? 0 : 56 }

    var body: some View {
        // 末尾留白给标签栏让位：滚到底时最后一条停在标签栏上方。
        RowCollection(items: chat.items, key: { item in
            switch item.kind {
            case .gift(let gift): return gift.imageURL ?? chat.giftIcons[gift.giftID]
            case .danmaku(let m): return chat.wealthIcons[m.wealthLevel]
            default: return 0
            }
        }, margin: 14, rowSpacing: 6, estimatedHeight: 22, contentTop: 8, bottomInset: (hasBottomBar ? barClearance : 18) + composeHeight, trailingInset: trailingInset,
                      tail: RowCollectionTail(isAtEnd: $stickToBottom, jump: jump)) { item in
            LiveChatRow(kind: item.kind, giftIcons: chat.giftIcons, wealthIcons: chat.wealthIcons).frame(maxWidth: .infinity, alignment: .leading)
        }
        #if DEBUG
        // 调试：`-debugChatFlood` 灌假消息，看排版、裁剪和跟随。
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-debugChatFlood") else { return }
            for _ in 0..<12 { chat.debugFlood(30); try? await Task.sleep(for: .seconds(1)) }
        }
        #endif
        .overlay(alignment: .center) {
            if chat.items.isEmpty {
                VStack(spacing: 6) {
                    if chat.state == .connected { Text("还没有人说话").font(.footnote).foregroundStyle(.secondary) }
                    else { ProgressView(); Text("正在连接弹幕…").font(.footnote).foregroundStyle(.secondary) }
                }
                .padding(.trailing, trailingInset)
            }
        }
        .overlay(alignment: .bottom) {
            if !stickToBottom, !chat.items.isEmpty {
                Button { jump += 1 } label: {
                    Label("回到最新", systemImage: "arrow.down")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14).frame(height: 34)
                        .modifier(FloatingGlassCapsule(interactive: true))
                }
                .buttonStyle(.plain)
                .padding(.bottom, (hasBottomBar ? barClearance : 16) + composeHeight)
                .padding(.trailing, trailingInset)
            }
        }
        .overlay(alignment: .bottom) {
            if let onCompose {
                // 只是个入口：真正的输入框在弹出的面板里，键盘由系统让位。
                Button(action: onCompose) {
                    HStack(spacing: 8) {
                        Image("IconDanmakuSend").renderingMode(.template).resizable().scaledToFit()
                            .frame(width: 20, height: 20)
                        Text(composeTitle).font(.subheadline)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14).frame(height: 44)
                    .contentShape(Capsule())
                    .modifier(FloatingGlassCapsule(interactive: true))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.bottom, hasBottomBar ? barClearance + 4 : 8)
                .padding(.trailing, trailingInset)
                .accessibilityLabel("发弹幕")
            }
        }
    }
}

private struct LiveChatRow: View {
    let kind: LiveChatModel.Kind
    let giftIcons: [Int: URL]
    let wealthIcons: [Int: URL]

    var body: some View {
        switch kind {
        case .danmaku(let m):
            LiveDanmakuLine(message: m, wealthIcon: wealthIcons[m.wealthLevel])
        case .gift(let g):
            HStack(spacing: 6) {
                if let url = g.imageURL ?? giftIcons[g.giftID] {
                    CachedImage(url: url).frame(width: 22, height: 22)
                }
                Text("\(g.userName) 送出 \(g.giftName) ×\(g.count)")
                    .font(.footnote.weight(.medium)).foregroundStyle(Color("AccentColor"))
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Color("AccentColor").opacity(0.1), in: Capsule())
        case .superChat(let sc):
            VStack(alignment: .leading, spacing: 3) {
                Text("¥\(sc.price)  \(sc.text)").font(.subheadline.weight(.semibold))
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        case .enter(let name): Text("\(name) 进入直播间").font(.caption).foregroundStyle(.tertiary)
        case .follow(let name): Text("\(name) 关注了主播").font(.caption).foregroundStyle(Color("AccentColor").opacity(0.8))
        case .guardBuy(let name, let gift): Text("\(name) 开通了 \(gift)").font(.footnote.weight(.medium)).foregroundStyle(.orange)
        case .system(let text): Text(text).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// 一条弹幕：大航海、荣耀等级、粉丝牌都做成行内图片，跟昵称、正文排在一起换行。
private struct LiveDanmakuLine: View {
    let message: LiveDanmakuMessage
    let wealthIcon: URL?
    @State private var loaded: [URL: UIImage] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            EmoteText(message: message.text,
                      emotes: message.emotes.mapValues { Comment.Content.Emote(url: $0.absoluteString, size: 1) },
                      lead: badges + Text(message.userName + "：").foregroundColor(.secondary), height: 18)
            // 大表情单独占一行；按宽高比先占好位置，图到了行高不变。
            if let sticker = message.stickerURL {
                CachedImage(url: sticker, placeholder: Color.secondary.opacity(0.12))
                    .frame(width: min(72 * message.stickerAspect, 200), height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
            .font(.subheadline)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(message.userName)：\(message.text)")
            .task(id: [message.guardIconURL, wealthIcon]) {
                for url in [message.guardIconURL, wealthIcon].compactMap({ $0 }) {
                    if let image = await ImageCache.shared.load(url) { loaded[url] = image }
                }
            }
    }

    private var badges: Text {
        var result = Text(verbatim: "")
        if let url = message.guardIconURL { result = result + badge(url, CGSize(width: 15, height: 15)) }
        if message.wealthLevel > 0 { result = result + badge(wealthIcon, CGSize(width: 36, height: 16)) }
        if let medal = message.medal { result = result + inline(LiveBadgeImage.medal(medal)) }
        return result
    }

    /// 图没到时也占同样大小，到了行高和换行都不变。
    private func badge(_ url: URL?, _ size: CGSize) -> Text {
        let image = url.flatMap { ImageCache.shared.cachedImage(for: $0) ?? loaded[$0] }
        return inline(LiveBadgeImage.icon(image, url: url, size: size))
    }

    private func inline(_ image: UIImage) -> Text {
        Text(Image(uiImage: image)).baselineOffset(-3)
    }
}

/// 行内徽章的位图，右边带 4pt 间隔。
@MainActor
private enum LiveBadgeImage {
    private static let cache = NSCache<NSString, UIImage>()

    private static func render(_ key: String, _ size: CGSize, _ draw: () -> Void) -> UIImage {
        if let hit = cache.object(forKey: key as NSString) { return hit }
        let image = UIGraphicsImageRenderer(size: CGSize(width: size.width + 4, height: size.height))
            .image { _ in draw() }.withRenderingMode(.alwaysOriginal)
        cache.setObject(image, forKey: key as NSString)
        return image
    }

    static func icon(_ image: UIImage?, url: URL?, size: CGSize) -> UIImage {
        render(image == nil ? "blank \(size.width)" : url?.absoluteString ?? "", size) {
            image?.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    static func medal(_ medal: LiveMedal) -> UIImage {
        let text = "\(medal.name) \(medal.level)" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: UIColor.white
        ]
        let textSize = text.size(withAttributes: attributes)
        let size = CGSize(width: ceil(textSize.width) + 10, height: ceil(textSize.height) + 2)
        return render("medal \(medal.color) \(text)", size) {
            UIColor(Color(rgb: UInt32(medal.color))).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 4).fill()
            text.draw(at: CGPoint(x: 5, y: 1), withAttributes: attributes)
        }
    }
}
