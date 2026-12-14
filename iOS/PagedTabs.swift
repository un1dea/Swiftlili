import SwiftUI
import UIKit

/// 标签切换器 + 两页内容：手指拖到哪里，内容和切换器的滑块就跟到哪里（交互式分页）。
/// 做法：横向 `UIScrollView`（系统分页，带橡皮筋和惯性），把滚动进度 0…1 实时交给切换器。
struct PagedTabs<First: View, Second: View>: View {
    let titles: [String]
    @Binding var selection: Int
    let first: First
    let second: Second
    @State private var progress: CGFloat

    init(titles: [String], selection: Binding<Int>, @ViewBuilder first: () -> First, @ViewBuilder second: () -> Second) {
        self.titles = titles
        _selection = selection
        self.first = first()
        self.second = second()
        _progress = State(initialValue: CGFloat(selection.wrappedValue))
    }

    var body: some View {
        ZStack(alignment: .top) {
            PagerRepresentable(pages: [AnyView(first), AnyView(second)],
                               selection: $selection, progress: $progress)
            TabSwitcher(titles: titles, progress: progress) { selection = $0 }
                .padding(.horizontal, 16)
                .padding(.top, 8)
        }
    }
}

/// 分段切换器：液态玻璃轨道 + 粉色 Q 弹滑块，支持点击切换、直接按住拖拽滑块切换、以及页面左右滑动同步跟随。
struct TabSwitcher: View {
    let titles: [String]
    let progress: CGFloat
    let onSelect: (Int) -> Void
    private let inset: CGFloat = 2

    @State private var isDragging = false
    @State private var dragProgress: CGFloat?
    @State private var lastHapticIndex: Int?

    private var effectiveProgress: CGFloat {
        dragProgress ?? progress
    }

    var body: some View {
        GeometryReader { geo in
            let count = max(titles.count, 1)
            let maxIndex = CGFloat(count - 1)
            let segment = (geo.size.width - inset * 2) / CGFloat(count)
            // 滑动或切换中段时滑块轻微拉伸形变，拖拽时微微放大浮起，松手落位时 Q 弹回弹。
            let mid = abs(effectiveProgress - effectiveProgress.rounded()) * 2
            let stretchX = (isDragging ? 1.05 : 1.0) + mid * 0.12
            let stretchY = (isDragging ? 1.06 : 1.0) - mid * 0.05

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color("AccentColor"))
                    .shadow(color: Color("AccentColor").opacity(isDragging ? 0.35 : 0.15),
                            radius: isDragging ? 8 : 3, y: isDragging ? 3 : 1)
                    .frame(width: segment, height: geo.size.height - inset * 2)
                    .scaleEffect(x: stretchX, y: stretchY)
                    .offset(x: inset + segment * effectiveProgress)

                HStack(spacing: 0) {
                    ForEach(titles.indices, id: \.self) { i in
                        let nearness = max(0, 1 - abs(effectiveProgress - CGFloat(i)))
                        Text(titles[i])
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color(UIColor.label).opacity(1 - nearness).mix(.white, nearness))
                            .scaleEffect(1 + nearness * 0.04)
                            .frame(width: segment, height: geo.size.height)
                            .contentShape(Rectangle())
                    }
                }
                .padding(.horizontal, inset)
            }
            .modifier(FloatingGlassCapsule(interactive: true))
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        let raw = (value.location.x - inset - segment / 2) / max(segment, 1)
                        let clamped: CGFloat
                        if raw < 0 {
                            clamped = raw * 0.22
                        } else if raw > maxIndex {
                            clamped = maxIndex + (raw - maxIndex) * 0.22
                        } else {
                            clamped = raw
                        }

                        if !isDragging, abs(value.translation.width) > 4 {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
                                isDragging = true
                            }
                        }
                        if isDragging {
                            dragProgress = clamped
                            let nearest = min(max(Int(clamped.rounded()), 0), count - 1)
                            if lastHapticIndex != nearest {
                                lastHapticIndex = nearest
                                UISelectionFeedbackGenerator().selectionChanged()
                            }
                        }
                    }
                    .onEnded { value in
                        let target: Int
                        if isDragging, let p = dragProgress {
                            target = min(max(Int(p.rounded()), 0), count - 1)
                        } else {
                            let tapped = Int(((value.location.x - inset) / max(segment, 1)).rounded(.down))
                            target = min(max(tapped, 0), count - 1)
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                        lastHapticIndex = nil
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.66)) {
                            isDragging = false
                            dragProgress = nil
                        }
                        onSelect(target)
                    }
            )
        }
        .frame(height: 36)
        .accessibilityElement(children: .contain)
    }
}

