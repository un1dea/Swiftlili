import Foundation

@MainActor
final class DynamicViewModel: ObservableObject {
    @Published private(set) var items: [DynamicItem] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published private(set) var hasMore = true
    private var nextOffset: String?
    private var page = 1

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let response = try await APIClient.shared.send(DynamicFeedEndpoint(offset: nil, page: 1))
            guard response.code == 0, let data = response.data else { throw APIError.server(code: response.code, message: response.message) }
            items = data.items
            page = 1
            nextOffset = normalizedOffset(data.offset)
            hasMore = data.hasMore && nextOffset != nil
        } catch { errorMessage = error.localizedDescription }
    }

    func loadMoreIfNeeded(current item: DynamicItem) async {
        guard item.id == items.last?.id else { return }
        await loadMore()
    }

    func loadMore() async {
        guard !isLoading, hasMore, let offset = nextOffset else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let nextPage = page + 1
            let response = try await APIClient.shared.send(
                DynamicFeedEndpoint(offset: offset, page: nextPage)
            )
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }

            var knownIDs = Set(items.map(\.id))
            items.append(contentsOf: data.items.filter { knownIDs.insert($0.id).inserted })
            page = nextPage

            let newOffset = normalizedOffset(data.offset)
            // An unchanged cursor would request the same page forever.
            nextOffset = newOffset
            hasMore = data.hasMore && newOffset != nil && newOffset != offset
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func normalizedOffset(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
