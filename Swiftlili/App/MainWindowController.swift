import AppKit
import Combine
import SwiftUI
import SwiftliliKit

extension NSToolbarItem.Identifier {
    static let back = NSToolbarItem.Identifier("swiftlili.back")
    static let close = NSToolbarItem.Identifier("swiftlili.close")
    static let search = NSToolbarItem.Identifier("swiftlili.search")
    static let account = NSToolbarItem.Identifier("swiftlili.account")
    static let refresh = NSToolbarItem.Identifier("swiftlili.refresh")
    static let compose = NSToolbarItem.Identifier("swiftlili.compose")
    static let bangumiTabs = NSToolbarItem.Identifier("swiftlili.bangumiTabs")
    static let messageTabs = NSToolbarItem.Identifier("swiftlili.messageTabs")
    static let popularTabs = NSToolbarItem.Identifier("swiftlili.popularTabs")
    static let liveTabs = NSToolbarItem.Identifier("swiftlili.liveTabs")
    static let historyTabs = NSToolbarItem.Identifier("swiftlili.historyTabs")
    static let followTabs = NSToolbarItem.Identifier("swiftlili.followTabs")
    static let favoriteFolders = NSToolbarItem.Identifier("swiftlili.favoriteFolders")
    static let inspectorTracking = NSToolbarItem.Identifier("swiftlili.inspectorTracking")
    static let inspectorToggle = NSToolbarItem.Identifier("swiftlili.inspectorToggle")
}

/// 主窗口：`NSSplitViewController`（侧栏 + 内容）+ `NSToolbar`，两列内容是 SwiftUI。
///
/// 标题、副标题、工具栏按钮全部由这里设置，页面视图里不再出现 `.toolbar` / `.searchable`。
/// 状态来自 `AppState`（`ObservableObject`），用 Combine 驱动刷新 —— 这样 macOS 12 也能跑，
/// 不依赖 macOS 14 才有的 `@Observable`。
@MainActor
final class MainWindowController: NSObject, NSToolbarDelegate, NSSearchFieldDelegate, NSWindowDelegate {
    static var shared: MainWindowController!

    let appState: AppState
    let settings: SettingsStore
    let window: NSWindow
    let splitViewController = MainSplitViewController()
    private var sidebarItem: NSSplitViewItem!
    private var inspectorItem: NSSplitViewItem!
    private var isRestoringLayout = true
    static let inspectorMinWidth: CGFloat = 300
    static let inspectorMaxWidth: CGFloat = 560
    static let inspectorDefaultWidth: CGFloat = 360

    private let toolbar = NSToolbar(identifier: "Main.Toolbar")
    private var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
    private var cancellables = Set<AnyCancellable>()
    private var settingsWindow: NSWindow?
    private var loginSheet: NSWindow?
    private var avatarTask: Task<Void, Never>?
    private var avatarURL: URL?
    private let searchItem = NSSearchToolbarItem(itemIdentifier: .search)
    private let searchField = SuggestingSearchField()
    private lazy var suggestions = SearchSuggestionsPresenter(appState: appState, field: searchField) { [weak self] in
        self?.submitSearch()
    }

