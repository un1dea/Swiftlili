import SwiftUI

struct TopToolbarView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var suggestionModel = SearchSuggestionViewModel()
    @FocusState private var searchFocused: Bool
    @State private var avatarImage: NSImage?
    @State private var isShowingAccountPopover = false
    @State private var isShowingSearchSuggestions = false
    @State private var isSearchEditing = false
    @State private var acceptsSearchEditingEvents = false
    var showsSidebarButton = true

    var body: some View {
        HStack(spacing: 12) {
            if showsSidebarButton {
                IconButton(symbol: "sidebar.left", tooltip: appState.isSidebarCollapsed ? "展开侧栏" : "折叠侧栏") {
                    appState.toggleSidebar()
                }
                .modifier(ToolbarCapsuleSurface())
            }
            HStack(spacing: 0) {
                IconButton(symbol: "chevron.left", tooltip: "后退") { appState.goBack() }
                    .disabled(appState.navigationHistory.isEmpty)
                Divider()
                    .frame(height: 18)
                IconButton(symbol: "chevron.right", tooltip: "前进", action: {})
                    .disabled(true)
            }
            .padding(.horizontal, 4)
            .modifier(ToolbarCapsuleSurface())
            Spacer(minLength: 20)
            HStack(spacing: 8) {
                Menu {
                    ForEach(SearchKind.allCases) { kind in
                        Button {
                            selectSearchKind(kind)
                        } label: {
                            if appState.searchKind == kind {
                                Label(kind.title, systemImage: "checkmark")
                            } else {
                                Text(kind.title)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(appState.searchKind.title)
                            .font(.system(size: 12, weight: .medium))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("选择搜索类型")

                Divider()
                    .frame(height: 18)

                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(
                    "搜索视频 / UP 主",
                    text: $appState.searchText,
                    onEditingChanged: { editing in
                        setSearchEditing(editing)
                    }
                )
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit { submitSearch() }
                    .simultaneousGesture(
                        TapGesture().onEnded {
                            acceptsSearchEditingEvents = true
                            setSearchEditing(true)
                        }
                    )
                Text("⌘K").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: 520, minHeight: 38)
            .modifier(ToolbarCapsuleSurface(isFocused: searchFocused))
            .popover(isPresented: $isShowingSearchSuggestions, arrowEdge: .bottom) {
                searchSuggestionsPopover
            }
            Spacer(minLength: 20)
            if appState.selection == .video {
                IconButton(
                    symbol: "text.bubble",
                    tooltip: appState.isCommentsCollapsed ? "展开评论区" : "折叠评论区"
                ) {
                    appState.toggleComments()
                }
                .modifier(ToolbarCapsuleSurface())
            }
            if let user = appState.user {
                Button { isShowingAccountPopover.toggle() } label: {
                    accountAvatar(size: 30)
                }
                .buttonStyle(.plain).frame(width: 36).help(user.name)
                .popover(isPresented: $isShowingAccountPopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 10) {
                            accountAvatar(size: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(user.name)
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(1)
                                Text("UID \(user.id)")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                MembershipStatusView(user: user)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)

                        Divider()

                        AccountPopoverAction(
                            title: "退出登录",
                            symbol: "rectangle.portrait.and.arrow.right"
                        ) {
                            isShowingAccountPopover = false
                            Task { await appState.logout() }
                        }
                        .padding(6)
                    }
                    .frame(width: 210)
                }
            } else {
                Button { appState.isShowingLogin = true } label: {
                    Image(systemName: "person.crop.circle").font(.title2).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).help("扫码登录")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: Metrics.toolbarHeight)
        .onChange(of: appState.searchFocusRequest) { _ in
            acceptsSearchEditingEvents = true
            isSearchEditing = true
            isShowingSearchSuggestions = true
            searchFocused = true
        }
        .onChange(of: searchFocused) { focused in
            // Monterey can lag behind NSTextField's actual editing state.
            // Trust FocusState only when it confirms focus; the field's
            // onEditingChanged callback owns the loss-of-focus transition.
            if focused { setSearchEditing(true) }
        }
        .onChange(of: appState.selection) { _ in deactivateSearch() }
        .onDisappear {
            if searchFocused { appState.isTextInputFocused = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            deactivateSearch()
        }
        .task(id: searchSuggestionRequestID) {
            let keyword = appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isSearchEditing else {
                suggestionModel.clear()
                isShowingSearchSuggestions = false
                return
            }
            isShowingSearchSuggestions = true
            guard !keyword.isEmpty else {
                suggestionModel.clear()
                return
            }
            do {
                try await Task.sleep(nanoseconds: 300_000_000)
                try Task.checkCancellation()
                await suggestionModel.load(keyword)
                try Task.checkCancellation()
                guard isSearchEditing,
                      keyword == appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
                isShowingSearchSuggestions = true
            } catch {
                // A new keystroke cancels the previous debounce task. That is
                // expected and should not surface as an error in the toolbar.
            }
        }
        .task(id: appState.user?.avatarURL) {
            guard let url = appState.user?.avatarURL else { avatarImage = nil; return }
            avatarImage = try? await ImageRepository.shared.image(for: url)
        }
        .onAppear {
            // SwiftUI can make the first TextField the initial first responder on
            // macOS. Ignore that transient editing callback so the history
            // popover does not flash during window creation, then accept real
            // mouse/keyboard focus after the responder has been cleared.
            acceptsSearchEditingEvents = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                searchFocused = false
                NSApp.keyWindow?.makeFirstResponder(nil)
                DispatchQueue.main.async {
                    acceptsSearchEditingEvents = true
                }
            }
        }
    }

    private var searchSuggestionRequestID: String {
        "\(isSearchEditing)|\(appState.searchKind.rawValue)|\(appState.searchText)"
    }

    private var searchSuggestionsPopover: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                if appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("搜索历史")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.top, 9)

                    ForEach(appState.searchHistory, id: \.self) { query in
                        SearchHistoryRow(
                            title: query,
                            selectAction: {
                                appState.searchText = query
                                submitSearch()
                            },
                            deleteAction: {
                                appState.removeSearchHistory(query)
                            }
                        )
                    }
                    if appState.searchHistory.isEmpty {
                        Text("暂无搜索历史")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 18)
                    }
                } else {
                    Text("搜索建议")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.top, 9)

                    ForEach(suggestionModel.suggestions, id: \.self) { suggestion in
                        SearchSuggestionRow(title: suggestion) {
                            appState.searchText = suggestion
                            submitSearch()
                        }
                    }
                    if suggestionModel.suggestions.isEmpty {
                        Text("正在获取搜索建议…")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 18)
                    }
                }
            }
            .padding(.bottom, 7)
        }
        .frame(width: 460)
        .frame(height: searchSuggestionsHeight)
    }

    private var searchSuggestionsHeight: CGFloat {
        let keyword = appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !keyword.isEmpty {
            // Give an already-filled field the same stable suggestion area it
            // gets when the user types from an empty field. Otherwise the
            // NSPopover is initially measured while the debounced result is
            // empty and can remain stuck at that collapsed height.
            return 300
        }
        let visibleHistoryRows = min(max(appState.searchHistory.count, 1), 8)
        return CGFloat(50 + visibleHistoryRows * 32)
    }

    private func submitSearch() {
        suggestionModel.clear()
        deactivateSearch()
        appState.submitSearch()
    }

    private func setSearchEditing(_ editing: Bool) {
        guard acceptsSearchEditingEvents || !editing else { return }
        isSearchEditing = editing
        isShowingSearchSuggestions = editing
        appState.isTextInputFocused = editing
    }

    private func deactivateSearch() {
        isSearchEditing = false
        isShowingSearchSuggestions = false
        searchFocused = false
        appState.isTextInputFocused = false
    }

    private func selectSearchKind(_ kind: SearchKind) {
        guard appState.searchKind != kind else { return }
        appState.searchKind = kind
        if !appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            submitSearch()
        }
    }

    @ViewBuilder
    private func accountAvatar(size: CGFloat) -> some View {
        if let avatarImage {
            Image(nsImage: avatarImage)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(Circle())
        } else {
            Image(systemName: "person.crop.circle.fill")
                .font(.system(size: size - 4))
                .foregroundStyle(Color.accentColor)
                .frame(width: size, height: size)
        }
    }
}

