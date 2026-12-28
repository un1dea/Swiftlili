import SwiftUI
import SwiftliliKit

enum MobileSearchScope: Int, CaseIterable, Identifiable {
    case video = 0
    case bangumi = 1
    case film = 2
    case user = 3
    case live = 4
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .video: "视频"
        case .bangumi: "番剧"
        case .user: "UP 主"
        case .live: "直播间"
        case .film: "影视"
        }
    }
}

@MainActor
final class SearchModel: ObservableObject {
    @Published var videos: [Video] = []
    @Published var users: [SearchUser] = []
    @Published var suggestions: [String] = []
    @Published var history: [String] = []
    @Published var activeQuery = ""
    @Published var hasSearched = false

    @Published var isLoadingVideos = false
    @Published var isLoadingMoreVideos = false
    @Published var hasMoreVideos = true
    @Published var videoError: String?
    @Published private(set) var hasLoadedVideos = false

    @Published var isLoadingUsers = false
    @Published var isLoadingMoreUsers = false
    @Published var hasMoreUsers = true
    @Published var userError: String?
    @Published private(set) var hasLoadedUsers = false

    @Published var liveRooms: [Video] = []
    @Published var isLoadingLive = false
    @Published var isLoadingMoreLive = false
    @Published var hasMoreLive = true
    @Published var liveError: String?
    @Published private(set) var hasLoadedLive = false
    private var livePage = 0

    /// 番剧和影视（电影、电视剧、纪录片等）是同一套条目，只是搜索类型不同，各存一份。
    struct Seasons {
        var cards: [BangumiCard] = []
        var isLoading = false
        var isLoadingMore = false
        var hasMore = true
        var error: String?
        var hasLoaded = false
        var page = 0
    }
    @Published private(set) var seasons: [MobileSearchScope: Seasons] = [:]

    private var videoPage = 0
    private var userPage = 0
    private var generation = 0
    private var suggestionTask: Task<Void, Never>?
    private static let historyKey = "ios.search.history"
    private static let maxHistory = 8

    init() {
        history = Array((UserDefaults.standard.stringArray(forKey: Self.historyKey) ?? []).prefix(Self.maxHistory))
    }

    func reloadHistory() { history = Array((UserDefaults.standard.stringArray(forKey: Self.historyKey) ?? []).prefix(Self.maxHistory)) }
    func record(_ keyword: String) { recordHistory(keyword) }