    init(appState: AppState, settings: SettingsStore) {
        self.appState = appState
        self.settings = settings

        let sidebar = NSHostingController(rootView: SidebarView().environmentObject(appState))
        let detail = NSHostingController(rootView:
            DetailRoot().environmentObject(appState).environmentObject(settings))
        if #available(macOS 13.0, *) {
            sidebar.sizingOptions = []
            detail.sizingOptions = []
        }
        if #available(macOS 14.0, *) {
            sidebar.sceneBridgingOptions = []
            detail.sceneBridgingOptions = []
        }

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 190
        sidebarItem.maximumThickness = 260
        sidebarItem.canCollapse = true
        let detailItem = NSSplitViewItem(viewController: detail)
        detailItem.minimumThickness = 480

        // 右侧栏（检查器）：视频页的评论 / 相关推荐 / 选集，直播间的消息。
        // 它是窗口的第三个分栏项：可以拖分隔线调宽、可以折叠，不是悬浮在内容上的卡片。
        let inspector = NSHostingController(rootView:
            InspectorRoot().environmentObject(appState).environmentObject(settings))
        if #available(macOS 13.0, *) { inspector.sizingOptions = [] }
        if #available(macOS 14.0, *) { inspector.sceneBridgingOptions = [] }
        let inspectorItem: NSSplitViewItem
        if #available(macOS 14.0, *) {
            inspectorItem = NSSplitViewItem(inspectorWithViewController: inspector)   // macOS 26 上自带 Liquid Glass 检查器样式
        } else {
            inspectorItem = NSSplitViewItem(viewController: inspector)
        }
        inspectorItem.minimumThickness = Self.inspectorMinWidth
        inspectorItem.maximumThickness = Self.inspectorMaxWidth
        inspectorItem.canCollapse = true
        inspectorItem.isCollapsed = true
        // 窗口变宽 / 变窄时让内容区伸缩，右侧栏保持用户拖出来的宽度。
        inspectorItem.holdingPriority = NSLayoutConstraint.Priority(rawValue: 261)

        self.sidebarItem = sidebarItem
        self.inspectorItem = inspectorItem
        splitViewController.addSplitViewItem(sidebarItem)
        splitViewController.addSplitViewItem(detailItem)
        splitViewController.addSplitViewItem(inspectorItem)
        // 不用 NSSplitView 的 autosave：右侧栏会随页面自动折叠 / 展开，autosave 会把"折叠"当成用户的选择存下来。
        // 侧栏、右侧栏的宽度和开关都由 `saveLayout()` / `restoreLayout()` 自己管。
        if UserDefaults.standard.bool(forKey: "sidebarCollapsed") { sidebarItem.isCollapsed = true }

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.contentViewController = splitViewController
        window.setContentSize(NSSize(width: 1180, height: 760))
        window.contentMinSize = NSSize(width: 900, height: 600)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.toolbarStyle = .unified
        // 内容滚到工具栏下面时靠材质 / 边缘效果自然过渡，不再画一条硬分隔线。
        window.titlebarSeparatorStyle = .none
        window.titlebarAppearsTransparent = true
        window.setFrameAutosaveName("Swiftlili.MainWindow")
        if !window.setFrameUsingName("Swiftlili.MainWindow") { window.center() }

        super.init()
        window.delegate = self
        splitViewController.onDidResize = { [weak self] in self?.splitViewDidResize() }
        buildItems()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        window.toolbar = toolbar

        appState.onSelectionChange = { [weak self] in self?.refreshInspector(animated: false) }
        // 任何状态变化都在下一个主线程轮次刷新一次；refresh 是幂等的，只写变化了的属性。
        appState.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        PlaybackController.shared.$isVideoFullscreen
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] on in self?.videoFullscreenChanged(on) }
            .store(in: &cancellables)
        settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshAppearance() }
            .store(in: &cancellables)
        refresh()
        refreshAppearance()
    }

    // MARK: Actions

    /// App 在后台时把窗口带到最前（例如点了系统画中画窗口上的「回到应用」）。
    /// macOS 14 起后台的 App 不能用 `NSApp.activate` 自己切到最前，要请系统来打开，和点程序坞图标一样。
    func showFromBackground() {
        show()
        guard !NSApp.isActive else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
    }

    func show() {
        let isReopening = !window.isVisible
        if window.isMiniaturized { window.deminiaturize(nil) }
        // 重新打开时不走系统的弹出动画：动画期间侧栏带主题色的图标会消失两次（系统问题，换图标写法照样）。
        // 只在这一次关掉，关窗动画照旧。
        let animation = window.animationBehavior
        if isReopening { window.animationBehavior = .none }
        window.makeKeyAndOrderFront(nil)
        if isReopening { DispatchQueue.main.async { [window] in window.animationBehavior = animation } }
        NSApp.activate(ignoringOtherApps: true)
        fixLegacySidebarInset()
        if isReopening { nudgeLegacyLayout() }
        if isRestoringLayout {
            // 窗口第一次排版完之后，恢复上次拖出来的侧栏宽度。
            DispatchQueue.main.async { [weak self] in self?.restoreLayout() }
        }
    }

    // MARK: macOS 12：侧栏顶部与红绿灯重叠

    /// macOS 12 上，侧栏里的列表窗口刚打开时拿不到标题栏的安全区（进出一次全屏后系统才重新算对），
    /// 第一行会压在红绿灯下面。这里按"标题栏实际高度"补一个附加安全区，并且每次都按差值重算，
    /// 所以系统自己算对之后不会出现双倍留白。macOS 13+ 不需要。
    private func fixLegacySidebarInset() {
        guard #unavailable(macOS 13.0) else { return }
        let apply: () -> Void = { [weak self] in
            guard let self, let sidebar = self.sidebarItem?.viewController else { return }
            let titlebar = max(0, self.window.frame.height - self.window.contentLayoutRect.height)
            let extra = sidebar.view.additionalSafeAreaInsets.top
            let system = max(0, sidebar.view.safeAreaInsets.top - extra)
            let needed = max(0, titlebar - system)
            if abs(needed - extra) > 0.5 { sidebar.view.additionalSafeAreaInsets = NSEdgeInsets(top: needed, left: 0, bottom: 0, right: 0) }
        }
        apply()
        DispatchQueue.main.async(execute: apply)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: apply)
    }

    /// 实测：在 macOS 12 上，窗口出现后只要有一次真实的尺寸变化（拖动窗口边缘、进出全屏），
    /// 系统就会把侧栏的安全区算对。所以每次打开窗口后主动做一次 1pt 的尺寸变化再还原，复现这个"触发"。
    /// 只能减、不能加：窗口占满屏幕时，系统会把加高的 1pt 挡回去，尺寸没变就触发不了。
    private func nudgeLegacyLayout() {
        guard #unavailable(macOS 13.0) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.window.isVisible, !self.window.styleMask.contains(.fullScreen) else { return }
            let frame = self.window.frame
            var smaller = frame
            smaller.size.height -= 1; smaller.origin.y += 1
            self.window.setFrame(smaller, display: true, animate: false)
            self.window.setFrame(frame, display: true, animate: false)
        }
    }

    func windowDidResize(_ notification: Notification) {
        fixLegacySidebarInset()
        updateSwitcherWidth()
    }

    /// 工具栏切换器可用的宽度 = 内容区宽度减去后退按钮，再减去右边的刷新、搜索框（压缩后）和头像。
    private func updateSwitcherWidth() {
        let leading = sidebarItem.isCollapsed ? 170 : sidebarItem.viewController.view.frame.width
        let content = window.frame.width - leading
        // 内容区很窄时搜索框本来就会收成按钮，省出来的宽度给切换器。
        let width = max(content - 60 - (content < 720 ? 170 : 330), 120)
        if ToolbarSpace.shared.switcherWidth != width { ToolbarSpace.shared.switcherWidth = width }
    }
    // 视频全屏的过渡动画自己做（`FullscreenTransition`）；普通的窗口全屏返回 nil，走系统动画。
    func customWindowsToEnterFullScreen(for window: NSWindow) -> [NSWindow]? {
        PlaybackController.shared.fullscreenAnimationWindows(for: window, entering: true)
    }
    func window(_ window: NSWindow, startCustomAnimationToEnterFullScreenWithDuration duration: TimeInterval) {
        PlaybackController.shared.startFullscreenAnimation(in: window, entering: true, duration: duration)
    }
    func customWindowsToExitFullScreen(for window: NSWindow) -> [NSWindow]? {
        PlaybackController.shared.fullscreenAnimationWindows(for: window, entering: false)
    }
    func window(_ window: NSWindow, startCustomAnimationToExitFullScreenWithDuration duration: TimeInterval) {
        PlaybackController.shared.startFullscreenAnimation(in: window, entering: false, duration: duration)
    }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { PlaybackController.shared.finishTransition(window) }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { PlaybackController.shared.finishTransition(window) }

    func windowDidEnterFullScreen(_ notification: Notification) { fixLegacySidebarInset() }
    func windowDidExitFullScreen(_ notification: Notification) {
        // 晚一轮：等系统把退出全屏的收尾做完。
        DispatchQueue.main.async { [window] in PlaybackController.shared.restoreToolbarAfterAnimatedExit(window) }
        fixLegacySidebarInset()
    }

    // MARK: 视频全屏：两侧栏无动画收起，画面铺满

    private var isVideoFullscreen = false
    private var fullscreenSettleUntil = Date.distantPast
    private var sidebarWasOpen = false

    /// 进入视频全屏：侧栏和右侧栏**无动画**直接收起，播放器铺满内容区；退出时直接恢复进入前的状态。
    /// 这是程序动作，不是用户拖动，所以期间不记录宽度和开合（`isApplyingWidth`）。
    func videoFullscreenChanged(_ on: Bool) {
        guard on != isVideoFullscreen else { return }
        isVideoFullscreen = on
        fullscreenSettleUntil = Date().addingTimeInterval(1.5)
        FlightRecorder.log("主窗口收到全屏状态=\(on)，开始\(on ? "收起" : "恢复")两侧栏")
        guard !isRestoringLayout else { return }
        isApplyingWidth = true
        if on {
            sidebarWasOpen = !sidebarItem.isCollapsed
            sidebarItem.isCollapsed = true
            inspectorItem.isCollapsed = true
        } else {
            if sidebarWasOpen { sidebarItem.isCollapsed = false }
            refreshInspector(animated: false)     // 按页面和用户设置决定右侧栏开不开，并恢复记住的宽度
        }
        FlightRecorder.log("两侧栏\(on ? "已收起" : "已恢复")")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.isApplyingWidth = false }
    }

    // MARK: 分栏：宽度记忆、右侧栏开合

    private var inspectorAvailable: Bool { appState.selection == .video || appState.selection == .liveRoom }

    private func restoreLayout() {
        defer { isRestoringLayout = false }
        let defaults = UserDefaults.standard
        let sidebarWidth = defaults.double(forKey: "sidebarWidth")
        if !sidebarItem.isCollapsed, sidebarWidth >= 190 {
            splitViewController.splitView.setPosition(CGFloat(sidebarWidth), ofDividerAt: 0)
        }
        refreshInspector(animated: false)
    }

    private var inspectorWidth: CGFloat {
        let saved = CGFloat(UserDefaults.standard.double(forKey: "inspectorWidth"))
        return min(max(saved > 0 ? saved : Self.inspectorDefaultWidth, Self.inspectorMinWidth), Self.inspectorMaxWidth)
    }

    /// 页面决定右侧栏"能不能有"（只有视频页、直播间），用户决定"开不开"（`appState.isInspectorOpen`）。
    ///
    /// 用户手动开合时滑动；换页时（`animated: false`）宽度一步到位、内容淡入：
    /// 滑动会让内容区每一帧都重排，和进出小窗的动画撞在一起就掉帧。
    private func refreshInspector(animated: Bool = true) {
        guard !isRestoringLayout else { return }
        let wantsOpen = inspectorAvailable && appState.isInspectorOpen && !isVideoFullscreen
        guard inspectorItem.isCollapsed == wantsOpen else { return }
        if wantsOpen {
            // 展开的瞬间分栏是默认宽度，不能把它当成用户拖出来的宽度记下来：等恢复完再开始记。
            isApplyingWidth = true
            ensureWindowFitsInspector()
            if animated {
                inspectorItem.animator().isCollapsed = false
            } else {
                // 刚展开时 `setPosition` 不生效，先把宽度范围锁成记住的值，第一次排版就是最终宽度。
                inspectorItem.minimumThickness = inspectorWidth
                inspectorItem.maximumThickness = inspectorWidth
                inspectorItem.isCollapsed = false
                fadeInInspector()
            }
            // 展开动画结束后恢复上次的宽度（分隔线在检查器左边，位置 = 总宽 - 检查器宽 - 分隔线厚度）。
            applyInspectorWidthWhenExpanded(attempt: 0)
        } else {
            if animated { inspectorItem.animator().isCollapsed = true } else { inspectorItem.isCollapsed = true }
        }
    }

    private var isApplyingWidth = false

    private func fadeInInspector() {
        let view = inspectorItem.viewController.view
        view.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            view.animator().alphaValue = 1
        }
    }

    /// 展开动画 / 页面首次排版期间分栏可能还没到位：每 0.1 秒看一次，展开且有宽度了再设（最多等 2 秒）。
    private func applyInspectorWidthWhenExpanded(attempt: Int) {
        let ready = !inspectorItem.isCollapsed && inspectorItem.viewController.view.frame.width > 1
        if ready, attempt >= 2 {            // 至少等 0.2 秒，让展开动画走完
            applyInspectorWidth()
        } else if attempt < 20 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.applyInspectorWidthWhenExpanded(attempt: attempt + 1)
            }
        } else {
            applyInspectorWidth(attempt: 20)
        }
    }

    /// 把右侧栏设成记住的宽度，并**验证**：分栏刚展开时 `setPosition` 会被忽略（动画 / 首次排版还没结束），
    /// 所以每 0.1 秒试一次，直到实际宽度到位（最多 2 秒）。
    private func applyInspectorWidth(attempt: Int = 0) {
        isApplyingWidth = true
        if inspectorItem.minimumThickness != Self.inspectorMinWidth { inspectorItem.minimumThickness = Self.inspectorMinWidth }
        if inspectorItem.maximumThickness != Self.inspectorMaxWidth { inspectorItem.maximumThickness = Self.inspectorMaxWidth }
        guard !inspectorItem.isCollapsed else { isApplyingWidth = false; return }
        let target = inspectorWidth
        let split = splitViewController.splitView
        let actual = inspectorItem.viewController.view.frame.width
        if abs(actual - target) <= 1 || attempt >= 20 {
            DispatchQueue.main.async { [weak self] in self?.isApplyingWidth = false }
            return
        }
        split.setPosition(split.bounds.width - target - split.dividerThickness, ofDividerAt: 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.applyInspectorWidth(attempt: attempt + 1)
        }
    }

    /// 打开右侧栏时窗口不够宽就向右长出来，别把内容区挤到比最小宽度还窄。
    private func ensureWindowFitsInspector() {
        let sidebar: CGFloat = sidebarItem.isCollapsed ? 0 : max(sidebarItem.viewController.view.frame.width, 190)
        let needed = sidebar + 480 + inspectorWidth + 2
        let current = window.contentLayoutRect.width
        guard current < needed, !window.styleMask.contains(.fullScreen) else { return }
        var frame = window.frame
        frame.size.width += needed - current
        if let screen = window.screen?.visibleFrame, frame.maxX > screen.maxX { frame.origin.x = max(screen.minX, screen.maxX - frame.width) }
        window.setFrame(frame, display: true, animate: true)
    }

    /// 用户拖分隔线、折叠 / 展开分栏之后：把状态记下来。
    private func splitViewDidResize() {
        updateSwitcherWidth()
        // 视频全屏期间、以及全屏进出的系统动画结束前，分栏的收起 / 恢复都是程序动作，不是用户的选择：不记录。
        guard !isRestoringLayout, !isApplyingWidth, !isVideoFullscreen, Date() > fullscreenSettleUntil else { return }
        let defaults = UserDefaults.standard
        defaults.set(sidebarItem.isCollapsed, forKey: "sidebarCollapsed")
        if !sidebarItem.isCollapsed { defaults.set(Double(sidebarItem.viewController.view.frame.width), forKey: "sidebarWidth") }
        guard inspectorAvailable else { return }
        if inspectorItem.isCollapsed {
            // 用户把右侧栏拖到底折叠了。
            if appState.isInspectorOpen { appState.isInspectorOpen = false }
        } else {
            if !appState.isInspectorOpen { appState.isInspectorOpen = true }
            let width = inspectorItem.viewController.view.frame.width
            if width >= Self.inspectorMinWidth { defaults.set(Double(width), forKey: "inspectorWidth") }
        }
    }

    #if DEBUG
    func debugSetInspectorWidth(_ width: CGFloat) {
        let split = splitViewController.splitView
        split.setPosition(split.bounds.width - width - split.dividerThickness, ofDividerAt: 1)
    }
    func debugReport() {
        let split = splitViewController.splitView
        let widths = splitViewController.splitViewItems.map { Int($0.viewController.view.frame.width) }
        let text = "widths=\(widths) sidebarCollapsed=\(sidebarItem.isCollapsed) inspectorCollapsed=\(inspectorItem.isCollapsed) saved=\(UserDefaults.standard.double(forKey: "inspectorWidth")) open=\(appState.isInspectorOpen) window=\(Int(window.frame.width))"
        try? text.write(toFile: "/tmp/swiftlili-layout.txt", atomically: true, encoding: .utf8)
    }
    #endif

    func toggleInspector() {
        guard inspectorAvailable else { return }
        appState.isInspectorOpen.toggle()
    }

    func toggleSidebar() { splitViewController.toggleSidebar(nil) }

    func showSettings() {
        if settingsWindow == nil {
            // 工具栏式标签（图标在标题栏里），与系统设置、Safari 设置同一种窗口。
            let tabs = SettingsTabViewController()
            tabs.tabStyle = .toolbar
            for pane in SettingsPane.allCases {
                let host = NSHostingController(rootView:
                    SettingsView(pane: pane).environmentObject(appState).environmentObject(settings))
                if #available(macOS 13.0, *) { host.sizingOptions = [] }
                host.title = pane.title
                let item = NSTabViewItem(viewController: host)
                item.label = pane.title
                item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
                tabs.addTabViewItem(item)
            }
            let w = NSWindow(contentViewController: tabs)
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            settingsWindow = w
            sizeSettingsPanes()
            // 先定好第一页的高度再居中。
            if let size = tabs.tabViewItems.first?.viewController?.preferredContentSize { w.setContentSize(size) }
            w.center()
        } else {
            // 内容会变（登录 / 退出），每次打开重新量。
            sizeSettingsPanes()
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// 每页的窗口高度按内容实际量出来，打开就能看全；比屏幕还高时停在屏幕高度，表单自己滚动。
    private func sizeSettingsPanes() {
        guard let tabs = settingsWindow?.contentViewController as? NSTabViewController else { return }
        // 100：标题栏和工具栏。
        let maxHeight = ((settingsWindow?.screen ?? NSScreen.main)?.visibleFrame.height ?? 900) - 100
        for (pane, item) in zip(SettingsPane.allCases, tabs.tabViewItems) {
            let probe = NSHostingView(rootView:
                SettingsView(pane: pane, measuring: true).environmentObject(appState).environmentObject(settings))
            // 弹幕页内容长，只给到「过滤」一组的高度，下面的屏蔽词滚动着看。
            let limit = pane == .danmaku ? min(500, maxHeight) : maxHeight
            item.viewController?.preferredContentSize = NSSize(width: 520, height: min(ceil(probe.fittingSize.height), limit))
        }
    }

    @objc private func goBack() { appState.goBack() }

    @objc func closeContent() {
        PlaybackController.shared.close()
        if appState.selection == .video { appState.closeVideoToOrigin() } else { appState.goBack() }
    }

    @objc private func inspectorAction() { toggleInspector() }

    @objc private func refreshPage() { appState.requestRefresh() }

    @objc private func logIn() { appState.isShowingLogin = true }

    @objc private func logOut() { Task { await appState.logout() } }

    private func submitSearch() {
        appState.submitSearch()
        suggestions.dismiss()
        window.makeFirstResponder(nil)
    }

    func focusSearch() {
        searchField.focus()
    }

    // MARK: Toolbar

    /// 侧栏列之外的、始终存在的部分。`.sidebarTrackingSeparator` 之前的内容属于侧栏那一段工具栏，
    /// 开头的弹性空白把开关推到侧栏右缘、分割线旁，与「照片」一致。
    private let fixedHead: [NSToolbarItem.Identifier] = [.flexibleSpace, .toggleSidebar, .sidebarTrackingSeparator]

    /// 有「刷新」的页面（工具栏按钮与 ⌘R）。
    private static let refreshablePages: Set<AppDestination> = [.home, .popular, .dynamic, .live, .history, .watchLater, .favorites, .following, .follows, .messages]

    /// 能发动态的页面（工具栏按钮；菜单里的「发动态」随处可用）。
    private static let composablePages: Set<AppDestination> = [.dynamic, .following, .profile]

    private func desiredIdentifiers() -> [NSToolbarItem.Identifier] {
        var ids = fixedHead
        ids.append(.back)
        if appState.selection == .video || appState.selection == .liveRoom { ids.append(.close) }
        if let switcher = switcherIdentifier { ids.append(switcher) }
        // 弹性空白放在刷新前面：有切换器的页面不显示标题，刷新仍要靠右。
        ids.append(.flexibleSpace)
        if Self.composablePages.contains(appState.selection), appState.user != nil { ids.append(.compose) }
        if Self.refreshablePages.contains(appState.selection) { ids.append(.refresh) }
        ids.append(.search)
        ids.append(.account)
        if inspectorAvailable {
            // 分隔条之后的按钮落在右侧栏那一栏的上方（与「邮件」「备忘录」的检查器开关同一个位置）。
            ids.append(.inspectorTracking)
            ids.append(.inspectorToggle)
        }
        return ids
    }

    /// 占标题位置的页面切换器。
    private var switcherIdentifier: NSToolbarItem.Identifier? {
        switch appState.selection {
        case .bangumi: return .bangumiTabs
        case .popular: return .popularTabs
        case .live: return .liveTabs
        case .history: return .historyTabs
        case .follows: return .followTabs
        case .messages: return appState.user == nil ? nil : .messageTabs
        // 没有收藏夹（还在加载、没登录）时照常显示标题。
        case .favorites: return LibraryViewModel.store(for: .favorites).folders.isEmpty ? nil : .favoriteFolders
        default: return nil
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { desiredIdentifiers() }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        fixedHead + [.back, .close, .bangumiTabs, .popularTabs, .liveTabs, .historyTabs, .followTabs, .messageTabs, .favoriteFolders, .compose, .refresh, .flexibleSpace, .search, .account, .inspectorTracking, .inspectorToggle]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == .sidebarTrackingSeparator {
            return NSTrackingSeparatorToolbarItem(
                identifier: id, splitView: splitViewController.splitView, dividerIndex: 0)
        }
        if id == .inspectorTracking {
            return NSTrackingSeparatorToolbarItem(identifier: id, splitView: splitViewController.splitView, dividerIndex: 1)
        }
        return items[id]
    }

    private func buildItems() {
        let back = NSToolbarItem(itemIdentifier: .back)
        back.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "后退")
        back.label = "后退"; back.paletteLabel = "后退"; back.toolTip = "后退 (⌘[)"
        back.target = self; back.action = #selector(goBack)
        back.isBordered = true; back.autovalidates = false
        if #available(macOS 13.0, *) { back.isNavigational = true }   // 导航按钮放在标题的左边
        items[.back] = back

        let close = NSToolbarItem(itemIdentifier: .close)
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "关闭")
        close.label = "关闭"; close.paletteLabel = "关闭"
        close.target = self; close.action = #selector(closeContent)
        close.isBordered = true; close.autovalidates = false
        if #available(macOS 13.0, *) { close.isNavigational = true }
        items[.close] = close

        let refresh = NSToolbarItem(itemIdentifier: .refresh)
        refresh.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "刷新")
        refresh.label = "刷新"; refresh.paletteLabel = "刷新"; refresh.toolTip = "刷新 (⌘R)"
        refresh.target = self; refresh.action = #selector(refreshPage)
        refresh.isBordered = true; refresh.autovalidates = false
        items[.refresh] = refresh

        let compose = NSToolbarItem(itemIdentifier: .compose)
        compose.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: "发动态")
        compose.label = "发动态"; compose.paletteLabel = "发动态"; compose.toolTip = "发动态 (⌘N)"
        compose.target = self; compose.action = #selector(composeDynamic)
        compose.isBordered = true; compose.autovalidates = false
        items[.compose] = compose

        // 番剧的分区切换，占标题的位置。
        let tabs = NSToolbarItem(itemIdentifier: .bangumiTabs)
        tabs.label = "番剧分区"; tabs.paletteLabel = "番剧分区"
        tabs.view = ToolbarHostingView(rootView: BangumiTabBar())
        tabs.visibilityPriority = .high          // 窗口变窄时先压缩搜索框
        items[.bangumiTabs] = tabs

        addSwitcher(.popularTabs, "榜单栏目", PopularToolbarTabs())
        addSwitcher(.liveTabs, "直播分区", LiveToolbarTabs())
        addSwitcher(.historyTabs, "历史类型", HistoryToolbarTabs())
        addSwitcher(.followTabs, "追番分类", BangumiFollowToolbarTabs())
        addSwitcher(.messageTabs, "消息分类", MessagesToolbarTabs())
        addSwitcher(.favoriteFolders, "收藏夹", FavoriteFolderToolbarMenu())
        // 收藏夹列表到了才有这一项。
        foldersObserver = LibraryViewModel.store(for: .favorites).$folders
            .map(\.isEmpty).removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }

        searchField.placeholderString = "搜索视频 / UP 主"
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchFieldAction)
        searchField.sendsSearchStringImmediately = false
        searchField.sendsWholeSearchString = true  // 只在按下回车时触发搜索，输入过程中不触发
        searchField.onFocus = { [weak self] in self?.suggestions.present() }
        searchField.onClear = { [weak self] in
            self?.appState.searchText = ""
            self?.suggestions.textChanged()
        }
        searchItem.searchField = searchField
        searchItem.label = "搜索"; searchItem.paletteLabel = "搜索"
        if #available(macOS 13.0, *) { searchItem.preferredWidthForSearchField = 300 }
        items[.search] = searchItem

        let inspector = NSToolbarItem(itemIdentifier: .inspectorToggle)
        inspector.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: "右侧栏")
        inspector.label = "右侧栏"; inspector.paletteLabel = "右侧栏"; inspector.toolTip = "显示或隐藏右侧栏 (⌥⌘I)"
        inspector.target = self; inspector.action = #selector(inspectorAction)
        inspector.isBordered = true; inspector.autovalidates = false
        items[.inspectorToggle] = inspector

        let account = NSToolbarItem(itemIdentifier: .account)
        account.label = "账号"; account.paletteLabel = "账号"
        accountButton.isBordered = false
        accountButton.imageScaling = .scaleProportionallyUpOrDown
        accountButton.target = self
        accountButton.action = #selector(accountAction)
        accountButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            accountButton.widthAnchor.constraint(equalToConstant: 30 + AvatarButton.trailingSpace),
            accountButton.heightAnchor.constraint(equalToConstant: 30),
        ])
        account.view = accountButton
        items[.account] = account
    }

    private func addSwitcher<V: View>(_ id: NSToolbarItem.Identifier, _ label: String, _ view: V) {
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = label; item.paletteLabel = label
        item.view = ToolbarHostingView(rootView: view)
        item.visibilityPriority = .high
        items[id] = item
    }
    private var foldersObserver: AnyCancellable?

    @objc private func searchFieldAction() {
        // 点叉号清除时也会走到这里，且不一定先有 `controlTextDidChange`：模型里还是旧词，直接提交就会把旧词再搜一遍。
        appState.searchText = searchField.stringValue
        guard !searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            suggestions.textChanged()
            return
        }
        submitSearch()
    }

    // 搜索框文字 → 模型 → 联想
    func controlTextDidChange(_ obj: Notification) {
        appState.searchText = searchField.stringValue
        suggestions.textChanged()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        suggestions.dismiss()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            suggestions.dismiss(); window.makeFirstResponder(nil); return true
        }
        return false
    }

    /// 与菜单栏、页面共用同一份 `appState`；这里只把状态写到 AppKit 控件上。
    private func refresh() {
        let page = appState.selection
        let title = appState.titleOverride ?? page.title
        if window.title != title { window.title = title }

        // 番剧、直播、历史、收藏的标题位置放切换器，番剧详情页的主视觉顶到窗口上沿、标题压在画面上读不清；侧栏已经标明位置。
        // 视频页和直播间的画面下面就有标题，工具栏不重复。
        let hidesTitle = [.bangumiDetail, .video, .liveRoom].contains(page) || switcherIdentifier != nil
        if window.titleVisibility != (hidesTitle ? .hidden : .visible) { window.titleVisibility = hidesTitle ? .hidden : .visible }

        // 增减页面专属的工具栏项（NSToolbarItem.isHidden 需要 macOS 15，所以用 insert/remove）。
        updateSwitcherWidth()
        syncToolbarItems()
        refreshInspector()

        items[.back]?.isEnabled = !appState.navigationHistory.isEmpty
        items[.close]?.label = page == .liveRoom ? "关闭直播间" : "关闭视频"
        items[.close]?.toolTip = page == .liveRoom ? "关闭直播间" : "关闭视频"

        if !searchField.isEditing, searchField.stringValue != appState.searchText {
            searchField.stringValue = appState.searchText
        }
        if appState.searchFocusRequest != lastSearchFocusRequest {
            lastSearchFocusRequest = appState.searchFocusRequest
            focusSearch()
        }

        refreshAccount()
        refreshLoginSheet()
        refreshLightbox()
    }
    private var lastSearchFocusRequest = 0

    private func syncToolbarItems() {
        let desired = desiredIdentifiers()
        let current = toolbar.items.map(\.itemIdentifier)
        guard current != desired else { return }
        for index in stride(from: current.count - 1, through: 0, by: -1) where !desired.contains(current[index]) {
            toolbar.removeItem(at: index)
        }
        for (index, id) in desired.enumerated() {
            let now = toolbar.items.map(\.itemIdentifier)
            if index < now.count, now[index] == id { continue }
            toolbar.insertItem(withItemIdentifier: id, at: index)
        }
    }

    private let accountButton = AvatarButton()
    private let accountPopover = NSPopover()

    @objc private func accountAction() {
        guard let user = appState.user else { logIn(); return }
        if accountPopover.isShown { accountPopover.performClose(nil); return }
        accountPopover.behavior = .transient
        accountPopover.contentViewController = NSHostingController(rootView: AccountPopoverView(
            user: user,
            editProfile: { [weak self] in
                self?.accountPopover.performClose(nil)
                self?.showEditProfile()
            },
            logOut: { [weak self] in
                self?.accountPopover.performClose(nil)
                self?.logOut()
            },
            open: { [weak self] destination in
                guard let self else { return }
                self.accountPopover.performClose(nil)
                // 「动态」= 个人中心里的动态标签页。
                if destination == .dynamic {
                    UserViewModel.model(for: user.id).tab = .dynamics
                    self.appState.push(.profile)
                } else {
                    self.appState.push(destination)
                }
            }))
        accountPopover.show(relativeTo: accountButton.avatarRect, of: accountButton, preferredEdge: .minY)
    }

    private var composeSheet: NSWindow?

    @objc private func composeDynamic() { showDynamicComposer() }

    func showDynamicComposer() {
        guard let user = appState.user else { logIn(); return }
        guard composeSheet == nil, window.attachedSheet == nil else { return }
        show()
        let host = NSHostingController(rootView: DynamicComposeSheet(model: DynamicDraft.model(for: user.id)) { [weak self] published in
            guard let self, let sheet = self.composeSheet else { return }
            self.window.endSheet(sheet)
            self.composeSheet = nil
            guard published else { return }
            // 刚发的动态过一会儿才进列表。
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                DynamicViewModel.shared.loadedUserID = nil
                // 别的页面不用跟着刷新；进关注页时会重新取。
                if Self.composablePages.contains(self.appState.selection) { self.appState.requestRefresh() }
            }
        })
        let sheet = NSWindow(contentViewController: host)
        sheet.styleMask = [.titled]
        composeSheet = sheet
        window.beginSheet(sheet)
    }

    private var profileSheet: NSWindow?

    private func showEditProfile() {
        guard profileSheet == nil, let user = appState.user else { return }
        let host = NSHostingController(rootView: EditProfileView(avatarURL: user.avatarURL) { [weak self] saved in
            guard let self, let sheet = self.profileSheet else { return }
            self.window.endSheet(sheet)
            self.profileSheet = nil
            if saved { Task { if let fresh = try? await AuthService.shared.currentUser() { self.appState.user = fresh } } }
        })
        let sheet = NSWindow(contentViewController: host)
        sheet.styleMask = [.titled]
        profileSheet = sheet
        window.beginSheet(sheet)
    }

    private func refreshAccount() {
        if let user = appState.user {
            accountButton.toolTip = user.name
            if avatarURL != user.avatarURL {
                avatarURL = user.avatarURL
                loadAvatar(user.avatarURL)
            }
        } else {
            accountButton.toolTip = "扫码登录"
            avatarURL = nil
            avatarTask?.cancel()
            accountButton.image = NSImage(systemSymbolName: "person.crop.circle", accessibilityDescription: "账号")
            if accountPopover.isShown { accountPopover.performClose(nil) }
        }
    }

    private func loadAvatar(_ url: URL?) {
        avatarTask?.cancel()
        accountButton.image = NSImage(systemSymbolName: "person.crop.circle.fill", accessibilityDescription: "账号")
        guard let url else { return }
        avatarTask = Task { [weak self] in
            guard let image = try? await ImageRepository.shared.image(for: url), !Task.isCancelled else { return }
            self?.accountButton.image = Self.circular(image, side: 28)
        }
    }

    private static func circular(_ image: NSImage, side: CGFloat) -> NSImage {
        let size = NSSize(width: side, height: side)
        return NSImage(size: size, flipped: false) { rect in
            NSBezierPath(ovalIn: rect).addClip()
            image.draw(in: rect)
            return true
        }
    }

    // MARK: 图片浏览层

    private var lightboxContainer: LightboxContainerView?
    private var lightboxHost: NSHostingView<AnyView>?
    /// 评论 sheet 打开时浏览层要盖在 sheet 之上：sheet 是独立窗口，盖在主窗口上的视图会被它挡住，
    /// 所以这时改用一个挂在 sheet 下面的无边框子窗口（大小同主窗口）。
    private var lightboxWindow: NSWindow?
    private final class LightboxWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }

    /// 浏览层是盖在整个窗口内容上的一个视图（不是新窗口 / sheet）。
    private func refreshLightbox() {
        guard let state = appState.lightbox else {
            if let container = lightboxContainer {
                container.removeFromSuperview()
                lightboxContainer = nil; lightboxHost = nil
                if let overlay = lightboxWindow {
                    let parent = overlay.parent
                    parent?.removeChildWindow(overlay)
                    overlay.orderOut(nil)
                    lightboxWindow = nil
                    parent?.makeKey()
                }
                appState.isTextInputFocused = false
                window.makeFirstResponder(nil)
            }
            return
        }
        let root = AnyView(ImageLightbox(state: state).environmentObject(appState))
        if let host = lightboxHost { host.rootView = root; return }
        // 盖住整个窗口（含标题栏 / 工具栏），所以挂在内容视图的父视图（窗口的 frame view）上。
        let sheet = window.attachedSheet
        // 一律用盖在主窗口（或 sheet）上的无边框子窗口：窗口内的视图会被标题栏 / 工具栏那一条挡在下面，顶部露出一截。
        let container = LightboxContainerView(frame: NSRect(origin: .zero, size: window.frame.size))
        container.wantsLayer = true
        container.layer?.masksToBounds = true
        container.layer?.cornerCurve = .continuous
        if #available(macOS 26.0, *) { container.layer?.cornerRadius = 26 } else { container.layer?.cornerRadius = 10 }
        container.autoresizingMask = [.width, .height]
        let host = NSHostingView(rootView: root)
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        container.onKey = { [weak self] event in
            guard let self, let state = self.appState.lightbox else { return false }
            switch event.keyCode {
            case 53: NotificationCenter.default.post(name: .lightboxRequestClose, object: nil); return true                      // Esc
            case 123 where state.index > 0:                                          // ←
                NotificationCenter.default.post(name: .lightboxRequestStep, object: nil, userInfo: ["delta": -1]); return true
            case 124 where state.index < state.urls.count - 1:                       // →
                NotificationCenter.default.post(name: .lightboxRequestStep, object: nil, userInfo: ["delta": 1]); return true
            default: return event.keyCode == 123 || event.keyCode == 124            // 到头了也吞掉，不让视频跟着快进
            }
        }
        lightboxContainer = container
        lightboxHost = host
        // 浏览层打开期间：键盘归它；视频页的空格 / 方向键快捷键让开。
        appState.isTextInputFocused = true
        let parent = sheet ?? window
        let overlay = LightboxWindow(contentRect: window.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        overlay.hasShadow = false
        overlay.contentView = container
        parent.addChildWindow(overlay, ordered: .above)
        overlay.setFrame(window.frame, display: true)
        overlay.makeKeyAndOrderFront(nil)
        overlay.makeFirstResponder(container)
        lightboxWindow = overlay
    }

    // MARK: Login sheet

    private var loginCancelObserver: NSObjectProtocol?

    private func refreshLoginSheet() {
        if appState.isShowingLogin, loginSheet == nil {
            let host = NSHostingController(rootView: LoginView { [weak self] user in
                self?.appState.user = user
                self?.appState.isShowingLogin = false
            })
            let sheet = NSWindow(contentViewController: host)
            sheet.styleMask = [.titled]
            loginCancelObserver = NotificationCenter.default.addObserver(forName: .loginSheetCancelled, object: nil, queue: .main) { [weak self] _ in
                self?.appState.isShowingLogin = false
            }
            loginSheet = sheet
            window.beginSheet(sheet) { [weak self] _ in
                self?.loginSheet = nil
                self?.appState.isShowingLogin = false
            }
        } else if !appState.isShowingLogin, let sheet = loginSheet {
            window.endSheet(sheet)
        }
    }

    // MARK: Appearance

    private func refreshAppearance() {
        let target: NSAppearance? = switch settings.appearance {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
        if NSApp.appearance?.name != target?.name { NSApp.appearance = target }
    }

    func windowWillClose(_ notification: Notification) {}
}


/// 带"尺寸变了"回调的分栏控制器：用来记住用户拖出来的侧栏 / 右侧栏宽度。
final class MainSplitViewController: NSSplitViewController {
    var onDidResize: (() -> Void)?
    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        onDidResize?()
    }
}

