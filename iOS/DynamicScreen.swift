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
    @Published private var localForwardAdds: [String: Int] = [:]

    private var nextOffset: String?
    private var page = 1
    private var hasLoaded = false
    /// 非 nil：只看这位 UP 主自己发的动态（关注页里选了某位 UP 主）；nil：我关注的所有人的动态流。
    let hostMid: Int64?

    init(hostMid: Int64? = nil) { self.hostMid = hostMid }

    private func fetch(offset: String?, page: Int) async throws -> BiliEnvelope<DynamicPayload> {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-debugFollowingMid") { return try await Self.debugPage(page) }
        #endif
        if let hostMid { return try await APIClient.shared.send(SpaceDynamicEndpoint(mid: hostMid, offset: offset)) }
        return try await APIClient.shared.send(DynamicFeedEndpoint(offset: offset, page: page))
    }

    #if DEBUG
    /// 调试：动态接口必须登录，用假数据看版面和翻页（3 页，每页 12 条，文字 / 图片 / 视频混排）。
    private static func debugPage(_ page: Int) async throws -> BiliEnvelope<DynamicPayload> {
        try? await Task.sleep(for: .seconds(0.6))
        let cover = "https://i0.hdslb.com/bfs/archive/be27fd62c99036dce67efface486fb0a88ffed06.jpg"
        let items = (0..<12).map { n -> String in
            let id = page * 100 + n
            let text = String(repeating: "第 \(page) 页第 \(n) 条，用来看不同长度的文字。", count: n % 4 + 1)
            let major: String
            switch n % 3 {
            case 0: major = "{\"type\":\"MAJOR_TYPE_ARCHIVE\",\"archive\":{\"bvid\":\"BV1Eb411u7Fw\",\"title\":\"测试视频 \(id)\",\"cover\":\"\(cover)\",\"desc\":\"\",\"duration_text\":\"12:34\",\"stat\":{\"play\":\"1万\",\"danmaku\":\"20\"}}}"
            case 1: major = "{\"type\":\"MAJOR_TYPE_DRAW\",\"draw\":{\"items\":[" + Array(repeating: "{\"src\":\"\(cover)\"}", count: n % 9 + 1).joined(separator: ",") + "]}}"
            default: major = "null"
            }
            return "{\"id_str\":\"\(id)\",\"type\":\"DYNAMIC_TYPE_WORD\",\"modules\":{\"module_author\":{\"mid\":2,\"name\":\"测试UP\",\"face\":\"\",\"pub_time\":\"\(n) 小时前\"},\"module_dynamic\":{\"desc\":{\"text\":\"\(text)\"},\"major\":\(major)},\"module_stat\":{\"like\":{\"count\":\(id)},\"comment\":{\"count\":3},\"forward\":{\"count\":1}}}}"
        }.joined(separator: ",")
        let json = "{\"code\":0,\"message\":\"\",\"data\":{\"items\":[\(items)],\"has_more\":\(page < 3),\"offset\":\"\(page)\"}}"
        return try JSONDecoder().decode(BiliEnvelope<DynamicPayload>.self, from: Data(json.utf8))
    }
    #endif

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

    func forwardCount(_ item: DynamicItem) -> Int {
        item.forwardCount + (localForwardAdds[item.id] ?? 0)
    }

    /// 转发一条动态（可附一句话）。成功返回 true。
    func repost(_ item: DynamicItem, content: ComposedContent) async -> Bool {
        do {
            let csrf = try await AuthService.shared.authenticatedCSRFToken()
            let response = try await APIClient.shared.send(
                DynamicRepostEndpoint(dynamicID: item.id, content: content, csrf: csrf)
            )
            guard response.code == 0 else {
                toastMessage = response.message.isEmpty ? "转发失败（\(response.code)）" : response.message
                return false
            }
            localForwardAdds[item.id, default: 0] += 1
            toastMessage = "已转发"
            return true
        } catch {
            toastMessage = error.localizedDescription
            return false
        }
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
            let response = try await fetch(offset: nil, page: 1)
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
            let response = try await fetch(offset: offset, page: nextPage)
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
        localForwardAdds = [:]
    }

    private func normalizedOffset(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

/// 动态页：按 Apple HIG（`lists-and-tables.md` / `layout.md`）设计——
/// 顶部筛选分段控件 + 居中可读宽度卡片流 + 下拉刷新与无限滚动 + 点视频直达播放页。
struct DynamicScreen: View {
    @StateObject private var model: MobileDynamicModel
    /// 嵌在「关注」页右栏 / 下半部分时：上方已有 UP 主条和页头，这里不画自己的标题、渐变和顶部留白。
    /// 值 = 内容要让出的顶部高度。nil = 独占整页（原来的动态页）。
    private let embeddedTop: CGFloat?

    /// 嵌入时外层给的顶部背景：要垫在筛选条下面、动态流上面，只能画在这一层。
    private let frostedBottom: CGFloat?
    init(hostMid: Int64? = nil, embeddedTop: CGFloat? = nil, frostedBottom: CGFloat? = nil) {
        self.frostedBottom = frostedBottom
        _model = StateObject(wrappedValue: MobileDynamicModel(hostMid: hostMid))
        self.embeddedTop = embeddedTop
    }
    @EnvironmentObject private var session: SessionModel
    @Environment(\.openVideo) private var openVideo
    @Environment(\.switchSection) private var switchSection
    @State private var tabIndex = 0
    @State private var commentItem: DynamicItem?
    @State private var repostItem: DynamicItem?
    @State private var isComposing = false
    @StateObject private var tabProgress = PagerProgress()

    var body: some View {
        Group {
            if session.user == nil && !session.isRestoring {
                signedOutView
            } else {
                feedView
            }
        }
        // 导航栏显不显示由外层页面（关注、我的）决定，这里不要设置。
        .background(Color(.systemBackground))
        .onChange(of: session.user?.id) { newID in
            if newID == nil {
                model.reset()
            } else {
                Task { await model.refresh() }
            }
        }
        .sheet(isPresented: $isComposing) {
            if let uid = session.user?.id {
                DynamicComposeSheet(model: DynamicDraft.model(for: uid)) {
                    // 刚发的动态过一会儿才进列表。
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        await model.refresh()
                    }
                }
            }
        }
        .sheet(item: $commentItem) { item in
            DynamicCommentsSheet(item: item, currentUserID: session.user?.id)
        }
        .sheet(item: $repostItem) { item in
            DynamicRepostSheet(item: item) { content in await model.repost(item, content: content) }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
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
                pages: model.hostMid != nil
                    ? [AnyView(dynamicList(items: model.items, videosOnly: false, emptyText: "TA 还没有发过动态"))]
                    : [
                        AnyView(dynamicList(items: model.items, videosOnly: false, emptyText: "暂无动态")),
                        AnyView(dynamicList(items: videoItems, videosOnly: true, emptyText: "暂无视频动态"))
                    ],
                selection: $tabIndex,
                progress: tabProgress
            )
            // iPad：列表铺到屏幕右边缘（滚动条贴边），内容由 `RowCollection` 让开标签栏。
            .ignoresSafeArea(edges: isPad ? [.vertical, .trailing] : .vertical)

            if let embeddedTop {
                // 嵌入：只有「全部 / 视频」筛选条（某位 UP 主自己的动态不分类），紧贴在上方页头下面。
                if model.hostMid == nil {
                    TabSwitcher(titles: ["全部", "视频"], progress: tabProgress) { tabIndex = $0 }
                        // iPad 竖屏的右栏不到 500 宽，也按文字宽度。
                        .fixedSize(horizontal: isPad, vertical: false)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, 14)
                        .padding(.top, embeddedTop + 8)   // 与选中 UP 主时头像条下的 8pt 间距一致
                }
            } else {
            if UIDevice.current.userInterfaceIdiom == .pad {
                // iPad（HIG `toolbars.md` / `designing-for-ipados.md`）：与其它页面的顶栏同一条水平中线的工具栏式一行——
                // 左标题「动态」，右侧分段筛选；不再用整行铺满的标签条。
                let barTop = SafeInsets.barTop(height: TabSwitcherView.height)
                ZStack(alignment: .top) {
                    Text("动态")
                        .font(.title2.weight(.bold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 16)
                        .frame(height: TabSwitcherView.height)
                    TabSwitcher(titles: ["全部", "视频"], progress: tabProgress) { tabIndex = $0 }
                        .fixedSize()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.trailing, 16)
                }
                .padding(.top, barTop)
            } else {
                // 顶部完全无背景：液态玻璃标签胶囊直接悬浮在动态流上方（低版本自动回退毛玻璃）。
                TabSwitcher(titles: ["全部", "视频"], progress: tabProgress) { tabIndex = $0 }
                    .padding(.leading, 14)
                    .padding(.trailing, 14)
                    .padding(.top, SafeInsets.barTop(height: TabSwitcherView.height))
            }
            }
        }
        .ignoresSafeArea(edges: .top)
        .composeControl(isEnabled: model.hostMid == nil && session.user != nil) { isComposing = true }
        .task { await model.loadInitialIfNeeded() }
        .onSectionChange { if $0 { Task { await model.loadInitialIfNeeded() } } }
    }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private func requireLogin(_ action: () -> Void) {
        if session.user == nil { model.toastMessage = "请先登录" } else { action() }
    }

    private func dynamicList(items: [DynamicItem], videosOnly: Bool, emptyText: String) -> some View {
        // 无卡片的连续列表（`lists-and-tables.md`）：行自带边距，之间用分隔线。
        RowCollection(
            items: items,
            key: { [AnyHashable(model.isLiked($0)), AnyHashable(model.likeCount($0)), AnyHashable(model.workingIDs.contains($0.id)),
                    AnyHashable(model.forwardCount($0)), AnyHashable($0.modules.moduleAuthor.pubTime), AnyHashable(session.user?.id)] },
            maxWidth: isPad ? 760 : 680,
            estimatedHeight: videosOnly ? 120 : 320,
            topInset: embeddedTop.map { $0 + (model.hostMid == nil ? TabSwitcherView.height + 16 : 0) } ?? 42 + SafeInsets.top,
            frostedBottom: frostedBottom,
            bottomInset: SafeInsets.tabBarClearance(phone: 90, pad: 24),
            footer: footer(isEmpty: items.isEmpty, videosOnly: videosOnly, emptyText: emptyText),
            onNearEnd: { if let last = model.items.last { Task { await model.loadMoreIfNeeded(current: last) } } },
            onRefresh: { await model.refresh() }
        ) { item in
            VStack(spacing: 0) {
                if videosOnly {
                    DynamicVideoRow(
                        item: item,
                        isLiked: model.isLiked(item),
                        onLike: { Task { await model.toggleLike(item) } },
                        onComment: { requireLogin { commentItem = item } },
                        onForward: { requireLogin { repostItem = item } },
                        onOpenVideo: openVideo
                    )
                } else {
                    DynamicCardView(
                        item: item,
                        isLiked: model.isLiked(item),
                        likeCount: model.likeCount(item),
                        isWorking: model.workingIDs.contains(item.id),
                        forwardCount: model.forwardCount(item),
                        onLike: { Task { await model.toggleLike(item) } },
                        onComment: { requireLogin { commentItem = item } },
                        onForward: { requireLogin { repostItem = item } },
                        onOpenVideo: openVideo
                    )
                }
                Divider().padding(.leading, 16)
            }
            .id(item.id)
        }
    }

    private func footer(isEmpty: Bool, videosOnly: Bool, emptyText: String) -> AnyView {
        if model.isLoading && model.items.isEmpty { return AnyView(DynamicSkeleton(videosOnly: videosOnly)) }
        if let error = model.errorMessage, model.items.isEmpty {
            return AnyView(VStack(spacing: 10) {
                Text(error).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("重试") { Task { await model.refresh() } }.buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity).padding(.top, 60))
        }
        if isEmpty { return AnyView(Text(emptyText).font(.callout).foregroundStyle(.secondary).padding(.top, 70)) }
        if model.isLoadingMore { return AnyView(DynamicSkeleton(videosOnly: videosOnly, count: 1)) }
        if !model.hasMore { return AnyView(Text("没有更多动态了").font(.footnote).foregroundStyle(.tertiary).padding(20)) }
        return AnyView(EmptyView())
    }
}

