import Foundation
import SwiftliliKit

@MainActor
final class SearchViewModel: ObservableObject {
    @Published private(set) var videos: [Video] = []
    @Published private(set) var users: [SearchUser] = []
    @Published private(set) var bangumi: [BangumiCard] = []
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?
    /// 常驻一份：进视频页再回来时结果和滚动位置原样还在。
    static let shared = SearchViewModel()
    /// 已经处理过的提交序号；视图重建时同一次提交不再重新搜索。
    var handledSubmissionID = 0
    private var activeSearch = ""
    private var query = ""
    private var page = 0
    /// 到底之后不再翻页：骨架屏出现、消失本身就会再触发一次"快到底了"。
    private var hasMore = true
    /// 代际计数。reset / prepare 时 +1，用来丢弃"上一批关键词"的迟到响应。
    /// 否则"清空输入框的瞬间刚好有请求返回"会把旧数据写回列表。
    private var generation = 0

    /// 输入框内容变化时调用：作废上一批结果与分页状态，并让在飞的旧请求作废。
    /// 幂等：同一个关键词重复调用只会清一次。
    func prepare(keyword: String) {
        guard keyword != query else { return }
        generation += 1
        activeSearch = ""
        query = keyword
        videos = []
        users = []
        bangumi = []
        page = 0
        hasMore = true
        errorMessage = nil
        isLoading = false
    }

    /// 输入框被清空时调用：回到空态。
    func reset() {
        generation += 1
        activeSearch = ""
        query = ""
        videos = []
        users = []
        bangumi = []
        page = 0
        hasMore = true
        errorMessage = nil
        isLoading = false
    }

    /// 加载下一页。用内部记录的关键词，而不是调用方手里的"上一次提交词"。
    func loadNextPage() async {
        guard !activeSearch.isEmpty, !isLoading, hasMore else { return }
        await performSearch(activeSearch, page: page + 1)
    }

