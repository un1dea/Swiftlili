import Foundation

@MainActor
final class SearchViewModel: ObservableObject {
    @Published private(set) var videos: [Video] = []
    @Published private(set) var users: [SearchUser] = []
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?
    private var activeSearch = ""
    private var page = 0

    func search(_ keyword: String, kind: SearchKind, reset: Bool = false) async {
        let keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { videos = []; users = []; return }
        let searchKey = "\(kind.rawValue):\(keyword)"
        if reset || searchKey != activeSearch {
            activeSearch = searchKey
            videos = []
            users = []
            page = 0
            errorMessage = nil
        }
        guard !isLoading else { return }
        isLoading = true; defer { isLoading = false }
        do {
            page += 1
            switch kind {
            case .video:
                let response = try await APIClient.shared.send(SearchEndpoint(keyword: keyword, page: page))
                guard response.code == 0, let data = response.data else { throw APIError.server(code: response.code, message: response.message) }
                let known = Set(videos.map(\.id))
                videos.append(contentsOf: data.videos.map(Video.init).filter { !known.contains($0.id) })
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
                guard response.code == 0, let data = response.data else { throw APIError.server(code: response.code, message: response.message) }
                let known = Set(users.map(\.id))
                users.append(contentsOf: data.users.filter { !known.contains($0.id) })
            }
        } catch { page = max(0, page - 1); errorMessage = error.localizedDescription }
    }
}