/// 工具栏里的 SwiftUI 控件：按住拖动是在操作控件，不是拖窗口；也不按标题栏的安全区内缩。
private final class ToolbarHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { false }
    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsets() }
}

/// 工具栏的头像按钮。macOS 26 起工具栏右边距比左边窄，头像会贴着窗口边：按钮自己在右侧多占一点，和左边的返回按钮对称。
/// 不要改成外面套一层容器：系统会给非按钮的视图垫一圈玻璃底。
private final class AvatarButton: NSButton {
    static var trailingSpace: CGFloat { if #available(macOS 26.0, *) { 4 } else { 0 } }

    override class var cellClass: AnyClass? { get { Cell.self } set {} }

    var avatarRect: NSRect {
        let space = Self.trailingSpace
        return NSRect(x: userInterfaceLayoutDirection == .rightToLeft ? space : 0, y: 0, width: bounds.width - space, height: bounds.height)
    }

    private final class Cell: NSButtonCell {
        override func imageRect(forBounds rect: NSRect) -> NSRect {
            super.imageRect(forBounds: (controlView as? AvatarButton)?.avatarRect ?? rect)
        }
        override func drawImage(_ image: NSImage, withFrame frame: NSRect, in controlView: NSView) {
            super.drawImage(image, withFrame: imageRect(forBounds: controlView.bounds), in: controlView)
        }
    }
}

/// 切到更高的页面时窗口向下长，底边超出屏幕就整体上移。
private final class SettingsTabViewController: NSTabViewController {
    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.view.window, let visible = window.screen?.visibleFrame,
                  window.frame.minY < visible.minY else { return }
            var frame = window.frame
            frame.origin.y = visible.minY
            window.setFrame(frame, display: true, animate: true)
        }
    }
}
