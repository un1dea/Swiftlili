import SwiftUI

struct TopToolbarView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var suggestionModel = SearchSuggestionViewModel()
    @FocusState private var searchFocused: Bool
    @State private var avatarImage: NSImage?
    @State private var isShowingAccountPopover = false
    @State private var isSearchEditing = false
    @State private var acceptsSearchEditingEvents = false
    /// 每 +1 表示发生了一次"下拉该关"的事件（失焦 / 回车 / 切换页面 / 切到别的 App）。
    @State private var searchPopoverCloseRevision = 0
    /// 已经关到哪一版。仅当它与上面相等时，下拉才允许显示。
    @State private var searchPopoverClosedRevision = 0
    /// NSPopover 的真实绑定值。由 showsSearchPopover 单向同步过来，
    /// 不用 `.constant(...)`，避免 SwiftUI 关闭时写回只读派生值。
    @State private var isShowingSearchPopover = false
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
            if appState.selection == .video {
                // 关闭视频：直接回到进入第一个视频之前的页面，并且彻底停止播放，
                // 不进入小窗。
                IconButton(symbol: "xmark", tooltip: "关闭视频") {
                    MPVPlaybackController.shared.stop()
                    appState.closeVideoToOrigin()
                }
                .modifier(ToolbarCapsuleSurface())
            }
            if appState.selection == .liveRoom {
                // 关闭直播间：停掉直播流并回到上一页（直播列表），不进入小窗。
                IconButton(symbol: "xmark", tooltip: "关闭直播间") {
                    MPVPlaybackController.shared.stop()
                    appState.goBack()
                }
                .modifier(ToolbarCapsuleSurface())
            }
            Spacer(minLength: 20)
            if let user = appState.user {
                Button { isShowingAccountPopover.toggle() } label: {
                    accountAvatar(size: 30)
                }
                .buttonStyle(.plain)
                .pointerCursor().frame(width: 36).help(user.name)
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
                .buttonStyle(.plain)
                .pointerCursor().help("扫码登录")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: Metrics.toolbarHeight)
        // 搜索框放在 overlay 里，相对整条工具栏**居中**，不随左右两侧按钮数量变化而偏移
        // （影片页左边多一个关闭按钮、右边多一个评论按钮）。左右各留出按钮区的宽度，
        // 窗口很窄时搜索框自己收窄，不会压到按钮。
        .overlay {
            searchBar
                .padding(.horizontal, Self.searchSideInset)
        }
        .onChange(of: appState.searchFocusRequest) { _ in
            acceptsSearchEditingEvents = true
            isSearchEditing = true
            // ⌘K / 侧栏「搜索」也是"用户想搜索"的入口，重新武装下拉。
            rearmSearchPopoverIfNeeded()
            searchFocused = true
        }
        .onChange(of: searchFocused) { focused in
            // Monterey can lag behind NSTextField's actual editing state.
            // Trust FocusState only when it confirms focus; the field's
            // onEditingChanged callback owns the loss-of-focus transition.
            if focused {
                // 启动期的临时焦点不是用户操作，忽略（见 onAppear）。
                guard acceptsSearchEditingEvents else { return }
                // 点进输入框 = 用户想搜索：重新武装下拉。
                rearmSearchPopoverIfNeeded()
                setSearchEditing(true)
            } else {
                // 失焦是"该关"的事件之一。
                closeSearchPopover()
            }
        }
        .onChange(of: appState.searchText) { newValue in
            // 关键补丁：onEditingChanged(begin) 会被启动期抑制逻辑丢掉
            // （见 onAppear），所以不能只依赖它来判断"用户正在搜索"。
            // 只要文本在变，就认定搜索区处于活动状态。
            setSearchEditing(true)
            // 清空输入框时重新武装：让下拉切回"搜索历史"并保持可见。
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rearmSearchPopoverIfNeeded()
            }
        }
        .onChange(of: showsSearchPopover) { visible in
            isShowingSearchPopover = visible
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
            // 下拉的可见性由 showsSearchPopover 派生，这里只负责取建议。
            // 旧实现是在这里把下拉关掉，"每次按键都关一次"，
            // 一旦 isSearchEditing 为假，打字期间就永远弹不出来。
            guard isSearchActive else { return }
            guard !keyword.isEmpty else {
                suggestionModel.clear()
                return
            }
            do {
                try await Task.sleep(nanoseconds: 300_000_000)
                try Task.checkCancellation()
                await suggestionModel.load(keyword)
                try Task.checkCancellation()
                guard keyword == appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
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

    /// 左右两侧按钮区预留的宽度（取较宽的那一侧，左右对称才能让搜索框居中）。
    private static let searchSideInset: CGFloat = 200

    private var searchBar: some View {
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
                        restoreSearchPopoverIfDismissed()
                    }
                )
            Text("⌘K").font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: 520, minHeight: 38)
        .modifier(ToolbarCapsuleSurface(isFocused: searchFocused))
        .popover(isPresented: $isShowingSearchPopover, arrowEdge: .bottom) {
            searchSuggestionsPopover
        }
    }

    private var searchSuggestionRequestID: String {
        // 用 isSearchActive 而不是 isSearchEditing：从"非活动"变"活动"时
        // 也要重启这个任务，否则第一次打字不会去取建议。
        "\(isSearchActive)|\(appState.searchKind.rawValue)|\(appState.searchText)"
    }

    // MARK: - 搜索下拉的可见性

    /// 是否有任何"正在搜索"的迹象。三个信号取或，任一命中即算活动。
    ///
    /// 不用单一回调的理由：onAppear 会抑制 onEditingChanged(begin)，
    /// 该回调一旦被丢掉，旧实现里的 isSearchEditing 永远是 false。
    private var isSearchActive: Bool {
        // 启动期（`acceptsSearchEditingEvents == false`）系统会把搜索框临时设成
        // 第一响应者，`searchFocused` 因此短暂为真，下拉就会闪一下再消失。
        // 这段时间里的焦点不算"用户在搜索"。
        (searchFocused && acceptsSearchEditingEvents) || isSearchEditing || appState.isTextInputFocused
    }

    /// 下拉里是否有东西可展示：空输入显示搜索历史，有输入显示建议。
    private var searchPopoverHasContent: Bool {
        appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || isSearchEditing
            || !suggestionModel.suggestions.isEmpty
    }

    /// 唯一决定下拉是否可见的地方。
    private var showsSearchPopover: Bool {
        searchPopoverClosedRevision == searchPopoverCloseRevision
            && isSearchActive
            && searchPopoverHasContent
    }

    /// 已激活时再点一下搜索框，NSPopover（transient）会把这次点击当成"点在弹层外面"而自行关闭，
    /// 并把 `isShowingSearchPopover` 写回 false。可见性派生值 `showsSearchPopover` 全程为真、
    /// 没有变化，`onChange(of: showsSearchPopover)` 不会再触发，下拉就再也弹不出来。
    /// 点击不应该改变激活状态，所以在这里把被系统关掉的下拉补回去。
    /// 绑定值的回写时机不固定，分两次检查。
    private func restoreSearchPopoverIfDismissed() {
        for delay in [0.0, 0.12] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if showsSearchPopover && !isShowingSearchPopover {
                    isShowingSearchPopover = true
                }
            }
        }
    }

    /// 关闭下拉：版本号 +1，showsSearchPopover 立刻变假。
    private func closeSearchPopover() {
        searchPopoverCloseRevision += 1
    }

    /// 重新武装：把"已关版本"追平到"关版本"，让下拉可以再次弹出。
    /// 调用时机：聚焦、⌘K / 侧栏搜索、输入框被清空。
    private func rearmSearchPopoverIfNeeded() {
        searchPopoverClosedRevision = searchPopoverCloseRevision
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
        appState.isTextInputFocused = editing
        // 不再直接操作下拉可见性，只登记"该关"这一事实。
        if !editing { closeSearchPopover() }
    }

    private func deactivateSearch() {
        isSearchEditing = false
        searchFocused = false
        appState.isTextInputFocused = false
        closeSearchPopover()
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
                .pointerCursor()

            Button(action: deleteAction) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
                .pointerCursor()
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
                .pointerCursor()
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
                .pointerCursor()
        .onHover { hovered in
            withAnimation(.easeOut(duration: 0.1)) { isHovered = hovered }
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
                .pointerCursor()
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
