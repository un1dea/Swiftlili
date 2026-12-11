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

/// 列表捲动状态。
///
/// 实测（Instruments，首页捲动 10 秒）：主线程约 29% 的时间花在 hover 与鼠标指针的追踪上 ——
/// 鼠标不动、内容在底下飞过时，SwiftUI 每一帧都要对每张卡片的 `onHover` 重新做命中判断，
/// 每张卡片上 `.pointerCursor()` 那个带追踪区的 NSView 也每帧都要更新。
/// 光是"忽略回调"省不掉这部分，必须在捲动期间**把这些追踪整个拿掉**。
///
/// 这里用一个本地滚轮监听记下"最近是否在捲动"（惯性滑动的事件也算）。
/// 它是 `ObservableObject`，但只有下面那两个很小的"追踪层"视图观察它，
/// 卡片本身不观察，所以开始 / 结束捲动时不会让所有卡片重算。
@MainActor
final class ScrollActivity: ObservableObject {
    static let shared = ScrollActivity()

    @Published private(set) var isScrolling = false
    private var monitor: Any?
    private var endWork: DispatchWorkItem?
    /// 最后一个滚轮事件之后，再等多久才算"停了"。
    private let settleDelay: TimeInterval = 0.15

    private init() {}

    /// 装上滚轮监听。幂等，卡片出现时调一次即可。
    func startMonitoringIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.noteScrollEvent() }
            return event
        }
    }

    /// 记一次滚轮事件。滚轮被别处的监听截走、转发给页面时（播放画面上的滚轮转发），也要调这个，
    /// 不然从播放画面上滚动时这里什么都看不到。
    func noteScrollEvent() {
        if !isScrolling { isScrolling = true }
        endWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.isScrolling = false }
        }
        endWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + settleDelay, execute: work)
    }
}

/// 手型光标 + hover 回报层：捲动时不放那个带追踪区的 NSView，停下后再放回去。
///
/// hover 不用 SwiftUI 的 `onHover`：它挂在卡片的 Button 上才收得到，而且每帧都要对
/// 所有卡片重做命中判断。这里让光标追踪的 NSView 顺便回报进入 / 离开，一套追踪两件事。
/// 视图停下后重新挂上时会按当前鼠标位置补报一次，鼠标底下那张卡片会自己亮起来。
private struct ScrollAwarePointerCursor: View {
    @ObservedObject private var scroll = ScrollActivity.shared
    let onHoverChange: (Bool) -> Void

    var body: some View {
        Group {
            if scroll.isScrolling {
                Color.clear
            } else {
                Color.clear.pointerCursor(onHoverChange: onHoverChange)
            }
        }
        // 捲动一开始视图就被拿掉了，不会再收到"离开"，先把高亮熄掉。
        .onChange(of: scroll.isScrolling) { scrolling in
            if scrolling { onHoverChange(false) }
        }
    }
}

extension View {
    /// 给列表里大量重复的可点卡片用：手型光标 + hover 高亮，捲动期间整个拿掉（见 `ScrollActivity`）。
    func scrollAwarePointerCursor(onHoverChange: @escaping (Bool) -> Void) -> some View {
        overlay { ScrollAwarePointerCursor(onHoverChange: onHoverChange).allowsHitTesting(false) }
    }
}

/// 悬停时盖在封面上的一层：底部渐暗 + 居中的毛玻璃播放按钮。
/// 调用处负责把它裁到封面的圆角里。
struct ThumbnailHoverOverlay: View {
    let isVisible: Bool
    var playSize: CGFloat = 46

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [.black.opacity(0.0), .black.opacity(0.30)],
                startPoint: .center,
                endPoint: .bottom
            )
            Image(systemName: "play.fill")
                .font(.system(size: playSize * 0.34, weight: .bold))
                .foregroundStyle(.white)
                .offset(x: playSize * 0.03)
                .frame(width: playSize, height: playSize)
                .background(.black.opacity(0.38), in: Circle())
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 1))
                .scaleEffect(isVisible ? 1 : 0.78)
        }
        .opacity(isVisible ? 1 : 0)
        .allowsHitTesting(false)
    }
}

struct VideoThumbnail: View {
    let url: URL?
    var cornerRadius = Metrics.thumbnailRadius
    /// 封面解码的最长边（像素）。卡片最宽约 360pt，Retina 下 720px 足够；
    /// 默认的 960 会白白多解码、多缩放。小卡片（如相关推荐）传更小的值。
    var maximumPixelSize = 720
    /// 悬停时封面轻微放大（在圆角裁切之内放大，不会越出卡片）。
    var zoom: CGFloat = 1

    var body: some View {
        // Size the grid from a neutral 16:9 container rather than the loaded
        // image. SwiftUI 3 can otherwise feed an image's intrinsic dimensions
        // back into LazyVGrid and make a portrait/large cover span rows.
        Color.clear
            .aspectRatio(Metrics.videoThumbnailAspectRatio, contentMode: .fit)
            .overlay {
                CachedAsyncImage(url: url, maximumPixelSize: maximumPixelSize)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .scaleEffect(zoom)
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
                    VideoThumbnail(url: video.thumbnailURL, zoom: hovered ? 1.06 : 1)
                        .overlay {
                            ThumbnailHoverOverlay(isVisible: hovered)
                                .clipShape(RoundedRectangle(cornerRadius: Metrics.thumbnailRadius, style: .continuous))
                        }
                    Text(video.duration)
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 4))
                        .padding(7)
                }
                VStack(alignment: .leading, spacing: 7) {
                    Text(video.title).font(.system(size: 15, weight: .medium))
                        .foregroundStyle(hovered ? Color.biliPink : AppTheme.primaryText)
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
            // 悬停：底板淡入 + 柔和投影 + 整张卡片轻微上浮放大。
            // 只有悬停的那一张在做这些，捲动时 hover 整个拿掉（见 `ScrollActivity`），不会拖慢列表。
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AppTheme.hover.opacity(hovered ? 1 : 0))
                    .shadow(
                        color: .black.opacity(hovered ? 0.13 : 0),
                        radius: hovered ? 14 : 0,
                        y: hovered ? 6 : 0
                    )
            }
            .scaleEffect(hovered ? 1.015 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .zIndex(hovered ? 1 : 0)
        .scrollAwarePointerCursor { inside in
            let value = inside
                && !settings.disableCardHover && !settings.reduceAnimations && !settings.lowPowerMode
            guard value != hovered else { return }
            withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { hovered = value }
        }
        .onAppear { ScrollActivity.shared.startMonitoringIfNeeded() }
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
