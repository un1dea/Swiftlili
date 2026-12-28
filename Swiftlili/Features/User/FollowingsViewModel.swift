import Foundation
import SwiftliliKit

@MainActor
final class FollowingsViewModel: ObservableObject {
    @Published private(set) var users: [FollowingUser] = []
    @Published private(set) var total = 0
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?
    /// 左栏当前选中的 UP 主。放在模型里：进视频页再回来时还停在原处。
    @Published private(set) var selected: Int64?
    @Published var filter = ""
    let mid: Int64
    private var page = 0
    @Published private(set) var hasMore = true
    var searchIncomplete: Bool { hasMore || users.count < total }
    private var loadedAt = Date.distantPast
    /// 看过的 UP 主投稿留着，切回来不用重新请求。单独一份，不和主页的排序 / 搜索状态串。
    private var videoModels: [Int64: UserViewModel] = [:]

    init(mid: Int64) { self.mid = mid }

    /// 当前账号的单例（页面视图在进出视频页时会销毁重建）。
    private static var cached: FollowingsViewModel?
    static func model(for mid: Int64) -> FollowingsViewModel {
        if let cached, cached.mid == mid { return cached }
        let created = FollowingsViewModel(mid: mid)
        cached = created
        return created
    }

    /// 左栏最前面的「全部动态」（所有关注的人的动态流），不是某位 UP 主。
    static let allID: Int64 = -1
    var showsAll: Bool { selected == Self.allID }
    var selectedUser: FollowingUser? { users.first { $0.mid == selected } }

    func videos(for user: FollowingUser) -> UserViewModel {
        if let existing = videoModels[user.mid] { return existing }
        let created = UserViewModel(mid: user.mid)
        created.knownName = user.uname
        videoModels[user.mid] = created
        return created
    }

    func select(_ mid: Int64?) {
        if let mid, mid != selected { selected = mid }
    }

    /// 从「全部动态」回到按 UP 主浏览。
    func showUsers() {
        if showsAll { selected = users.first?.mid }
    }

    /// 进页面时：没数据就拉；放了几分钟再回来就重拉（别处新关注的人能看到）。
    func appear() async {
        if users.isEmpty { await loadMoreIfNeeded() }
        else if Date().timeIntervalSince(loadedAt) > 300 { await reload() }
    }

    func reload() async {
        guard !isLoading else { return }
        page = 0; hasMore = true
        await loadMoreIfNeeded()
    }

    /// 搜索必须覆盖尚未滚动到的分页；输入变化不重新请求已加载的页。
    func loadRemainingForSearch() async {
        while !Task.isCancelled, hasMore, errorMessage == nil {
            if isLoading {
                do { try await Task.sleep(nanoseconds: 150_000_000) }
                catch { return }
            } else {
                await loadMoreIfNeeded()
            }
        }
    }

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
            // 重拉第一页时整体替换，旧数据在新数据到手前一直显示。
            let base = nextPage == 1 ? [] : users
            var known = Set(base.map(\.id))
            users = base + data.list.filter { known.insert($0.id).inserted }
            total = data.total
            page = nextPage
            hasMore = users.count < data.total && !data.list.isEmpty
            loadedAt = Date()
            // 默认进入第一位 UP 主的投稿；「全部动态」是用户自己点出来的。
            if selectedUser == nil, !showsAll { selected = users.first?.mid }
        } catch is CancellationError {
            // 清空搜索或离开页面会取消正在进行的分页。
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }
}
