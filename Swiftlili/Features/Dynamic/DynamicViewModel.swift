import Foundation
import SwiftliliKit

@MainActor
final class DynamicViewModel: ObservableObject {
    /// 动态页的单例：离开去看视频再回来，列表数据不丢。
    static let shared = DynamicViewModel()
    var loadedUserID: AnyHashable?
    @Published private(set) var items: [DynamicItem] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published private(set) var hasMore = true
    /// 正在请求互动的动态 id，用于禁用按钮与显示进行中。
    @Published private(set) var workingIDs: Set<String> = []
    private var nextOffset: String?
    private var page = 1

    /// 互动结果提示（点赞/转发/评论后给用户一句反馈）。
    @Published var actionMessage: String?
    /// 本地点赞覆盖：只记「与服务器不一致」的那些动态。
    ///
    /// `DynamicItem` 是只读解码出来的嵌套结构，为了改一个 `has_like` 把整棵
    /// 模块树重建一遍不值得，所以状态放在这里、显示时合并。
    @Published private var localLikeOverrides: [String: Bool] = [:]

    /// 合并了本地覆盖之后的点赞态。
    func isLiked(_ item: DynamicItem) -> Bool {
        localLikeOverrides[item.id] ?? item.isLiked
    }

    /// 合并了本地覆盖之后的点赞数（覆盖生效时相应 ±1）。
    func likeCount(_ item: DynamicItem) -> Int {
        guard let overridden = localLikeOverrides[item.id], overridden != item.isLiked else {
            return item.likeCount
        }
        return max(0, item.likeCount + (overridden ? 1 : -1))
    }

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

    // MARK: - 互动

    /// 点赞 / 取消点赞一条动态。
    ///
    /// 乐观更新 + 失败回滚：互动按钮点下去没有即时反馈会让人以为没反应，
    /// 但直接改本地又可能在服务端失败后留下错误状态，所以两边都要做。
    func toggleLike(_ item: DynamicItem) async {
        guard !workingIDs.contains(item.id) else { return }
        let original = isLiked(item)
        let target = !original

        localLikeOverrides[item.id] = target
        workingIDs.insert(item.id)
        defer { workingIDs.remove(item.id) }

        do {
            let csrf = try await AuthService.shared.authenticatedCSRFToken()
            let response = try await APIClient.shared.send(DynamicThumbEndpoint(
                dynamicID: item.id,
                isLike: target,
                csrf: csrf
            ))
            if response.code == 0 {
                actionMessage = target ? "已点赞" : "已取消点赞"
                return
            }
            // 新端点被拒时回退到文档里同样存在的旧版端点。
            let legacy = try? await APIClient.shared.send(LegacyDynamicThumbEndpoint(
                dynamicID: item.id,
                isLike: target,
                csrf: csrf
            ))
            if let legacy, legacy.code == 0 {
                actionMessage = target ? "已点赞" : "已取消点赞"
                return
            }
            localLikeOverrides.removeValue(forKey: item.id)
            let legacyCode = legacy.map { "\($0.code)" } ?? "网络失败"
            actionMessage = "点赞失败：新端点 \(response.code)（\(response.message)），旧端点 \(legacyCode)"
            actionMessage = target ? "已点赞" : "已取消点赞"
        } catch {
            localLikeOverrides.removeValue(forKey: item.id)
            actionMessage = "点赞失败：\(error.localizedDescription)"
        }
    }

    private func normalizedOffset(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
