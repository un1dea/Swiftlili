import SwiftUI
import UIKit
import SwiftliliKit

/// 视频卡片长按菜单里的操作（对应 macOS 右键菜单，`Swiftlili/Core/Library/VideoActions.swift`）。
enum VideoActions {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    @MainActor static func addToWatchLater(bvid: String) async throws -> String {
        let (aid, csrf, _) = try await prepare(bvid)
        try validate(try await APIClient.shared.send(AddToWatchLaterEndpoint(aid: aid, csrf: csrf)))
        return "已添加到稍后再看"
    }

    @MainActor static func removeFromWatchLater(bvid: String) async throws -> String {
        let (aid, csrf, _) = try await prepare(bvid)
        try validate(try await APIClient.shared.send(RemoveFromWatchLaterEndpoint(aid: aid, csrf: csrf)))
        return "已移出稍后再看"
    }

    @MainActor static func addToFavorites(bvid: String) async throws -> String {
        let (aid, csrf, user) = try await prepare(bvid)
        let folders = try await APIClient.shared.send(FavoriteFoldersEndpoint(mid: user.id))
        guard folders.code == 0, let list = folders.data?.list else {
            throw APIError.server(code: folders.code, message: folders.message)
        }
        guard let folder = list.first else { throw Failure("没有可用的收藏夹") }
        try validate(try await APIClient.shared.send(AddToFavoriteEndpoint(aid: aid, folderID: folder.id, csrf: csrf)))
        return "已添加到收藏"
    }

    @MainActor static func removeFromFavorites(bvid: String, folderID: Int64) async throws -> String {
        let (aid, csrf, _) = try await prepare(bvid)
        try validate(try await APIClient.shared.send(RemoveFromFavoriteEndpoint(aid: aid, folderID: folderID, csrf: csrf)))
        return "已取消收藏"
    }

    @MainActor static func deleteHistory(key: String) async throws -> String {
        let csrf: String
        do { csrf = try await AuthService.shared.authenticatedCSRFToken() } catch { throw Failure("未找到安全凭证，请重新登录后再试") }
        // 刚看过的那条还在上报时先等它发完，否则删掉又被写回来。
        await HistoryReports.settle()
        try validate(try await APIClient.shared.send(DeleteHistoryEndpoint(key: key, csrf: csrf)))
        return "已删除这条记录"
    }

    @MainActor static func copyLink(bvid: String) -> String {
        UIPasteboard.general.string = "https://www.bilibili.com/video/\(bvid)"
        return "视频链接已复制"
    }

    // MARK: -

    @MainActor private static func prepare(_ bvid: String) async throws -> (Int64, String, AuthenticatedUser) {
        guard let user = SessionModel.current?.user else { throw Failure("请先登录后再执行此操作") }
        let csrf: String
        do { csrf = try await AuthService.shared.authenticatedCSRFToken() } catch { throw Failure("未找到安全凭证，请重新登录后再试") }
        let detail = try await APIClient.shared.send(VideoDetailEndpoint(bvid: bvid))
        guard detail.code == 0, let data = detail.data else { throw APIError.server(code: detail.code, message: detail.message) }
        return (data.aid, csrf, user)
    }

    private static func validate(_ response: LibraryActionResponse) throws {
        guard response.code == 0 else { throw APIError.server(code: response.code, message: response.message) }
    }
}

/// 轻提示：窗口底部上方的一条深色胶囊（与播放器浮层同一套底色），1.6 秒后消失。
@MainActor
enum Toast {
    private static weak var current: UIView?

    static func show(_ text: String) {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.keyWindow else { return }
        current?.removeFromSuperview()
        let label = UILabel()
        label.text = text
        label.textColor = .white
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.numberOfLines = 2
        label.textAlignment = .center
        let chip = UIView()
        chip.backgroundColor = UIColor.black.withAlphaComponent(0.78)
        chip.layer.cornerRadius = 18
        chip.layer.cornerCurve = .continuous
        label.translatesAutoresizingMaskIntoConstraints = false
        chip.addSubview(label)
        chip.translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(chip)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: chip.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: chip.bottomAnchor, constant: -10),
            label.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 18),
            label.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -18),
            chip.centerXAnchor.constraint(equalTo: window.centerXAnchor),
            chip.bottomAnchor.constraint(equalTo: window.safeAreaLayoutGuide.bottomAnchor, constant: -96),
            chip.widthAnchor.constraint(lessThanOrEqualTo: window.widthAnchor, constant: -64),
        ])
        current = chip
        chip.alpha = 0
        chip.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
        UIView.animate(withDuration: 0.22) { chip.alpha = 1; chip.transform = .identity }
        UIView.animate(withDuration: 0.25, delay: 1.6, options: .beginFromCurrentState) { chip.alpha = 0 } completion: { _ in chip.removeFromSuperview() }
    }
}
