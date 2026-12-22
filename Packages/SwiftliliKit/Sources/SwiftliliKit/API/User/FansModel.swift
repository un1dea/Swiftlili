import Foundation
import Combine

/// 粉丝列表的分页与回关，Mac 与 iOS 共用。
@MainActor
public final class FansModel: ObservableObject {
    @Published public private(set) var fans: [FanUser] = []
    @Published public private(set) var following: Set<Int64> = []
    @Published public private(set) var busy: Set<Int64> = []
    @Published public private(set) var total = 0
    @Published public private(set) var isLoading = false
    @Published public private(set) var error: String?
    @Published public var message: String?
    private let mid: Int64
    private var page = 1
    private var reachedEnd = false

    public init(mid: Int64) { self.mid = mid }

    public func loadMore() async {
        guard !isLoading, !reachedEnd else { return }
        isLoading = true; error = nil
        defer { isLoading = false }
        do {
            let response = try await APIClient.shared.send(FansEndpoint(mid: mid, page: page))
            guard let data = response.data else {
                // B 站只允许翻到前若干页：已经有内容时，把它当作到底了。
                if fans.isEmpty { error = response.message } else { reachedEnd = true }
                return
            }
            let known = Set(fans.map(\.mid))
            let fresh = data.list.filter { !known.contains($0.mid) }
            fans += fresh
            following.formUnion(fresh.filter { $0.attribute == 2 || $0.attribute == 6 }.map(\.mid))
            total = data.total
            page += 1
            reachedEnd = data.list.isEmpty || fans.count >= data.total
        } catch {
            self.error = error.localizedDescription
        }
    }

    public func setFollow(_ fan: Int64, _ on: Bool) async {
        busy.insert(fan)
        defer { busy.remove(fan) }
        do {
            let csrf = try await AuthService.shared.authenticatedCSRFToken()
            let response = try await APIClient.shared.send(ModifyRelationEndpoint(mid: fan, isFollow: on, csrf: csrf))
            guard response.code == 0 else { message = response.message; return }
            if on { following.insert(fan) } else { following.remove(fan) }
        } catch {
            message = error.localizedDescription
        }
    }
}
