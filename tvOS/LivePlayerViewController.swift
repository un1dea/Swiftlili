import AVKit
import Combine
import UIKit
import SwiftliliKit

/// 直播间：系统播放器 + 画面上的实时弹幕；下滑的内容标签里可以直接换台。
/// HIG › Live-viewing apps：按一下就开播，换台立即有反馈，离开直播就停止声音。
@MainActor
final class LivePlayerViewController: AVPlayerViewController {
    private var room: Video
    private let rooms: [Video]
    private let chat = LiveChatModel()
    private let canvas = DanmakuCanvasView(frame: .zero)
    private var comments: [DanmakuMessage] = []
    private var commentCounter: UInt64 = 0
    private var qualities: [LiveQuality] = []
    private var quality = 0
    private var preferredQuality = 10000
    private var roomTitle = ""
    private var loadTask: Task<Void, Never>?
    private var statusObservers = Set<AnyCancellable>()
    private var watchdog: PlaybackWatchdog?
    private var liveRoomID: Int64?
    private let spinner = UIActivityIndicatorView(style: .large)
    private var related: RelatedViewController?

    init(room: Video, rooms: [Video]) {
        self.room = room
        self.rooms = rooms.filter(\.isLive)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        if let overlay = contentOverlayView {
            canvas.frame = overlay.bounds
            canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            overlay.addSubview(canvas)
            spinner.color = .white
            spinner.center = CGPoint(x: overlay.bounds.midX, y: overlay.bounds.midY)
            spinner.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
            overlay.addSubview(spinner)
        }
        DanmakuSettings.apply(to: canvas)
        player = AVPlayer()
        canvas.currentTime = { [weak self] in
            let t = self?.player?.currentTime().seconds ?? 0
            return t.isFinite ? t : 0
        }
        canvas.isPlaying = { [weak self] in self?.player?.timeControlStatus == .playing }
        canvas.playbackRate = { [weak self] in Double(self?.player?.rate ?? 1) }
        player?.publisher(for: \.timeControlStatus).sink { [weak self] status in
            if status == .playing { self?.spinner.stopAnimating() }
        }.store(in: &statusObservers)
        if let player {
            // 断网后重新取流：连不上就保持原样，下一轮再试；真下播了由聊天连接提示。
            watchdog = PlaybackWatchdog(player: player, isLive: { true }) { [weak self] in
                guard let self, let id = liveRoomID, presentedViewController == nil else { return }
                try? await play(roomID: id)
            }
        }
        chat.onDanmaku = { [weak self] messages in self?.append(messages) }
        chat.onRoomStatusChange = { [weak self] live in
            if !live { self?.fail(title: "直播已结束", message: "主播已下播。") }
        }
        if rooms.count > 1 {
            let list = RelatedViewController(title: "正在直播")
            list.onSelect = { [weak self] next in self?.open(next) }
            customInfoViewControllers = [list]
            list.show(rooms, current: room.id)
            related = list
        }
        start()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed else { return }
        loadTask?.cancel()
        watchdog?.stop(); watchdog = nil
        chat.stop()
        player?.pause()
        player?.replaceCurrentItem(with: nil)
    }

    private func open(_ next: Video) {
        guard next.id != room.id else { return }
        room = next
        related?.show(rooms, current: room.id)
        start()
    }

    // MARK: 开播

    private func start() {
        guard let roomID = room.liveRoomID else { return }
        loadTask?.cancel()
        chat.stop()
        liveRoomID = nil
        player?.replaceCurrentItem(with: nil)
        comments = []; canvas.messages = []
        roomTitle = ""
        spinner.startAnimating()
        loadTask = Task {
            do {
                let response = try await APIClient.shared.send(LiveRoomInfoEndpoint(roomID: roomID))
                guard response.code == 0, let info = response.data else {
                    throw APIError.server(code: response.code, message: response.message)
                }
                try Task.checkCancellation()
                guard info.isLive else { return fail(title: "还没有开播", message: "主播现在不在直播。") }
                roomTitle = info.title
                LiveRoomEntryEndpoint.reportEntry(roomID: info.roomID)
                chat.start(roomID: info.roomID, uid: Session.shared.user?.id ?? 0)
                try await play(roomID: info.roomID)
                liveRoomID = info.roomID
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { fail(title: "无法观看直播", message: error.localizedDescription) }
            }
        }
    }