private extension Color {
    /// 简单的线性混色（文字在"主色"和"白"之间渐变）。
    func mix(_ other: Color, _ t: CGFloat) -> Color {
        var a: (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0), b = a
        UIColor(self).getRed(&a.0, green: &a.1, blue: &a.2, alpha: &a.3)
        UIColor(other).getRed(&b.0, green: &b.1, blue: &b.2, alpha: &b.3)
        return Color(red: a.0 + (b.0 - a.0) * t, green: a.1 + (b.1 - a.1) * t, blue: a.2 + (b.2 - a.2) * t)
    }
}

struct PagerRepresentable: UIViewControllerRepresentable {
    let pages: [AnyView]
    @Binding var selection: Int
    @Binding var progress: CGFloat

    func makeUIViewController(context: Context) -> PagerController {
        let vc = PagerController(pages: pages)
        vc.onProgress = { value in progress = value }
        vc.onSettle = { index in if selection != index { selection = index } }
        return vc
    }

    func updateUIViewController(_ vc: PagerController, context: Context) {
        vc.onProgress = { value in progress = value }
        vc.onSettle = { index in if selection != index { selection = index } }
        vc.update(pages: pages)
        vc.show(index: selection, animated: true)
    }
}

final class PagerController: UIViewController, UIScrollViewDelegate {
    private let scroll = UIScrollView()
    private var hosts: [UIHostingController<AnyView>]
    private var index = 0
    private var lastWidth: CGFloat = 0
    private var isProgrammaticScroll = false
    var onProgress: (CGFloat) -> Void = { _ in }
    var onSettle: (Int) -> Void = { _ in }

    init(pages: [AnyView]) {
        hosts = pages.map { UIHostingController(rootView: $0) }
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        scroll.isPagingEnabled = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.alwaysBounceVertical = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delegate = self
        scroll.backgroundColor = .clear
        view.addSubview(scroll)
        for host in hosts {
            addChild(host)
            host.view.backgroundColor = .clear
            if #available(iOS 16.4, *) { host.safeAreaRegions = [] }
            scroll.addSubview(host.view)
            host.didMove(toParent: self)
        }
    }

