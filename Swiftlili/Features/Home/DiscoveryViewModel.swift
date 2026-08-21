import Foundation

@MainActor
final class DiscoveryViewModel: ObservableObject {
    enum Mode { case recommended, popular }
    static let recommendedStore = DiscoveryViewModel(mode: .recommended)
    static let popularStore = DiscoveryViewModel(mode: .popular)
    @Published private(set) var videos: [Video] = []
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?
    private let mode: Mode
    private var page = 0
    private var hasMore = true

    init(mode: Mode) { self.mode = mode }

    func loadInitialIfNeeded() async {
        guard videos.isEmpty, page == 0 else { return }
        await loadMoreIfNeeded()
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true; errorMessage = nil
        defer { isLoading = false }
        do {
            let firstPage = try await fetch(page: 1)
            videos = firstPage
            page = 1
            hasMore = !firstPage.isEmpty
        } catch { errorMessage = error.localizedDescription }
    }

    func loadMoreIfNeeded(current: Video? = nil) async {
        if let current, current.id != videos.last?.id { return }
        guard !isLoading, hasMore else { return }
        isLoading = true; errorMessage = nil
        defer { isLoading = false }
        do {
            page += 1
            let next = try await fetch(page: page)
            let known = Set(videos.map(\.id)); videos.append(contentsOf: next.filter { !known.contains($0.id) })
            hasMore = hasMore && !next.isEmpty
        } catch { page = max(0, page - 1); errorMessage = error.localizedDescription }
    }

    private func fetch(page: Int) async throws -> [Video] {
        switch mode {
        case .recommended:
            let response = try await APIClient.shared.send(RecommendedEndpoint(page: page))
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            return data.item.map(Video.init)
        case .popular:
            let response = try await APIClient.shared.send(PopularEndpoint(page: page))
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            hasMore = !(data.noMore ?? false)
            return data.list.map(Video.init)
        }
    }
}
