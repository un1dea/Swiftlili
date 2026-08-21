import AppKit
import SwiftUI

private struct VideoCardFeedback: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

enum VideoCardLibraryContext: Equatable {
    case standard
    case watchLater
    case favorites(folderID: Int64)
}

struct VideoThumbnail: View {
    let url: URL?
    var cornerRadius = Metrics.thumbnailRadius

    var body: some View {
        // Size the grid from a neutral 16:9 container rather than the loaded
        // image. SwiftUI 3 can otherwise feed an image's intrinsic dimensions
        // back into LazyVGrid and make a portrait/large cover span rows.
        Color.clear
            .aspectRatio(Metrics.videoThumbnailAspectRatio, contentMode: .fit)
            .overlay {
                CachedAsyncImage(url: url)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct VideoCard: View {
    let video: Video
    var libraryContext: VideoCardLibraryContext = .standard
    var onRemoved: (() -> Void)?
    @State private var hovered = false
    @State private var isPerformingLibraryAction = false
    @State private var feedback: VideoCardFeedback?
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Button { appState.openVideo(video.bvid) } label: {
            VStack(alignment: .leading, spacing: 10) {
                ZStack(alignment: .bottomTrailing) {
                    VideoThumbnail(url: video.thumbnailURL)
                    Text(video.duration)
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 4))
                        .padding(7)
                }
                VStack(alignment: .leading, spacing: 7) {
                    Text(video.title).font(.system(size: 15, weight: .medium))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .multilineTextAlignment(.leading)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(video.creator).lineLimit(1)
                        Text("\(video.views) · \(video.published)").lineLimit(1)
                    }
                    .font(.system(size: 12)).foregroundStyle(AppTheme.secondaryText)
                }
                .padding(.horizontal, 7)
                .padding(.bottom, 7)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovered ? AppTheme.hover : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 && !settings.disableCardHover && !settings.reduceAnimations && !settings.lowPowerMode }
        .contextMenu {
            Button("打开") { appState.openVideo(video.bvid) }
            if libraryContext == .watchLater {
                Button("移出稍后再看") { removeFromWatchLater() }
                    .disabled(isPerformingLibraryAction)
            } else {
                Button("添加到稍后再看") { addToWatchLater() }
                    .disabled(isPerformingLibraryAction)
            }
            if case let .favorites(folderID) = libraryContext {
                Button("取消收藏") { removeFromFavorites(folderID: folderID) }
                    .disabled(isPerformingLibraryAction)
            } else {
                Button("收藏") { addToFavorites() }
                    .disabled(isPerformingLibraryAction)
            }
            Divider()
            Button("复制视频链接") { copyVideoLink() }
            if let ownerID = video.ownerID { Button("打开 UP 主") { appState.openUser(ownerID) } }
        }
        .alert(item: $feedback) { feedback in
            Alert(
                title: Text(feedback.title),
                message: Text(feedback.message),
                dismissButton: .default(Text("好"))
            )
        }
    }

    private func addToWatchLater() {
        performAuthenticatedAction(successMessage: "已添加到稍后再看") { aid, csrf, _ in
            let response = try await APIClient.shared.send(AddToWatchLaterEndpoint(aid: aid, csrf: csrf))
            try validate(response)
        }
    }

    private func removeFromWatchLater() {
        performAuthenticatedAction(successMessage: "已移出稍后再看", onSuccess: onRemoved) { aid, csrf, _ in
            let response = try await APIClient.shared.send(RemoveFromWatchLaterEndpoint(aid: aid, csrf: csrf))
            try validate(response)
        }
    }

    private func addToFavorites() {
        performAuthenticatedAction(successMessage: "已添加到收藏") { aid, csrf, user in
            let foldersResponse = try await APIClient.shared.send(FavoriteFoldersEndpoint(mid: user.id))
            guard foldersResponse.code == 0, let folders = foldersResponse.data?.list else {
                throw APIError.server(code: foldersResponse.code, message: foldersResponse.message)
            }
            guard let folder = folders.first else {
                throw APIError.server(code: -1, message: "没有可用的收藏夹")
            }
            let response = try await APIClient.shared.send(AddToFavoriteEndpoint(
                aid: aid,
                folderID: folder.id,
                csrf: csrf
            ))
            try validate(response)
        }
    }

    private func removeFromFavorites(folderID: Int64) {
        performAuthenticatedAction(successMessage: "已取消收藏", onSuccess: onRemoved) { aid, csrf, _ in
            let response = try await APIClient.shared.send(RemoveFromFavoriteEndpoint(
                aid: aid,
                folderID: folderID,
                csrf: csrf
            ))
            try validate(response)
        }
    }

    private func performAuthenticatedAction(
        successMessage: String,
        onSuccess: (() -> Void)? = nil,
        action: @escaping (Int64, String, AuthenticatedUser) async throws -> Void
    ) {
        guard !isPerformingLibraryAction else { return }
        guard let user = appState.user else {
            feedback = VideoCardFeedback(title: "需要登录", message: "请先登录后再执行此操作")
            return
        }
        guard let csrf = csrfToken else {
            feedback = VideoCardFeedback(title: "登录状态异常", message: "未找到安全凭证，请重新登录后再试")
            return
        }

        isPerformingLibraryAction = true
        Task {
            defer { isPerformingLibraryAction = false }
            do {
                let detailResponse = try await APIClient.shared.send(VideoDetailEndpoint(bvid: video.bvid))
                guard detailResponse.code == 0, let detail = detailResponse.data else {
                    throw APIError.server(code: detailResponse.code, message: detailResponse.message)
                }
                try await action(detail.aid, csrf, user)
                onSuccess?()
                feedback = VideoCardFeedback(title: "操作成功", message: successMessage)
            } catch {
                feedback = VideoCardFeedback(title: "操作失败", message: error.localizedDescription)
            }
        }
    }

    private func copyVideoLink() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let copied = pasteboard.setString("https://www.bilibili.com/video/\(video.bvid)", forType: .string)
        feedback = VideoCardFeedback(
            title: copied ? "已复制" : "复制失败",
            message: copied ? "视频链接已复制到剪贴板" : "无法写入系统剪贴板"
        )
    }

    private var csrfToken: String? {
        HTTPCookieStorage.shared.cookies?
            .first(where: { $0.name == "bili_jct" && $0.domain.hasSuffix("bilibili.com") })?
            .value
    }

    private func validate(_ response: LibraryActionResponse) throws {
        guard response.code == 0 else {
            throw APIError.server(code: response.code, message: response.message)
        }
    }
}
