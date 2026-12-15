import Foundation

/// 播放队列里的一项。
///
/// 队列只有两个来源，且**互不混排**：
/// - 单个稿件的**分P**（`VideoDetailPayload.pages`，多于 1 个才成队列）；
/// - 稿件的**合集**（`VideoDetailPayload.season`，B 站叫 `ugc_season`）。
///
/// 分P 优先：它是同一个稿件的内部结构，语义上比跨稿件的合集更"近"。
public struct PlaylistEntry: Equatable, Identifiable, Sendable {
    /// 在队列里的序号，从 1 开始（界面直接显示这个数）。
    public let index: Int
    public let bvid: String
    public let aid: Int64
    public let cid: Int64
    public let title: String
    public let duration: Int

    public init(index: Int, bvid: String, aid: Int64, cid: Int64, title: String, duration: Int) {
        self.index = index; self.bvid = bvid; self.aid = aid; self.cid = cid; self.title = title; self.duration = duration
    }

    public var id: String { "\(bvid)#\(cid)" }
    public var url: URL? { URL(string: "https://www.bilibili.com/video/\(bvid)") }
}

/// 当前视频所属的播放队列。
public struct PlaybackPlaylist: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        /// 一个稿件里的分P。
        case parts
        /// UP 主的合集。
        case season(title: String)
    }

    public let source: Source
    public let entries: [PlaylistEntry]

    public init(source: Source, entries: [PlaylistEntry]) { self.source = source; self.entries = entries }

    public var count: Int { entries.count }

    /// 队列是否值得给用户看。单项队列不显示面板。
    public var isPresentable: Bool { entries.count > 1 }

    public func position(of bvid: String) -> Int? {
        entries.firstIndex { $0.bvid == bvid }
    }

    /// 按 bvid + cid 定位。
    ///
    /// **分P 队列里每一集的 bvid 完全相同**，只有 cid 不同，所以只按 bvid 定位
    /// 会永远命中的是第一项 —— 表现就是"播完第 1 个分P 一直重复第 2 个"。
    /// 界面里"高亮当前集"也必须用这个。
    public func position(ofBVID bvid: String, cid: Int64) -> Int? {
        entries.firstIndex { $0.bvid == bvid && $0.cid == cid }
    }

    public func entry(at index: Int) -> PlaylistEntry? {
        guard entries.indices.contains(index) else { return nil }
        return entries[index]
    }

    /// 队列里 `bvid`/`cid` 的下一项。已经在最后一项（或不在队列里）时返回 nil ——
    /// 界面上的含义是"这一集播完就该停下"，不区分"用户没开连续播放"。
    public func next(afterBVID bvid: String, cid: Int64) -> PlaylistEntry? {
        guard let index = position(ofBVID: bvid, cid: cid) else { return nil }
        return entry(at: index + 1)
    }

    public var panelTitle: String {
        switch source {
        case .parts: return "分P"
        case .season(let title): return title
        }
    }

    // MARK: - 构建

    /// 从稿件详情构造队列。分P 与合集同时存在时只取分P。
    public static func make(from detail: VideoDetailPayload, currentBVID: String) -> PlaybackPlaylist? {
        if detail.pages.count > 1 {
            let entries = detail.pages.enumerated().map { offset, page in
                PlaylistEntry(
                    index: offset + 1,
                    bvid: currentBVID,
                    aid: detail.aid,
                    cid: page.cid,
                    title: page.part,
                    duration: page.duration
                )
            }
            return PlaybackPlaylist(source: .parts, entries: entries)
        }

        guard let season = detail.season else { return nil }
        // 合集的 sections 是 UP 主自定义的分部（默认只有一个"正片"）。
        // 这里按顺序摊平成一个队列：跨分部连播是 B 站自己的行为，
        // 而把分部当成需要展开的容器会让"上一集/下一集"的含义变得含糊。
        var entries: [PlaylistEntry] = []
        for section in season.sections {
            for episode in section.episodes {
                entries.append(
                    PlaylistEntry(
                        index: entries.count + 1,
                        bvid: episode.bvid,
                        aid: episode.aid,
                        cid: episode.cid,
                        title: episode.title,
                        duration: episode.duration
                    )
                )
            }
        }
        guard entries.count > 1 else { return nil }
        return PlaybackPlaylist(source: .season(title: season.title), entries: entries)
    }
}

/// 合集的标题是否要显示成"合集"，由这个扩展统一口径。
extension PlaybackPlaylist.Source {
    public var badgeText: String {
        switch self {
        case .parts: return "分P"
        case .season: return "合集"
        }
    }
}
