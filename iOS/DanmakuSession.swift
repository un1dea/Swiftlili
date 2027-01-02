import AVFoundation
import Combine
import SwiftUI
import SwiftliliKit

/// 一次播放对应的弹幕：取数（按 6 分钟分段懒加载）、过滤、设置，以及画布。
@MainActor
final class DanmakuSession: ObservableObject {
    let canvas = DanmakuCanvasView(frame: .zero)

    @Published var isEnabled: Bool {
        didSet { canvas.isEnabled = isEnabled }
    }
    @Published var opacity: Double {
        didSet { UserDefaults.standard.set(opacity, forKey: "danmakuOpacity"); canvas.displayOpacity = opacity }
    }
    @Published var fontScale: Double {
        didSet { UserDefaults.standard.set(fontScale, forKey: "danmakuFontScale"); canvas.fontScale = fontScale }
    }

    /// 用户开关弹幕：同时记进设置里的「默认开启弹幕」。
    func toggle() {
        isEnabled.toggle()
        MobileSettings.shared.defaultDanmakuEnabled = isEnabled
    }

    private var all: [DanmakuMessage] = []
    /// 直播间里发弹幕走这条消息连接；点播时为 nil。
    private(set) var liveChat: LiveChatModel?
    private var loadedSegments = Set<Int>()
    private var loadingSegments = Set<Int>()
    private var cid: Int64?
    private var bvid: String?
    private var duration: TimeInterval = 0
    private weak var player: AVPlayer?
    private var timeObserver: Any?
    private var loadGeneration = 0
    private var filtering: Task<Void, Never>?

