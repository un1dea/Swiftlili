import AVFoundation
import SwiftUI
import SwiftliliKit

/// 一次播放对应的弹幕：取数（按 6 分钟分段懒加载）、过滤、设置，以及画布。
@MainActor
final class DanmakuSession: ObservableObject {
    let canvas = DanmakuCanvasView(frame: .zero)

    @Published var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: "danmakuEnabled"); canvas.isEnabled = isEnabled }
    }
    @Published var opacity: Double {
        didSet { UserDefaults.standard.set(opacity, forKey: "danmakuOpacity"); canvas.displayOpacity = opacity }
    }
    @Published var fontScale: Double {
        didSet { UserDefaults.standard.set(fontScale, forKey: "danmakuFontScale"); canvas.fontScale = fontScale }
    }

    private var all: [DanmakuMessage] = []
    private var loadedSegments = Set<Int>()
    private var loadingSegments = Set<Int>()
    private var cid: Int64?
    private var bvid: String?
    private var duration: TimeInterval = 0
    private weak var player: AVPlayer?
    private var timeObserver: Any?
    private var loadGeneration = 0

    init() {
        let defaults = UserDefaults.standard
        isEnabled = defaults.object(forKey: "danmakuEnabled") as? Bool ?? true
        opacity = defaults.object(forKey: "danmakuOpacity") as? Double ?? 0.9
        fontScale = defaults.object(forKey: "danmakuFontScale") as? Double ?? 1.0
        canvas.isEnabled = isEnabled
        canvas.displayOpacity = opacity
        canvas.fontScale = fontScale
    }

    /// 换了视频 / 分P：清空旧弹幕，挂到新的播放器上。
    func start(bvid: String, cid: Int64, duration: TimeInterval, player: AVPlayer) {
        stop()
        self.bvid = bvid
        self.cid = cid
        self.duration = duration
        self.player = player
        loadGeneration += 1
        all = []; loadedSegments = []; loadingSegments = []
        canvas.messages = []
        canvas.currentTime = { [weak player] in player?.currentTime().seconds.finiteOrZero ?? 0 }
        canvas.isPlaying = { [weak player] in player?.timeControlStatus == .playing }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 2, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.ensureLoaded(around: time.seconds.finiteOrZero) }
        }
        ensureLoaded(around: 0)
    }

    func stop() {
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        canvas.isPlaying = { false }
        canvas.messages = []
        all = []
        cid = nil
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
        merge([DanmakuMessage(id: UInt64(Date().timeIntervalSince1970 * 1_000_000), time: max(0, time), text: message,
                              color: color, mode: mode, pool: 0, weight: 0, attr: 1)])
    }

    private func merge(_ new: [DanmakuMessage]) {
        let known = Set(all.map(\.id))
        all.append(contentsOf: new.filter { !known.contains($0.id) })
        all.sort { $0.time < $1.time }
        // 这一版只画滚动 / 顶部 / 底部弹幕；高级弹幕、字幕池、特殊池先不显示。
        let settings = DanmakuFilterSettings(allowsAdvanced: false, allowsSubtitle: false, allowsSpecial: false)
        canvas.messages = DanmakuFilter.apply(settings, to: all)
    }
}

private extension Double {
    var finiteOrZero: Double { isFinite ? self : 0 }
}