    func updateSuggestions(for text: String) {
        suggestionTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            suggestions = []
            return
        }
        suggestionTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            await self?.fetchSuggestions(trimmed)
        }
    }

    private func fetchSuggestions(_ keyword: String) async {
        do {
            let response = try await APIClient.shared.send(SearchSuggestionEndpoint(keyword: keyword))
            guard !Task.isCancelled, response.code == 0 else { return }
            var seen = Set<String>()
            suggestions = (response.result?.tag ?? [])
                .map { $0.value.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
                .prefix(8)
                .map { $0 }
        } catch {
            if !Task.isCancelled { suggestions = [] }
        }
    }

    func search(_ keyword: String, initialScope: MobileSearchScope) async {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recordHistory(trimmed)
        suggestionTask?.cancel()
        suggestions = []

        generation += 1
        activeQuery = trimmed
        videos = []; users = []; liveRooms = []; seasons = [:]
        videoPage = 0; userPage = 0; livePage = 0
        hasMoreVideos = true; hasMoreUsers = true; hasMoreLive = true
        videoError = nil; userError = nil; liveError = nil
        hasLoadedVideos = false; hasLoadedUsers = false; hasLoadedLive = false
        hasSearched = true

        await ensureLoaded(scope: initialScope)
    }

    func ensureLoaded(scope: MobileSearchScope) async {
        guard hasSearched, !activeQuery.isEmpty else { return }
        switch scope {
        case .video:
            guard !hasLoadedVideos, !isLoadingVideos else { return }
            await loadVideoPage(1, generation: generation)
        case .bangumi, .film:
            guard seasons[scope]?.hasLoaded != true, seasons[scope]?.isLoading != true else { return }
            await loadSeasonPage(1, scope: scope, generation: generation)
        case .user:
            guard !hasLoadedUsers, !isLoadingUsers else { return }
            await loadUserPage(1, generation: generation)
        case .live:
            guard !hasLoadedLive, !isLoadingLive else { return }
            await loadLivePage(1, generation: generation)
        }
    }

    func retry(scope: MobileSearchScope) async {
        guard hasSearched, !activeQuery.isEmpty else { return }
        switch scope {
        case .video:
            videoError = nil
            await loadVideoPage(1, generation: generation)
        case .bangumi, .film:
            seasons[scope]?.error = nil
            await loadSeasonPage(1, scope: scope, generation: generation)
        case .user:
            userError = nil
            await loadUserPage(1, generation: generation)
        case .live:
            liveError = nil
            await loadLivePage(1, generation: generation)
        }
    }

    func loadMoreSeasonsIfNeeded(_ scope: MobileSearchScope) async {
        let state = seasons[scope] ?? Seasons()
        guard hasSearched, state.hasMore, !state.isLoading, !state.isLoadingMore, !activeQuery.isEmpty else { return }
        await loadSeasonPage(state.page + 1, scope: scope, generation: generation)
    }

    func loadMoreLiveIfNeeded() async {
        guard hasSearched, hasMoreLive, !isLoadingLive, !isLoadingMoreLive, !activeQuery.isEmpty else { return }
        await loadLivePage(livePage + 1, generation: generation)
    }

    func loadMoreVideosIfNeeded() async {
        guard hasSearched, hasMoreVideos, !isLoadingVideos, !isLoadingMoreVideos, !activeQuery.isEmpty else { return }
        await loadVideoPage(videoPage + 1, generation: generation)
    }

    func loadMoreUsersIfNeeded() async {
        guard hasSearched, hasMoreUsers, !isLoadingUsers, !isLoadingMoreUsers, !activeQuery.isEmpty else { return }
        await loadUserPage(userPage + 1, generation: generation)
    }

    func clearSearch() {
        generation += 1
        suggestionTask?.cancel()
        suggestions = []
        activeQuery = ""
        videos = []; users = []; liveRooms = []; seasons = [:]
        videoPage = 0; userPage = 0; livePage = 0
        hasMoreVideos = true; hasMoreUsers = true; hasMoreLive = true
        videoError = nil; userError = nil; liveError = nil
        hasLoadedVideos = false; hasLoadedUsers = false; hasLoadedLive = false
        hasSearched = false
        isLoadingVideos = false; isLoadingMoreVideos = false
        isLoadingUsers = false; isLoadingMoreUsers = false
        isLoadingLive = false; isLoadingMoreLive = false
    }

    func removeHistory(_ item: String) {
        history.removeAll { $0 == item }
        UserDefaults.standard.set(history, forKey: Self.historyKey)
    }

    func clearHistory() {
        history = []
        UserDefaults.standard.removeObject(forKey: Self.historyKey)
    }

    private func recordHistory(_ keyword: String) {
        var next = history.filter { $0 != keyword }
        next.insert(keyword, at: 0)
        if next.count > Self.maxHistory { next = Array(next.prefix(Self.maxHistory)) }
        history = next
        UserDefaults.standard.set(next, forKey: Self.historyKey)
    }

    private func loadVideoPage(_ targetPage: Int, generation reqGen: Int) async {
        if targetPage == 1 { isLoadingVideos = true } else { isLoadingMoreVideos = true }
        defer {
            if reqGen == generation {
                isLoadingVideos = false
                isLoadingMoreVideos = false
            }
        }
        do {
            let response = try await APIClient.shared.send(SearchEndpoint(keyword: activeQuery, page: targetPage))
            guard reqGen == generation else { return }
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            var known = Set(videos.map(\.id))
            // 同一页里也可能有重复的稿件（ForEach 遇到重复 id 会把格子画乱），所以边过滤边登记。
            let fresh = data.videos.map(Video.init).filter { known.insert($0.id).inserted }
            videos.append(contentsOf: fresh)
            videoPage = targetPage
            hasLoadedVideos = true
            hasMoreVideos = !data.videos.isEmpty && !fresh.isEmpty
        } catch is CancellationError {
        } catch {
            guard reqGen == generation else { return }
            if targetPage == 1 { videoError = error.localizedDescription }
            hasMoreVideos = false
        }
    }

    private func loadSeasonPage(_ targetPage: Int, scope: MobileSearchScope, generation reqGen: Int) async {
        var state = seasons[scope] ?? Seasons()
        if targetPage == 1 { state.isLoading = true } else { state.isLoadingMore = true }
        seasons[scope] = state
        defer {
            if reqGen == generation { seasons[scope]?.isLoading = false; seasons[scope]?.isLoadingMore = false }
        }
        do {
            let signedItems = try await WBISigner.shared.sign([
                "search_type": scope == .film ? "media_ft" : "media_bangumi", "keyword": activeQuery, "page": String(targetPage),
                "platform": "pc", "highlight": "1", "web_location": "1430654"
            ])
            let response = try await APIClient.shared.send(BangumiSearchEndpoint(signedItems: signedItems))
            guard reqGen == generation else { return }
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            var known = Set((seasons[scope]?.cards ?? []).map(\.id))
            let fresh = data.cards.filter { known.insert($0.id).inserted }
            seasons[scope]?.cards.append(contentsOf: fresh)
            seasons[scope]?.page = targetPage
            seasons[scope]?.hasLoaded = true
            seasons[scope]?.hasMore = !data.cards.isEmpty && !fresh.isEmpty
        } catch is CancellationError {
        } catch {
            guard reqGen == generation else { return }
            if targetPage == 1 { seasons[scope]?.error = error.localizedDescription }
            seasons[scope]?.hasMore = false
        }
    }

    private func loadLivePage(_ targetPage: Int, generation reqGen: Int) async {
        if targetPage == 1 { isLoadingLive = true } else { isLoadingMoreLive = true }
        defer {
            if reqGen == generation { isLoadingLive = false; isLoadingMoreLive = false }
        }
        do {
            let signedItems = try await WBISigner.shared.sign([
                "search_type": "live_room", "keyword": activeQuery, "page": String(targetPage),
                "order": "online", "platform": "pc", "highlight": "1", "web_location": "1430654"
            ])
            let response = try await APIClient.shared.send(LiveSearchEndpoint(signedItems: signedItems))
            guard reqGen == generation else { return }
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            var known = Set(liveRooms.map(\.id))
            let fresh = data.rooms.map(Self.liveCard).filter { known.insert($0.id).inserted }
            liveRooms.append(contentsOf: fresh)
            livePage = targetPage
            hasLoadedLive = true
            hasMoreLive = !data.rooms.isEmpty && !fresh.isEmpty
        } catch is CancellationError {
        } catch {
            guard reqGen == generation else { return }
            if targetPage == 1 { liveError = error.localizedDescription }
            hasMoreLive = false
        }
    }

    /// 搜索到的直播间 → 视频卡（带 `liveRoomID`，点开进直播间）。
    private static func liveCard(_ room: SearchLiveRoom) -> Video {
        let cover = (room.userCover.flatMap { $0.isEmpty ? nil : $0 } ?? room.cover).flatMap(LiveURL.secure)
        var video = Video(
            id: "live:\(room.roomid)",
            title: Formatters.plainTitle(room.title),
            creator: Formatters.plainTitle(room.uname),
            views: room.liveStatus == 1 ? "\(Formatters.count(room.online ?? 0))人气" : "未开播",
            published: Formatters.plainTitle(room.areaName ?? ""),
            duration: "直播",
            thumbnailURL: cover,
            ownerID: room.uid)
        video.liveRoomID = room.roomid
        video.liveOffline = room.liveStatus != 1
        return video
    }

    private func loadUserPage(_ targetPage: Int, generation reqGen: Int) async {
        if targetPage == 1 { isLoadingUsers = true } else { isLoadingMoreUsers = true }
        defer {
            if reqGen == generation {
                isLoadingUsers = false
                isLoadingMoreUsers = false
            }
        }
        do {
            let signedItems = try await WBISigner.shared.sign([
                "search_type": "bili_user",
                "keyword": activeQuery,
                "page": String(targetPage),
                "page_size": "36",
                "order_sort": "0",
                "user_type": "0",
                "platform": "pc",
                "highlight": "1",
                "single_column": "0",
                "from_source": "web_search",
                "source_tag": "3",
                "web_location": "1430654"
            ])
            let response = try await APIClient.shared.send(UserSearchEndpoint(signedItems: signedItems))
            guard reqGen == generation else { return }
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            var known = Set(users.map(\.id))
            let fresh = data.users.filter { known.insert($0.id).inserted }
            users.append(contentsOf: fresh)
            userPage = targetPage
            hasLoadedUsers = true
            hasMoreUsers = !data.users.isEmpty && !fresh.isEmpty
        } catch is CancellationError {
        } catch {
            guard reqGen == generation else { return }
            if targetPage == 1 { userError = error.localizedDescription }
            hasMoreUsers = false
        }
    }
}

