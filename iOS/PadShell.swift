import Combine
import SwiftUI
import SwiftliliKit

/// iPad 外壳：自绘标签栏 + 各栏目页面，不用系统的侧栏 / 标签栏，iPadOS 16 起所有机型表现一致。
///
/// 版式照 iPhone Duo（`designing-for-iphone-duo.md › Vertical controls`）：控件竖排在右侧下方、靠近拇指，搜索按钮紧挨在标签栏上面
/// （「首页」除外：它顶上有搜索框）。
/// 分屏很窄时放不下竖栏，标签栏改到底部横排。
///
/// 标签栏在所有页面之上，进二级页面也不隐藏，只在视频 / 直播全屏时收起。竖排时二级页面的返回、播放 / 暂停、
/// 全屏也在这一列（`PadControls`），页面自己不再画返回按钮；横排时仍由页面自己画。
struct PadRoot: View {
    @Binding var selection: AppSection
    @EnvironmentObject private var session: SessionModel
    @EnvironmentObject private var settings: MobileSettings
    @State private var routers = Dictionary(uniqueKeysWithValues: AppSection.allCases.map { ($0, SectionRouter()) })

    var body: some View {
        GeometryReader { geo in
            let isSide = PadTabBar.isSide(width: geo.size.width)
            ZStack(alignment: isSide ? .trailing : .bottom) {
                PadSectionHost(selection: selection, page: page, activity: { routers[$0]!.activity })
                    .ignoresSafeArea()
                PadTabBar(selection: $selection, router: routers[selection]!, isSide: isSide, height: geo.size.height)
                    .ignoresSafeArea(.keyboard)
            }
            .onAppear { PadLayout.shared.isSide = isSide }
            .onChange(of: isSide) { PadLayout.shared.isSide = $0 }
            #if DEBUG
            .onAppear { PadTabBench.startIfNeeded { selection = $0 } }
            #endif
        }
        .ignoresSafeArea(.keyboard)
        .background(Color(.systemBackground).ignoresSafeArea())
    }

    /// 栏目页放在单独的 `UIHostingController` 里，SwiftUI 的环境传不进去，要在这里重新挂上。
    private func page(_ section: AppSection) -> AnyView {
        AnyView(SectionScreen(section: section, router: routers[section]!)
            .environment(\.switchSection) { selection = $0 }
            .environment(\.sectionActivity, routers[section]!.activity)
            .environmentObject(session)
            .environmentObject(settings)
            .tint(Color("AccentColor")))
    }
}

/// 标签栏是不是竖排在右侧。iPhone 上始终是 false。
@MainActor final class PadLayout: ObservableObject {
    static let shared = PadLayout()
    @Published var isSide = UIDevice.current.userInterfaceIdiom == .pad
        && PadTabBar.isSide(width: DeviceLayout.window?.bounds.width ?? 1000)
}

/// 给标签栏留安全区，挂在每个需要让位的页面上（`SectionScreen.routed`）。视频页、直播间不挂：它们自己排版，画面要铺到屏幕边缘。
/// 不能统一加在外层再让这两页抵消（安全区不接受负值）；而带着安全区，iPadOS 17 及以下的 `Menu` 会把伸进去的部分算进自己的宽度，
/// 播放器底栏的图标就偏了。
struct PadPageInsets: UIViewControllerRepresentable {
    @ObservedObject private var layout = PadLayout.shared

    final class Controller: UIViewController {
        var isSide = true { didSet { apply() } }
        override func didMove(toParent parent: UIViewController?) { super.didMove(toParent: parent); apply() }
        override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); apply() }

        private func apply() {
            // 导航栈里的这一页，不影响栈里别的页面。
            var page: UIViewController = self
            while let parent = page.parent, !(parent is UINavigationController) { page = parent }
            guard page.parent is UINavigationController else { return }
            let insets = UIEdgeInsets(top: 0, left: 0, bottom: isSide ? 0 : PadTabBar.bottomHeight, right: isSide ? PadTabBar.sideWidth : 0)
            if page.additionalSafeAreaInsets != insets { page.additionalSafeAreaInsets = insets }
        }
    }

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.isSide = layout.isSide
        controller.view.isUserInteractionEnabled = false
        return controller
    }
    func updateUIViewController(_ controller: Controller, context: Context) {
        if controller.isSide != layout.isSide { controller.isSide = layout.isSide }
    }
}

/// 二级页面放进右侧竖栏的按钮。页面用 `sideControls` 登记，出现时加入、消失时移除，最后出现的那个生效。
@MainActor final class PadControls: ObservableObject {
    static let shared = PadControls()

    struct Entry {
        let id: UUID
        var isFullscreen = false
        var back: () -> Void
        var playback: PlaybackState?
        var canFullscreen = true
    }