    func search(_ keyword: String, kind: SearchKind, reset: Bool = false) async {
        let keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            self.reset()
            return
        }
        let searchKey = "\(kind.rawValue):\(keyword)"
        let isNewSearch = reset || searchKey != activeSearch
        if isNewSearch {
            beginNewSearch(searchKey: searchKey, keyword: keyword)
        }
        await performSearch(searchKey, page: 1)
    }

    private static func liveVideo(_ room: SearchLiveRoom) -> Video {
        func url(_ s: String?) -> URL? {
            guard let s, !s.isEmpty else { return nil }
            return URL(string: s.hasPrefix("//") ? "https:\(s)" : s.replacingOccurrences(of: "http://", with: "https://"))
        }
        var video = Video(
            id: "live:\(room.roomid)", title: Formatters.plainTitle(room.title), creator: Formatters.plainTitle(room.uname),
            views: room.liveStatus == 0 ? "未开播" : "\(Formatters.count(room.online ?? 0))人气",
            published: Formatters.plainTitle(room.areaName ?? ""), duration: "直播",
            thumbnailURL: url(room.cover) ?? url(room.userCover), ownerID: room.uid
        )
        video.liveRoomID = room.roomid
        video.liveOffline = room.liveStatus == 0
        return video
    }

    private func beginNewSearch(searchKey: String, keyword: String) {
        generation += 1
        activeSearch = searchKey
        query = keyword
        videos = []
        users = []
        bangumi = []
        page = 0
        hasMore = true
        errorMessage = nil
        isLoading = false
    }

    /// 没有新结果，或已经是接口说的最后一页，就到底了。
    private func updateHasMore(fresh: Int, pages: Int?) {
        hasMore = fresh > 0 && page < (pages ?? .max)
    }

    /// - Parameters:
    ///   - searchKey: "kind:keyword"，用于解析关键词与搜索类型。
    ///   - page: 本次要请求的页码。
    private func performSearch(_ searchKey: String, page requestedPage: Int) async {
        guard let separator = searchKey.firstIndex(of: ":") else { return }
        let kind = SearchKind(rawValue: String(searchKey[searchKey.startIndex..<separator])) ?? .video
        let keyword = String(searchKey[searchKey.index(after: separator)...])
        guard !isLoading else { return }
        let requestGeneration = generation
        isLoading = true
        defer {
            if requestGeneration == generation { isLoading = false }
        }
        #if DEBUG
        // 调试：`defaults write life.vae.Swiftlili debugSlowLoad -bool YES` 让搜索慢 5 秒，方便看骨架屏。
        if UserDefaults.standard.bool(forKey: "debugSlowLoad") { try? await Task.sleep(nanoseconds: 5_000_000_000) }
        #endif
        do {
            page = requestedPage
            switch kind {
            case .video:
                let response = try await APIClient.shared.send(SearchEndpoint(keyword: keyword, page: page))
                guard response.code == 0, let data = response.data else {
                    throw APIError.server(code: response.code, message: response.message)
                }
                guard requestGeneration == generation else { return }
                let known = Set(videos.map(\.id))
                let fresh = data.videos.map(Video.init).filter { !known.contains($0.id) }
                videos.append(contentsOf: fresh)
                updateHasMore(fresh: fresh.count, pages: data.numPages)
            case .live:
                let signedItems = try await WBISigner.shared.sign([
                    "search_type": "live_room",
                    "keyword": keyword,
                    "page": String(page),
                    "order": "online",
                    "platform": "pc",
                    "highlight": "1",
                    "web_location": "1430654"
                ])
                let response = try await APIClient.shared.send(LiveSearchEndpoint(signedItems: signedItems))
                guard response.code == 0, let data = response.data else {
                    throw APIError.server(code: response.code, message: response.message)
                }
                guard requestGeneration == generation else { return }
                let known = Set(videos.map(\.id))
                let fresh = data.rooms.map(Self.liveVideo).filter { !known.contains($0.id) }
                videos.append(contentsOf: fresh)
                updateHasMore(fresh: fresh.count, pages: data.numPages)
            case .bangumi, .film:
                // 影视（电影、电视剧、纪录片等）和番剧是同一套条目，只是搜索类型不同。
                let signedItems = try await WBISigner.shared.sign([
                    "search_type": kind == .film ? "media_ft" : "media_bangumi",
                    "keyword": keyword,
                    "page": String(page),
                    "platform": "pc",
                    "highlight": "1",
                    "web_location": "1430654"
                ])
                let response = try await APIClient.shared.send(BangumiSearchEndpoint(signedItems: signedItems))
                guard response.code == 0, let data = response.data else {
                    throw APIError.server(code: response.code, message: response.message)
                }
                guard requestGeneration == generation else { return }
                let known = Set(bangumi.map(\.id))
                let fresh = data.cards.filter { !known.contains($0.id) }
                bangumi.append(contentsOf: fresh)
                updateHasMore(fresh: fresh.count, pages: data.numPages)
            case .user:
                let signedItems = try await WBISigner.shared.sign([
                    "search_type": "bili_user",
                    "keyword": keyword,
                    "page": String(page),
                    "page_size": "36",
                    "order_sort": "0",
                    "user_type": "0",
                    "platform": "pc",
                    "highlight": "1",
                    "single_column": "0",
                    "from_source": "web_search",
                    "source_tag": "3",
                    "web_location": "1430654"
                ])
                let response = try await APIClient.shared.send(UserSearchEndpoint(signedItems: signedItems))
                guard response.code == 0, let data = response.data else {
                    throw APIError.server(code: response.code, message: response.message)
                }
                guard requestGeneration == generation else { return }
                let known = Set(users.map(\.id))
                let fresh = data.users.filter { !known.contains($0.id) }
                users.append(contentsOf: fresh)
                updateHasMore(fresh: fresh.count, pages: data.numPages > 0 ? data.numPages : nil)
            }
        } catch {
            guard requestGeneration == generation else { return }
            page = max(0, requestedPage - 1)
            hasMore = false
            errorMessage = error.localizedDescription
        }
    }
}
