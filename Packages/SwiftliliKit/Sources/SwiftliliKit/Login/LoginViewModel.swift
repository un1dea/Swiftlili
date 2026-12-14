import Foundation
import SwiftliliKit

@MainActor
public final class LoginViewModel: ObservableObject {
    public enum State: Equatable {
        case loading, waiting, scanned, expired, success, failure(String)
        public var message: String {
            switch self {
            case .loading: "正在获取二维码…"
            case .waiting: "请使用哔哩哔哩 App 扫码"
            case .scanned: "已扫码，请在手机上确认"
            case .expired: "二维码已过期"
            case .success: "登录成功"
            case let .failure(message): message
            }
        }
    }

    @Published public var state: State = .loading
    @Published public var qrContent: String?
    private var pollTask: Task<Void, Never>?

    public init() {}

    public func start(onSuccess: @escaping (AuthenticatedUser) -> Void) {
        pollTask?.cancel()
        state = .loading; qrContent = nil
        pollTask = Task {
            do {
                let payload = try await AuthService.shared.generateQRCode()
                guard !Task.isCancelled else { return }
                qrContent = payload.url; state = .waiting
                while !Task.isCancelled {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    let result = try await AuthService.shared.pollQRCode(key: payload.qrcodeKey)
                    switch result.code {
                    case 0:
                        state = .success
                        if let user = try await AuthService.shared.currentUser() { onSuccess(user) }
                        return
                    case 86090: state = .scanned
                    case 86038: state = .expired; return
                    case 86101: state = .waiting
                    default: state = .failure(result.message)
                    }
                }
            } catch is CancellationError {
            } catch {
                state = .failure(error.localizedDescription)
            }
        }
    }

    public func stop() { pollTask?.cancel() }
}

