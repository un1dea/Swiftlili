import AppKit
import SwiftUI
import SwiftliliKit

/// 工具栏里的搜索框。比 `NSSearchField` 多两件事：
/// 1. 取得焦点时通知外部（弹出历史 / 联想）；已有焦点时再点一下也通知，因为弹层可能已被系统收起。
/// 2. 暴露“正在编辑”状态，避免刷新时覆盖用户正在输入的文字。
final class SuggestingSearchField: NSSearchField {
    var onFocus: (() -> Void)?

    var isEditing: Bool { currentEditor() != nil }

    /// 只有用户主动操作才允许取得焦点：点击、⌘K（`focus()`）、Tab。
    ///
    /// 侧栏折叠时原来持有焦点的侧栏列表消失，AppKit 会把焦点交给键盘循环里的下一个控件 ——
    /// 就是这个搜索框，于是一折叠侧栏就自动激活搜索并弹出下拉。拒绝非用户发起的焦点即可。
    private var userInitiated = false

    override func becomeFirstResponder() -> Bool {
        let tab = NSApp.currentEvent.map { $0.type == .keyDown && $0.keyCode == 48 } ?? false
        guard userInitiated || tab else { return false }
        let ok = super.becomeFirstResponder()
        if ok { DispatchQueue.main.async { [weak self] in self?.onFocus?() } }
        return ok
    }

    /// 程序化聚焦（⌘K / 搜索命令）。
    func focus() {
        userInitiated = true
        window?.makeFirstResponder(self)
        userInitiated = false
    }

    private var clickMonitor: Any?

    /// 已在编辑时，点击会被字段编辑器（NSTextView）接走，`mouseDown` 收不到；
    /// 用本地事件监视器兜底，保证再点一下搜索框总能重新弹出历史 / 联想。
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
        guard window != nil else { return }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, event.window === self.window, self.window != nil else { return event }
            let point = self.convert(event.locationInWindow, from: nil)
            if self.bounds.contains(point) {
                DispatchQueue.main.async { [weak self] in self?.onFocus?() }
            }
            return event
        }
    }

    override func mouseDown(with event: NSEvent) {
        userInitiated = true
        super.mouseDown(with: event)
        userInitiated = false
        onFocus?()
    }
}

@MainActor
final class SearchSuggestionModel: ObservableObject {
    @Published private(set) var suggestions: [String] = []
    private var task: Task<Void, Never>?

    func update(keyword: String) {
        task?.cancel()
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { suggestions = []; return }
        task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)   // 防抖
            guard !Task.isCancelled else { return }
            await self?.load(trimmed)
        }
    }

    private func load(_ keyword: String) async {
        do {
            let response = try await APIClient.shared.send(SearchSuggestionEndpoint(keyword: keyword))
            guard !Task.isCancelled, response.code == 0 else { return }
            var seen = Set<String>()
            suggestions = (response.result?.tag ?? [])
                .map { $0.value.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
                .prefix(8).map { $0 }
        } catch {
            guard !Task.isCancelled else { return }
            suggestions = []
        }
    }

    func clear() { task?.cancel(); suggestions = [] }
}

/// 管理搜索下拉。`.semitransient`：不抢走搜索框的键盘焦点，点到外面才会收起。
@MainActor
final class SearchSuggestionsPresenter {
    private let appState: AppState
    private weak var field: NSSearchField?
    private let model = SearchSuggestionModel()
    private let popover = NSPopover()
    private let choose: () -> Void

    init(appState: AppState, field: NSSearchField, choose: @escaping () -> Void) {
        self.appState = appState
        self.field = field
        self.choose = choose
        popover.behavior = .semitransient
        let view = SearchSuggestionsView(model: model) { [weak self] query in
            self?.appState.searchText = query
            self?.field?.stringValue = query
            self?.choose()
        }.environmentObject(appState)
        popover.contentViewController = NSHostingController(rootView: view)
    }

    func present() {
        guard let field, field.window != nil else { return }
        // 输入框里已有内容（如搜索提交后再点回搜索框）：重新取联想，否则会显示"没有建议"。
        if !appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            model.update(keyword: appState.searchText)
        }
        guard !popover.isShown else { return }
        // 只让出现 / 收起带系统动画；显示之后关掉，否则边打字边换联想时弹层尺寸会跟着一直做动画。
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.show(relativeTo: field.bounds, of: field, preferredEdge: .minY)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak popover] in popover?.animates = false }
    }

    func textChanged() {
        model.update(keyword: appState.searchText)
        present()
    }

    func dismiss() {
        if popover.isShown {
            popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            popover.performClose(nil)
        }
        model.clear()
    }
}

private struct SearchSuggestionsView: View {
    @ObservedObject var model: SearchSuggestionModel
    @EnvironmentObject private var appState: AppState
    let choose: (String) -> Void

    private var keyword: String { appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if keyword.isEmpty {
                header("搜索历史")
                if appState.searchHistory.isEmpty {
                    empty("暂无搜索历史")
                } else {
                    ForEach(appState.searchHistory, id: \.self) { query in
                        row(query, symbol: "clock.arrow.circlepath", trailing: {
                            Button { appState.removeSearchHistory(query) } label: {
                                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                            }
                            .buttonStyle(.plain)
                            .help("删除这条历史")
                        })
                    }
                }
            } else {
                header("搜索建议")
                if model.suggestions.isEmpty {
                    empty("没有建议")
                } else {
                    ForEach(model.suggestions, id: \.self) { s in
                        row(s, symbol: "magnifyingglass", trailing: { EmptyView() })
                    }
                }
            }
        }
        .padding(.vertical, 6)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.vertical, 5)
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity).padding(.vertical, 14)
    }

    private func row<T: View>(_ title: String, symbol: String, @ViewBuilder trailing: () -> T) -> some View {
        SuggestionRow(title: title, symbol: symbol, trailing: trailing(), choose: { choose(title) })
    }
}

/// 一行建议 / 历史：鼠标悬停时整行高亮（强调色底 + 白字）。
private struct SuggestionRow<T: View>: View {
    let title: String
    let symbol: String
    let trailing: T
    let choose: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(hovering ? Color.white : Color.secondary).frame(width: 16)
            Text(title).lineLimit(1)
            Spacer(minLength: 8)
            trailing.foregroundStyle(hovering ? Color.white : Color.secondary.opacity(0.7))
        }
        .foregroundStyle(hovering ? Color.white : Color.primary)
        .padding(.horizontal, 8).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(hovering ? Color.accentColor : Color.clear))
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: choose)
    }
}