    init() {
        let defaults = UserDefaults.standard
        isEnabled = MobileSettings.shared.defaultDanmakuEnabled
        opacity = defaults.object(forKey: "danmakuOpacity") as? Double ?? 0.9
        fontScale = defaults.object(forKey: "danmakuFontScale") as? Double ?? 1.0
        canvas.isEnabled = isEnabled
        canvas.displayOpacity = opacity
        canvas.fontScale = fontScale
        canvas.areaFraction = MobileSettings.shared.danmakuArea
        // 账号屏蔽列表同步到了、改了、开关动了：按新规则重筛（直播只影响之后到的弹幕）。
        let list = DanmakuBlockList.shared
        blockSubscription = list.$rules.combineLatest(list.$isSyncEnabled)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.refilter() } }
    }
    private var blockSubscription: AnyCancellable?

    /// 换了视频 / 分P：清空旧弹幕，挂到新的播放器上。
    func start(bvid: String, cid: Int64, duration: TimeInterval, player: AVPlayer) {
        stop()
        DanmakuBlockList.shared.refreshIfStale()
        // 每次开始新的播放都按当前设置取显示区域、默认开关。
        canvas.areaFraction = MobileSettings.shared.danmakuArea
        self.bvid = bvid
        self.cid = cid
        canvas.cid = cid
        self.duration = duration
        self.player = player
        loadGeneration += 1
        all = []; loadedSegments = []; loadingSegments = []
        canvas.messages = []
        canvas.currentTime = { [weak player] in player?.currentTime().seconds.finiteOrZero ?? 0 }
        canvas.isPlaying = { [weak player] in player?.timeControlStatus == .playing }
        canvas.playbackRate = { [weak player] in Double(player?.rate ?? 1) }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 2, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.ensureLoaded(around: time.seconds.finiteOrZero) }
        }
        ensureLoaded(around: 0)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-debugSpecial") {
            // 调试：注入一条高级弹幕（0.2,0.3 → 0.7,0.6，旋转 -15°，存活 30 秒）。
            merge([DanmakuMessage(id: 9_000_001, time: 1, text: "[0.2,0.3,\"1-0.6\",30,\"高级弹幕测试\",-15,0,0.7,0.6,6000,0,1,\"\",1]",
                                  color: 0xFFD302, mode: 7, pool: 0, weight: 0, attr: 0)])
        }
        #endif
    }

    // MARK: 直播：聊天消息当作弹幕滚动

    private var liveCounter: UInt64 = 0

    /// 直播间：弹幕时间轴就是播放器当前时间；聊天文字到达时按"此刻"发射。
    func startLive(player: AVPlayer, chat: LiveChatModel? = nil) {
        stop()
        DanmakuBlockList.shared.refreshIfStale()
        liveChat = chat
        self.player = player
        all = []
        canvas.cid = nil
        canvas.messages = []
        canvas.specialMessages = []
        canvas.currentTime = { [weak player] in player?.currentTime().seconds.finiteOrZero ?? 0 }
        canvas.isPlaying = { [weak player] in player?.timeControlStatus == .playing }
        canvas.playbackRate = { [weak player] in Double(player?.rate ?? 1) }
    }

    func appendLive(_ messages: [LiveDanmakuMessage]) {
        guard !messages.isEmpty else { return }
        let now = (player?.currentTime().seconds ?? 0).finiteOrZero
        let filter = MobileSettings.shared.danmakuFilter
        for message in messages {
            liveCounter += 1
            var item = DanmakuMessage(id: DanmakuMarks.localID(liveCounter), time: now + 0.05, text: message.text, color: 0xFFFFFF,
                                      mode: 1, pool: 0, weight: 0, attr: 0)
            item.emotes = message.emotes
            item.isOwn = message.isOwn
            if !item.isOwn, filter.isBlocked(DanmakuMessage(id: item.id, time: 0, text: item.text, color: 0, mode: 1, pool: 0, weight: 0, attr: 0,
                                                           midHash: DanmakuMarks.senderHash(String(message.userID)))) { continue }
            all.append(item)
        }
        // 只在很长时才裁剪（裁剪会让画布重置一次）。
        if all.count > 3000 { all.removeFirst(all.count - 1500) }
        canvas.messages = all
    }

    func stop() {
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        canvas.isPlaying = { false }
        filtering?.cancel()
        canvas.messages = []
        canvas.specialMessages = []
        all = []
        cid = nil
        liveChat = nil
    }

    /// 当前所在分段必须加载；离下一段不到 30 秒时顺便预取下一段。
    private func ensureLoaded(around time: TimeInterval) {
        let segment = Int(time / DanmakuService.segmentDuration) + 1
        load(segment: segment)
        let intoSegment = time - Double(segment - 1) * DanmakuService.segmentDuration
        if DanmakuService.segmentDuration - intoSegment < 30, Double(segment) * DanmakuService.segmentDuration < duration {
            load(segment: segment + 1)
        }
    }

    private func load(segment: Int) {
        guard let cid, !loadedSegments.contains(segment), !loadingSegments.contains(segment) else { return }
        loadingSegments.insert(segment)
        let generation = loadGeneration
        Task { [weak self] in
            let messages = (try? await DanmakuService.shared.load(cid: cid, segment: segment)) ?? []
            guard let self, generation == self.loadGeneration else { return }
            self.loadingSegments.remove(segment)
            self.loadedSegments.insert(segment)
            self.merge(messages)
        }
    }

    /// 发送弹幕：成功后立刻在画面上显示自己发的这一条。
    func send(_ text: String, color: UInt32, mode: Int, at time: TimeInterval) async throws {
        // 直播间：只发滚动白字，发出后由消息连接推回来。
        if let liveChat {
            try await liveChat.send(text)
            isEnabled = true
            return
        }
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { throw APIError.server(code: -1, message: "弹幕内容不能为空") }
        guard message.count <= 100 else { throw APIError.server(code: -1, message: "弹幕不能超过 100 个字符") }
        guard let bvid, let cid else { throw APIError.invalidResponse }
        let cookies = HTTPCookieStorage.shared.cookies ?? []
        guard cookies.contains(where: { $0.name == "SESSDATA" && $0.domain.hasSuffix("bilibili.com") }),
              let csrf = cookies.first(where: { $0.name == "bili_jct" && $0.domain.hasSuffix("bilibili.com") })?.value else {
            throw APIError.server(code: -1, message: "请先登录后再发送弹幕")
        }
        let response = try await APIClient.shared.send(SendDanmakuEndpoint(
            bvid: bvid, cid: cid, message: message, progressMilliseconds: Int(max(0, time) * 1000), csrf: csrf,
            color: Int(color), mode: mode))
        guard response.code == 0 else { throw APIError.server(code: response.code, message: response.message) }
        let own = DanmakuMessage(id: response.dmid ?? DanmakuMarks.localID(UInt64(Date().timeIntervalSince1970 * 1_000_000)), time: max(0, time),
                                 text: message, color: color, mode: mode, pool: 0, weight: 0, attr: 1)
        DanmakuMarks.addSent(own, cid: cid)
        merge([own])
        if !DanmakuMode.isAdvanced(mode) { canvas.showNow(own) }
    }

    private func merge(_ new: [DanmakuMessage]) {
        let known = Set(all.map(\.id))
        all.append(contentsOf: new.filter { !known.contains($0.id) })
        all.sort { $0.time < $1.time }
        refilter()
    }

    private func refilter() {
        guard cid != nil else { return }
        // 一段可能有上万条，逐条比对屏蔽词放在后台。滚动 / 顶部 / 底部走画布；高级弹幕（mode 7）单独一层；代码 / BAS 弹幕（8、9）不支持。
        let settings = MobileSettings.shared.danmakuFilter, all = all
        filtering?.cancel()
        filtering = Task { [weak self] in
            let (regular, special) = await Task.detached(priority: .userInitiated) {
                let filtered = DanmakuFilter.apply(settings, to: all)
                return (filtered.filter { !DanmakuMode.isAdvanced($0.mode) }, filtered.filter { $0.mode == 7 })
            }.value
            guard let self, !Task.isCancelled else { return }
            self.canvas.messages = regular
            self.canvas.specialMessages = special
        }
    }
}

private extension Double {
    var finiteOrZero: Double { isFinite ? self : 0 }
}