private struct SearchHistoryRow: View {
    let title: String
    let selectAction: () -> Void
    let deleteAction: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: selectAction) {
                HStack(spacing: 9) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                    Text(title)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: deleteAction) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("删除这条搜索历史")
        }
        .padding(.leading, 12)
        .padding(.trailing, 7)
        .frame(height: 32)
        .background(
            isHovered ? Color.accentColor.opacity(0.1) : Color.clear,
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .padding(.horizontal, 5)
        .onHover { hovered in
            withAnimation(.easeOut(duration: 0.1)) { isHovered = hovered }
        }
    }
}

@MainActor
private final class SearchSuggestionViewModel: ObservableObject {
    @Published private(set) var suggestions: [String] = []

    func load(_ keyword: String) async {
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
            guard !Task.isCancelled else { return }
            suggestions = []
        }
    }

    func clear() { suggestions = [] }
}

private struct SearchSuggestionRow: View {
    let title: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                Text(title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
                Image(systemName: "arrow.up.left")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(
                isHovered ? Color.accentColor.opacity(0.1) : Color.clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 5)
        .onHover { hovered in
            withAnimation(.easeOut(duration: 0.1)) { isHovered = hovered }
        }
    }
}

private struct AccountPopoverAction: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .frame(width: 16)
                Text(title)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 9)
            .frame(height: 32)
            .background(
                isHovered ? Color.accentColor.opacity(0.12) : Color.clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered in
            withAnimation(.easeOut(duration: 0.12)) { isHovered = hovered }
        }
    }
}

