import AppKit
import SwiftUI

private struct VideoInteractionFeedback: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

struct VideoDetailView: View {
    private static let topAnchor = "video-detail-top"

    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settings: SettingsStore
    @StateObject private var model: VideoDetailViewModel
    @State private var isDescriptionExpanded = false
    @State private var isShowingCoinPicker = false
    @State private var isPerformingInteraction = false
    @State private var interactionFeedback: VideoInteractionFeedback?
    private let playerWidth: CGFloat
    private let commentsWidth: CGFloat

    init(bvid: String, playerWidth: CGFloat, commentsWidth: CGFloat) {
        self.playerWidth = playerWidth
        self.commentsWidth = commentsWidth
        _model = StateObject(wrappedValue: VideoDetailViewModel(bvid: bvid))
    }

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if #available(macOS 13.0, *) {
                    ScrollViewReader { scrollProxy in
                        page(scrollProxy: scrollProxy)
                    }
                } else {
                    // SwiftUI 3's ScrollViewReader re-anchors a ScrollView whose
                    // content grows asynchronously. The only thing on this page that
                    // wants the proxy is the retry button's scroll-to-top, which is
                    // not worth that risk on Monterey.
                    page(scrollProxy: nil)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 0) {
                Divider()

                Group {
                    if let detail = model.detail {
                        CommentsView(aid: detail.aid, paneWidth: commentsWidth)
                    } else {
                        ProgressView("正在加载评论…")
                            .controlSize(.small)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(width: commentsWidth)
                .frame(maxHeight: .infinity)
                .background(AppTheme.background)
            }
            .frame(width: appState.isCommentsCollapsed ? 0 : commentsWidth + 1, alignment: .leading)
            .frame(maxHeight: .infinity)
            .clipped()
            .allowsHitTesting(!appState.isCommentsCollapsed)
            .accessibilityHidden(appState.isCommentsCollapsed)
        }
        .onDisappear { model.stop() }
        .onChange(of: appState.user) { user in
            model.vlcController.hasVIPAccess = user?.isVIP == true
        }
        .alert(item: $interactionFeedback) { feedback in
            Alert(
                title: Text(feedback.title),
                message: Text(feedback.message),
                dismissButton: .default(Text("好"))
            )
        }
    }

    @ViewBuilder
    private func page(scrollProxy: ScrollViewProxy?) -> some View {
            ScrollView {
                        // The column is centred with spacers and sized to an
                        // explicit width, not with `.frame(maxWidth:)`.
                        //
                        // Every `.frame(maxWidth:…)` carries an `alignment`, and
                        // its vertical component applies whenever the frame ends
                        // up taller than its child. On SwiftUI 3 inside a
                        // ScrollView that happens once the detail sections are
                        // inserted, and the child gets pushed down by a
                        // content-dependent amount - which is exactly the bug:
                        // the reserved black box slid down while nothing in the
                        // scroll view itself moved. A fixed width cannot do that.
                        HStack(alignment: .top, spacing: 0) {
                            Spacer(minLength: 0)
                            VStack(alignment: .leading, spacing: 0) {

                            Rectangle()
                                .fill(Color.black)
                                // Do not ask SwiftUI 3 to infer this aspect ratio
                                // inside a ScrollView. Its proposed height can
                                // change after asynchronous detail sections are
                                // inserted, leaving an extra black document-flow
                                // area below an otherwise correctly sized player.
                                .frame(width: playerWidth, height: playerWidth * 9 / 16)
                                .overlay {
                            // Overlay content does not participate in the base
                            // view's size proposal. This matters on SwiftUI 3:
                            // putting ProgressView beside Color in a ZStack can
                            // leave the stack with its loading-time height after
                            // the async detail request finishes.
                            if model.isLoading {
                                PlayerLoadingOverlay(message: "正在加载视频…")
                            }
                                }
                                .reportsPlayerBounds()
                    if let detail = model.detail {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(detail.title)
                                .font(.system(size: 24, weight: .semibold, design: .default))
                                .foregroundStyle(AppTheme.primaryText)
                                .lineLimit(2)
                                .lineSpacing(3)
                                .textSelection(.enabled)

                            HStack(spacing: 7) {
                                Text("\(Formatters.count(detail.stat.view)) 次观看")
                                metadataSeparator
                                Text("\(Formatters.count(detail.stat.danmaku)) 条弹幕")
                            }
                            .font(.system(size: 13))
                            .foregroundStyle(AppTheme.secondaryText)
                        }
                        .padding(.top, 20)

                        Button { appState.openUser(detail.owner.mid) } label: {
                            HStack(spacing: 13) {
                                CachedAsyncImage.avatar(url: secureURL(detail.owner.face), pointSize: 44)
                                    .frame(width: 44, height: 44)
                                    .clipShape(Circle())
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(detail.owner.name)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(AppTheme.primaryText)
                                    Text("视频作者")
                                        .font(.system(size: 12))
                                        .foregroundStyle(AppTheme.secondaryText)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 18)

                        HStack(spacing: 0) {
                            engagementButton(
                                model.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup",
                                Formatters.count(model.likeCount),
                                "点赞",
                                isActive: model.isLiked
                            ) {
                                performAuthenticatedInteraction { _ in
                                    let isLiked = try await model.toggleLike()
                                    return isLiked ? "已点赞" : "已取消点赞"
                                }
                            }
                            engagementDivider
                            engagementButton(
                                "dollarsign.circle.fill",
                                Formatters.count(model.coinCount),
                                "投币",
                                isActive: model.userCoinCount > 0
                            ) {
                                guard requireAuthenticatedUser() != nil else { return }
                                isShowingCoinPicker = true
                            }
                            .popover(isPresented: $isShowingCoinPicker, arrowEdge: .bottom) {
                                coinPicker
                            }
                            engagementDivider
                            engagementButton(
                                model.isFavorited ? "star.fill" : "star",
                                Formatters.count(model.favoriteCount),
                                "收藏",
                                isActive: model.isFavorited
                            ) {
                                performAuthenticatedInteraction { user in
                                    let isFavorited = try await model.toggleFavorite(user: user)
                                    return isFavorited ? "已添加到收藏" : "已取消收藏"
                                }
                            }
                            engagementDivider
                            engagementButton(
                                "square.and.arrow.up",
                                Formatters.count(detail.stat.share),
                                "分享"
                            ) {
                                copyVideoLink(detail.bvid)
                            }
                        }
                        .padding(.vertical, 12)
                        .background(AppTheme.hover, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .padding(.top, 18)

                        if !detail.desc.isEmpty {
                            VStack(alignment: .leading, spacing: 9) {
                                Text("简介")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(AppTheme.primaryText)
                                Text(detail.desc)
                                    .font(.system(size: 14))
                                    .foregroundStyle(AppTheme.secondaryText)
                                    .lineSpacing(5)
                                    .lineLimit(isDescriptionExpanded ? nil : 4)
                                    .textSelection(.enabled)
                                if detail.desc.count > 120 {
                                    Button(isDescriptionExpanded ? "收起" : "展开") {
                                        withAnimation(.easeInOut(duration: 0.18)) {
                                            isDescriptionExpanded.toggle()
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(AppTheme.primaryText)
                                }
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(AppTheme.hover, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .padding(.top, 18)
                        }
                        relatedVideosSection
                    }
                    if let error = model.errorMessage {
                        HStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(.red)
                            Text(error).font(.system(size: 13)).foregroundStyle(.red)
                            Spacer()
                            Button("重试") {
                                Task {
                                    scrollProxy?.scrollTo(Self.topAnchor, anchor: .top)
                                    await model.load()
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(12)
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                    }
                    if let error = model.vlcController.errorMessage {
                        Label(error, systemImage: "exclamationmark.circle.fill")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.red)
                    }
                            }
                            .frame(width: playerWidth)
                            .background(alignment: .top) {
                                // Debug-only, and absent entirely otherwise: the
                                // probe observes scroll notifications, which is
                                // not something to pay for on every wheel tick.
                                // "outer" sits above the vertical padding and
                                // "column" below it, so together they say whether
                                // anything inserts space between them.
                                if PlayerGeometryDebug.isEnabled {
                                    DetailScrollGeometry(label: "column").frame(height: 0)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, Metrics.pagePadding)
                        .id(Self.topAnchor)
                        .background(alignment: .top) {
                            if PlayerGeometryDebug.isEnabled {
                                DetailScrollGeometry(label: "outer").frame(height: 0)
                            }
                        }
            }
            .reportsPlayerViewportBounds()
            .task {
                model.vlcController.hasVIPAccess = appState.user?.isVIP == true
                model.vlcController.danmakuEnabled = settings.defaultDanmakuEnabled && !settings.lowPowerMode
                model.setRate(Float(settings.defaultSpeed))
                await model.load(quality: settings.defaultQuality, autoplay: settings.autoplay,
                                 rememberProgress: settings.rememberProgress)
                if appState.user != nil { await model.loadInteractionState() }
            }
    }

    private var metadataSeparator: some View {
        Circle()
            .fill(AppTheme.secondaryText.opacity(0.55))
            .frame(width: 3, height: 3)
    }

    @ViewBuilder
    private var relatedVideosSection: some View {
        if model.isLoadingRelatedVideos || !model.relatedVideos.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                Text("相关推荐")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(AppTheme.primaryText)

                if model.relatedVideos.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                } else {
                    LazyVGrid(
                        columns: Array(
                            repeating: GridItem(.flexible(minimum: 0), spacing: 18),
                            count: 3
                        ),
                        alignment: .leading,
                        spacing: 22
                    ) {
                        ForEach(model.relatedVideos) { video in
                            VideoCard(video: video)
                        }
                    }
                }
            }
            .padding(.top, 26)
        }
    }

    private var engagementDivider: some View {
        Rectangle()
            .fill(AppTheme.separator.opacity(0.7))
            .frame(width: 1, height: 28)
    }

    private func engagementButton(
        _ symbol: String,
        _ value: String,
        _ label: String,
        isActive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            engagementLabel(symbol, value, label, isActive: isActive)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isPerformingInteraction)
        .opacity(isPerformingInteraction ? 0.65 : 1)
        .frame(maxWidth: .infinity)
    }

    private func engagementLabel(
        _ symbol: String,
        _ value: String,
        _ label: String,
        isActive: Bool
    ) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                Text(value)
                    .font(.system(size: 13, weight: .semibold))
            }
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.secondaryText)
        }
        .foregroundStyle(isActive ? Color.accentColor : AppTheme.primaryText)
        .frame(maxWidth: .infinity)
    }

    private var coinPicker: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                Text("投币支持一下")
                    .font(.system(size: 15, weight: .semibold))
                Text(model.userCoinCount > 0
                     ? "已为这个视频投过 \(model.userCoinCount) 个币"
                     : "请选择投币数量")
                    .font(.system(size: 11.5))
                    .foregroundStyle(AppTheme.secondaryText)
            }

            HStack(spacing: 10) {
                coinChoiceButton(count: 1)
                coinChoiceButton(count: 2)
            }
        }
        .padding(16)
        .frame(width: 240)
    }

    private func coinChoiceButton(count: Int) -> some View {
        Button {
            isShowingCoinPicker = false
            performAuthenticatedInteraction { _ in
                try await model.addCoins(count)
                return "已投 \(count) 个币"
            }
        } label: {
            VStack(spacing: 5) {
                Image(systemName: "dollarsign.circle.fill")
                    .font(.system(size: 21))
                Text("\(count) 个币")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(Color.accentColor)
            .frame(maxWidth: .infinity, minHeight: 62)
            .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .disabled(model.userCoinCount + count > 2)
        .opacity(model.userCoinCount + count > 2 ? 0.4 : 1)
    }

    private func performAuthenticatedInteraction(
        action: @escaping (AuthenticatedUser) async throws -> String
    ) {
        guard !isPerformingInteraction, let user = requireAuthenticatedUser() else { return }
        isPerformingInteraction = true
        Task {
            defer { isPerformingInteraction = false }
            do {
                let message = try await action(user)
                interactionFeedback = VideoInteractionFeedback(title: "操作成功", message: message)
            } catch {
                interactionFeedback = VideoInteractionFeedback(
                    title: "操作失败",
                    message: error.localizedDescription
                )
            }
        }
    }

    @discardableResult
    private func requireAuthenticatedUser() -> AuthenticatedUser? {
        guard let user = appState.user else {
            interactionFeedback = VideoInteractionFeedback(
                title: "需要登录",
                message: "请先登录后再执行此操作"
            )
            return nil
        }
        return user
    }

    private func copyVideoLink(_ bvid: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let copied = pasteboard.setString("https://www.bilibili.com/video/\(bvid)", forType: .string)
        interactionFeedback = VideoInteractionFeedback(
            title: copied ? "已复制" : "复制失败",
            message: copied ? "视频链接已复制到剪贴板" : "无法写入系统剪贴板"
        )
    }

    private func secureURL(_ value: String) -> URL? {
        let normalized = value.hasPrefix("//")
            ? "https:\(value)"
            : value.replacingOccurrences(of: "http://", with: "https://")
        return URL(string: normalized)
    }
}
