import SwiftUI

enum SearchKind: String, CaseIterable, Identifiable {
    case video
    case user

    var id: String { rawValue }
    var title: String { self == .video ? "视频" : "UP主" }
}

enum AppDestination: String, CaseIterable, Identifiable {
    case home, popular, search, video, user, dynamic, watchLater, favorites, history, following, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "首页"
        case .popular: "热门"
        case .search: "搜索"
        case .video: "视频"
        case .user: "UP主"
        case .dynamic: "动态"
        case .watchLater: "稍后再看"
        case .favorites: "收藏"
        case .history: "历史"
        case .following: "我的关注"
        case .settings: "设置"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .popular: "flame"
        case .search: "magnifyingglass"
        case .video: "play.rectangle"
        case .user: "person.crop.circle"
        case .dynamic: "bolt.horizontal"
        case .watchLater: "clock"
        case .favorites: "star"
        case .history: "clock.arrow.circlepath"
        case .following: "person.2"
        case .settings: "gearshape"
        }
    }

    var appearsInSidebar: Bool {
        switch self {
        case .home, .popular, .dynamic, .search, .watchLater, .favorites, .history, .following, .settings:
            true
        case .video, .user:
            false
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var selection: AppDestination = .home
    @Published var isSidebarCollapsed = false
    @Published var isCommentsCollapsed = true
    @Published var searchText = ""
    @Published var searchKind: SearchKind = .video
    @Published var searchFocusRequest = 0
    @Published var isTextInputFocused = false
    @Published private(set) var submittedSearchText = ""
    @Published private(set) var submittedSearchKind: SearchKind = .video
    @Published private(set) var searchSubmissionID = 0
    @Published private(set) var searchHistory: [String]
    @Published var user: AuthenticatedUser?
    @Published var isRestoringSession = true
    @Published var isShowingLogin = false
    @Published var selectedBVID: String?
    @Published private(set) var videoPresentationID = 0
    @Published var selectedUserMID: Int64?
    private(set) var navigationHistory: [AppDestination] = []

    init() {
        searchHistory = Array(
            (UserDefaults.standard.stringArray(forKey: "searchHistory") ?? []).prefix(15)
        )
    }

    var sidebarSelection: AppDestination? {
        if selection.appearsInSidebar { return selection }
        return navigationHistory.reversed().first(where: \.appearsInSidebar)
    }

    func focusSearch() { searchFocusRequest += 1 }

    func toggleSidebar() {
        withAnimation(.easeInOut(duration: 0.22)) {
            isSidebarCollapsed.toggle()
        }
    }

    func toggleComments() {
        withAnimation(.easeInOut(duration: 0.24)) {
            isCommentsCollapsed.toggle()
        }
    }

    func submitSearch() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        searchText = query
        recordSearchHistory(query)
        submittedSearchText = query
        submittedSearchKind = searchKind
        searchSubmissionID += 1
        selection = .search
    }

    func removeSearchHistory(_ query: String) {
        searchHistory.removeAll { $0 == query }
        UserDefaults.standard.set(searchHistory, forKey: "searchHistory")
    }

    private func recordSearchHistory(_ query: String) {
        searchHistory.removeAll { $0 == query }
        searchHistory.insert(query, at: 0)
        searchHistory = Array(searchHistory.prefix(15))
        UserDefaults.standard.set(searchHistory, forKey: "searchHistory")
    }

    func openVideo(_ bvid: String) {
        navigationHistory.append(selection)
        selectedBVID = bvid
        videoPresentationID += 1
        selection = .video
    }

    func openUser(_ mid: Int64) {
        navigationHistory.append(selection)
        selectedUserMID = mid
        selection = .user
    }

    func goBack() {
        guard let previous = navigationHistory.popLast() else { return }
        selection = previous
    }

    func restoreSession() async {
        defer { isRestoringSession = false }
        user = try? await AuthService.shared.restoreSession()
    }

    func logout() async {
        try? await AuthService.shared.logout()
        user = nil
    }
}
