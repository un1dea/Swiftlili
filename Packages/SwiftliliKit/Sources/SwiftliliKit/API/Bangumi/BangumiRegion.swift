import Foundation

/// 番剧自己的取流接口。这里只用它的状态码判断当前地区能不能看，不拿它的播放地址。
private struct BangumiPlayCheckEndpoint: BiliEndpoint {
    struct Status: Decodable, Sendable { let code: Int; let message: String? }
    typealias Response = Status
    let host = "api.bilibili.com"
    let path = "/pgc/player/web/playurl"
    let episodeID: Int64
    var queryItems: [URLQueryItem] { [.init(name: "ep_id", value: String(episodeID)), .init(name: "fnval", value: "16")] }
}

public enum BangumiRegion {
    /// 打开视频失败时，把笼统的报错换成看得懂的原因。
    ///
    /// 当前地区没有版权时，稿件详情和取流接口只回「-404 啥都木有」，和视频被删除一模一样；
    /// 番剧取流接口才会明确回 `-10403 …所在地区不可观看`，确认是它就按地区限制处理；
    /// 其余的 -404 换成「已失效或地区无版权」，别的错误原样返回。
    public static func explain(_ error: Error, bvid: String, seasonID: Int64?) async -> Error {
        guard case let APIError.server(code, _) = error, code != 0 else { return error }
        let fallback = code == -404 ? APIError.videoUnavailable : error
        // 历史记录进来的没有 seasonID，但拉列表时已经知道它是哪一集。
        var episodeID = await HistoryReports.episodeID(of: bvid)
        if episodeID == nil, let seasonID {
            episodeID = try? await APIClient.shared.send(BangumiSeasonEndpoint(seasonID: seasonID)).result?
                .episodes.first(where: { $0.bvid == bvid })?.epID
        }
        guard let episodeID,
              let status = try? await APIClient.shared.send(BangumiPlayCheckEndpoint(episodeID: episodeID)),
              // -10403 也用于「大会员专享」，以文案里的「地区」区分。
              status.code == -10403, status.message?.contains("地区") == true else { return fallback }
        return APIError.regionLocked
    }
}
