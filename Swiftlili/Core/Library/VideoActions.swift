import AppKit
import SwiftliliKit

/// 卡片右键菜单里的业务动作（稍后再看 / 收藏 / 复制链接）。
///
/// 与界面无关：成功返回提示文字，失败抛出带可读信息的错误，由调用方决定怎么展示。
@MainActor
enum VideoActions {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func addToWatchLater(bvid: String) async throws -> String {
        try await perform(bvid: bvid) { aid, csrf, _ in
            try validate(try await APIClient.shared.send(AddToWatchLaterEndpoint(aid: aid, csrf: csrf)))
        }
        return "已添加到稍后再看"
    }

    static func removeFromWatchLater(bvid: String) async throws -> String {
        try await perform(bvid: bvid) { aid, csrf, _ in
            try validate(try await APIClient.shared.send(RemoveFromWatchLaterEndpoint(aid: aid, csrf: csrf)))
        }
        return "已移出稍后再看"
    }

    static func addToFavorites(bvid: String) async throws -> String {
        try await perform(bvid: bvid) { aid, csrf, user in
            let folders = try await APIClient.shared.send(FavoriteFoldersEndpoint(mid: user.id))
            guard folders.code == 0, let list = folders.data?.list else {
                throw APIError.server(code: folders.code, message: folders.message)
            }
            guard let folder = list.first else { throw Failure("没有可用的收藏夹") }
            try validate(try await APIClient.shared.send(
                AddToFavoriteEndpoint(aid: aid, folderID: folder.id, csrf: csrf)))
        }
        return "已添加到收藏"
    }

    static func removeFromFavorites(bvid: String, folderID: Int64) async throws -> String {
        try await perform(bvid: bvid) { aid, csrf, _ in
            try validate(try await APIClient.shared.send(
                RemoveFromFavoriteEndpoint(aid: aid, folderID: folderID, csrf: csrf)))
        }
        return "已取消收藏"
    }

    static func deleteHistory(key: String) async throws -> String {
        guard let csrf = csrfToken else { throw Failure("未找到安全凭证，请重新登录后再试") }
        // 刚看过的那条还在上报时先等它发完，否则删掉又被写回来。
        await HistoryReports.settle()
        try validate(try await APIClient.shared.send(DeleteHistoryEndpoint(key: key, csrf: csrf)))
        return "已删除这条记录"
    }

    static func copyLink(bvid: String) -> String {
        let board = NSPasteboard.general
        board.clearContents()
        return board.setString("https://www.bilibili.com/video/\(bvid)", forType: .string)
            ? "视频链接已复制" : "无法写入系统剪贴板"
    }

    // MARK: -

    private static func perform(
        bvid: String,
        _ action: (Int64, String, AuthenticatedUser) async throws -> Void
    ) async throws {
        guard let user = AppState.shared.user else { throw Failure("请先登录后再执行此操作") }
        guard let csrf = csrfToken else { throw Failure("未找到安全凭证，请重新登录后再试") }
        let detail = try await APIClient.shared.send(VideoDetailEndpoint(bvid: bvid))
        guard detail.code == 0, let data = detail.data else {
            throw APIError.server(code: detail.code, message: detail.message)
        }
        try await action(data.aid, csrf, user)
    }

    private static var csrfToken: String? {
        HTTPCookieStorage.shared.cookies?
            .first(where: { $0.name == "bili_jct" && $0.domain.hasSuffix("bilibili.com") })?.value
    }

    private static func validate(_ response: LibraryActionResponse) throws {
        guard response.code == 0 else {
            throw APIError.server(code: response.code, message: response.message)
        }
    }
}