    private var boundPopGesture: UIGestureRecognizer?

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        bindInteractivePopGesture()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        bindInteractivePopGesture()
        let w = view.bounds.width, h = view.bounds.height
        scroll.frame = view.bounds
        scroll.contentSize = CGSize(width: w * CGFloat(hosts.count), height: h)
        for (i, host) in hosts.enumerated() {
            host.view.frame = CGRect(x: w * CGFloat(i), y: 0, width: w, height: h)
        }
        if w != lastWidth {
            lastWidth = w
            scroll.contentOffset = CGPoint(x: w * CGFloat(index), y: 0)
        }
    }

    private func bindInteractivePopGesture() {
        guard let pop = findNavigationController()?.interactivePopGestureRecognizer,
              pop !== boundPopGesture else { return }
        boundPopGesture = pop
        scroll.panGestureRecognizer.require(toFail: pop)
    }

    private func findNavigationController() -> UINavigationController? {
        if let nav = navigationController { return nav }
        var current: UIViewController? = parent
        while let vc = current {
            if let nav = vc as? UINavigationController { return nav }
            current = vc.parent
        }
        return nil
    }

    func update(pages: [AnyView]) {
        for (host, page) in zip(hosts, pages) { host.rootView = page }
    }

    /// 外部（点切换器）要求显示某一页。使用弹簧曲线带来原生 Q 弹动效；拖动 / 惯性滚动期间不打断。
    func show(index target: Int, animated: Bool) {
        guard target != index, !scroll.isDragging, !scroll.isDecelerating, view.bounds.width > 0 else { return }
        index = target
        let targetX = view.bounds.width * CGFloat(target)
        if animated {
            isProgrammaticScroll = true
            DispatchQueue.main.async {
                withAnimation(.spring(response: 0.36, dampingFraction: 0.66)) {
                    self.onProgress(CGFloat(target))
                }
            }
            UIView.animate(
                withDuration: 0.42,
                delay: 0,
                usingSpringWithDamping: 0.78,
                initialSpringVelocity: 0.35,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                self.scroll.contentOffset = CGPoint(x: targetX, y: 0)
            } completion: { _ in
                self.isProgrammaticScroll = false
            }
        } else {
            scroll.contentOffset = CGPoint(x: targetX, y: 0)
            DispatchQueue.main.async { self.onProgress(CGFloat(target)) }
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isProgrammaticScroll, view.bounds.width > 0 else { return }
        // 允许轻微越界回弹传递给滑块（0.08 阻尼），让弹簧过冲时滑块也有自然的 Q 弹感。
        let raw = scrollView.contentOffset.x / view.bounds.width
        let maxIndex = CGFloat(max(hosts.count - 1, 0))
        let p: CGFloat
        if raw < 0 {
            p = raw * 0.25
        } else if raw > maxIndex {
            p = maxIndex + (raw - maxIndex) * 0.25
        } else {
            p = raw
        }
        onProgress(p)
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle() }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { settle() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { settle() } }

    private func settle() {
        guard view.bounds.width > 0 else { return }
        let i = Int((scroll.contentOffset.x / view.bounds.width).rounded())
        index = min(max(i, 0), hosts.count - 1)
        onSettle(index)
    }
}

// MARK: - 吸顶标签页（头部 + 吸顶切换器 + 跟手左右分页）

/// 头部（标题、UP主、选集、简介）与下方双页列表作为一个整体纵向滚动；
/// 头部滚出画面后，标签切换器吸附在顶部（视频画面下方），同时两页仍支持跟手左右滑动切换。
struct StickyPagedTabs<Header: View, First: View, Second: View>: View {
    let titles: [String]
    @Binding var selection: Int
    let header: Header
    let first: First
    let second: Second
    @StateObject private var state = StickyPagerState()

    init(
        titles: [String],
        selection: Binding<Int>,
        @ViewBuilder header: () -> Header,
        @ViewBuilder first: () -> First,
        @ViewBuilder second: () -> Second
    ) {
        self.titles = titles
        _selection = selection
        self.header = header()
        self.first = first()
        self.second = second()
    }

    var body: some View {
        StickyPagedTabsRepresentable(
            titles: titles,
            selection: $selection,
            state: state,
            header: AnyView(header),
            first: AnyView(first),
            second: AnyView(second)
        )
        .onAppear { state.progress = CGFloat(selection) }
    }
}

@MainActor
private final class StickyPagerState: ObservableObject {
    @Published var progress: CGFloat = 0
}

private struct StickyTabBarWrapper: View {
    let titles: [String]
    @ObservedObject var state: StickyPagerState
    let onSelect: (Int) -> Void

    var body: some View {
        TabSwitcher(titles: titles, progress: state.progress, onSelect: onSelect)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
    }
}

private struct StickyHeaderWrapper: View {
    let content: AnyView
    let onHeightChange: (CGFloat) -> Void

    var body: some View {
        content
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { onHeightChange(geo.size.height) }
                    .onChange(of: geo.size.height) { onHeightChange($0) }
            })
    }
}

