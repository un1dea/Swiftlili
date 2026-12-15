import Foundation
import SwiftliliKit

/// 番剧详情页的数据。
@MainActor
final class BangumiDetailViewModel: ObservableObject {
    let seasonID: Int64
    @Published private(set) var season: BangumiSeason?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    init(seasonID: Int64) { self.seasonID = seasonID }

    func load() async {
        guard season == nil, !isLoading else { return }
        isLoading = true; errorMessage = nil
        defer { isLoading = false }
        do {
            let response = try await APIClient.shared.send(BangumiSeasonEndpoint(seasonID: seasonID))
            guard response.code == 0, let result = response.result else {
                throw APIError.server(code: response.code, message: response.message)
            }
            season = result
            AppState.shared.rememberBangumiEpisodes(result.episodes.map(\.bvid), seasonID: result.seasonID)
        } catch { errorMessage = error.localizedDescription }
    }
}
