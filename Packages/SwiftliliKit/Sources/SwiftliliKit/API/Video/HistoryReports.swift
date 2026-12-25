import Foundation

/// 本机发出的播放进度上报。退出播放和刷新历史几乎同时发生，服务端那时往往还停在开播的 0 秒，
/// 所以刷新前先等上报发完，并以本机刚报过的进度为准。
@MainActor
public enum HistoryReports {
    private static var latest: [String: (seconds: Int, at: Date)] = [:]
    private static var lastSend: Task<Void, Never>?

    /// 分集号 → bvid。一次请求拿到整季，同一部番剧的多条记录只查一次。
    private static var episodeBVIDs: [Int64: String] = [:]

    /// 历史列表里见过的番剧分集：bvid 对应的分集号。
    static func episodeID(of bvid: String) -> Int64? { episodeBVIDs.first { $0.value == bvid }?.key }

    /// 番剧（`pgc`）历史条目只带分集号、没有 bvid，不补上的话列表里会被当成无法打开而丢掉。
    public static func resolvingEpisodes(_ items: [HistoryItem]) async -> [HistoryItem] {
        var items = items
        for index in items.indices {
            let history = items[index].history
            guard history.business == "pgc", let epid = history.epid, epid > 0 else { continue }
            if let bvid = history.bvid, !bvid.isEmpty { episodeBVIDs[epid] = bvid; continue }
            if episodeBVIDs[epid] == nil,
               let season = try? await APIClient.shared.send(BangumiSeasonEndpoint(episodeID: epid)).result {
                for episode in season.episodes { episodeBVIDs[episode.epID] = episode.bvid }
            }
            items[index].history.bvid = episodeBVIDs[epid]
        }
        return items
    }

    /// 账号里这个稿件上次看到哪一 P、第几秒（任何入口打开都续播）。没登录、没看过、刚开头或已看完时返回 nil。
    public static func resumePoint(aid: Int64, bvid: String, cid: Int64) async -> (cid: Int64, seconds: Double)? {
        await lastSend?.value
        guard let response = try? await APIClient.shared.send(PlayProgressEndpoint(aid: aid, bvid: bvid, cid: cid)),
              response.code == 0, let data = response.data,
              let lastCID = data.lastPlayCID, let milliseconds = data.lastPlayTime, milliseconds > 5000 else { return nil }
        return (lastCID, Double(milliseconds) / 1000)
    }

    /// 上次的进度是否值得续播：已经看过 98% 以上就当看完了，重新从头播
    /// （落在片尾黑场 / 职员表上，看起来像没加载出画面）。
    public static func shouldResume(seconds: Double, duration: Int) -> Bool {
        duration <= 0 || seconds < Double(duration) * 0.98
    }

    public static func send(_ endpoint: HistoryHeartbeatEndpoint) {
        latest[endpoint.bvid] = (endpoint.playedTime, Date())
        let previous = lastSend
        // 按发出顺序送达，后报的进度不会被先报的盖掉。
        lastSend = Task {
            await previous?.value
            _ = try? await APIClient.shared.send(endpoint)
        }
    }

    /// 请求历史记录前调用：刚播放过就稍等一下（离开播放页的最后一次上报可能还没发出），再等它送达。
    public static func settle() async {
        if latest.values.contains(where: { Date().timeIntervalSince($0.at) < 30 }) {
            try? await Task.sleep(nanoseconds: 600_000_000)
        }
        await lastSend?.value
    }

    /// 历史条目该显示的进度。本机上报不早于服务端记录时间就用本机的；之后在别处看过则用服务端的。
    public static func progress(bvid: String?, server: Int, duration: Int, viewAt: Int) -> Int {
        guard let bvid, let local = latest[bvid], local.seconds > 0,
              local.at.timeIntervalSince1970 >= Double(viewAt) - 20 else { return server }
        return duration > 0 && local.seconds >= duration - 1 ? -1 : local.seconds
    }
}

/// 播放器信息接口里的“上次播放位置”。
struct PlayProgressEndpoint: BiliEndpoint {
    struct Response: Decodable, Sendable {
        struct Payload: Decodable, Sendable {
            let lastPlayTime: Int?
            let lastPlayCID: Int64?
            enum CodingKeys: String, CodingKey { case lastPlayTime = "last_play_time", lastPlayCID = "last_play_cid" }
        }
        let code: Int
        let data: Payload?
    }
    let aid: Int64
    let bvid: String
    let cid: Int64
    var host: String { "api.bilibili.com" }
    var path: String { "/x/player/wbi/v2" }
    var signedItems: [String: String]? { ["aid": String(aid), "bvid": bvid, "cid": String(cid)] }
}