private struct StickyPagedTabsRepresentable: UIViewControllerRepresentable {
    let titles: [String]
    @Binding var selection: Int
    let state: StickyPagerState
    let header: AnyView
    let first: AnyView
    let second: AnyView

    func makeUIViewController(context: Context) -> StickyPagedTabsController {
        let vc = StickyPagedTabsController(state: state, pages: [first, second])
        vc.onSelectTab = { index in
            if selection != index { selection = index }
        }
        vc.onSettle = { index in
            if selection != index { selection = index }
        }
        vc.update(titles: titles, header: header, pages: [first, second])
        return vc
    }

    func updateUIViewController(_ vc: StickyPagedTabsController, context: Context) {
        vc.onSelectTab = { index in
            if selection != index { selection = index }
        }
        vc.onSettle = { index in
            if selection != index { selection = index }
        }
        vc.update(titles: titles, header: header, pages: [first, second])
        vc.show(index: selection, animated: true)
    }
}

/// 允许外层纵向滚动视图与内层列表的纵向滚动视图同时识别手势，但不同时识别横向分页手势。
private final class SimultaneousScrollView: UIScrollView, UIGestureRecognizerDelegate {
    weak var horizontalPager: UIScrollView?

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard let otherView = otherGestureRecognizer.view as? UIScrollView else { return false }
        if otherView === horizontalPager { return false }
        // 只与嵌套的纵向滚动视图协同，不与水平选集滚动条协同。
        if otherView.contentSize.width > otherView.bounds.width + 1,
           otherView.contentSize.height <= otherView.bounds.height + 1 {
            return false
        }
        return true
    }
}

private final class StickyPagedTabsController: UIViewController, UIScrollViewDelegate {
    private let outerScroll = SimultaneousScrollView()
    private let pagerScroll = UIScrollView()
    private let headerHost = UIHostingController(rootView: AnyView(EmptyView()))
    private let tabBarHost = UIHostingController(rootView: AnyView(EmptyView()))
    private var pageHosts: [UIHostingController<AnyView>]
    private let state: StickyPagerState

    private let tabBarHeight: CGFloat = 50
    private var headerHeight: CGFloat = 0
    private var index = 0
    private var lastWidth: CGFloat = 0

    private var outerCanScroll = true
    private var innerCanScroll = false
    private var isAdjusting = false
    private var isProgrammaticScroll = false

    private var innerScrolls: [Int: UIScrollView] = [:]
    private var innerObservers: [Int: NSKeyValueObservation] = [:]
    private var boundPopGesture: UIGestureRecognizer?

    var onSelectTab: (Int) -> Void = { _ in }
    var onSettle: (Int) -> Void = { _ in }

    init(state: StickyPagerState, pages: [AnyView]) {
        self.state = state
        self.pageHosts = pages.map { UIHostingController(rootView: $0) }
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        outerScroll.horizontalPager = pagerScroll
        outerScroll.showsVerticalScrollIndicator = false
        outerScroll.showsHorizontalScrollIndicator = false
        outerScroll.contentInsetAdjustmentBehavior = .never
        outerScroll.delegate = self
        outerScroll.backgroundColor = .clear
        view.addSubview(outerScroll)

        pagerScroll.isPagingEnabled = true
        pagerScroll.showsHorizontalScrollIndicator = false
        pagerScroll.showsVerticalScrollIndicator = false
        pagerScroll.alwaysBounceHorizontal = true
        pagerScroll.alwaysBounceVertical = false
        pagerScroll.contentInsetAdjustmentBehavior = .never
        pagerScroll.delegate = self
        pagerScroll.backgroundColor = .clear

        for host in [headerHost, tabBarHost] {
            addChild(host)
            host.view.backgroundColor = .clear
            if #available(iOS 16.4, *) { host.safeAreaRegions = [] }
            outerScroll.addSubview(host.view)
            host.didMove(toParent: self)
        }

        outerScroll.addSubview(pagerScroll)
        outerScroll.bringSubviewToFront(tabBarHost.view)

        for host in pageHosts {
            addChild(host)
            host.view.backgroundColor = .clear
            if #available(iOS 16.4, *) { host.safeAreaRegions = [] }
            pagerScroll.addSubview(host.view)
            host.didMove(toParent: self)
        }
    }