/// 搜索页：按 Apple HIG（`searching.md` / `search-fields.md` / `liquid-glass.md`）设计——
/// 顶部无通栏背景，液态玻璃搜索框与分类切换器直接悬浮在内容上方，支持跟手左右滑动切换「视频 / UP 主」。
struct SearchScreen: View {
    /// 从首页带进来的搜索词：进入后直接搜索，不再弹键盘。
    var initialQuery = ""
    @StateObject private var model = SearchModel()
    @Environment(\.openVideo) private var openVideo
    @Environment(\.openBangumi) private var openBangumi
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var text = ""
    @State private var scopeIndex = 0
    @ObservedObject private var padLayout = PadLayout.shared
    @State private var startedInitialQuery = false
    @State private var sideBar = SafeInsets.hasSideStatusBar
    @StateObject private var scopeProgress = PagerProgress()
    @State private var plainOffset = ScrollOffset()
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    private var currentScope: MobileSearchScope {
        MobileSearchScope(rawValue: scopeIndex) ?? .video
    }

    /// 宽屏（iPad、Duo 展开）；iPad 分屏变窄后按手机排。
    private var isWide: Bool { sizeClass == .regular }

    private var showingSuggestions: Bool {
        isFocused && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.suggestions.isEmpty
    }

    var body: some View {
        ZStack(alignment: .top) {
            if showingSuggestions {
                suggestionsList
                    .hidesSystemTopEdge()
                    .overlay(alignment: .top) { ScrollTopFade(offset: plainOffset, controlsBottom: SafeInsets.barBottom(height: 44)) }
            } else if !initialQuery.isEmpty, !startedInitialQuery {
                Color.clear   // 带着词进来：马上就是结果，推入动画里不闪「最近搜索」
            } else if !model.hasSearched {
                landingView
                    .hidesSystemTopEdge()
                    .overlay(alignment: .top) { ScrollTopFade(offset: plainOffset, controlsBottom: SafeInsets.barBottom(height: 44)) }
            } else {
                PagerRepresentable(
                    pages: [
                        AnyView(videoResultsScroll.environment(\.openVideo, openVideo)),
                        AnyView(seasonResultsScroll(.bangumi).environment(\.openBangumi, openBangumi)),
                        AnyView(seasonResultsScroll(.film).environment(\.openBangumi, openBangumi)),
                        AnyView(userResultsScroll),
                        AnyView(liveResultsScroll.environment(\.openVideo, openVideo))
                    ],
                    selection: $scopeIndex,
                    progress: scopeProgress
                )
                .ignoresSafeArea()
            }

            searchHeader
        }
        .ignoresSafeArea(edges: .top)
        .background(Color(.systemBackground))
        .sideControls($sideBar) { isFocused = false; dismiss() }
        .onAppear {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-debugSearch") { startedInitialQuery = true; return }
            #endif
            if !initialQuery.isEmpty, !model.hasSearched { submit(initialQuery) }
            startedInitialQuery = true
            // 不带词进来（iPad 其它栏目的搜索按钮）：推入动画结束后直接弹键盘。
            if initialQuery.isEmpty, !model.hasSearched {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { isFocused = true }
            }
        }
        #if DEBUG
        .onAppear {
            // 调试：`-debugSearch 关键词 [scope序号]`
            let args = ProcessInfo.processInfo.arguments
            guard let i = args.firstIndex(of: "-debugSearch"), args.indices.contains(i + 1) else { return }
            if args.indices.contains(i + 2), let n = Int(args[i + 2]) { scopeIndex = n }
            submit(args[i + 1])
            if args.contains("-debugSearchTap") {
                // 调试：搜索结果出来后，走与点击格子相同的回调（onSelect → openVideo）打开第一条。
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { if let first = model.videos.first { openVideo(first) } }
            }
            if args.contains("-debugSearchBack") { DispatchQueue.main.asyncAfter(deadline: .now() + 4) { dismiss() } }
        }
        #endif
        .onChange(of: text) { newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                model.clearSearch()
            } else {
                model.updateSuggestions(for: newValue)
            }
        }
        .onChange(of: scopeIndex) { next in
            if let scope = MobileSearchScope(rawValue: next) {
                Task { await model.ensureLoaded(scope: scope) }
            }
        }
    }

    // MARK: - 顶部悬浮液态玻璃搜索栏 + 范围切换

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("搜索视频、番剧、影视、UP 主", text: $text)
                .font(.body)
                .submitLabel(.search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($isFocused)
                .onSubmit { submit(text) }
            if !text.isEmpty {
                Button {
                    text = ""
                    model.clearSearch()
                    isFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.tertiary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索词")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .modifier(FloatingGlassCapsule(interactive: true))
    }

    private var searchHeader: some View {
        Group {
            if isWide { padHeader } else { phoneHeader }
        }
    }

    /// 宽屏（iPad、Duo 展开）：一行搞定。左边是返回圆钮，搜索框和范围切换器在同一条水平中线上并排居中
    /// （iPhone 那种「搜索框一行 + 切换器一行」在宽屏上会浪费一整条高度，而且切换器孤零零地悬在中间）。
    private var padHeader: some View {
        let showsScope = model.hasSearched && !showingSuggestions
        return ZStack(alignment: .leading) {
            HStack(spacing: 12) {
                searchField.frame(maxWidth: SafeInsets.hasSideBack ? .infinity : showsScope ? 420 : 560)   // 返回在右侧竖栏里时，左右与封面对齐
                if showsScope {
                    TabSwitcher(titles: MobileSearchScope.allCases.map(\.title), progress: scopeProgress) { scopeIndex = $0 }
                        .fixedSize()
                }
            }
            .padding(.horizontal, SafeInsets.hasSideBack ? 14 : 12 + 44 + 12)
            .frame(maxWidth: .infinity)

            if !SafeInsets.hasSideBack {
                Button {
                    isFocused = false
                    dismiss()
                } label: {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .modifier(FloatingGlassCircle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 12)
                .accessibilityLabel("返回")
            }
        }
        .padding(.top, SafeInsets.barTop(height: 44))
        .animation(.easeOut(duration: 0.2), value: isFocused || model.hasSearched)
    }

    private var phoneHeader: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                searchField

                // 返回在右侧竖栏里时，这里不再放「取消」。
                if !SafeInsets.hasSideBack {
                    Button("取消") {
                        isFocused = false
                        dismiss()
                    }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .fixedSize()
                        .padding(.horizontal, 14)
                        .frame(height: 44)
                        .modifier(FloatingGlassCapsule(interactive: true))
                        .buttonStyle(.plain)
                }
            }
            .clipped()
            .padding(.horizontal, 14)
            .padding(.top, 8 + SafeInsets.top)
            .animation(.easeOut(duration: 0.2), value: isFocused || model.hasSearched)

            if model.hasSearched && !showingSuggestions {
                TabSwitcher(
                    titles: MobileSearchScope.allCases.map(\.title),
                    progress: scopeProgress
                ) { scopeIndex = $0 }
                .padding(.horizontal, 14)
            }
        }
    }

    // MARK: - 实时联想列表

    private var suggestionsList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                Color.clear.frame(height: 60 + SafeInsets.top)
                    .background(ScrollProbe { plainOffset.value = $0 })
                ForEach(model.suggestions, id: \.self) { item in
                    HStack(spacing: 12) {
                        Button {
                            submit(item)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "magnifyingglass")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Text(item)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            text = item
                            model.updateSuggestions(for: item)
                        } label: {
                            Image(systemName: "arrow.up.left")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.tertiary)
                                .frame(width: 36, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("填入搜索词")
                    }
                    .padding(.horizontal, 16)
                    Divider().padding(.leading, 44)
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .onTapGesture { isFocused = false; dismissKeyboard() }
    }

    // MARK: - 搜索落地页（最近搜索 + 空态引导）

    private var landingView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Color.clear.frame(height: 54 + SafeInsets.top)
                    .background(ScrollProbe { plainOffset.value = $0 })
                if !model.history.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("最近搜索")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("清空") {
                                withAnimation(.easeInOut(duration: 0.2)) { model.clearHistory() }
                            }
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(minHeight: 28)
                        }

                        SearchFlowLayout(spacing: 8) {
                            ForEach(model.history, id: \.self) { item in
                                Button {
                                    submit(item)
                                } label: {
                                    Text(item)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(Color(.secondarySystemFill), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        withAnimation { model.removeHistory(item) }
                                    } label: {
                                        Label("删除这条记录", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(.tertiary)
                        Text("搜索视频与 UP 主")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                        Text("输入关键词即可查看实时联想与分类结果")
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 70)
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .onTapGesture { isFocused = false; dismissKeyboard() }
    }

    // MARK: - 搜索结果双页（支持跟手左右滑动切换）

    /// 毛玻璃下沿：搜索框，手机上再加一行切换器，下面留 10。
    private var resultsFrost: CGFloat { SafeInsets.barBottom(height: 44) + (isWide ? 0 : 10 + TabSwitcherView.height) + 10 }

    private var videoResultsScroll: some View {
        VideoCollection(
            videos: model.videos,
            topInset: (isWide ? 60 : 100) + SafeInsets.top,
            footer: resultFooter(isLoading: model.isLoadingVideos, isLoadingMore: model.isLoadingMoreVideos, error: model.videoError,
                                 isEmpty: model.videos.isEmpty, hasLoaded: model.hasLoadedVideos, hasMore: model.hasMoreVideos,
                                 emptyText: "没有找到与「\(model.activeQuery)」相关的视频"),
            onNearEnd: { _ in Task { await model.loadMoreVideosIfNeeded() } },
            onSelect: { openVideo($0) },
            onRetry: { Task { await model.retry(scope: .video) } },
            frostedBottom: resultsFrost
        )
        .ignoresSafeArea()
    }

    /// 番剧、影视两页。
    private func seasonResultsScroll(_ scope: MobileSearchScope) -> some View {
        let state = model.seasons[scope] ?? SearchModel.Seasons()
        let loadingFirst = state.isLoading && state.cards.isEmpty
        let footer: AnyView? = {
            guard state.cards.isEmpty, !loadingFirst else { return nil }
            if let error = state.error { return AnyView(errorView(error) { Task { await model.retry(scope: scope) } }) }
            // 未登录时 B 站的番剧、影视搜索接口返回空数据（不是真的没有结果），单独提示。
            if state.hasLoaded, SessionModel.current?.user == nil { return AnyView(emptyResultView("登录后才能搜索\(scope.title)")) }
            if state.hasLoaded { return AnyView(emptyResultView("没有找到与「\(model.activeQuery)」相关的\(scope.title)")) }
            return nil
        }()
        return BangumiCollection(
            cards: state.cards,
            topInset: (isWide ? 60 : 100) + SafeInsets.top, frostedBottom: resultsFrost,
            footer: footer,
            skeletonCount: loadingFirst ? 24 : (state.isLoadingMore ? 3 : 0),
            onNearEnd: { Task { await model.loadMoreSeasonsIfNeeded(scope) } },
            onSelect: { openBangumi($0.seasonID) })
            .ignoresSafeArea()
    }

    private var liveResultsScroll: some View {
        VideoCollection(
            videos: model.liveRooms,
            topInset: (isWide ? 60 : 100) + SafeInsets.top,
            footer: resultFooter(isLoading: model.isLoadingLive, isLoadingMore: model.isLoadingMoreLive, error: model.liveError,
                                 isEmpty: model.liveRooms.isEmpty, hasLoaded: model.hasLoadedLive, hasMore: model.hasMoreLive,
                                 emptyText: "没有找到与「\(model.activeQuery)」相关的直播间"),
            onNearEnd: { _ in Task { await model.loadMoreLiveIfNeeded() } },
            onSelect: { openVideo($0) },
            onRetry: { Task { await model.retry(scope: .live) } },
            frostedBottom: resultsFrost
        )
        .ignoresSafeArea()
    }

    private func resultFooter(isLoading: Bool, isLoadingMore: Bool, error: String?, isEmpty: Bool, hasLoaded: Bool,
                              hasMore: Bool, emptyText: String) -> VideoCollectionFooter {
        if isEmpty {
            if isLoading { return .loading }
            if let error { return .message(error, retryable: true) }
            if hasLoaded { return .message(emptyText, retryable: false) }
            return .none
        }
        if isLoadingMore { return .loading }
        return hasMore ? .none : .end("没有更多了")
    }

    private var userResultsScroll: some View {
        RowCollection(items: model.users, minColumnWidth: 300, margin: 14, rowSpacing: 12,
                      topInset: (isWide ? 60 : 100) + SafeInsets.top, frostedBottom: resultsFrost,
                      bottomInset: SafeInsets.tabBarClearance(phone: 84, pad: 20),
                      footer: userFooter,
                      onNearEnd: { Task { await model.loadMoreUsersIfNeeded() } }) { user in
            SearchUserCard(user: user)
        }
        .ignoresSafeArea(edges: .vertical)
        .simultaneousGesture(TapGesture().onEnded { isFocused = false; dismissKeyboard() })
    }

    private var userFooter: AnyView {
        if !model.users.isEmpty {
            return AnyView(loadMoreFooter(isLoadingMore: model.isLoadingMoreUsers, hasMore: model.hasMoreUsers))
        }
        if model.isLoadingUsers { return AnyView(UserRowsSkeleton()) }
        if let error = model.userError { return AnyView(errorView(error) { Task { await model.retry(scope: .user) } }) }
        if model.hasLoadedUsers { return AnyView(emptyResultView("没有找到与「\(model.activeQuery)」相关的 UP 主")) }
        return AnyView(EmptyView())
    }

    private func errorView(_ message: String, retry: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("重试", action: retry)
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 50)
        .padding(.horizontal, 24)
    }

    private func emptyResultView(_ text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.tertiary)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
        .padding(.horizontal, 24)
    }

    @ViewBuilder private func loadMoreFooter(isLoadingMore: Bool, hasMore: Bool) -> some View {
        if isLoadingMore {
            UserRowsSkeleton(count: 2).padding(.top, 12)
        } else if !hasMore {
            Text("没有更多结果")
                .font(.footnote)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
                .padding(20)
        }
    }

    private func submit(_ keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        text = trimmed
        isFocused = false
        Task { await model.search(trimmed, initialScope: currentScope) }
    }
}

private struct SearchUserCard: View {
    let user: SearchUser
    @Environment(\.openUser) private var openUser

    private var avatarURL: URL? {
        let raw = user.upic
        if raw.hasPrefix("//") { return URL(string: "https:\(raw)") }
        return URL(string: raw.replacingOccurrences(of: "http://", with: "https://"))
    }

    private var statsText: String {
        var parts: [String] = []
        if let fans = user.fans { parts.append("\(Formatters.count(fans))粉丝") }
        if let videos = user.videos { parts.append("\(Formatters.count(videos))视频") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            CachedImage(url: avatarURL, placeholder: Color.secondary.opacity(0.15))
                .frame(width: 52, height: 52)
                .clipShape(Circle())

            VStack(alignment: .leading, spacing: 4) {
                Text(Formatters.plainTitle(user.uname))
                    .font(.headline)
                    .lineLimit(1)
                if !statsText.isEmpty {
                    Text(statsText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let sign = user.usign?.trimmingCharacters(in: .whitespacesAndNewlines), !sign.isEmpty {
                    Text(sign)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { openUser(user.mid) }
    }
}

/// 自动换行的胶囊流式布局（用于最近搜索历史）。
struct SearchFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : x, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
    }
}