    @Published private(set) var entries: [Entry] = []
    var current: Entry? { entries.last }

    func set(_ entry: Entry) {
        if let i = entries.firstIndex(where: { $0.id == entry.id }) { entries[i] = entry } else { entries.append(entry) }
    }
    func remove(_ id: UUID) { entries.removeAll { $0.id == id } }

    /// 栏目首页的「发动态」，在搜索按钮上面。用 `composeControl` 登记。
    @Published private(set) var compose: (id: UUID, action: () -> Void)?
    func setCompose(_ id: UUID, _ action: @escaping () -> Void) { compose = (id, action) }
    func removeCompose(_ id: UUID) { if compose?.id == id { compose = nil } }
}

/// 各栏目的容器：第一次用到才创建，切走时只是隐藏，留在视图树里。移出再放回会让整页重算外观、安全区和列表布局，
/// 旧 iPad 上每次切换都要卡一下。控制器的出现 / 消失由这里转告；SwiftUI 的 `onAppear` / `onDisappear` / `task` 不会因为隐藏而触发，
/// 要跟着切换栏目做的事（暂停播放、刷新历史等）用 `onSectionChange`。
///
/// 标签栏占的地方作为额外安全区交给页面（iPhone Duo 的系统竖栏也是这样），列表、背景各自按安全区让位或铺满。
private struct PadSectionHost: UIViewControllerRepresentable {
    let selection: AppSection
    let page: (AppSection) -> AnyView
    let activity: (AppSection) -> SectionActivity

    final class Controller: UIViewController {
        private var pages: [AppSection: UIHostingController<AnyView>] = [:]
        private var current: UIHostingController<AnyView>?
        private var section: AppSection?
        private var isShown = false

        func show(_ section: AppSection, make: (AppSection) -> AnyView, activity: (AppSection) -> SectionActivity) {
            let next = pages[section] ?? UIHostingController(rootView: make(section))
            guard next !== current else { return }
            let previous = current
            current = next
            // 页面在这之后才处理（见 `SectionActivity`），不拖慢换页。
            if let old = self.section { activity(old).set(false) }
            activity(section).set(true)
            self.section = section

            previous?.view.endEditing(true)
            if isShown {
                previous?.beginAppearanceTransition(false, animated: false)
                next.beginAppearanceTransition(true, animated: false)
            }
            UIView.performWithoutAnimation {
                if pages[section] == nil {
                    pages[section] = next
                    addChild(next)
                    next.view.frame = view.bounds
                    view.addSubview(next.view)
                    next.didMove(toParent: self)
                } else {
                    if next.view.frame != view.bounds { next.view.frame = view.bounds }
                    next.view.isHidden = false
                }
                previous?.view.isHidden = true
            }
            if isShown {
                previous?.endAppearanceTransition()
                next.endAppearanceTransition()
            }
            setNeedsStatusBarAppearanceUpdate()
            setNeedsUpdateOfHomeIndicatorAutoHidden()
        }

        /// 只排正在显示的那一页；隐藏的等切回来再按新尺寸排，旋转时不用陪着一起算。
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            if let page = current?.view, page.frame != view.bounds { page.frame = view.bounds }
        }

        override var shouldAutomaticallyForwardAppearanceMethods: Bool { false }
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            isShown = true
            current?.beginAppearanceTransition(true, animated: animated)
        }
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); current?.endAppearanceTransition() }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            isShown = false
            current?.beginAppearanceTransition(false, animated: animated)
        }
        override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); current?.endAppearanceTransition() }

        override var childForStatusBarStyle: UIViewController? { current }
        override var childForHomeIndicatorAutoHidden: UIViewController? { current }
    }

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.show(selection, make: page, activity: activity)
    }

    /// 再点一次当前标签：回到顶部（系统标签栏的习惯）。取页面中间那个竖向列表。
    static func scrollToTop() {
        guard let window = DeviceLayout.window else { return }
        var view = window.hitTest(CGPoint(x: window.bounds.midX, y: window.bounds.midY), with: nil)
        while let candidate = view {
            if let scroll = candidate as? UIScrollView, !scroll.isPagingEnabled, scroll.contentSize.height > scroll.bounds.height {
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: -scroll.adjustedContentInset.top), animated: true)
                return
            }
            view = candidate.superview
        }
    }
}

/// 栏目此刻是不是正在显示。iPad 切走的栏目只是隐藏（`PadSectionHost`）；iPhone 用系统标签栏，这里始终不变。
@MainActor final class SectionActivity {
    private(set) var isActive = true
    let changes = PassthroughSubject<Bool, Never>()