    /// 依次试每个 HLS 候选地址，第一个能起播的就用。
    private func play(roomID: Int64) async throws {
        let response = try await APIClient.shared.send(LivePlayInfoEndpoint(roomID: roomID, qn: preferredQuality))
        guard response.code == 0, let payload = response.data else {
            throw APIError.server(code: response.code, message: response.message)
        }
        try Task.checkCancellation()
        let info = payload.makePlayInfo()
        qualities = info.qualities
        quality = info.currentQN
        rebuildMenu()
        let headers = Self.headers()
        for url in info.candidateURLs where url.pathExtension != "flv" {
            // 直播 HLS 的分片是相对路径、不带签名参数：经本机桥转一道补上。
            var local = url
            if url.query != nil { local = try await LocalHLSBridge.shared.registerLive(url: url, headers: headers) }
            let item = AVPlayerItem(asset: AVURLAsset(url: local, options: ["AVURLAssetHTTPHeaderFieldsKey": headers]))
            item.externalMetadata = metadata()
            try Task.checkCancellation()
            player?.replaceCurrentItem(with: item)
            player?.play()
            // 起播以后中断（断网等）不弹窗：由 `watchdog` 重新取流。
            if await ready(item) { return }
            try Task.checkCancellation()
        }
        throw APIError.server(code: -1, message: "直播流暂时无法播放")
    }

    private func ready(_ item: AVPlayerItem) async -> Bool {
        for _ in 0..<80 {
            if item.status != .unknown { return item.status == .readyToPlay }
            guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return false }
        }
        return false
    }

    private static func headers() -> [String: String] {
        var headers = [
            "Referer": "https://live.bilibili.com/",
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
        ]
        let cookies = (HTTPCookieStorage.shared.cookies ?? []).filter { $0.domain.hasSuffix("bilibili.com") }
        let value = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        if !cookies.isEmpty, !value.contains(",") { headers["Cookie"] = value }
        return headers
    }

    private func metadata() -> [AVMetadataItem] {
        [(AVMetadataIdentifier.commonIdentifierTitle, roomTitle.isEmpty ? room.title : roomTitle),
         (.iTunesMetadataTrackSubTitle, [room.creator, room.published].filter { !$0.isEmpty }.joined(separator: " · ")),
         (.commonIdentifierDescription, roomTitle)].map { identifier, value in
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            item.extendedLanguageTag = "und"
            return item
        }
    }

    // MARK: 弹幕与菜单

    private func append(_ messages: [LiveDanmakuMessage]) {
        let t = player?.currentTime().seconds ?? 0
        let now = t.isFinite ? t : 0
        for message in messages {
            commentCounter += 1
            var item = DanmakuMessage(id: commentCounter, time: now + 0.05, text: message.text, color: 0xFFFFFF,
                                      mode: 1, pool: 0, weight: 0, attr: 0)
            item.emotes = message.emotes
            comments.append(item)
        }
        // 只在很长时才裁剪（裁剪会让画布重置一次）。
        if comments.count > 3000 { comments.removeFirst(comments.count - 1500) }
        canvas.messages = comments
    }

    private func rebuildMenu() {
        let quality = UIMenu(title: "清晰度", image: UIImage(systemName: "sparkles.tv"), children: qualities.map { option in
            UIAction(title: option.title, state: option.qn == self.quality ? .on : .off) { [weak self] _ in
                guard let self, option.qn != self.quality else { return }
                preferredQuality = option.qn
                start()
            }
        })
        transportBarCustomMenuItems = [quality, DanmakuSettings.menu(for: canvas) { [weak self] in self?.rebuildMenu() }]
    }

    private func fail(title: String, message: String) {
        spinner.stopAnimating()
        player?.pause()
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "重试", style: .default) { [weak self] _ in self?.start() })
        alert.addAction(UIAlertAction(title: "返回", style: .cancel) { [weak self] _ in self?.dismiss(animated: true) })
        present(alert, animated: true)
    }
}
