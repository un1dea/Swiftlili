import Foundation
import SwiftliliKit

@MainActor
public final class DiscoveryViewModel: ObservableObject {
    public enum Mode { case recommended, popular }
    public static let recommendedStore = DiscoveryViewModel(mode: .recommended)
    public static let popularStore = DiscoveryViewModel(mode: .popular)
    @Published public private(set) var videos: [Video] = []
    @Published public private(set) var isLoading = false
    @Published public var errorMessage: String?
    private let mode: Mode
    private var page = 0
    public private(set) var hasMore = true

    public init(mode: Mode) { self.mode = mode }

    public func loadInitialIfNeeded() async {
        guard videos.isEmpty, page == 0 else { return }
        await loadMoreIfNeeded()
    }

    public func refresh() async {
        guard !isLoading else { return }
        isLoading = true; errorMessage = nil
        defer { isLoading = false }
        do {
            let firstPage = try await fetch(page: 1)
            videos = firstPage
            page = 1
            hasMore = !firstPage.isEmpty
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch { errorMessage = error.localizedDescription }
    }

    /// 重新加载第一页并清掉错误状态。
    ///
    /// 关键点：`loadMoreIfNeeded` 在 `hasMore == false` 时会直接 return、
    /// **完全不碰 errorMessage**，所以"点击重试"如果用它，就会变成一个
    /// 永远按不掉的死横幅。这里强制走 `refresh()`。
    public func retry() async {
        errorMessage = nil
        await refresh()
    }

    public func loadMoreIfNeeded(current: Video? = nil) async {
        if let current, current.id != videos.last?.id { return }
        guard !isLoading, hasMore else { return }
        isLoading = true; errorMessage = nil
        defer { isLoading = false }
        do {
            page += 1
            let next = try await fetch(page: page)
            var known = Set(videos.map(\.id)); videos.append(contentsOf: next.filter { known.insert($0.id).inserted })
            hasMore = hasMore && !next.isEmpty
        } catch is CancellationError {
            // 卡片滚出可视区时 SwiftUI 会取消这个 task，这是**预期行为**。
            // 以前它会掉进下面的 catch，于是正常滚动就能弹出一个红色的
            // "加载失败"横幅 —— 纯属误报。
            page = max(0, page - 1)
            return
        } catch {
            page = max(0, page - 1); errorMessage = error.localizedDescription
        }
    }

    private func fetch(page: Int) async throws -> [Video] {
        switch mode {
        case .recommended:
            let response = try await APIClient.shared.send(RecommendedEndpoint(page: page))
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            return data.item.map(Video.init)
        case .popular:
            let response = try await APIClient.shared.send(PopularEndpoint(page: page))
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            hasMore = !(data.noMore ?? false)
            return data.list.map(Video.init)
        }
    }
}
