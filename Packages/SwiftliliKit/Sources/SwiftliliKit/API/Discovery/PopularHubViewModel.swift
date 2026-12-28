import Combine
import Foundation

/// 「榜单」：对应官网热门页的六个栏目。常驻一份，切栏目、进视频页再回来时数据和滚动位置都还在。
@MainActor
public final class PopularHubViewModel: ObservableObject {
    public static let shared = PopularHubViewModel()

    public enum Section: String, CaseIterable, Sendable {
        case all, weekly, precious, rank, music, game
        public var title: String {
            switch self {
            case .all: "综合热门"
            case .weekly: "每周必看"
            case .precious: "入站必刷"
            case .rank: "排行榜"
            case .music: "全站音乐榜"
            case .game: "手游热榜"
            }
        }
    }

    /// 排行榜的分区：投稿分区按 `rid`，番剧影视按 `season_type`。
    public enum RankCategory: Hashable, Sendable {
        case video(Int), bangumi, season(Int)

        public static let all: [(title: String, value: RankCategory)] = [
            ("全部", .video(0)), ("番剧", .bangumi), ("国创", .season(4)), ("纪录片", .season(3)), ("电影", .season(2)),
            ("电视剧", .season(5)), ("综艺", .season(7)), ("动画", .video(1005)), ("游戏", .video(1008)), ("鬼畜", .video(1007)),
            ("音乐", .video(1003)), ("舞蹈", .video(1004)), ("影视", .video(1001)), ("娱乐", .video(1002)), ("知识", .video(1010)),
            ("科技数码", .video(1012)), ("美食", .video(1020)), ("汽车", .video(1013)), ("时尚美妆", .video(1014)),
            ("体育运动", .video(1018)), ("动物", .video(1024))
        ]
        public var isVideo: Bool { if case .video = self { true } else { false } }
    }

    /// 一份列表的状态。每个栏目 / 期数 / 分区各一份，切换时互不覆盖。
    public struct Feed {
        /// 综合热门用视频网格，其余栏目用 `ChartList`。
        public var videos: [Video] = []
        public var entries: [ChartEntry] = []
        public var isLoading = false
        public var error: String?
        public var hasMore = true
        public var next = 0
        public var isEmpty: Bool { videos.isEmpty && entries.isEmpty }
    }

    @Published public var section: Section = .all
    @Published public var category: RankCategory = .video(0)
    @Published public var musicKind: MusicChartKind = .hot

    @Published public private(set) var weeklyPeriods: [WeeklyPeriod] = []
    /// nil = 最新一期。
    @Published public var weeklyNumber: Int?
    @Published public private(set) var musicPeriods: [MusicChartKind: [MusicPeriod]] = [:]
    @Published public var musicPeriodID: [MusicChartKind: Int] = [:]

    @Published private var feeds: [String: Feed] = [:]

    public var weekly: WeeklyPeriod? { weeklyPeriods.first { $0.number == weeklyNumber } ?? weeklyPeriods.first }
    public var music: MusicPeriod? {
        let periods = musicPeriods[musicKind] ?? []
        return periods.first { $0.id == musicPeriodID[musicKind] } ?? periods.first
    }

    /// 当前页面内容的标识：变了就换一份列表（也用作滚动位置的 key）。
    public var key: String {
        switch section {
        case .all, .precious, .game: section.rawValue
        case .weekly: "weekly-\(weekly?.number ?? 0)"
        case .rank: "rank-\(category)"
        case .music: "music-\(musicKind.rawValue)-\(music?.id ?? 0)"
        }
    }
    public var feed: Feed { feeds[key] ?? Feed() }

    public func loadIfNeeded() async {
        await loadPeriodsIfNeeded()
        if feed.isEmpty, feed.error == nil { await load(reset: true) }
    }

    public func refresh() async {
        await loadPeriodsIfNeeded(reload: true)
        await load(reset: true)
    }

    public func loadMore() async {
        guard section == .all || section == .game, feed.hasMore, feed.error == nil, !feed.isEmpty else { return }
        await load(reset: false)
    }