private struct DynamicCardView: View {
    let item: DynamicItem
    let isLiked: Bool
    let likeCount: Int
    let isWorking: Bool
    let forwardCount: Int
    let onLike: () -> Void
    let onComment: () -> Void
    let onForward: () -> Void
    let onOpenVideo: (Video) -> Void

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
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
                avatar(author.face, size: isPad ? 44 : 38).opensUserPage(author.mid)
                VStack(alignment: .leading, spacing: 2) {
                    Text(author.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .opensUserPage(author.mid)
                    if !author.pubTime.isEmpty || item.type == "DYNAMIC_TYPE_LIVE_RCMD" {
                        Text(author.pubTime.isEmpty ? "直播了" : author.pubTime)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 10) {
                if let title = bodyModule.major?.opus?.title, !title.isEmpty {
                    Text(title).font(.headline)
                }

                if let textContent {
                    EmoteText(message: textContent, emotes: (bodyModule.desc ?? bodyModule.major?.opus?.summary)?.emotes ?? [:])
                        .font(isPad ? .body : .subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // 专栏只给了标题和开头，点进去看全文。
                if item.type == "DYNAMIC_TYPE_ARTICLE" { readMore }
            }
            .modifier(OpensArticle(ref: item.type == "DYNAMIC_TYPE_ARTICLE" ? .opus(item.id) : nil))

            if let archive = bodyModule.major?.archive {
                archiveEmbed(archive, ownerName: author.name, ownerID: author.mid)
            } else {
                liveAttachment(bodyModule.major, ownerName: author.name, ownerID: author.mid)
            }

            if !imageURLs.isEmpty {
                imageGrid(imageURLs, sourceID: "dynamic-\(item.id)")
            }

            if let additional = bodyModule.additional, !additional.goods.isEmpty {
                goodsCard(additional)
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

                Button(action: onComment) {
                    Label(
                        item.commentCount > 0 ? Formatters.count(item.commentCount) : "评论",
                        systemImage: "bubble.right"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button(action: onForward) {
                    Label(
                        forwardCount > 0 ? Formatters.count(forwardCount) : "转发",
                        systemImage: "arrowshape.turn.up.right"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var readMore: some View {
        Text("阅读全文").font(.footnote.weight(.semibold)).foregroundStyle(Color("AccentColor"))
    }

    @ViewBuilder private func liveAttachment(_ major: DynamicItem.Modules.Body.Major?, ownerName: String, ownerID: Int64) -> some View {
        if let live = major?.live ?? major?.liveRecommendation?.live {
            liveEmbed(live, ownerName: ownerName, ownerID: ownerID)
        } else if major?.type == "MAJOR_TYPE_LIVE" || major?.type == "MAJOR_TYPE_LIVE_RCMD" {
            Text("直播信息暂不可用").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func liveEmbed(_ live: DynamicItem.Modules.Body.Major.Live, ownerName: String, ownerID: Int64) -> some View {
        let roomID = live.roomID.flatMap { $0 > 0 ? $0 : nil }
        let title = live.title.isEmpty ? "直播间" : live.title
        return Button {
            openLive(live, ownerName: ownerName, ownerID: ownerID)
        } label: {
            HStack(spacing: 10) {
                Color.secondary.opacity(0.12)
                    .frame(width: isPad ? 192 : 120, height: isPad ? 108 : 68)
                    .overlay { CachedImage(url: secureURL(live.cover).map { ImageLightbox.thumbnail($0, width: 480) }, showsStatus: true) }
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        .lineLimit(2).multilineTextAlignment(.leading)
                    Text(live.status == 0 ? "直播已结束" : "直播")
                        .font(.caption.weight(.medium)).foregroundStyle(Color("AccentColor"))
                    let detail = [live.area, live.viewers].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(roomID == nil)
        .accessibilityLabel("直播：\(title)")
        .accessibilityHint(roomID == nil ? "直播间信息不可用" : "打开直播间")
    }

    private func openLive(_ live: DynamicItem.Modules.Body.Major.Live, ownerName: String, ownerID: Int64) {
        guard let roomID = live.roomID, roomID > 0 else { return }
        var video = Video(id: "live:\(roomID)", title: live.title, creator: ownerName,
                          views: live.viewers, published: "", duration: "",
                          thumbnailURL: secureURL(live.cover), ownerID: ownerID)
        video.liveRoomID = roomID
        onOpenVideo(video)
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
        let cover = CoverImage(url: secureURL(archive.cover), radius: 10, showsStatus: true, scrimHeight: archive.durationText.isEmpty ? 0 : 52) {
            CoverDuration(text: archive.durationText)
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        let info = VStack(alignment: .leading, spacing: 8) {
            Text(archive.title)
                .font(isPad ? .headline : .subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text("\(archive.stat.play)播放 · \(archive.stat.danmaku)弹幕")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        return Button { onOpenVideo(video) } label: {
            Group {
                if isPad {
                    // iPad：封面在左、标题与数据在右，横向利用宽度，卡片不再被一张超大封面撑高。
                    HStack(alignment: .top, spacing: 14) {
                        cover.frame(width: 300)
                        info.frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) { cover; info }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func imageGrid(_ urls: [URL], sourceID: String) -> some View {
        let cols = urls.count == 1
            ? [GridItem(.flexible())]
            : Array(repeating: GridItem(.flexible(), spacing: 6), count: urls.count == 2 || urls.count == 4 ? 2 : 3)
        return LazyVGrid(columns: cols, spacing: 6) {
            ForEach(Array(urls.prefix(9).enumerated()), id: \.offset) { offset, url in
                Color.secondary.opacity(0.12)
                    .aspectRatio(urls.count == 1 ? 16 / 9 : 1, contentMode: .fit)
                    .overlay { CachedImage(url: ImageLightbox.thumbnail(url, width: urls.count == 1 ? 1080 : 720), showsStatus: true) }
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                    .lightboxSource(sourceID, index: offset)
                    .onTapGesture { ImageLightbox.present(urls: Array(urls.prefix(9)), index: offset, sourceID: sourceID) }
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
        let origArticle = orig.type == "DYNAMIC_TYPE_ARTICLE" ? orig.id.map { ArticleRef.opus($0) } : nil
        return VStack(alignment: .leading, spacing: 8) {
            Text("@\(origAuthor.name)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color("AccentColor"))
            VStack(alignment: .leading, spacing: 8) {
                if origArticle != nil, let title = origBody.major?.opus?.title, !title.isEmpty {
                    Text(title).font(.subheadline.weight(.semibold))
                }
                if let origText, !origText.isEmpty {
                    EmoteText(message: origText, emotes: (origBody.desc ?? origBody.major?.opus?.summary)?.emotes ?? [:], height: 17)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                }
                if origArticle != nil { readMore }
            }
            .modifier(OpensArticle(ref: origArticle))
            if let archive = origBody.major?.archive {
                archiveEmbed(archive, ownerName: origAuthor.name, ownerID: origAuthor.mid)
            } else {
                liveAttachment(origBody.major, ownerName: origAuthor.name, ownerID: origAuthor.mid)
                if !origPics.isEmpty { imageGrid(origPics, sourceID: "dynamic-\(item.id)-orig") }
            }
            if let additional = origBody.additional, !additional.goods.isEmpty {
                goodsCard(additional)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// UP 主推荐的商品：点整行用系统打开链接（装了对应 App 会直接跳过去，否则走浏览器）。
    private func goodsCard(_ additional: DynamicItem.Modules.Body.Additional) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(additional.headText.isEmpty ? "UP主的推荐" : additional.headText, systemImage: "bag")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(additional.goods) { goods in
                if let url = secureURL(goods.jumpURL), url.scheme == "https" {
                    Link(destination: url) {
                        HStack(spacing: 12) {
                            Color.secondary.opacity(0.12)
                                .frame(width: 64, height: 64)
                                .overlay { CachedImage(url: secureURL(goods.cover).map { ImageLightbox.thumbnail($0, width: 240) }) }
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading, spacing: 6) {
                                Text(goods.name)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                if !goods.price.isEmpty {
                                    Text("\(goods.price) 起")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color("AccentColor"))
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.up.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("打开商品页面")
                }
            }
        }
    }

    private func secureURL(_ raw: String) -> URL? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("//") { return URL(string: "https:\(s)") }
        return URL(string: s.replacingOccurrences(of: "http://", with: "https://"))
    }
}


/// 「视频」标签的一行：缩略图 + 标题 + UP 主与时间 + 数据。整行点开播放；点赞 / 评论 / 转发长按呼出。
private struct DynamicVideoRow: View {
    let item: DynamicItem
    let isLiked: Bool
    let onLike: () -> Void
    let onComment: () -> Void
    let onForward: () -> Void
    let onOpenVideo: (Video) -> Void

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
        let own = item.modules.moduleDynamic.major?.archive
        if let archive = own ?? item.orig?.modules.moduleDynamic.major?.archive {
            let author = item.modules.moduleAuthor
            // 转发的视频：UP 主是原作者，另起一行标出谁转发的。
            let owner = own != nil ? author : (item.orig?.modules.moduleAuthor ?? author)
            let cover = secureURL(archive.cover)
            let video = Video(id: archive.bvid, title: archive.title, creator: owner.name, views: "\(archive.stat.play)播放",
                              published: "", duration: archive.durationText, thumbnailURL: cover, ownerID: owner.mid)
            Button { onOpenVideo(video) } label: {
                HStack(alignment: .top, spacing: 12) {
                    CoverImage(url: cover.map { ImageLightbox.thumbnail($0, width: 480) }, radius: 8,
                               scrimHeight: archive.durationText.isEmpty ? 0 : 44) { CoverDuration(text: archive.durationText) }
                        .frame(width: isPad ? 224 : 148, height: isPad ? 126 : 83)
                    VStack(alignment: .leading, spacing: 4) {
                        if own == nil {
                            Label("\(author.name) 转发", systemImage: "arrowshape.turn.up.right")
                                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Text(archive.title)
                            .font(isPad ? .headline : .subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text([owner.name, author.pubTime].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Text("\(archive.stat.play)播放 · \(archive.stat.danmaku)弹幕")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button(action: onLike) { Label(isLiked ? "取消点赞" : "点赞", systemImage: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup") }
                Button(action: onComment) { Label("评论", systemImage: "bubble.right") }
                Button(action: onForward) { Label("转发", systemImage: "arrowshape.turn.up.right") }
            }
        }
    }

    private func secureURL(_ raw: String) -> URL? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("//") { return URL(string: "https:\(s)") }
        return URL(string: s.replacingOccurrences(of: "http://", with: "https://"))
    }
}

/// 动态评论面板：复用视频评论列表（`CommentsList`），评论对象换成动态。
private struct DynamicCommentsSheet: View {
    let item: DynamicItem
    let currentUserID: Int64?
    @StateObject private var model = MobileCommentsModel()
    @Environment(\.dismiss) private var dismiss
    @State private var subject: CommentSubject?
    @State private var isResolving = false

    var body: some View {
        NavigationStack {
            Group {
                if subject != nil || isResolving {
                    CommentsList(model: model, subject: subject, currentUserID: currentUserID, bottomInset: 34).ignoresSafeArea(edges: .bottom)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "text.bubble").font(.largeTitle).foregroundStyle(.tertiary)
                        Text(item.isForwardType ? "这是一条转发动态，评论在被转发的原动态下" : "这条动态没有评论区")
                            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .padding(32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("评论")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDragIndicator(.visible)
        .task { await resolve() }
    }

    /// feed 条目不一定带评论对象：拿不到时拉一次详情（与 macOS 同一做法）。
    private func resolve() async {
        if let s = item.commentSubject, !item.isForwardType || item.basic != nil { subject = s; return }
        isResolving = true
        defer { isResolving = false }
        if let response = try? await APIClient.shared.send(DynamicDetailEndpoint(dynamicID: item.id)),
           response.code == 0, let detail = response.data?.item {
            subject = detail.commentSubject
        }
    }
}

/// 转发面板：附一句话 + 被转发动态的摘要。
private struct DynamicRepostSheet: View {
    let item: DynamicItem
    let onSubmit: (ComposedContent) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = ComposerModel()
    @StateObject private var editor = ComposerEditorController()

    private var summary: String {
        let body = item.modules.moduleDynamic
        let raw = body.desc?.text ?? body.major?.archive?.title ?? body.major?.live?.title
            ?? body.major?.liveRecommendation?.live?.title ?? body.major?.opus?.summary?.text ?? ""
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var summaryEmotes: [String: Comment.Content.Emote] {
        let body = item.modules.moduleDynamic
        return (body.desc ?? body.major?.opus?.summary)?.emotes ?? [:]
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                RichComposer(model: model, editor: editor, kind: .repost, placeholder: "说点什么…（可留空）",
                             lines: 3...6) { EmptyView() }
                    .padding(12)
                    .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    Text("@\(item.modules.moduleAuthor.name)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color("AccentColor"))
                    if !summary.isEmpty {
                        EmoteText(message: summary, emotes: summaryEmotes, height: 17).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                Spacer(minLength: 0)
            }
            .sheetContentMargins()
            .padding(.vertical, 16)
            .fixedSheetBackground()
            .navigationTitle("转发动态")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        let content = model.content
                        model.isSubmitting = true
                        Task {
                            let ok = await onSubmit(content)
                            model.isSubmitting = false
                            if ok { UINotificationFeedbackGenerator().notificationOccurred(.success); dismiss() }
                        }
                    } label: {
                        if model.isSubmitting { ProgressView().controlSize(.small) } else { Text("转发").fontWeight(.semibold) }
                    }
                    .disabled(!model.canSubmit(.repost))
                }
            }
            .onAppear { editor.focus() }
        }
    }
}

/// 没发出去的动态：关掉弹层再打开还在，发布成功或换账号后清空。
@MainActor
private enum DynamicDraft {
    private static var owner: Int64?
    private static var model = ComposerModel()

    static func model(for uid: Int64) -> ComposerModel {
        if owner != uid { owner = uid; model = ComposerModel() }
        return model
    }
}

/// 发动态。
private struct DynamicComposeSheet: View {
    @ObservedObject var model: ComposerModel
    let onPublished: () -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var editor = ComposerEditorController()
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    RichComposer(model: model, editor: editor, kind: .dynamic, placeholder: "有什么想和大家分享的？",
                                 lines: 6...12) { EmptyView() }
                        .padding(12)
                        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.circle")
                            .font(.footnote).foregroundStyle(.red)
                    }
                }
                .sheetContentMargins()
                .padding(.vertical, 16)
            }
            .navigationTitle("发动态")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(model.isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: publish) {
                        if model.isSubmitting { ProgressView().controlSize(.small) } else { Text("发布").fontWeight(.semibold) }
                    }
                    .disabled(!model.canSubmit(.dynamic))
                }
            }
            .onAppear { editor.focus() }
        }
        .interactiveDismissDisabled(model.isSubmitting)
    }

    private func publish() {
        guard model.canSubmit(.dynamic) else { return }
        let content = model.content, images = model.images
        model.isSubmitting = true
        errorMessage = nil
        Task {
            do {
                try await ComposeService.publishDynamic(content, images: images)
                model.isSubmitting = false
                model.reset()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onPublished()
                dismiss()
            } catch {
                model.isSubmitting = false
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// 点一下进专栏阅读页；`ref` 是 nil 就什么都不加。
private struct OpensArticle: ViewModifier {
    let ref: ArticleRef?
    @Environment(\.openArticle) private var openArticle

    func body(content: Content) -> some View {
        if let ref {
            content.contentShape(Rectangle()).onTapGesture { openArticle(ref) }
                .accessibilityAddTraits(.isButton)
        } else {
            content
        }
    }
}