    fileprivate func set(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        // 在 SwiftUI 更新过程中调用，状态要等这一轮结束再改；来回切得快时以最后的为准。
        DispatchQueue.main.async { [self] in if isActive == active { changes.send(active) } }
    }
}

private struct SectionActivityKey: EnvironmentKey {
    @MainActor static let always = SectionActivity()
    static var defaultValue: SectionActivity { MainActor.assumeIsolated { always } }
}

extension EnvironmentValues {
    var sectionActivity: SectionActivity {
        get { self[SectionActivityKey.self] }
        set { self[SectionActivityKey.self] = newValue }
    }
}

extension View {
    /// iPad 切走（false）或切回（true）所在栏目，只在这一页本来就显示着（没被推入的页面盖住）时回调。
    /// 第一次出现、推入和返回仍然用 `onAppear` / `onDisappear` / `task`。
    func onSectionChange(_ action: @escaping (Bool) -> Void) -> some View { modifier(SectionChangeReader(action: action)) }
}

private struct SectionChangeReader: ViewModifier {
    let action: (Bool) -> Void
    @Environment(\.sectionActivity) private var activity
    @State private var page = Page()
    private final class Page { var isVisible = false }

    func body(content: Content) -> some View {
        content
            .onAppear { page.isVisible = true }
            .onDisappear { page.isVisible = false }
            .onReceive(activity.changes) { if page.isVisible { action($0) } }
    }
}

/// 自绘标签栏：竖排（右侧，只有图标，上面是搜索和二级页面的按钮）或横排（底部，图标 + 文字）。
struct PadTabBar: View {
    @Binding var selection: AppSection
    @ObservedObject var router: SectionRouter
    let isSide: Bool
    let height: CGFloat
    @ObservedObject private var controls = PadControls.shared
    @State private var keyboardHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let size: CGFloat = 48
    private static let margin: CGFloat = 16
    private static let bottomMargin: CGFloat = 24
    private static let itemHeight: CGFloat = 54
    /// 搜索按钮和标签栏之间的空。
    private static let gap: CGFloat = 12
    private static let barHeight: CGFloat = itemHeight * CGFloat(AppSection.allCases.count) + 8
    /// 竖栏占的宽度；页面内容自己还有 14pt 边距。
    static let sideWidth: CGFloat = size + margin + 12
    static let bottomHeight: CGFloat = 68
    /// 竖栏连同返回、播放和全屏一共多高（从屏幕底边算起）。
    static let columnHeight: CGFloat = bottomMargin + barHeight + gap + size + gap + size * 2

    static func isSide(width: CGFloat) -> Bool { width >= 500 }

    /// 竖栏这一列在窗口里的中线：首页的搜索框收起时平移到这里。底部横排时没有竖栏。
    @MainActor static var columnCenterX: CGFloat? {
        guard UIDevice.current.userInterfaceIdiom == .pad, let window = DeviceLayout.window,
              isSide(width: window.bounds.width) else { return nil }
        return window.bounds.width - margin - size / 2
    }

    private var hasPages: Bool { !router.path.isEmpty }
    private var isHidden: Bool { hasPages && controls.current?.isFullscreen == true }

