import AVFoundation
import Combine

/// 长时间断网后的自动恢复（三端点播和直播共用）：盯着播放器，发现它想播却再也走不动了，就让界面重新装载。
///
/// - 点播：分片连着取不到约半分钟，AVPlayer 就彻底放弃（网络恢复、拖进度都不再发请求，`item.status` 仍是 `readyToPlay`），
///   只能换一个播放项。以本机桥的 `needsReload` 为准（播放器不再要数据、且 CDN 连得上），慢速缓冲不会误判。
/// - 直播：连续卡住 15 秒就重新取流；`recover` 取不到（还没网）应当什么都不改，下一轮再试。
@MainActor
public final class PlaybackWatchdog {
    private let player: AVPlayer
    private let isLive: () -> Bool
    private let wantsPlaying: (() -> Bool)?
    private let recover: () async -> Void
    private var timer: Timer?
    private var lastTime = -1.0
    private var stuckSince: Date?
    private var busy = false
    private var wasActive = false
    private var rateObserver: AnyCancellable?
    /// 播放器自己停下了（没数据 / 取流失败），不是谁按了暂停。直播断流时缓冲不一定是空的，只有速率变化的原因能分清。
    public private(set) var stoppedByItself = false

    /// `wantsPlaying`：用户此刻是不是想让它播。不传时按播放器自己的状态判断（系统播放界面用）。
    public init(player: AVPlayer, isLive: @escaping () -> Bool, wantsPlaying: (() -> Bool)? = nil,
                recover: @escaping () async -> Void) {
        self.player = player
        self.isLive = isLive
        self.wantsPlaying = wantsPlaying
        self.recover = recover
        // 主人丢掉监视器后定时器自己停。
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] timer in
            guard self != nil else { return timer.invalidate() }
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        rateObserver = NotificationCenter.default.publisher(for: AVPlayer.rateDidChangeNotification, object: player)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                let reason = note.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason
                MainActor.assumeIsolated { self?.rateChanged(reason) }
            }
    }

    private func rateChanged(_ reason: AVPlayer.RateDidChangeReason?) {
        if player.rate != 0 { stoppedByItself = false; return }
        switch reason {
        case .setRateCalled, .audioSessionInterrupted, .appBackgrounded: break
        default: stoppedByItself = true
        }
    }

    /// 用户按了暂停（播放器本来就停着时没有速率变化，要由界面说一声）。
    public func userPaused() { stoppedByItself = false }

    public func stop() { timer?.invalidate(); timer = nil }

    /// 用户暂停、系统打断引起的暂停都不算；数据耗尽停下、一直在等、播放项失败才算。
    private func looksStuck(_ item: AVPlayerItem) -> Bool {
        if item.status == .failed { return wasActive }
        if stoppedByItself { return true }
        switch player.timeControlStatus {
        case .paused:
            if !item.isPlaybackBufferEmpty { wasActive = false }
            return wasActive
        default:
            wasActive = true
            return true
        }
    }

    private func tick() {
        guard !busy, let item = player.currentItem else { stuckSince = nil; return }
        let time = item.currentTime().seconds
        let moved = time.isFinite && abs(time - lastTime) > 0.3
        if time.isFinite { lastTime = time }
        let wants = wantsPlaying?() ?? looksStuck(item)
        guard wants, !moved || item.status == .failed else { stuckSince = nil; return }
        let since = stuckSince ?? Date()
        stuckSince = since
        let live = isLive()
        guard Date().timeIntervalSince(since) >= (live ? 15 : 9) else { return }
        let total = item.duration.seconds
        if !live, total.isFinite, total > 0, time >= total - 1 { return }
        busy = true
        let url = (item.asset as? AVURLAsset)?.url
        Task { [weak self] in
            var reload = live
            if !live, let url { reload = await LocalHLSBridge.shared.needsReload(url) }
            // 问的这会儿换了播放项（切清晰度、换视频），就不用管了。
            if reload, let self, self.player.currentItem === item { await self.recover() }
            self?.stuckSince = nil
            self?.busy = false
        }
    }
}
