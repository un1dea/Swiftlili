import Foundation
import SwiftliliKit

@MainActor
final class UserViewModel: ObservableObject {
    /// 主页的标签页。用户明确说「动态和投稿视频」是主要的，其余次要。
    enum Tab: String, CaseIterable, Identifiable {
        case videos, collections, dynamics
        var id: String { rawValue }
        var title: String {
            switch self {
            case .videos: "投稿视频"
            case .collections: "合集"
            case .dynamics: "动态"
            }
        }
    }

    @Published private(set) var profile: UserProfile?
    @Published private(set) var videos: [Video] = []
    /// 投稿总数（接口分页信息里的）。
    @Published private(set) var videoTotal = 0
    /// 只要资料卡上的几项时用：不拉完整主页。
    func loadFollowerCount() async {
        guard stat == nil, let response = try? await APIClient.shared.send(UserStatEndpoint(mid: mid)), response.code == 0 else { return }
        stat = response.data
    }
    /// 粉丝数/关注数（`/x/relation/stat`，实测匿名可用）。
    @Published private(set) var stat: UserStatPayload?
    /// 充电信息（`/x/upower/item/detail`，实测匿名可用）。
    @Published private(set) var upower: UserUpowerPayload?

    // MARK: - 关注
    @Published private(set) var relation: UserRelationPayload?
    @Published private(set) var isUpdatingRelation = false
    @Published var relationMessage: String?

    // MARK: - 投稿视频的排序与搜索
    @Published private(set) var videoOrder: UserVideoOrder = .pubdate
    /// 在**这个 UP 主的投稿内**搜索的关键词（服务端过滤）。
    @Published private(set) var videoKeyword = ""
    @Published private(set) var isLoadingVideos = false
    @Published var videosError: String?
    private var videoPage = 1
    @Published private(set) var hasMoreVideos = true
    @Published var tab: Tab = .videos
    @Published var isLoading = false
    @Published var errorMessage: String?

    // MARK: - 动态（TA 自己的）
    @Published private(set) var dynamics: [DynamicItem] = []
    @Published private(set) var isLoadingDynamics = false
    @Published var dynamicsError: String?
    @Published private(set) var hasMoreDynamics = true
    @Published private(set) var workingDynamicIDs: Set<String> = []
    @Published var dynamicActionMessage: String?
    @Published private var localLikeOverrides: [String: Bool] = [:]
    private var dynamicsOffset: String?

    let mid: Int64
    init(mid: Int64) { self.mid = mid; collections = UserCollectionsModel(mid: mid) }
    let collections: UserCollectionsModel
    /// 点开的合集 / 系列；nil 是合集列表。
    @Published var openCollection: UserCollectionVideosModel?
    /// 只拉投稿、不拉资料时（「我的关注」页），卡片上的 UP 主名用它。
    var knownName = ""

    /// 最近看过的几个 UP 主主页常驻：进视频再回来时内容和滚动位置原样还在。
    private static var cache: [Int64: UserViewModel] = [:]
    private static var cacheOrder: [Int64] = []
    static func model(for mid: Int64) -> UserViewModel {
        if let existing = cache[mid] {
            cacheOrder.removeAll { $0 == mid }; cacheOrder.append(mid)
            return existing
        }
        let created = UserViewModel(mid: mid)
        cache[mid] = created; cacheOrder.append(mid)
        if cacheOrder.count > 6 { cache[cacheOrder.removeFirst()] = nil }
        return created
    }
    private(set) var hasLoaded = false

    func isLiked(_ item: DynamicItem) -> Bool { localLikeOverrides[item.id] ?? item.isLiked }
    func likeCount(_ item: DynamicItem) -> Int {
        guard let overridden = localLikeOverrides[item.id], overridden != item.isLiked else {
            return item.likeCount
        }
        return max(0, item.likeCount + (overridden ? 1 : -1))
    }

