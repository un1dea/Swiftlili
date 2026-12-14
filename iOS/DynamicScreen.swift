import SwiftUI
import SwiftliliKit

enum DynamicFeedFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case video = "视频"
    var id: String { rawValue }
}

@MainActor
final class MobileDynamicModel: ObservableObject {
    @Published private(set) var items: [DynamicItem] = []
    @Published var filter: DynamicFeedFilter = .all
    @Published var isLoading = false
    @Published var isLoadingMore = false
    @Published var hasMore = true
    @Published var errorMessage: String?
    @Published var toastMessage: String?
    @Published private(set) var workingIDs: Set<String> = []
    @Published private var localLikeOverrides: [String: Bool] = [:]

    private var nextOffset: String?
    private var page = 1
    private var hasLoaded = false

    var filteredItems: [DynamicItem] {
        switch filter {
        case .all: return items
        case .video:
            return items.filter {
                $0.modules.moduleDynamic.major?.archive != nil
                    || $0.orig?.modules.moduleDynamic.major?.archive != nil
            }
        }
    }

    func isLiked(_ item: DynamicItem) -> Bool {
        localLikeOverrides[item.id] ?? item.isLiked
    }

    func likeCount(_ item: DynamicItem) -> Int {
        guard let overridden = localLikeOverrides[item.id], overridden != item.isLiked else {
            return item.likeCount
        }
        return max(0, item.likeCount + (overridden ? 1 : -1))
    }

    func loadInitialIfNeeded() async {
        guard !hasLoaded else { return }
        await refresh()
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let response = try await APIClient.shared.send(DynamicFeedEndpoint(offset: nil, page: 1))
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            items = data.items
            page = 1
            nextOffset = normalizedOffset(data.offset)
            hasMore = data.hasMore && nextOffset != nil
            hasLoaded = true
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadMoreIfNeeded(current item: DynamicItem) async {
        guard !isLoading, !isLoadingMore, hasMore, let offset = nextOffset else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let nextPage = page + 1
            let response = try await APIClient.shared.send(DynamicFeedEndpoint(offset: offset, page: nextPage))
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            var known = Set(items.map(\.id))
            items.append(contentsOf: data.items.filter { known.insert($0.id).inserted })
            page = nextPage
            let freshOffset = normalizedOffset(data.offset)
            nextOffset = freshOffset
            hasMore = data.hasMore && freshOffset != nil && freshOffset != offset
        } catch {
            hasMore = false
        }
    }

    func toggleLike(_ item: DynamicItem) async {
        guard !workingIDs.contains(item.id) else { return }
        let target = !isLiked(item)
        localLikeOverrides[item.id] = target
        workingIDs.insert(item.id)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        defer { workingIDs.remove(item.id) }

        do {
            let csrf = try await AuthService.shared.authenticatedCSRFToken()
            let response = try await APIClient.shared.send(
                DynamicThumbEndpoint(dynamicID: item.id, isLike: target, csrf: csrf)
            )
            if response.code == 0 { return }
            let legacy = try? await APIClient.shared.send(
                LegacyDynamicThumbEndpoint(dynamicID: item.id, isLike: target, csrf: csrf)
            )
            if let legacy, legacy.code == 0 { return }
            localLikeOverrides.removeValue(forKey: item.id)
            toastMessage = response.message.isEmpty ? "操作失败" : response.message
        } catch {
            localLikeOverrides.removeValue(forKey: item.id)
            toastMessage = error.localizedDescription
        }
    }

    func reset() {
        items = []
        nextOffset = nil
        page = 1
        hasMore = true
        hasLoaded = false
        errorMessage = nil
        localLikeOverrides = [:]
    }