    var body: some View {
        ZStack(alignment: isSide ? .trailing : .bottom) {
            if !isHidden {
                Group { if isSide { side } else { bottom } }
                    .background { shortcuts }
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: isSide ? nil : .infinity, maxHeight: isSide ? .infinity : nil)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification), perform: keyboardChanged)
        .animation(.easeInOut(duration: 0.25), value: isHidden)
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.36, dampingFraction: 0.82), value: hasPages)
    }

    /// 点当前标签：有二级页面就回到栏目首页，否则回到顶部（系统标签栏的习惯）。
    private func select(_ section: AppSection) {
        if section != selection { selection = section }
        else if hasPages { router.path = NavigationPath() }
        else { PadSectionHost.scrollToTop() }
    }

    private func search() { router.path.append(SearchRoute()) }

    private func goBack() {
        if let back = controls.current?.back { back() } else if hasPages { router.path.removeLast() }
    }

    private func circle(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        circle(title, Image(systemName: symbol), action: action)
    }

    private func circle(_ title: String, _ icon: Image, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            icon
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: Self.size, height: Self.size)
                .modifier(FloatingGlassCapsule(interactive: true))   // 和标签栏同一种玻璃，正方形里就是圆
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.lift)
        .accessibilityLabel(title)
    }

    /// 二级页面的按钮。
    private var pageButtons: some View {
        VStack(spacing: Self.gap) {
            // 窗口太矮时放不下，画面里本来就有这两个按钮。
            if let playback = controls.current?.playback, height >= Self.columnHeight + 16 {
                PadMediaButtons(playback: playback, canFullscreen: controls.current?.canFullscreen == true, size: Self.size)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
            circle("返回", "chevron.backward", action: goBack)
        }
        .transition(.scale(scale: 0.6).combined(with: .opacity))
    }

    /// 键盘会盖住竖栏：返回按钮升到键盘上方，搜索时也能直接返回。
    private var keyboardLift: CGFloat {
        let backBottom = Self.bottomMargin + Self.barHeight + Self.gap
        return keyboardHeight > 0 ? max(0, keyboardHeight + Self.gap - backBottom) : 0
    }

    private func keyboardChanged(_ note: Notification) {
        guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect, let window = DeviceLayout.window else { return }
        let frame = window.convert(end, from: window.screen.coordinateSpace)
        // 悬浮键盘不占底部，不用让。
        let docked = frame.width >= window.bounds.width && frame.maxY >= window.bounds.height - 1
        let covered = docked ? max(0, window.bounds.height - window.safeAreaInsets.bottom - frame.minY) : 0
        withAnimation(.easeOut(duration: 0.25)) { keyboardHeight = covered }
    }

    private var side: some View {
        VStack(spacing: Self.gap) {
            // 搜索只在栏目首页有（「首页」自带搜索框，收起后停在这一列的顶上）；进了二级页面，这个位置换成返回。
            // 关注页「全部动态」时多一个发动态，摞在搜索上面。
            if !hasPages, selection == .following, let compose = controls.compose {
                circle("发动态", Image("IconCompose"), action: compose.action)
            }
            if hasPages {
                pageButtons.offset(y: -keyboardLift)
            } else if selection != .home {
                circle("搜索", "magnifyingglass", action: search)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }

            strip.frame(width: Self.size, height: Self.barHeight)
        }
        .padding(.trailing, Self.margin)
        .padding(.bottom, Self.bottomMargin)
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    private var bottom: some View {
        strip
            .frame(maxWidth: 420)
            .frame(height: 56)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
    }

    private var strip: some View {
        PadTabStrip(selection: $selection, isSide: isSide) { select(selection) }
    }

    /// 外接键盘：⌘1–⌘5 切栏目，⌘F 搜索（只在栏目首页；首页自己处理）。
    private var shortcuts: some View {
        ZStack {
            ForEach(Array(AppSection.allCases.enumerated()), id: \.element) { index, section in
                Button(section.title) { select(section) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            }
            if selection != .home, !hasPages { Button("搜索", action: search).keyboardShortcut("f", modifiers: .command) }
        }
        .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// 视频页、直播间的播放 / 暂停和全屏，画面里的控件照常保留。
private struct PadMediaButtons: View {
    @ObservedObject var playback: PlaybackState
    let canFullscreen: Bool
    let size: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            button(playback.isPlaying ? "暂停" : "播放", playback.isPlaying ? "pause.fill" : "play.fill") { playback.togglePlay() }
            if canFullscreen {
                button("全屏", "arrow.up.left.and.arrow.down.right") { playback.isFullscreen = true }
            }
        }
        .modifier(FloatingGlassCapsule(interactive: true))
    }

    private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(title)
    }
}

#if DEBUG
/// 调试：`-debugTabBench` 6 秒后自动轮切各栏目三遍，把每次切换后 0.7 秒内主线程的最长一次停顿写到 `tmp/tab-bench.txt`。
@MainActor enum PadTabBench {
    private static var link: CADisplayLink?
    private static let ticker = Ticker()

    @MainActor private final class Ticker: NSObject {
        var last: CFTimeInterval = 0, worst: CFTimeInterval = 0, total: CFTimeInterval = 0
        @objc func tick() {
            let now = CACurrentMediaTime()
            let gap = now - last
            if last > 0 { worst = max(worst, gap); if gap > 0.025 { total += gap } }
            last = now
        }
    }

    static func startIfNeeded(_ select: @escaping (AppSection) -> Void) {
        guard link == nil, ProcessInfo.processInfo.arguments.contains("-debugTabBench") else { return }
        link = CADisplayLink(target: ticker, selector: #selector(Ticker.tick))
        link?.add(to: .main, forMode: .common)
        Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            var lines: [String] = []
            for round in 1...3 {
                for section in [AppSection.popular, .bangumi, .following, .me, .home] {
                    ticker.last = CACurrentMediaTime(); ticker.worst = 0; ticker.total = 0
                    select(section)
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    lines.append(String(format: "%d %@ worst %.0f ms, stalls %.0f ms", round, section.rawValue, ticker.worst * 1000, ticker.total * 1000))
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
            try? lines.joined(separator: "\n").write(toFile: NSTemporaryDirectory() + "tab-bench.txt", atomically: true, encoding: .utf8)
        }
    }
}
#endif