    func load() async {
        hasLoaded = true
        isLoading = true; defer { isLoading = false }
        errorMessage = nil
        // 三个接口互不依赖，同时请求。
        async let extras: Void = loadExtras()
        do {
            let profileItems = try await WBISigner.shared.sign(["mid": String(mid)])
            let profileResponse = try await APIClient.shared.send(UserInfoEndpoint(signedItems: profileItems))
            guard profileResponse.code == 0, let profile = profileResponse.data else { throw APIError.server(code: profileResponse.code, message: profileResponse.message) }
            self.profile = profile
            await loadVideos(reset: true)
            await loadRelation()
        } catch { errorMessage = error.localizedDescription }
        await extras
    }

    private func loadExtras() async {
        async let power = try? APIClient.shared.send(UserUpowerEndpoint(mid: mid))
        // 粉丝数单独拉：它走的是另一个接口，而且**实测匿名可用**，
        // 即使资料接口失败也能显示出来。
        if let statResponse = try? await APIClient.shared.send(UserStatEndpoint(mid: mid)),
           statResponse.code == 0 {
            stat = statResponse.data
        }
        // 充电信息单独拉，同样匿名可用；失败就不显示，不打扰用户。
        if let upowerResponse = await power,
           upowerResponse.code == 0 {
            upower = upowerResponse.data
        }
    }

    // MARK: - 关注状态

    func loadRelation() async {
        guard let response = try? await APIClient.shared.send(UserRelationEndpoint(mid: mid)),
              response.code == 0 else { return }
        relation = response.data
    }

    /// 关注 / 取关。
    ///
    /// 乐观更新 + 失败回滚：按钮点下去没有立即变化会让人以为没反应。
    func toggleFollow() async {
        guard !isUpdatingRelation else { return }
        let wasFollowing = relation?.isFollowing ?? false
        let target = !wasFollowing
        isUpdatingRelation = true
        relation = UserRelationPayload(attribute: target ? 2 : 0, special: relation?.special)
        defer { isUpdatingRelation = false }
        do {
            let csrf = try await AuthService.shared.authenticatedCSRFToken()
            let response = try await APIClient.shared.send(ModifyRelationEndpoint(mid: mid, isFollow: target, csrf: csrf))
            guard response.code == 0 else {
                relation = UserRelationPayload(attribute: wasFollowing ? 2 : 0, special: relation?.special)
                relationMessage = followFailureMessage(code: response.code, fallback: response.message)
                return
            }
            relationMessage = target ? "已关注" : "已取消关注"
            // 视频页和主页各有一份：在这边改了，常驻的主页也要跟着变。
            if let page = Self.cache[mid], page !== self { page.relation = relation }
            // 关注数会变，顺手刷新一下。
            if let statResponse = try? await APIClient.shared.send(UserStatEndpoint(mid: mid)),
               statResponse.code == 0 {
                stat = statResponse.data
            }
        } catch {
            relation = UserRelationPayload(attribute: wasFollowing ? 2 : 0, special: relation?.special)
            relationMessage = "操作失败：\(error.localizedDescription)"
        }
    }

    /// 关注相关错误码给出可读解释（文档 `docs/user/relation.md`）。
    private func followFailureMessage(code: Int, fallback: String) -> String {
        switch code {
        case -101: return "请先登录后再关注"
        case -111: return "登录校验失败，请重新登录"
        case 22001: return "不能关注自己"
        case 22002: return "对方隐私设置不允许关注"
        case 22003: return "对方已将你拉黑"
        case 22009: return "关注已达上限"
        case 22013: return "该账号已注销"
        case 22014: return "已经关注过了"
        case 40061: return "用户不存在"
        default: return "关注失败（\(code)）：\(fallback)"
        }
    }

    // MARK: - 投稿视频：排序 / 搜索 / 分页

    func changeVideoOrder(_ order: UserVideoOrder) async {
        guard order != videoOrder else { return }
        videoOrder = order
        await loadVideos(reset: true)
    }

    func searchVideos(keyword: String) async {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != videoKeyword else { return }
        videoKeyword = trimmed
        await loadVideos(reset: true)
    }

    func loadMoreVideosIfNeeded(current video: Video) async {
        guard video.id == videos.last?.id, hasMoreVideos, !isLoadingVideos else { return }
        await loadVideos(reset: false)
    }

