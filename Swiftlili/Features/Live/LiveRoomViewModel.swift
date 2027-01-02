import Combine
import Foundation
import SwiftliliKit

/// 直播间页面的数据与播放控制。
///
/// 直播间是**独立的页面**，跟视频详情页（`VideoDetailView`）不共用视图和 view model。
/// 唯一共用的是底层的播放器 / 画面（`PlaybackController.shared`）：
/// 整个 App 只有一个播放核心和一块画面，直播间只是把它切到"直播模式"。
@MainActor
final class LiveRoomViewModel: ObservableObject {
    let roomID: Int64
    let controller = PlaybackController.shared
    /// 直播消息（弹幕 / 礼物 / 进场）。面板由 `RootView` 画在播放器上面，所以数据放在共享的 `LiveChatCenter` 里。
    let chatCenter = LiveChatCenter.shared
    /// 当前登录用户的 UID；未登录是 0。由页面传入。
    var viewerUID: Int64 = 0

    @Published private(set) var info: LiveRoomInfo?
    @Published private(set) var anchor: LiveAnchorPayload?
    @Published private(set) var isLoading = true
    @Published private(set) var errorMessage: String?

    private var desiredQN = 10000
    private var isLoadingStream = false
    /// 当前这条流的清晰度列表，从小窗回来时重新交给播放器。
    private var playInfo: LivePlayInfo?

    /// 离开直播间后在小窗里接着播的那一页（和 `VideoDetailViewModel.suspended` 同一个做法）：回来时直接用它，
    /// 画面、房间信息、消息都不重新加载；播放器关闭或换了内容就放掉。
    private static var suspended: LiveRoomViewModel?
    private var suspendedObservation: AnyCancellable?
    /// 消息连接全 App 只有一条，记下是谁连的：旧页面收尾时不能断掉新直播间的连接。
    private static weak var chatOwner: LiveRoomViewModel?
    /// 这次显示是从小窗接回来的，不用再加载。
    private(set) var isResumed = false

    /// 打开直播间用的数据：正在播的就是它时接着用原来那一份。
    static func make(roomID: Int64) -> LiveRoomViewModel {
        guard let kept = suspended, kept.roomID == roomID, kept.isPlayingHere, !kept.isLoading, !kept.isLoadingStream,
              kept.errorMessage == nil, kept.info?.isLive == true, !kept.controller.hasReachedEnd else {
            return LiveRoomViewModel(roomID: roomID)
        }
        return kept
    }

    private var isPlayingHere: Bool { controller.bvid == "live:\(roomID)" }

    func pageDidAppear(viewerUID: Int64) {
        let previous = Self.suspended
        Self.suspended = nil
        previous?.suspendedObservation = nil
        isResumed = previous === self
        if !isResumed { previous?.disconnectChat() }
        let accountChanged = self.viewerUID != viewerUID
        self.viewerUID = viewerUID
        guard isResumed else { return }
        // 离开期间可能点开过视频又退了回来，播放器上的回调要重新接上。
        attachToPlayer()
        if accountChanged || Self.chatOwner !== self { connectChat() } else { attachChat() }
        Task { await refreshInfo() }
    }

    /// 离开直播间：直播流留给小窗继续播，消息也一直连着，回来时列表不断。
    /// 真正关闭（工具栏的关闭按钮、小窗的关闭按钮）由调用方先停掉播放器。
    func pageDidDisappear() {
        // 直接换到另一个直播间时不留：新页面马上会接管播放器和消息。
        guard isPlayingHere, AppState.shared.selection != .liveRoom else { disconnectChat(); return }
        // 小窗不画弹幕，不用再往画面上送。
        if Self.chatOwner === self { chatCenter.chat.onDanmaku = nil }
        Self.suspended = self
        suspendedObservation = controller.$bvid.sink { [weak self] bvid in
            guard let self, bvid != "live:\(self.roomID)", Self.suspended === self else { return }
            Self.suspended = nil
            self.disconnectChat()
        }
    }

    init(roomID: Int64) {
        self.roomID = roomID
    }

    var isOffline: Bool { info.map { !$0.isLive } ?? false }