    /// 每周必看和音乐榜要先知道有哪些期数。
    private func loadPeriodsIfNeeded(reload: Bool = false) async {
        do {
            if section == .weekly, weeklyPeriods.isEmpty || reload {
                feeds[key, default: Feed()].error = nil
                let placeholder = key, wasEmpty = weeklyPeriods.isEmpty
                if wasEmpty { feeds[placeholder] = Feed(isLoading: true) }
                defer { if wasEmpty { feeds[placeholder] = nil } }
                weeklyPeriods = try await value(WeeklyPeriodsEndpoint()).list
            } else if section == .music, musicPeriods[musicKind] == nil || reload {
                let kind = musicKind, placeholder = key
                let wasEmpty = musicPeriods[kind] == nil
                if wasEmpty { feeds[placeholder] = Feed(isLoading: true) }
                defer { if wasEmpty { feeds[placeholder] = nil } }
                let years = try await value(MusicPeriodsEndpoint(kind: kind)).list
                musicPeriods[kind] = years.values.flatMap { $0 }.sorted { $0.publishTime > $1.publishTime }
            }
        } catch {
            feeds[key] = Feed(error: error.localizedDescription)
        }
    }

    private func load(reset: Bool) async {
        let key = key, section = section
        if section == .weekly, weekly == nil { return }
        if section == .music, music == nil { return }
        var feed = feeds[key] ?? Feed()
        guard !feed.isLoading else { return }
        if reset { feed.next = 0; feed.hasMore = true }
        feed.isLoading = true; feed.error = nil
        feeds[key] = feed
        do {
            switch section {
            case .all:
                let page = feed.next + 1
                let data = try await value(HubPopularEndpoint(page: page))
                let videos = data.list.map { item in
                    var video = Video(item.video)
                    video.tag = item.note
                    return video
                }
                var known = Set(reset ? [] : feed.videos.map(\.id))
                feed.videos = (reset ? [] : feed.videos) + videos.filter { known.insert($0.id).inserted }
                feed.next = page
                feed.hasMore = !data.noMore && !data.list.isEmpty
            case .weekly:
                feed.entries = try await value(WeeklyEndpoint(number: weekly?.number ?? 1)).list.map { item in
                    var entry = Self.entry(Video(item.video))
                    entry.headline = item.note.isEmpty ? item.video.title : "“\(item.note)”"
                    entry.caption = item.video.title
                    entry.subtitle = "\(item.video.owner.name) · \(entry.detail)"
                    return entry
                }
                feed.hasMore = false
            case .precious:
                feed.entries = try await value(PreciousEndpoint()).list.map { item in
                    let video = Video(item.video)
                    var entry = Self.entry(video)
                    let year = item.video.pubdate.map { String(Calendar.current.component(.year, from: Date(timeIntervalSince1970: TimeInterval($0)))) }
                    entry.caption = item.note
                    entry.subtitle = [video.creator, year].compactMap { $0 }.joined(separator: " · ")
                    entry.detail = video.duration
                    return entry
                }
                feed.hasMore = false
            case .rank:
                switch category {
                case .video(let rid):
                    feed.entries = try await value(VideoRankEndpoint(rid: rid)).list.enumerated().map { i, item in
                        var entry = Self.entry(Video(item.video))
                        entry.rank = i + 1
                        // 大图上只有一行副标题，带上播放量。
                        if i < 3 { entry.subtitle = "\(item.video.owner.name) · \(entry.detail)" }
                        return entry
                    }
                case .bangumi:
                    let response = try await APIClient.shared.send(BangumiRankEndpoint())
                    guard response.code == 0, let result = response.result else {
                        throw APIError.server(code: response.code, message: response.message)
                    }
                    feed.entries = result.cards.enumerated().map(Self.entry)
                case .season(let type):
                    feed.entries = try await value(SeasonRankEndpoint(seasonType: type)).cards.enumerated().map(Self.entry)
                }
                feed.hasMore = false
            case .music:
                feed.entries = try await value(MusicChartEndpoint(periodID: music?.id ?? 0)).list.map(Self.entry)
                feed.hasMore = false
            case .game:
                let data = try await value(GameRankEndpoint(start: feed.next))
                let entries = data.rankings.map(Self.entry)
                var known = Set(reset ? [] : feed.entries.map(\.id))
                feed.entries = (reset ? [] : feed.entries) + entries.filter { known.insert($0.id).inserted }
                feed.next = data.nextIndex
                feed.hasMore = data.hasMore && !data.rankings.isEmpty
            }
        } catch {
            feed.error = error.localizedDescription
        }
        feed.isLoading = false
        feeds[key] = feed
    }

