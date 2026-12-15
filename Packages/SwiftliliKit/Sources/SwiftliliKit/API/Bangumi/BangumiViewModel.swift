import Foundation

/// 番剧页的数据：发现（Hero + 各个货架）、索引（筛选 + 分页）、排行、时间表。
/// 常驻一份：进详情页再回来，滚动位置和已加载的内容原样还在。
@MainActor
public final class BangumiViewModel: ObservableObject {
    public static let shared = BangumiViewModel()

    public enum Tab: String, CaseIterable, Identifiable {
        case discover, index, rank, timeline
        public var id: String { rawValue }
        public var title: String {
            switch self { case .discover: "发现"; case .index: "索引"; case .rank: "排行"; case .timeline: "时间表" }
        }
    }

    @Published public var tab: Tab = .discover

    public init() {}

    // MARK: 发现
    @Published public private(set) var hotShelf: [BangumiCard] = []
    @Published public private(set) var scoreShelf: [BangumiCard] = []
    @Published public private(set) var recentShelf: [BangumiCard] = []
    @Published public private(set) var isLoadingDiscover = false
    @Published public private(set) var discoverError: String?

    // MARK: 排行
    @Published public var rankDays = 3 { didSet { if oldValue != rankDays { rank = []; Task { await loadRank() } } } }
    @Published public private(set) var rank: [BangumiCard] = []
    @Published public private(set) var isLoadingRank = false
    @Published public private(set) var rankError: String?

    // MARK: 时间表
    @Published public private(set) var days: [BangumiTimelineDay] = []
    @Published public var selectedDayID: Int?
    @Published public private(set) var isLoadingTimeline = false
    @Published public private(set) var timelineError: String?

    // MARK: 索引
    @Published public private(set) var condition: BangumiCondition?
    @Published public var order = "3" { didSet { if oldValue != order { resetIndex() } } }
    /// field → keyword（缺省 = 不筛选）。
    @Published public private(set) var selectedFilters: [String: String] = [:]
    @Published public private(set) var indexCards: [BangumiCard] = []
    @Published public private(set) var indexTotal = 0
    @Published public private(set) var hasMoreIndex = true
    @Published public private(set) var isLoadingIndex = false
    @Published public private(set) var indexError: String?
    private var indexPage = 0
    private var indexGeneration = 0

    public func setFilter(_ field: String, keyword: String) {
        if keyword == "-1" { selectedFilters[field] = nil } else { selectedFilters[field] = keyword }
        resetIndex()
    }

    public func clearFilters() {
        guard !selectedFilters.isEmpty else { return }
        selectedFilters = [:]
        resetIndex()
    }

    private func resetIndex() {
        indexGeneration += 1
        indexCards = []; indexPage = 0; hasMoreIndex = true; indexError = nil; isLoadingIndex = false
        Task { await loadMoreIndex() }
    }

    // MARK: 加载

    public func loadInitialIfNeeded() async {
        switch tab {
        case .discover: if hotShelf.isEmpty { await loadDiscover() }
        case .index:
            if condition == nil { await loadCondition() }
            if indexCards.isEmpty && hasMoreIndex { await loadMoreIndex() }
        case .rank: if rank.isEmpty { await loadRank() }
        case .timeline: if days.isEmpty { await loadTimeline() }
        }
    }

    public func refresh() async {
        switch tab {
        case .discover: await loadDiscover()
        case .index: resetIndexAndWait()
        case .rank: await loadRank()
        case .timeline: await loadTimeline()
        }
    }

    private func resetIndexAndWait() { resetIndex() }

    public func loadDiscover() async {
        guard !isLoadingDiscover else { return }
        isLoadingDiscover = true; discoverError = nil
        defer { isLoadingDiscover = false }
        async let rankResult = Self.fetchRank(days: 3)
        async let hot = Self.fetchIndex(order: "3")
        async let score = Self.fetchIndex(order: "4")
        async let recent = Self.fetchIndex(order: "0")
        do {
            let (r, h, s, u) = try await (rankResult, hot, score, recent)
            rank = r
            hotShelf = h; scoreShelf = s; recentShelf = u
        } catch {
            discoverError = error.localizedDescription
        }
    }

    public func loadRank() async {
        guard !isLoadingRank else { return }
        isLoadingRank = true; rankError = nil
        defer { isLoadingRank = false }
        do { rank = try await Self.fetchRank(days: rankDays) }
        catch { rankError = error.localizedDescription }
    }

    public func loadTimeline() async {
        guard !isLoadingTimeline else { return }
        isLoadingTimeline = true; timelineError = nil
        defer { isLoadingTimeline = false }
        do {
            let response = try await APIClient.shared.send(BangumiTimelineEndpoint())
            guard response.code == 0, let result = response.result else {
                throw APIError.server(code: response.code, message: response.message)
            }
            days = result
            if selectedDayID == nil || !result.contains(where: { $0.id == selectedDayID }) {
                selectedDayID = (result.first(where: \.isToday) ?? result.first)?.id
            }
        } catch { timelineError = error.localizedDescription }
    }

    public func loadCondition() async {
        guard condition == nil else { return }
        do {
            let response = try await APIClient.shared.send(BangumiConditionEndpoint())
            if response.code == 0 { condition = response.data }
        } catch {}
    }

    public func loadMoreIndex() async {
        guard hasMoreIndex, !isLoadingIndex else { return }
        let generation = indexGeneration
        isLoadingIndex = true; indexError = nil
        defer { if generation == indexGeneration { isLoadingIndex = false } }
        do {
            let response = try await APIClient.shared.send(
                BangumiIndexEndpoint(page: indexPage + 1, order: order, filters: selectedFilters))
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            guard generation == indexGeneration else { return }
            indexPage += 1
            let known = Set(indexCards.map(\.id))
            indexCards.append(contentsOf: data.cards.filter { !known.contains($0.id) })
            indexTotal = data.total
            hasMoreIndex = data.hasNext
        } catch {
            guard generation == indexGeneration else { return }
            indexError = error.localizedDescription
        }
    }

    private static func fetchRank(days: Int) async throws -> [BangumiCard] {
        let response = try await APIClient.shared.send(BangumiRankEndpoint(day: days))
        guard response.code == 0, let result = response.result else {
            throw APIError.server(code: response.code, message: response.message)
        }
        return result.cards
    }

    private static func fetchIndex(order: String) async throws -> [BangumiCard] {
        let response = try await APIClient.shared.send(BangumiIndexEndpoint(page: 1, order: order))
        guard response.code == 0, let data = response.data else {
            throw APIError.server(code: response.code, message: response.message)
        }
        return data.cards
    }
}

