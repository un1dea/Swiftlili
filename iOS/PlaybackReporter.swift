import Combine
import Foundation
import SwiftliliKit

/// 播放记录上报（与 macOS 版同一接口 `HistoryHeartbeatEndpoint`）：
/// 开播上报 0 秒、播放中每 15 秒一次、暂停 / 拖动落位 / 播完 / 离开页面各一次。
/// 登录后才上报（没有 `bili_jct` 就什么都不做）；同时把进度记在本机，下次打开同一视频接着看。
@MainActor
final class PlaybackReporter {
    private let aid: Int64
    private let bvid: String
    private let cid: Int64
    private let playback: PlaybackState
    private let startTimestamp = Int(Date().timeIntervalSince1970)
    private var timer: Task<Void, Never>?
    private var cancellable: AnyCancellable?
    private var lastReported = -1

    static func savedProgress(for bvid: String) -> Double {
        UserDefaults.standard.double(forKey: "playbackProgress.\(bvid)")
    }

    init(aid: Int64, bvid: String, cid: Int64, playback: PlaybackState) {
        self.aid = aid; self.bvid = bvid; self.cid = cid; self.playback = playback
        report(at: 0)
        // 暂停（含缓冲以外的停止）时上报一次。
        cancellable = playback.$isPlaying.removeDuplicates().dropFirst().sink { [weak self] playing in
            guard let self else { return }
            if !playing { self.flush() }
        }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled, let self else { return }
                if self.playback.isPlaying { self.flush() }
            }
        }
    }

    /// 上报当前进度并存本机。
    func flush() {
        let seconds = playback.currentTime
        guard seconds.isFinite else { return }
        if seconds > 0 {
            let nearEnd = playback.duration > 0 && seconds >= playback.duration - 3
            UserDefaults.standard.set(nearEnd ? 0 : seconds, forKey: "playbackProgress.\(bvid)")
        }
        report(at: Int(seconds))
    }

    func stop() {
        flush()
        timer?.cancel(); timer = nil
        cancellable = nil
    }

    private func report(at playedTime: Int) {
        guard let csrf = HTTPCookieStorage.shared.cookies?
            .first(where: { $0.name == "bili_jct" && $0.domain.hasSuffix("bilibili.com") })?.value else { return }
        let cap = playback.duration > 0 ? Int(playback.duration) : playedTime
        let endpoint = HistoryHeartbeatEndpoint(
            aid: aid, bvid: bvid, cid: cid, playedTime: min(playedTime, max(cap, 0)),
            realTime: max(0, Int(Date().timeIntervalSince1970) - startTimestamp),
            startTimestamp: startTimestamp, csrf: csrf)
        Task { _ = try? await APIClient.shared.send(endpoint) }
    }
}
