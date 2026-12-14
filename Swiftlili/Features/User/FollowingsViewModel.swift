import Foundation
import SwiftliliKit

@MainActor
final class FollowingsViewModel: ObservableObject {
    @Published private(set) var users: [FollowingUser] = []
    @Published private(set) var total = 0
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?
    private let mid: Int64
    private var page = 0
    private var hasMore = true

    init(mid: Int64) { self.mid = mid }

    func loadMoreIfNeeded(current: FollowingUser? = nil) async {
        if let current, current.id != users.last?.id { return }
        guard !isLoading, hasMore else { return }
        isLoading = true; errorMessage = nil
        defer { isLoading = false }
        do {
            let nextPage = page + 1
            let response = try await APIClient.shared.send(FollowingsEndpoint(mid: mid, page: nextPage))
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            let known = Set(users.map(\.id))
            users.append(contentsOf: data.list.filter { !known.contains($0.id) })
            total = data.total
            page = nextPage
            hasMore = users.count < data.total && !data.list.isEmpty
        } catch { errorMessage = error.localizedDescription }
    }
}
