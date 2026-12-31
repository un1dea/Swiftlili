import SwiftUI
import SwiftliliKit

struct MessagesRoute: Hashable {}

private struct OpenMessagesKey: EnvironmentKey {
    static let defaultValue: @Sendable () -> Void = {}
}

extension EnvironmentValues {
    var openMessages: @Sendable () -> Void {
        get { self[OpenMessagesKey.self] }
        set { self[OpenMessagesKey.self] = newValue }
    }
}

/// 消息中心：回复我的 / @ 我的 / 收到的赞，三页可左右滑动。
struct MessagesScreen: View {
    @ObservedObject private var model = MessageCenterModel.shared
    @EnvironmentObject private var session: SessionModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// 分页里的页面拿不到这几个环境值，在这里取了传进去。
    @Environment(\.openVideo) private var openVideo
    @Environment(\.openArticle) private var openArticle
    @Environment(\.openUser) private var openUser
    @ObservedObject private var padLayout = PadLayout.shared
    @State private var sideBar = SafeInsets.hasSideStatusBar
    @State private var index = 0
    @StateObject private var progress = PagerProgress()
    @State private var replying: MessageEntry?

    private var isWide: Bool { sizeClass == .regular }
    private var barTop: CGFloat { SafeInsets.barTop(height: 44) }
    private var frostedBottom: CGFloat { barTop + 44 + (isWide ? 0 : 10 + TabSwitcherView.height) + 8 }
    private var sideTrailing: CGFloat { SafeInsets.hasSideStatusBar ? SafeInsets.right : 0 }

    var body: some View {
        ZStack(alignment: .top) {
            PagerRepresentable(
                pages: MessageKind.allCases.map { kind in
                    AnyView(MessageList(kind: kind, topInset: frostedBottom, trailingInset: sideTrailing,
                                        onReply: { replying = $0 })
                        .environment(\.openVideo, openVideo)
                        .environment(\.openArticle, openArticle)
                        .environment(\.openUser, openUser))
                },
                selection: $index,
                progress: progress
            )
            .ignoresSafeArea()

            bar
        }
        .ignoresSafeArea(edges: .top)
        .background(Color(.systemBackground))
        .sideControls($sideBar) { dismiss() }
        .task(id: session.user?.id) {
            model.setUser(session.user?.id)
            await model.refreshUnread()
            index = MessageKind.allCases.firstIndex(of: model.kind) ?? 0
            await model.loadIfNeeded(model.kind)
        }
        .onChange(of: index) { next in
            model.kind = MessageKind.allCases[next]
            Task { await model.loadIfNeeded(model.kind) }
        }
        .sheet(item: $replying) { entry in MessageReplySheet(entry: entry) }
    }

    private var bar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                if !SafeInsets.hasSideBack {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.backward")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .modifier(FloatingGlassCircle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("返回")
                }
                Text("消息").font(.title2.weight(.bold))
                Spacer()
                if isWide { switcher.fixedSize() }
            }
            .frame(height: 44)
            if !isWide { switcher }
        }
        .padding(.horizontal, 16)
        .padding(.trailing, sideTrailing)
        .padding(.top, barTop)
    }

    private var switcher: some View {
        TabSwitcher(titles: MessageKind.allCases.map(\.title), progress: progress) { index = $0 }
    }
}

private struct MessageList: View {
    let kind: MessageKind
    let topInset: CGFloat
    let trailingInset: CGFloat
    let onReply: (MessageEntry) -> Void
    @ObservedObject private var model = MessageCenterModel.shared

    var body: some View {
        let feed = model.feed(kind)
        RowCollection(
            items: feed.entries,
            maxWidth: 700, estimatedHeight: 110,
            topInset: topInset,
            frostedBottom: topInset,
            bottomInset: SafeInsets.tabBarClearance(phone: 90, pad: 34),
            trailingInset: trailingInset,
            footer: AnyView(footer(feed)),
            onNearEnd: { Task { await model.loadMore(kind) } },
            onRefresh: { await model.reload(kind) }
        ) { entry in
            VStack(spacing: 0) {
                MessageRow(entry: entry, onReply: onReply)
                Divider().padding(.leading, 68)
            }
        }
        .ignoresSafeArea()
    }

    @ViewBuilder private func footer(_ feed: MessageCenterModel.Feed) -> some View {
        if let error = feed.error {
            VStack(spacing: 12) {
                Text(error).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("重试") { Task { await model.reload(kind) } }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(30)
        } else if !feed.isLoaded || (feed.isLoading && feed.entries.isEmpty) {
            MessageSkeleton()
        } else if feed.entries.isEmpty {
            Text("还没有消息").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(40)
        } else if !feed.isEnd {
            MessageSkeleton(count: 2)
        }
    }
}

private struct MessageSkeleton: View {
    var count = 8
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { _ in
                HStack(alignment: .top, spacing: 12) {
                    SkeletonCircle(size: 40)
                    VStack(alignment: .leading, spacing: 6) {
                        SkeletonLine(.subheadline).padding(.trailing, 90)
                        SkeletonLine(.subheadline)
                        SkeletonLine(.caption).padding(.trailing, 160)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
        }
        .skeleton()
    }
}

private struct MessageRow: View {
    let entry: MessageEntry
    let onReply: (MessageEntry) -> Void
    @Environment(\.openUser) private var openUser
    private let open = TargetOpener()

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button { if let user = entry.users.first { openUser(user.mid) } } label: {
                CachedImage(url: entry.users.first?.face, shimmers: true).frame(width: 40, height: 40).clipShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entry.users.first?.name ?? "")

            VStack(alignment: .leading, spacing: 6) {
                // 封面只和标题、正文并排；引用框在下面占满整行。
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        (Text(entry.names).font(.subheadline.weight(.semibold))
                         + Text(" \(entry.action)").font(.subheadline).foregroundColor(.secondary))
                            .fixedSize(horizontal: false, vertical: true)
                        if !entry.content.isEmpty {
                            EmoteText(message: entry.content, emotes: entry.emotes, height: 19)
                                .font(.subheadline).lineLimit(6).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let cover = entry.cover {
                        Color.secondary.opacity(0.12).frame(width: 56, height: 56)
                            .overlay { CachedImage(url: ImageLightbox.thumbnail(cover, width: 200)) }
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .accessibilityHidden(true)
                    }
                }
                if !entry.quote.isEmpty {
                    EmoteText(message: entry.quote, emotes: entry.emotes, height: 16)
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                HStack(spacing: 16) {
                    Text(Formatters.relativeDate(Int(entry.date.timeIntervalSince1970)))
                    if entry.reply != nil {
                        Button { onReply(entry) } label: {
                            Label("回复", systemImage: "arrowshape.turn.up.left").frame(minHeight: 28).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .onTapGesture { if let target = entry.target { open(target) } }
        .accessibilityAddTraits(entry.target == nil ? [] : .isButton)
    }
}

/// 从消息里直接回复。发出去的是真实评论。
private struct MessageReplySheet: View {
    let entry: MessageEntry
    @StateObject private var draft = ComposerModel()
    @State private var message: String?

    var body: some View {
        CommentComposerSheet(replyingTo: (entry.users.first?.name ?? "", entry.content), emotes: entry.emotes,
                             draft: draft, isSubmitting: false) { content, images in
            guard let context = entry.reply else { return false }
            do {
                try await MessageCenterModel.shared.send(content, images: images, to: context)
                return true
            } catch {
                message = error.localizedDescription
                return false
            }
        }
        .presentationDetents([.height(300), .medium])
        .presentationDragIndicator(.visible)
        .alert("发送失败", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(message ?? "") }
    }
}