    private func value<E: BiliEndpoint, T>(_ endpoint: E) async throws -> T where E.Response == BiliEnvelope<T> {
        let response = try await APIClient.shared.send(endpoint)
        guard response.code == 0, let data = response.data else {
            throw APIError.server(code: response.code, message: response.message)
        }
        return data
    }

    /// 视频项的通用字段；各栏目再改标题和副标题。
    private static func entry(_ video: Video) -> ChartEntry {
        ChartEntry(id: video.id, target: .video(video), image: video.thumbnailURL, headline: video.title,
                   subtitle: video.creator, detail: video.views, detail2: video.danmaku)
    }

    private static func entry(_ pair: (offset: Int, element: BangumiCard)) -> ChartEntry {
        let card = pair.element
        return ChartEntry(id: "ss\(card.seasonID)", target: .season(card.seasonID), rank: card.rank ?? pair.offset + 1,
                          image: card.horizontalCover ?? card.cover, thumbnail: card.cover, headline: card.title,
                          subtitle: [card.subtitle, card.follow].filter { !$0.isEmpty }.joined(separator: " · "),
                          detail: card.score.isEmpty ? "" : "★ " + card.score.replacingOccurrences(of: "分", with: ""))
    }

    private static func entry(_ track: MusicTrack) -> ChartEntry {
        let last = track.lastRank ?? 0
        let trend: ChartEntry.Trend = last <= 0 ? .new : last > track.rank ? .up(last - track.rank)
            : last < track.rank ? .down(track.rank - last) : .same
        let video = track.bvid.map {
            Video(id: $0, title: track.videoTitle.isEmpty ? track.title : track.videoTitle, creator: "", views: "",
                  published: "", duration: "", thumbnailURL: track.cover, ownerID: nil)
        }
        return ChartEntry(id: "\(track.rank)-\(track.title)", target: video.map(ChartEntry.Target.video), rank: track.rank,
                          trend: trend, image: track.cover, thumbnail: track.artwork, headline: track.title,
                          subtitle: [track.singer ?? "", track.videoTitle].filter { !$0.isEmpty }.joined(separator: " · "),
                          detail: track.heat.map { "\(Formatters.count($0))热度" } ?? "")
    }

    private static func entry(_ item: GameRankEndpoint.Item) -> ChartEntry {
        let archive = item.archive
        let video = Video(id: archive.bvid, title: archive.title, creator: archive.owner.name,
                          views: "\(Formatters.count(archive.stat.view ?? 0))播放", published: "",
                          duration: Formatters.duration(archive.duration),
                          thumbnailURL: URL(string: archive.pic.replacingOccurrences(of: "http://", with: "https://")),
                          ownerID: archive.owner.mid, danmaku: archive.stat.danmaku)
        var entry = entry(video)
        entry.rank = item.rank
        entry.subtitle = "\(video.creator) · \(video.views)"
        entry.detail = item.hours.map { "在榜 \($0) 小时" } ?? ""
        entry.detail2 = item.highest.map { "最高第 \($0) 名" } ?? ""
        return entry
    }
}

/// 榜单里的一项。
public struct ChartEntry: Hashable, Identifiable {
    public enum Target: Hashable { case video(Video), season(Int64) }
    public enum Trend: Hashable { case same, up(Int), down(Int), new }

    public let id: String
    public var target: Target?
    public var rank = 0
    public var trend: Trend?
    /// 16:9 封面（大图用）。
    public var image: URL?
    /// 行里的小图；没有就用 `image`。
    public var thumbnail: URL?
    public var headline: String
    public var subtitle = ""
    /// 每周必看里推荐语下面那行标题。
    public var caption = ""
    public var detail = ""
    public var detail2 = ""

    public static func placeholder(_ index: Int) -> ChartEntry { ChartEntry(id: "__skeleton-\(index)", headline: "") }
    public var isPlaceholder: Bool { target == nil }
}
