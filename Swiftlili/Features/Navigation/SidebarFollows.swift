import AppKit
import Combine
import SwiftliliKit

/// 侧栏「关注」分组的数据：正在直播的在前，其次是有更新的，再按 B 站给的顺序补满。
/// 这里多备一些，实际显示前几位由侧栏按窗口高度决定。
///
/// 名单和顺序只在登录、手动刷新时重排；平时每几分钟只更新「直播中 / 有更新」标记，免得正要点的那一行突然换人。
@MainActor
final class SidebarFollows: ObservableObject {
    struct Item: Identifiable, Equatable {
        let mid: Int64
        let name: String
        let face: URL?
        var roomID: Int64?
        var hasUpdate = false
        var id: Int64 { mid }
    }

    static let shared = SidebarFollows()
    static let limit = 40

    @Published private(set) var items: [Item] = []
    @Published private(set) var total = 0
    /// 关注页当前停在「全部动态」。
    @Published private(set) var showsAllDynamics = false
    private var userID: Int64?
    private var selectionWatch: AnyCancellable?
    private var lastUpdate = Date.distantPast
    /// 点开看过的，等服务器那边的标记清掉之前先不再显示圆点。
    private var viewed: Set<Int64> = []

    func setUser(_ id: Int64?) async {
        guard id != userID else { return }
        userID = id
        items = []; total = 0; viewed = []; showsAllDynamics = false
        selectionWatch = nil
        guard let id else { return }
        selectionWatch = FollowingsViewModel.model(for: id).$selected
            .map { $0 == FollowingsViewModel.allID }.removeDuplicates()
            .sink { [weak self] in self?.showsAllDynamics = $0 }
        await reload()
    }

    /// 重新取一遍并重排。
    func reload() async {
        guard let id = userID else { return }
        async let portal = Self.fetch()
        async let stat = try? APIClient.shared.send(UserStatEndpoint(mid: id))
        var next = await portal ?? []
        if let count = await stat?.data?.following, id == userID { total = count }
        if next.count < Self.limit {
            // 头像条不够（刚注册、关注得少，或接口失败）：用关注列表补。
            let model = FollowingsViewModel.model(for: id)
            if model.users.isEmpty { await model.loadMoreIfNeeded() }
            let known = Set(next.map(\.mid))
            next += model.users.filter { !known.contains($0.mid) }.map { Item(mid: $0.mid, name: $0.uname, face: Self.url($0.face)) }
        }
        guard id == userID, !next.isEmpty else { return }
        viewed = []
        lastUpdate = Date()
        let live = next.filter { $0.roomID != nil }
        let updated = next.filter { $0.roomID == nil && $0.hasUpdate }
        let others = next.filter { $0.roomID == nil && !$0.hasUpdate }
        items = Array((live + updated + others).prefix(Self.limit))
        #if DEBUG
        // `-debugSidebarLive 房间号`：把第一位当作正在直播，看样式和跳转。
        let room = UserDefaults.standard.integer(forKey: "debugSidebarLive")
        if room > 0, !items.isEmpty { items[0].roomID = Int64(room) }
        #endif
    }

    /// 前台时每 3 分钟更新一次标记，不动名单和顺序。
    func keepBadgesFresh() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard !Task.isCancelled else { return }
            guard NSApp.isActive, !items.isEmpty, Date().timeIntervalSince(lastUpdate) > 180 else { continue }
            let id = userID
            lastUpdate = Date()
            guard let fresh = await Self.fetch(), id == userID else { continue }
            let byID = Dictionary(fresh.map { ($0.mid, $0) }, uniquingKeysWith: { a, _ in a })
            viewed = viewed.filter { byID[$0]?.hasUpdate == true }
            let next = items.map { item -> Item in
                var item = item
                item.roomID = byID[item.mid]?.roomID
                item.hasUpdate = byID[item.mid]?.hasUpdate == true && !viewed.contains(item.mid)
                return item
            }
            if next != items { items = next }
        }
    }

    /// 点开看过：去掉圆点，并让 B 站那边也清掉（和网页版点头像时发的是同一个请求）。
    func markViewed(_ mid: Int64) {
        guard let index = items.firstIndex(where: { $0.mid == mid }), items[index].hasUpdate else { return }
        items[index].hasUpdate = false
        viewed.insert(mid)
        Task { _ = try? await APIClient.shared.send(DynamicFeedEndpoint(offset: nil, page: 1, hostMid: mid)) }
    }

    private static func fetch() async -> [Item]? {
        guard let response = try? await APIClient.shared.send(FollowPortalEndpoint()), response.code == 0, let data = response.data else { return nil }
        let updated = Set(data.ups.filter(\.hasUpdate).map(\.mid))
        var seen = Set<Int64>()
        let live = data.lives.map { Item(mid: $0.mid, name: $0.uname, face: url($0.face), roomID: $0.roomID, hasUpdate: updated.contains($0.mid)) }
        let ups = data.ups.map { Item(mid: $0.mid, name: $0.uname, face: url($0.face), hasUpdate: $0.hasUpdate) }
        return (live + ups).filter { seen.insert($0.mid).inserted }
    }

    private static func url(_ string: String) -> URL? {
        URL(string: string.replacingOccurrences(of: "http://", with: "https://"))
    }
}