    func loadVideos(reset: Bool) async {
        guard !isLoadingVideos else { return }
        isLoadingVideos = true
        videosError = nil
        defer { isLoadingVideos = false }
        let page = reset ? 1 : videoPage + 1
        do {
            let signed = try await WBISigner.shared.sign(
                UserVideosEndpoint.parameters(mid: mid, page: page, order: videoOrder, keyword: videoKeyword)
            )
            let response = try await APIClient.shared.send(UserVideosEndpoint(signedItems: signed))
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            let name = profile?.name ?? knownName
            let mapped = data.list.vlist.map {
                Video(id: $0.bvid, title: $0.title, creator: name,
                      views: "\(Formatters.count($0.play))播放",
                      published: Formatters.relativeDate($0.created),
                      duration: $0.length,
                      thumbnailURL: URL(string: $0.pic.replacingOccurrences(of: "http://", with: "https://")),
                      ownerID: mid, danmaku: $0.videoReview, comments: $0.comment)
            }
            if reset { videos = [] }
            var known = Set(videos.map(\.id))
            videos.append(contentsOf: mapped.filter { known.insert($0.id).inserted })
            videoPage = page
            let total = data.page?.count ?? 0
            if videoKeyword.isEmpty { videoTotal = total }
            // 总数拿不到时退回"这一页是否装满"，避免误判成没有下一页。
            hasMoreVideos = mapped.isEmpty
                ? false
                : (total > 0 ? videos.count < total : mapped.count >= 30)
        } catch {
            videosError = error.localizedDescription
        }
    }
}


// MARK: - TA 的动态

extension UserViewModel {
    func loadDynamicsIfNeeded() async {
        guard dynamics.isEmpty, !isLoadingDynamics else { return }
        await loadDynamics(reset: true)
    }

    func loadMoreDynamicsIfNeeded(current item: DynamicItem) async {
        guard item.id == dynamics.last?.id, hasMoreDynamics else { return }
        await loadDynamics(reset: false)
    }

    func loadDynamics(reset: Bool) async {
        guard !isLoadingDynamics else { return }
        isLoadingDynamics = true
        dynamicsError = nil
        defer { isLoadingDynamics = false }
        do {
            let response = try await APIClient.shared.send(
                SpaceDynamicEndpoint(mid: mid, offset: reset ? nil : dynamicsOffset)
            )
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            if reset { dynamics = [] }
            var known = Set(dynamics.map(\.id))
            dynamics.append(contentsOf: data.items.filter { known.insert($0.id).inserted })
            let next = (data.offset?.isEmpty == false) ? data.offset : nil
            // 游标不变就说明到底了，否则会永远请求同一页。
            hasMoreDynamics = data.hasMore && next != nil && next != dynamicsOffset
            dynamicsOffset = next
        } catch {
            dynamicsError = error.localizedDescription
        }
    }

    func toggleDynamicLike(_ item: DynamicItem) async {
        guard !workingDynamicIDs.contains(item.id) else { return }
        let original = isLiked(item)
        let target = !original
        localLikeOverrides[item.id] = target
        workingDynamicIDs.insert(item.id)
        defer { workingDynamicIDs.remove(item.id) }
        do {
            let csrf = try await AuthService.shared.authenticatedCSRFToken()
            let response = try await APIClient.shared.send(DynamicThumbEndpoint(
                dynamicID: item.id, isLike: target, csrf: csrf
            ))
            if response.code == 0 {
                dynamicActionMessage = target ? "已点赞" : "已取消点赞"
                return
            }
            let legacy = try? await APIClient.shared.send(LegacyDynamicThumbEndpoint(
                dynamicID: item.id, isLike: target, csrf: csrf
            ))
            if let legacy, legacy.code == 0 {
                dynamicActionMessage = target ? "已点赞" : "已取消点赞"
                return
            }
            localLikeOverrides.removeValue(forKey: item.id)
            let legacyCode = legacy.map { "\($0.code)" } ?? "网络失败"
            dynamicActionMessage = "点赞失败：新端点 \(response.code)（\(response.message)），旧端点 \(legacyCode)"
        } catch {
            localLikeOverrides.removeValue(forKey: item.id)
            dynamicActionMessage = "点赞失败：\(error.localizedDescription)"
        }
    }
}