    func update(titles: [String], header: AnyView, pages: [AnyView]) {
        headerHost.rootView = AnyView(StickyHeaderWrapper(content: header) { [weak self] h in
            self?.setHeaderHeight(h)
        })
        tabBarHost.rootView = AnyView(StickyTabBarWrapper(titles: titles, state: state) { [weak self] i in
            self?.onSelectTab(i)
        })
        for (host, page) in zip(pageHosts, pages) {
            host.rootView = page
        }
        view.setNeedsLayout()
    }

    private func setHeaderHeight(_ newHeight: CGFloat) {
        let rounded = ceil(newHeight)
        guard abs(rounded - headerHeight) > 0.5 else { return }
        let wasPinned = !outerCanScroll && headerHeight > 0
        headerHeight = rounded
        view.setNeedsLayout()
        view.layoutIfNeeded()
        if wasPinned {
            isAdjusting = true
            outerScroll.contentOffset.y = headerHeight
            isAdjusting = false
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        bindInteractivePopGesture()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        bindInteractivePopGesture()
        let w = view.bounds.width
        let h = view.bounds.height
        guard w > 0, h > 0 else { return }

        if headerHeight == 0 {
            let fitted = headerHost.sizeThatFits(in: CGSize(width: w, height: .greatestFiniteMagnitude))
            if fitted.height > 0 { headerHeight = ceil(fitted.height) }
        }

        outerScroll.frame = view.bounds
        outerScroll.contentSize = CGSize(width: w, height: headerHeight + h)

        headerHost.view.frame = CGRect(x: 0, y: 0, width: w, height: headerHeight)
        tabBarHost.view.frame = CGRect(x: 0, y: headerHeight, width: w, height: tabBarHeight)

        // 分页内容从 headerHeight 开始，顶部的 50pt 由列表自身留白，滚上去时内容直接透在悬浮液态玻璃标签下方。
        let pagerH = max(0, h)
        pagerScroll.frame = CGRect(x: 0, y: headerHeight, width: w, height: pagerH)
        pagerScroll.contentSize = CGSize(width: w * CGFloat(pageHosts.count), height: pagerH)
        outerScroll.bringSubviewToFront(tabBarHost.view)

        for (i, host) in pageHosts.enumerated() {
            host.view.frame = CGRect(x: w * CGFloat(i), y: 0, width: w, height: pagerH)
        }

        if w != lastWidth {
            lastWidth = w
            pagerScroll.contentOffset = CGPoint(x: w * CGFloat(index), y: 0)
        }

        attachInnerScrollViewsIfNeeded()
    }

    private func bindInteractivePopGesture() {
        guard let pop = findNavigationController()?.interactivePopGestureRecognizer,
              pop !== boundPopGesture else { return }
        boundPopGesture = pop
        outerScroll.panGestureRecognizer.require(toFail: pop)
        pagerScroll.panGestureRecognizer.require(toFail: pop)
        for sv in innerScrolls.values {
            sv.panGestureRecognizer.require(toFail: pop)
        }
    }

    private func findNavigationController() -> UINavigationController? {
        if let nav = navigationController { return nav }
        var current: UIViewController? = parent
        while let vc = current {
            if let nav = vc as? UINavigationController { return nav }
            current = vc.parent
        }
        return nil
    }

    private func attachInnerScrollViewsIfNeeded() {
        for (i, host) in pageHosts.enumerated() {
            if innerScrolls[i] != nil { continue }
            if let sv = findVerticalScrollView(in: host.view) {
                innerScrolls[i] = sv
                if let pop = boundPopGesture {
                    sv.panGestureRecognizer.require(toFail: pop)
                }
                innerObservers[i] = sv.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, _ in
                    MainActor.assumeIsolated {
                        self?.innerScrollDidScroll(scrollView, pageIndex: i)
                    }
                }
            }
        }
    }

