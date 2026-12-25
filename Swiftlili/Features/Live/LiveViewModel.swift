import Foundation
import SwiftliliKit

/// 直播列表（按一级分区浏览，按人气排序）。
@MainActor
final class LiveViewModel: ObservableObject {
    @Published private(set) var rooms: [LiveRoomSummary] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var area: LiveParentArea = LiveParentArea.all[0]

    private var page = 0
    private(set) var hasMore = true
    /// 常驻一份：进直播间再回来时列表和滚动位置原样还在。
    static let shared = LiveViewModel()

    func loadInitialIfNeeded() async {
        guard rooms.isEmpty, !isLoading else { return }
        await loadMore()
    }

    func select(_ area: LiveParentArea) async {
        guard area != self.area else { return }
        self.area = area
        await reset()
    }

    func refresh() async { await reset() }

    private func reset() async {
        rooms = []
        page = 0
        hasMore = true
        errorMessage = nil
        await loadMore()
    }

    /// 只在最后一张卡片出现时翻页（调用处负责判断）。
    func loadMoreIfNeeded(current room: LiveRoomSummary) async {
        guard room.id == rooms.last?.id else { return }
        await loadMore()
    }

    func loadMore() async {
        guard !isLoading, hasMore else { return }
        isLoading = true
        errorMessage = nil
        let requestedArea = area
        defer {
            isLoading = false
            // 加载期间切了分区：那次切换因为正在加载没有发请求，这里补上，否则新分区会一直空着。
            if requestedArea != area { Task { await loadMore() } }
        }
        do {
            let nextPage = page + 1
            let response = try await APIClient.shared.send(
                LiveRoomListEndpoint(parentAreaID: requestedArea.id, page: nextPage)
            )
            // 加载期间用户切了分区：这一批属于旧分区，丢掉。
            guard requestedArea == area else { return }
            guard response.code == 0, let items = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            page = nextPage
            let known = Set(rooms.map(\.id))
            rooms.append(contentsOf: items.filter { !known.contains($0.id) })
            hasMore = !items.isEmpty
        } catch is CancellationError {
            // 卡片滚出可视区时任务会被取消，这是预期行为，不当成错误。
        } catch {
            guard requestedArea == area else { return }
            errorMessage = error.localizedDescription
        }
    }
}
