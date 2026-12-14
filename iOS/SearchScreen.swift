import SwiftUI
import SwiftliliKit

enum MobileSearchScope: String, CaseIterable, Identifiable {
    case video = "视频"
    case user = "UP 主"
    var id: String { rawValue }
}

@MainActor
final class SearchModel: ObservableObject {
    @Published var videos: [Video] = []
    @Published var users: [SearchUser] = []
    @Published var suggestions: [String] = []
    @Published var history: [String] = []
    @Published var scope: MobileSearchScope = .video
    @Published var activeQuery = ""
    @Published var isLoading = false
    @Published var isLoadingMore = false
    @Published var hasMore = true
    @Published var message: String?
    @Published var hasSearched = false

    private var page = 0
    private var generation = 0
    private var suggestionTask: Task<Void, Never>?
    private static let historyKey = "ios.search.history"
    private static let maxHistory = 12

    init() {
        history = UserDefaults.standard.stringArray(forKey: Self.historyKey) ?? []
    }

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

    func search(_ keyword: String, scope: MobileSearchScope? = nil) async {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let scope { self.scope = scope }
        recordHistory(trimmed)
        suggestionTask?.cancel()
        suggestions = []

        generation += 1
        activeQuery = trimmed
        videos = []
        users = []
        page = 0
        hasMore = true
        message = nil
        hasSearched = true

        await loadPage(1, generation: generation)
    }

    func switchScope(_ newScope: MobileSearchScope) async {
        guard scope != newScope else { return }
        scope = newScope
        guard hasSearched, !activeQuery.isEmpty else { return }
        generation += 1
        videos = []
        users = []
        page = 0
        hasMore = true
        message = nil
        await loadPage(1, generation: generation)
    }

    func loadMoreIfNeeded() async {
        guard hasSearched, hasMore, !isLoading, !isLoadingMore, !activeQuery.isEmpty else { return }
        await loadPage(page + 1, generation: generation)
    }

    func clearSearch() {
        generation += 1
        suggestionTask?.cancel()
        suggestions = []
        activeQuery = ""
        videos = []
        users = []
        page = 0
        hasMore = true
        message = nil
        hasSearched = false
        isLoading = false
        isLoadingMore = false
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

    private func loadPage(_ targetPage: Int, generation reqGen: Int) async {
        if targetPage == 1 { isLoading = true } else { isLoadingMore = true }
        defer {
            if reqGen == generation {
                isLoading = false
                isLoadingMore = false
            }
        }
        do {
            switch scope {
            case .video:
                let response = try await APIClient.shared.send(SearchEndpoint(keyword: activeQuery, page: targetPage))
                guard reqGen == generation else { return }
                guard response.code == 0, let data = response.data else {
                    throw APIError.server(code: response.code, message: response.message)
                }
                let known = Set(videos.map(\.id))
                let fresh = data.videos.map(Video.init).filter { !known.contains($0.id) }
                videos.append(contentsOf: fresh)
                page = targetPage
                hasMore = !data.videos.isEmpty && !fresh.isEmpty
            case .user:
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
                let known = Set(users.map(\.id))
                let fresh = data.users.filter { !known.contains($0.id) }
                users.append(contentsOf: fresh)
                page = targetPage
                hasMore = !data.users.isEmpty && !fresh.isEmpty
            }
        } catch is CancellationError {
        } catch {
            guard reqGen == generation else { return }
            if targetPage == 1 { message = error.localizedDescription }
            hasMore = false
        }
    }
}

/// 搜索页：按 Apple HIG（`searching.md` / `search-fields.md`）设计——
/// 顶部内联搜索栏 + 隐私可控的搜索历史 + 防抖实时联想 + 分类 Scope Bar + 无限滚动结果。
struct SearchScreen: View {
    @StateObject private var model = SearchModel()
    @Environment(\.padSidebarButtonInset) private var sidebarInset
    @State private var text = ""
    @FocusState private var isFocused: Bool

    private var showingSuggestions: Bool {
        isFocused && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.suggestions.isEmpty
    }

    var body: some View {
        Group {
            if showingSuggestions {
                suggestionsList
            } else if !model.hasSearched {
                landingView
            } else {
                resultsView
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            searchHeader
        }
        .background(Color(.systemBackground))
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: text) { newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                model.clearSearch()
            } else {
                model.updateSuggestions(for: newValue)
            }
        }
    }

    // MARK: - 顶部搜索栏 + 范围切换

    private var searchHeader: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("搜索视频、UP 主", text: $text)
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

                if isFocused || model.hasSearched {
                    Button("取消") {
                        withAnimation(.easeOut(duration: 0.2)) {
                            isFocused = false
                            text = ""
                            model.clearSearch()
                        }
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color("AccentColor"))
                    .fixedSize()
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .modifier(FloatingGlassCapsule(interactive: true))
                    .buttonStyle(.plain)
                    .transition(.asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .opacity
                    ))
                }
            }
            .clipped()
            .padding(.leading, max(16, 12 + sidebarInset))
            .padding(.trailing, 16)
            .padding(.top, 8)
            .animation(.easeOut(duration: 0.2), value: isFocused || model.hasSearched)

            if model.hasSearched && !showingSuggestions {
                BiliSegmentedPicker(
                    items: MobileSearchScope.allCases,
                    title: \.rawValue,
                    selection: Binding(
                        get: { model.scope },
                        set: { next in Task { await model.switchScope(next) } }
                    )
                )
                .frame(height: 32)
                .padding(.horizontal, 16)
                .padding(.bottom, 4)
            }
        }
        .padding(.bottom, 6)
    }

    // MARK: - 实时联想列表

    private var suggestionsList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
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
                    .padding(.top, 12)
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
                    .padding(.top, 90)
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .onTapGesture { isFocused = false; dismissKeyboard() }
    }

    // MARK: - 搜索结果

    private var resultsView: some View {
        ScrollView {
            if model.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
            } else if let message = model.message {
                VStack(spacing: 10) {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("重试") { Task { await model.search(model.activeQuery) } }
                        .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
                .padding(.horizontal, 24)
            } else {
                switch model.scope {
                case .video:
                    if model.videos.isEmpty {
                        emptyResultView("没有找到与「\(model.activeQuery)」相关的视频")
                    } else {
                        VideoGridView(videos: model.videos) { video in
                            if video.id == model.videos.last?.id {
                                Task { await model.loadMoreIfNeeded() }
                            }
                        }
                        loadMoreFooter
                    }
                case .user:
                    if model.users.isEmpty {
                        emptyResultView("没有找到与「\(model.activeQuery)」相关的 UP 主")
                    } else {
                        userGrid
                        loadMoreFooter
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .onTapGesture { isFocused = false; dismissKeyboard() }
    }

    private var userGrid: some View {
        let columns = [GridItem(.adaptive(minimum: 300), spacing: 12, alignment: .top)]
        return LazyVGrid(columns: columns, spacing: 12) {
            ForEach(model.users) { user in
                SearchUserCard(user: user)
                    .onAppear {
                        if user.id == model.users.last?.id {
                            Task { await model.loadMoreIfNeeded() }
                        }
                    }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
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
        .padding(.top, 70)
        .padding(.horizontal, 24)
    }

    @ViewBuilder private var loadMoreFooter: some View {
        if model.isLoadingMore {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(20)
        } else if !model.hasMore {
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
        Task { await model.search(trimmed) }
    }
}

private struct SearchUserCard: View {
    let user: SearchUser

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
    }
}

/// 自动换行的胶囊流式布局（用于最近搜索历史）。
private struct SearchFlowLayout: Layout {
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