    private func findVerticalScrollView(in view: UIView) -> UIScrollView? {
        if let sv = view as? UIScrollView { return sv }
        for sub in view.subviews {
            if let found = findVerticalScrollView(in: sub) { return found }
        }
        return nil
    }

    func show(index target: Int, animated: Bool) {
        guard target != index, !pagerScroll.isDragging, !pagerScroll.isDecelerating, view.bounds.width > 0 else { return }
        index = target
        syncScrollStateForActivePage()
        let targetX = view.bounds.width * CGFloat(target)
        if animated {
            isProgrammaticScroll = true
            DispatchQueue.main.async {
                withAnimation(.spring(response: 0.36, dampingFraction: 0.66)) {
                    self.state.progress = CGFloat(target)
                }
            }
            UIView.animate(
                withDuration: 0.42,
                delay: 0,
                usingSpringWithDamping: 0.78,
                initialSpringVelocity: 0.35,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                self.pagerScroll.contentOffset = CGPoint(x: targetX, y: 0)
            } completion: { _ in
                self.isProgrammaticScroll = false
            }
        } else {
            pagerScroll.contentOffset = CGPoint(x: targetX, y: 0)
            DispatchQueue.main.async { self.state.progress = CGFloat(target) }
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView === pagerScroll {
            guard !isProgrammaticScroll, view.bounds.width > 0 else { return }
            let raw = scrollView.contentOffset.x / view.bounds.width
            let maxIndex = CGFloat(max(pageHosts.count - 1, 0))
            let p: CGFloat
            if raw < 0 {
                p = raw * 0.25
            } else if raw > maxIndex {
                p = maxIndex + (raw - maxIndex) * 0.25
            } else {
                p = raw
            }
            state.progress = p
            return
        }

        guard scrollView === outerScroll, !isAdjusting else { return }
        let maxY = headerHeight
        if maxY <= 0 {
            outerCanScroll = false
            innerCanScroll = true
            return
        }

        if !outerCanScroll {
            isAdjusting = true
            outerScroll.contentOffset.y = maxY
            isAdjusting = false
        } else if outerScroll.contentOffset.y >= maxY {
            isAdjusting = true
            outerScroll.contentOffset.y = maxY
            isAdjusting = false
            outerCanScroll = false
            innerCanScroll = true
        }
    }

    private func innerScrollDidScroll(_ scrollView: UIScrollView, pageIndex: Int) {
        guard pageIndex == index, !isAdjusting else { return }
        if !innerCanScroll {
            if scrollView.contentOffset.y != 0 {
                isAdjusting = true
                scrollView.contentOffset.y = 0
                isAdjusting = false
            }
        } else if scrollView.contentOffset.y <= 0 {
            isAdjusting = true
            scrollView.contentOffset.y = 0
            isAdjusting = false
            innerCanScroll = false
            outerCanScroll = true
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if scrollView === pagerScroll { settle() }
    }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        if scrollView === pagerScroll { settle() }
    }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if scrollView === pagerScroll, !decelerate { settle() }
    }

    private func settle() {
        guard view.bounds.width > 0 else { return }
        let i = Int((pagerScroll.contentOffset.x / view.bounds.width).rounded())
        index = min(max(i, 0), pageHosts.count - 1)
        syncScrollStateForActivePage()
        onSettle(index)
    }

    private func syncScrollStateForActivePage() {
        attachInnerScrollViewsIfNeeded()
        if outerScroll.contentOffset.y < headerHeight - 0.5 {
            outerCanScroll = true
            innerCanScroll = false
            if let sv = innerScrolls[index], sv.contentOffset.y != 0 {
                isAdjusting = true
                sv.contentOffset.y = 0
                isAdjusting = false
            }
        } else {
            outerCanScroll = false
            innerCanScroll = true
        }
    }
}
