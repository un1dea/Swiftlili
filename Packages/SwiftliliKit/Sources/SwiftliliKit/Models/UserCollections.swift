import Foundation

public struct UserCollection: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case season, series }
    public let kind: Kind
    public let number: Int64
    public let mid: Int64
    public let title: String
    public let coverURL: URL?
    public let total: Int

    public var id: String { "\(Video.collectionPrefix)\(kind.rawValue)-\(number)" }
    public var kindTitle: String { kind == .season ? "合集" : "系列" }
    public func orderTitle(reversed: Bool) -> String {
        switch kind {
        case .season: reversed ? "倒序" : "默认顺序"   // 默认是 UP 主自己排的，不一定按时间
        case .series: reversed ? "最早在前" : "最新在前"
        }
    }

    /// 在视频网格里显示用：右下角是视频数，左上角是类别。
    public var card: Video {
        var video = Video(id: id, title: title, creator: "", views: "", published: "", duration: "\(total) 个视频",
                          thumbnailURL: coverURL, ownerID: nil)
        video.tag = kindTitle
        return video
    }
}

private func secureURL(_ raw: String?) -> URL? {
    guard let raw, !raw.isEmpty else { return nil }
    return URL(string: raw.hasPrefix("//") ? "https:" + raw : raw.replacingOccurrences(of: "http://", with: "https://"))
}

/// 一位 UP 主的合集和系列。
@MainActor
public final class UserCollectionsModel: ObservableObject {
    public let mid: Int64
    @Published public private(set) var items: [UserCollection] = []
    @Published public private(set) var isLoading = false
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var hasLoaded = false
    @Published public private(set) var hasMore = true
    private var page = 0
    private var received = 0

    public init(mid: Int64) { self.mid = mid }

    public func collection(id: String) -> UserCollection? { items.first { $0.id == id } }

    public func loadIfNeeded() async { if !hasLoaded { await loadMore() } }

    public func reload() async {
        guard !isLoading else { return }
        page = 0; received = 0; hasMore = true
        await loadMore(replacing: true)
    }

    public func loadMore() async { await loadMore(replacing: false) }

    private func loadMore(replacing: Bool) async {
        guard !isLoading, hasMore else { return }
        isLoading = true; errorMessage = nil
        defer { isLoading = false }
        do {
            let response = try await APIClient.shared.send(UserCollectionsEndpoint(mid: mid, page: page + 1))
            guard response.code == 0, let lists = response.data?.lists else {
                throw APIError.server(code: response.code, message: response.message)
            }
            let entries = (lists.seasons ?? []).map { (UserCollection.Kind.season, $0.meta) }
                + (lists.series ?? []).map { (UserCollection.Kind.series, $0.meta) }
            let found = entries.compactMap { kind, meta -> UserCollection? in
                guard let number = kind == .season ? meta.seasonID : meta.seriesID, (meta.total ?? 0) > 0 else { return nil }
                return UserCollection(kind: kind, number: number, mid: mid, title: meta.title ?? meta.name ?? "",
                                      coverURL: secureURL(meta.cover), total: meta.total ?? 0)
            }
            if replacing { items = [] }
            var known = Set(items.map(\.id))
            items.append(contentsOf: found.filter { known.insert($0.id).inserted })
            page += 1
            received += entries.count
            hasMore = !entries.isEmpty && received < lists.page.total
            hasLoaded = true
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            errorMessage = error.localizedDescription
            hasLoaded = true
        }
    }
}

/// 一个合集 / 系列里的视频。
@MainActor
public final class UserCollectionVideosModel: ObservableObject {
    public let collection: UserCollection
    public var ownerName: String
    @Published public private(set) var videos: [Video] = []
    @Published public private(set) var isLoading = false
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var hasLoaded = false
    @Published public private(set) var hasMore = true
    @Published public private(set) var reversed = false
    private var page = 0
    private var received = 0
    /// 换顺序时作废还在路上的请求。
    private var generation = 0

    public init(collection: UserCollection, ownerName: String) { self.collection = collection; self.ownerName = ownerName }

    public func loadIfNeeded() async { if !hasLoaded { await loadMore() } }

    public func setReversed(_ value: Bool) async {
        guard value != reversed else { return }
        reversed = value
        videos = []; hasLoaded = false
        await restart()
    }

    public func reload() async { await restart() }

    private func restart() async {
        generation += 1
        page = 0; received = 0; hasMore = true; isLoading = false
        await loadMore()
    }

    public func loadMore() async {
        guard !isLoading, hasMore else { return }
        isLoading = true; errorMessage = nil
        let current = generation
        do {
            let response: BiliEnvelope<CollectionArchivesPayload>
            switch collection.kind {
            case .season:
                response = try await APIClient.shared.send(SeasonArchivesEndpoint(
                    mid: collection.mid, seasonID: collection.number, reversed: reversed, page: page + 1))
            case .series:
                response = try await APIClient.shared.send(SeriesArchivesEndpoint(
                    mid: collection.mid, seriesID: collection.number, reversed: reversed, page: page + 1))
            }
            guard current == generation else { return }
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            let archives = data.archives ?? []
            let found = archives.map {
                Video(id: $0.bvid, title: $0.title, creator: ownerName,
                      views: "\(Formatters.count($0.stat?.view ?? 0))播放", published: Formatters.relativeDate($0.pubdate),
                      duration: Formatters.duration($0.duration), thumbnailURL: secureURL($0.pic),
                      ownerID: collection.mid, danmaku: $0.stat?.danmaku)
            }
            if page == 0 { videos = [] }
            var known = Set(videos.map(\.id))
            videos.append(contentsOf: found.filter { known.insert($0.id).inserted })
            page += 1
            received += archives.count
            hasMore = !archives.isEmpty && received < (data.page?.total ?? 0)
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            guard current == generation else { return }
            errorMessage = error.localizedDescription
        }
        guard current == generation else { return }
        isLoading = false
        hasLoaded = true
    }
}