    func load() async {
        isLoading = true
        errorMessage = nil
        let session = controller.closeCount
        defer { isLoading = false }
        do {
            let infoResponse = try await APIClient.shared.send(LiveRoomInfoEndpoint(roomID: roomID))
            guard infoResponse.code == 0, let info = infoResponse.data else {
                throw APIError.server(code: infoResponse.code, message: infoResponse.message)
            }
            guard controller.closeCount == session else { return }
            self.info = info
            LiveRoomEntryEndpoint.reportEntry(roomID: roomID)

            // 主播资料不影响看直播，失败就不显示。
            if info.uid > 0 {
                Task { [weak self] in
                    let response = try? await APIClient.shared.send(LiveAnchorEndpoint(uid: info.uid))
                    guard let self, response?.code == 0 else { return }
                    self.anchor = response?.data
                }
            }

            guard info.isLive else {
                // 未开播 / 轮播：不取流，也不连消息。
                if controller.isLive { controller.stop() }
                chatCenter.chat.stop()
                return
            }
            // 消息连接放在取流前面：两件事互不依赖，消息先连上，画面一出来就有弹幕。
            controller.danmakuEnabled = SettingsStore.shared.defaultDanmakuEnabled
            connectChat()
            await startStream(title: info.title)
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 取流并交给播放器。
    private func startStream(title: String) async {
        guard !isLoadingStream else { return }
        isLoadingStream = true
        let session = controller.closeCount
        defer { isLoadingStream = false }
        do {
            let response = try await APIClient.shared.send(LivePlayInfoEndpoint(roomID: roomID, qn: desiredQN))
            guard response.code == 0, let payload = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            guard controller.closeCount == session else { return }
            let playInfo = payload.makePlayInfo()
            guard playInfo.isLive, !playInfo.candidateURLs.isEmpty else {
                errorMessage = "主播暂时没有可用的直播流"
                return
            }

            self.playInfo = playInfo
            attachToPlayer()
            controller.selectedQuality = playInfo.currentQN
            // 直播弹幕 = 同步滚动的直播间评论：每次进入 / 重连先清空，之后由聊天连接实时追加。
            controller.danmakuMessages = []

            let ok = await controller.loadLive(
                urls: playInfo.candidateURLs,
                roomID: roomID,
                title: title,
                artist: anchor?.info.name ?? "",
                artworkURL: info?.coverURL
            )
            if !ok { errorMessage = controller.errorMessage ?? "直播流暂时无法播放" }
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func changeQuality(_ qn: Int) async {
        guard qn != controller.selectedQuality, let info, info.isLive else { return }
        desiredQN = qn
        controller.setVideoLoading(true, message: "正在切换清晰度…")
        await startStream(title: info.title)
    }

    /// 断流 / 下播之后的"重新连接"：重新问一次房间状态，开播了就重新取流。
    func reconnect() async {
        controller.setVideoLoading(true, message: "正在重新连接…")
        await load()
    }

    // MARK: - 接到播放器和消息上

    private func attachToPlayer() {
        guard let playInfo else { return }
        controller.qualityOptions = playInfo.qualities.map { ($0.qn, $0.title) }
        controller.vipRequiredQualities = []
        controller.qualityChangeHandler = { [weak self] qn in
            guard let self else { return }
            Task { await self.changeQuality(qn) }
        }
        controller.liveReconnectHandler = { [weak self] in
            guard let self else { return }
            Task { await self.reconnect() }
        }
        if isResumed {
            // 路过的视频页可能留下这些；正常进直播间时由 `loadLive` 清掉。
            controller.selectedQuality = playInfo.currentQN
            controller.playbackEndedHandler = nil
            controller.nextEpisodeTitle = ""
            controller.videoAspect = nil
        }
    }

    private func connectChat() {
        guard let info else { return }
        Self.chatOwner = self
        attachChat()
        chatCenter.chat.start(roomID: info.roomID, uid: viewerUID)
    }

    private func attachChat() {
        chatCenter.chat.onRoomStatusChange = { [weak self] isLive in
            guard isLive, let self, self.isOffline else { return }
            Task { await self.reconnect() }
        }
        chatCenter.chat.onDanmaku = { [weak self] messages in self?.controller.appendLiveDanmaku(messages) }
    }

    private func disconnectChat() {
        guard Self.chatOwner === self else { return }
        Self.chatOwner = nil
        chatCenter.chat.onRoomStatusChange = nil
        chatCenter.chat.onDanmaku = nil
        chatCenter.chat.stop()
    }

    /// 从小窗回来时悄悄更新标题和人气，失败就留着原来的。
    private func refreshInfo() async {
        guard let response = try? await APIClient.shared.send(LiveRoomInfoEndpoint(roomID: roomID)),
              response.code == 0, let fresh = response.data, fresh.isLive, isPlayingHere else { return }
        info = fresh
    }
}