    private func normalizedOffset(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

/// 动态页：按 Apple HIG（`lists-and-tables.md` / `layout.md`）设计——
/// 顶部筛选分段控件 + 居中可读宽度卡片流 + 下拉刷新与无限滚动 + 点视频直达播放页。
struct DynamicScreen: View {
    @StateObject private var model = MobileDynamicModel()
    @EnvironmentObject private var session: SessionModel
    @Environment(\.openVideo) private var openVideo
    @Environment(\.padSidebarButtonInset) private var sidebarInset
    @Environment(\.switchSection) private var switchSection
    @State private var tabIndex = 0
    @StateObject private var tabProgress = PagerProgress()

    var body: some View {
        Group {
            if session.user == nil && !session.isRestoring {
                signedOutView
            } else {
                feedView
            }
        }
        .background(Color(.systemGroupedBackground))
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: session.user?.id) { newID in
            if newID == nil {
                model.reset()
            } else {
                Task { await model.refresh() }
            }
        }
        .alert("提示", isPresented: Binding(get: { model.toastMessage != nil }, set: { if !$0 { model.toastMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(model.toastMessage ?? "") }
    }

    private var signedOutView: some View {
        VStack(spacing: 14) {
            Image(systemName: "rectangle.stack.person.crop")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(.tertiary)
            Text("登录后查看关注动态")
                .font(.headline)
            Text("关注 UP 主的新视频与图文动态会显示在这里")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("去登录") { switchSection(.me) }
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var feedView: some View {
        let videoItems = model.items.filter {
            $0.modules.moduleDynamic.major?.archive != nil
                || $0.orig?.modules.moduleDynamic.major?.archive != nil
        }
        return ZStack(alignment: .top) {
            PagerRepresentable(
                pages: [
                    AnyView(dynamicList(items: model.items, emptyText: "暂无动态")),
                    AnyView(dynamicList(items: videoItems, emptyText: "暂无视频动态"))
                ],
                selection: $tabIndex,
                progress: tabProgress
            )
            .ignoresSafeArea()

            TopScrim(height: SafeInsets.top + 64, color: Color(.systemGroupedBackground))

            // 顶部完全无背景：液态玻璃标签胶囊直接悬浮在动态流上方（低版本自动回退毛玻璃）。
            TabSwitcher(titles: ["全部", "视频"], progress: tabProgress) { tabIndex = $0 }
                .padding(.leading, max(16, 12 + sidebarInset))
                .padding(.trailing, 16)
                .padding(.top, 8 + SafeInsets.top)
        }
        .ignoresSafeArea(edges: .top)
        .task { await model.loadInitialIfNeeded() }
    }

    private func dynamicList(items: [DynamicItem], emptyText: String) -> some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                Color.clear.frame(height: 52 + SafeInsets.top)
                if model.isLoading && model.items.isEmpty {
                    ProgressView().padding(.top, 60)
                } else if let error = model.errorMessage, model.items.isEmpty {
                    VStack(spacing: 10) {
                        Text(error).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button("重试") { Task { await model.refresh() } }.buttonStyle(.bordered)
                    }
                    .padding(.top, 60)
                } else if items.isEmpty {
                    Text(emptyText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.top, 70)
                } else {
                    ForEach(items) { item in
                        DynamicCardView(
                            item: item,
                            isLiked: model.isLiked(item),
                            likeCount: model.likeCount(item),
                            isWorking: model.workingIDs.contains(item.id),
                            onLike: { Task { await model.toggleLike(item) } },
                            onOpenVideo: openVideo
                        )
                        .onAppear {
                            if item.id == items.last?.id {
                                Task { await model.loadMoreIfNeeded(current: item) }
                            }
                        }
                    }
                    if model.isLoadingMore {
                        ProgressView().padding(20)
                    } else if !model.hasMore {
                        Text("没有更多动态了")
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                            .padding(20)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, UIDevice.current.userInterfaceIdiom == .phone ? 90 : 24)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .shieldedRefreshable { await model.refresh() }
    }
}

private struct DynamicCardView: View {
    let item: DynamicItem
    let isLiked: Bool
    let likeCount: Int
    let isWorking: Bool
    let onLike: () -> Void
    let onOpenVideo: (Video) -> Void

    private var author: DynamicItem.Modules.Author { item.modules.moduleAuthor }
    private var bodyModule: DynamicItem.Modules.Body { item.modules.moduleDynamic }

    private var textContent: String? {
        let raw = bodyModule.desc?.text ?? bodyModule.major?.opus?.summary?.text
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }

    private var imageURLs: [URL] {
        let draw = bodyModule.major?.draw?.items.map(\.src) ?? []
        let opus = bodyModule.major?.opus?.pics?.map(\.url) ?? []
        return (draw + opus).compactMap(secureURL)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 作者栏
            HStack(spacing: 10) {
                avatar(author.face, size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(author.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if !author.pubTime.isEmpty {
                        Text(author.pubTime)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }

            if let title = bodyModule.major?.opus?.title, !title.isEmpty {
                Text(title).font(.headline)
            }

            if let textContent {
                Text(textContent)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let archive = bodyModule.major?.archive {
                archiveEmbed(archive, ownerName: author.name, ownerID: author.mid)
            }

            if !imageURLs.isEmpty {
                imageGrid(imageURLs)
            }

            if let orig = item.orig {
                originalEmbed(orig)
            }

            // 底部互动栏
            HStack(spacing: 24) {
                Button(action: onLike) {
                    Label(
                        likeCount > 0 ? Formatters.count(likeCount) : "赞",
                        systemImage: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup"
                    )
                    .font(.caption)
                    .foregroundStyle(isLiked ? Color("AccentColor") : .secondary)
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isWorking)

                Label(
                    item.commentCount > 0 ? Formatters.count(item.commentCount) : "评论",
                    systemImage: "bubble.right"
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                Label(
                    item.forwardCount > 0 ? Formatters.count(item.forwardCount) : "转发",
                    systemImage: "arrowshape.turn.up.right"
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                Spacer()
            }
            .padding(.top, 2)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func archiveEmbed(_ archive: DynamicItem.Modules.Body.Major.Archive, ownerName: String, ownerID: Int64) -> some View {
        let video = Video(
            id: archive.bvid,
            title: archive.title,
            creator: ownerName,
            views: "\(archive.stat.play)播放",
            published: "",
            duration: archive.durationText,
            thumbnailURL: secureURL(archive.cover),
            ownerID: ownerID
        )
        return Button { onOpenVideo(video) } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottomTrailing) {
                    Color.secondary.opacity(0.14)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .overlay { CachedImage(url: secureURL(archive.cover)) }
                        .clipped()
                    if !archive.durationText.isEmpty {
                        Text(archive.durationText)
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .padding(6)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                Text(archive.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text("\(archive.stat.play)播放 · \(archive.stat.danmaku)弹幕")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func imageGrid(_ urls: [URL]) -> some View {
        let cols = urls.count == 1
            ? [GridItem(.flexible())]
            : Array(repeating: GridItem(.flexible(), spacing: 6), count: urls.count == 2 || urls.count == 4 ? 2 : 3)
        return LazyVGrid(columns: cols, spacing: 6) {
            ForEach(Array(urls.prefix(9).enumerated()), id: \.offset) { offset, url in
                Color.secondary.opacity(0.12)
                    .aspectRatio(urls.count == 1 ? 16 / 9 : 1, contentMode: .fit)
                    .overlay { CachedImage(url: url) }
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                    .onTapGesture { ImageLightbox.present(urls: Array(urls.prefix(9)), index: offset) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("查看大图")
            }
        }
    }

    private func originalEmbed(_ orig: DynamicItem.Original) -> some View {
        let origAuthor = orig.modules.moduleAuthor
        let origBody = orig.modules.moduleDynamic
        let origText = (origBody.desc?.text ?? origBody.major?.opus?.summary?.text)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let origPics = ((origBody.major?.draw?.items.map(\.src) ?? [])
                        + (origBody.major?.opus?.pics?.map(\.url) ?? [])).compactMap(secureURL)
        return VStack(alignment: .leading, spacing: 8) {
            Text("@\(origAuthor.name)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color("AccentColor"))
            if let origText, !origText.isEmpty {
                Text(origText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            }
            if let archive = origBody.major?.archive {
                archiveEmbed(archive, ownerName: origAuthor.name, ownerID: origAuthor.mid)
            } else if !origPics.isEmpty {
                imageGrid(origPics)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func secureURL(_ raw: String) -> URL? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("//") { return URL(string: "https:\(s)") }
        return URL(string: s.replacingOccurrences(of: "http://", with: "https://"))
    }
}