private struct MembershipStatusView: View {
    let user: AuthenticatedUser

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(user.vipTitle, systemImage: user.isVIP ? "crown.fill" : "person.fill")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(user.isVIP ? Color.orange : Color.secondary)
            if user.isVIP, let dueDate = user.vipDueDate {
                Text("有效期至 \(dueDate.formatted(date: .numeric, time: .omitted))")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 2)
    }
}

private struct ToolbarCapsuleSurface: ViewModifier {
    var isFocused = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular.interactive(), in: Capsule())
                .overlay {
                    if isFocused {
                        Capsule().stroke(Color.accentColor.opacity(0.8), lineWidth: 1.5)
                    }
                }
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay {
                    Capsule().stroke(
                        isFocused ? Color.accentColor.opacity(0.8) : AppTheme.separator.opacity(0.8),
                        lineWidth: isFocused ? 1.5 : 1
                    )
                }
                .shadow(color: .black.opacity(0.07), radius: 3, y: 1)
        }
    }
}

struct NativeToolbarSearchField: View {
    @EnvironmentObject private var appState: AppState
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Picker("", selection: $appState.searchKind) {
                ForEach(SearchKind.allCases) { kind in Text(kind.title).tag(kind) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索视频 / UP 主", text: $appState.searchText)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit { appState.submitSearch() }
            Text("⌘K")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .modifier(NativeToolbarSearchSurface(isFocused: searchFocused))
        .onChange(of: appState.searchFocusRequest) { _ in searchFocused = true }
        .onChange(of: appState.selection) { _ in searchFocused = false }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                searchFocused = false
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
        }
    }
}

private struct NativeToolbarSearchSurface: ViewModifier {
    let isFocused: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            // The toolbar item supplies the native Liquid Glass capsule.
            // Avoid drawing a second card inside that system background.
            content
        } else {
            content
                .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(isFocused ? Color.accentColor : AppTheme.separator)
                }
        }
    }
}

struct NativeToolbarNavigationButtons: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        HStack(spacing: 10) {
            IconButton(symbol: "chevron.left", tooltip: "后退") {
                appState.goBack()
            }
            .disabled(appState.navigationHistory.isEmpty)
            IconButton(symbol: "chevron.right", tooltip: "前进", action: {})
                .disabled(true)
        }
    }
}

struct NativeToolbarSearchItem: View {
    @ViewBuilder
    var body: some View {
        if #available(macOS 26.0, *) {
            NativeToolbarSearchField()
                .frame(width: 420)
        } else {
            NativeToolbarSearchField()
                .frame(width: 420)
        }
    }
}

struct NativeToolbarAccountItem: View {
    var body: some View {
        ToolbarAccountButton()
    }
}

struct ToolbarAccountButton: View {
    @EnvironmentObject private var appState: AppState
    @State private var avatarImage: NSImage?
    @State private var isShowingAccountPopover = false

    var body: some View {
        Group {
            if let user = appState.user {
                Button { isShowingAccountPopover.toggle() } label: {
                    if let avatarImage {
                        Image(nsImage: avatarImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 28, height: 28)
                            .clipShape(Circle())
                    } else {
                        Image(systemName: "person.crop.circle.fill")
                            .font(.system(size: 24))
                    }
                }
                .buttonStyle(.plain)
                .help(user.name)
                .popover(isPresented: $isShowingAccountPopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(user.name).font(.headline)
                            Text("UID \(user.id)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            MembershipStatusView(user: user)
                        }
                        Divider()
                        Button("退出登录") {
                            isShowingAccountPopover = false
                            Task { await appState.logout() }
                        }
                    }
                    .padding(16)
                    .frame(minWidth: 180)
                }
            } else {
                Button { appState.isShowingLogin = true } label: {
                    Image(systemName: "person.crop.circle")
                }
                .help("扫码登录")
            }
        }
        .task(id: appState.user?.avatarURL) {
            guard let url = appState.user?.avatarURL else {
                avatarImage = nil
                return
            }
            avatarImage = try? await ImageRepository.shared.image(for: url)
        }
    }
}
