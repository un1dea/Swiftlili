import SwiftUI
import UIKit
import SwiftliliKit

/// 分页进度（0…页数-1，手指拖动时可略超出做橡皮筋）。
///
/// **不是 `@Published`**：进度每帧都在变，若走 SwiftUI 观察，每一帧都会让订阅者重算 `body`。
/// 这里只是把进度直接推给切换器的 UIKit 视图（`observer`），SwiftUI 完全不参与逐帧更新。
@MainActor
final class PagerProgress: ObservableObject {
    private(set) var value: CGFloat
    /// 切换器注册：`(进度, 是否用弹簧动画过去)`。
    /// 切换器注册：同一个进度可能同时挂着不止一个切换器视图（SwiftUI 重建 / 临时创建），各自按身份登记，销毁只撤自己的。
    private var observers: [ObjectIdentifier: (CGFloat, Bool) -> Void] = [:]
    func addObserver(_ owner: AnyObject, _ block: @escaping (CGFloat, Bool) -> Void) { observers[ObjectIdentifier(owner)] = block }
    func removeObserver(_ owner: AnyObject) { observers[ObjectIdentifier(owner)] = nil }
    func removeObserver(_ id: ObjectIdentifier) { observers[id] = nil }

    init(_ initial: CGFloat = 0) { value = initial }

    func set(_ newValue: CGFloat, animated: Bool = false) {
        value = newValue
        for block in observers.values { block(newValue, animated) }
    }
}

/// 标签切换器 + 两页内容：手指拖到哪里，内容和切换器的滑块就跟到哪里（交互式分页）。
/// 做法：横向 `UIScrollView`（系统分页，带橡皮筋和惯性），把滚动进度 0…1 实时交给切换器。
struct PagedTabs<First: View, Second: View>: View {
    let titles: [String]
    @Binding var selection: Int
    let first: First
    let second: Second
    var topInset: CGFloat = 0
    /// 切换器右侧让位；页面自己铺到右边缘、自己让内容。
    var trailingInset: CGFloat = 0
    @StateObject private var progress: PagerProgress

    init(titles: [String], selection: Binding<Int>, topInset: CGFloat = 0, trailingInset: CGFloat = 0, @ViewBuilder first: () -> First, @ViewBuilder second: () -> Second) {
        self.titles = titles
        _selection = selection
        self.topInset = topInset
        self.trailingInset = trailingInset
        self.first = first()
        self.second = second()
        _progress = StateObject(wrappedValue: PagerProgress(CGFloat(selection.wrappedValue)))
    }

    var body: some View {
        ZStack(alignment: .top) {
            PagerRepresentable(pages: [AnyView(first), AnyView(second)],
                               selection: $selection, progress: progress)
            // 宽屏右栏的底色是 secondarySystemGroupedBackground。
            SwitcherBackdrop(capsuleTop: topInset + 8, trailing: trailingInset, color: Color(.secondarySystemGroupedBackground))
                .frame(height: topInset + 8 + TabSwitcherView.height)
                .allowsHitTesting(false)
            TabSwitcher(titles: titles, progress: progress) { selection = $0 }
                .padding(.horizontal, 14)
                .padding(.top, topInset + 8)
                .padding(.trailing, trailingInset)
        }
    }
}

// MARK: - 切换器（纯 UIKit）

/// 分段切换器：液态玻璃轨道 + 粉色 Q 弹滑块；点击、按住拖动滑块、页面滑动同步跟随。
///
/// 为什么是 UIKit：
/// - 逐帧更新（手指拖动页面时每帧一次）只改两个 `CALayer` 的 frame，不经过 SwiftUI 的 `body` 重算；
/// - 点击切换的弹簧用 `UIView.animate(usingSpringWithDamping:)`，由 Core Animation 在渲染服务端插值，
///   主线程即使在忙（页面在 diff / 解码图片）滑块也不掉帧；
/// - 滑块盖住的那一段文字变白，用"白字层 + 跟着滑块走的遮罩"实现，颜色变化与滑块严格同步。
///
/// 宽度：窄的地方撑满；可用宽度到了 `wideThreshold`（iPad、iPhone Duo 横着展开）按文字宽度，靠右。
/// 和标题等控件排在同一行时加 `.fixedSize()`，也是按文字宽度。`fillsWidth`：总是撑满（设置、登录的表单里）。
struct TabSwitcher: View {
    static let wideThreshold: CGFloat = 500
    let titles: [String]
    let progress: PagerProgress
    var fillsWidth = false
    let onSelect: (Int) -> Void

    var body: some View {
        TabSwitcherRepresentable(titles: titles, progress: progress, fillsWidth: fillsWidth, onSelect: onSelect)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct TabSwitcherRepresentable: UIViewRepresentable {
    let titles: [String]
    let progress: PagerProgress
    let fillsWidth: Bool
    let onSelect: (Int) -> Void
    func makeUIView(context: Context) -> TabSwitcherView {
        TabSwitcherView(titles: titles, progress: progress, onSelect: onSelect)
    }

    func updateUIView(_ view: TabSwitcherView, context: Context) {
        view.onSelect = onSelect
        view.setTitles(titles)
    }

    @available(iOS 16.0, *)
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TabSwitcherView, context: Context) -> CGSize? {
        let fitting = TabSwitcherView.fittingWidth(titles)
        guard let width = proposal.width, width.isFinite else { return CGSize(width: fitting, height: TabSwitcherView.height) }
        let fits = !fillsWidth && width >= TabSwitcher.wideThreshold
        return CGSize(width: fits ? min(fitting, width) : width, height: TabSwitcherView.height)
    }
}

final class TabSwitcherView: UIView {
    static let height: CGFloat = 36
    private static let inset: CGFloat = 2
    private var inset: CGFloat { Self.inset }
    private static let font = UIFont.systemFont(ofSize: 14, weight: .semibold)

    /// 每段一样宽，按最长的文字左右各留 20。
    static func fittingWidth(_ titles: [String]) -> CGFloat {
        let longest = titles.map { ($0 as NSString).size(withAttributes: [.font: font]).width.rounded(.up) }.max() ?? 0
        return (longest + 40) * CGFloat(titles.count) + inset * 2
    }

    var onSelect: (Int) -> Void
    private let progress: PagerProgress
    private var titles: [String]

    private let glass: UIVisualEffectView
    private let pill = UIView()
    private let baseLayer = UIView()
    private let whiteLayer = UIView()
    private let whiteMask = UIView()
    private var baseLabels: [UILabel] = []
    private var whiteLabels: [UILabel] = []

    private var shown: CGFloat
    private var isDragging = false
    private var startX: CGFloat = 0
    private var lastHapticIndex = -1
    private let haptics = UISelectionFeedbackGenerator()

    // 果冻形变。跟手（拖滑块、滑页）时由 `ticker` 逐帧推进；点击 / 落位时整段预先算好。
    private var jelly = Jelly()
    private var ticker: CADisplayLink?
    private var speed: CGFloat = 0
    private var movedAt: CFTimeInterval = 0

    init(titles: [String], progress: PagerProgress, onSelect: @escaping (Int) -> Void) {
        self.titles = titles
        self.progress = progress
        self.onSelect = onSelect
        self.shown = progress.value
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect()
            effect.isInteractive = true
            glass = UIVisualEffectView(effect: effect)
        } else {
            glass = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        }
        super.init(frame: .zero)

        glass.isUserInteractionEnabled = false
        addSubview(glass)
        if #unavailable(iOS 26.0) {
            glass.layer.borderWidth = 0.5
            glass.layer.borderColor = UIColor.label.withAlphaComponent(0.08).cgColor
            glass.clipsToBounds = true
        }

        pill.backgroundColor = UIColor(named: "AccentColor") ?? .systemPink
        pill.isUserInteractionEnabled = false
        addSubview(pill)

        addSubview(baseLayer)
        whiteLayer.isUserInteractionEnabled = false
        whiteMask.backgroundColor = .black
        whiteLayer.mask = whiteMask
        addSubview(whiteLayer)
        baseLayer.isUserInteractionEnabled = false

        rebuildLabels()

        let press = UILongPressGestureRecognizer(target: self, action: #selector(handle(_:)))
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude
        addGestureRecognizer(press)

        progress.addObserver(self) { [weak self] value, animated in self?.apply(value, animated: animated) }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { let progress = progress, id = ObjectIdentifier(self); MainActor.assumeIsolated { progress.removeObserver(id) } }

    // MARK: 布局

    func setTitles(_ new: [String]) {
        guard new != titles else { return }
        let sameCount = new.count == titles.count
        titles = new
        if sameCount {
            for (i, t) in new.enumerated() { baseLabels[i].text = t; whiteLabels[i].text = t }
        } else {
            rebuildLabels()
        }
    }

    private func rebuildLabels() {
        (baseLabels + whiteLabels).forEach { $0.removeFromSuperview() }
        func make(_ color: UIColor) -> [UILabel] {
            titles.map { title in
                let label = UILabel()
                label.text = title
                label.font = Self.font
                label.textColor = color
                label.textAlignment = .center
                label.adjustsFontSizeToFitWidth = true
                label.minimumScaleFactor = 0.8
                return label
            }
        }
        baseLabels = make(.label)
        whiteLabels = make(.white)
        baseLabels.enumerated().forEach { i, l in
            l.isAccessibilityElement = true
            l.accessibilityTraits = .button
            l.accessibilityLabel = titles[i]
            baseLayer.addSubview(l)
        }
        whiteLabels.forEach { $0.isAccessibilityElement = false; whiteLayer.addSubview($0) }
        setNeedsLayout()
    }

    private var segment: CGFloat { (bounds.width - inset * 2) / CGFloat(max(titles.count, 1)) }

    override func layoutSubviews() {
        super.layoutSubviews()
        glass.frame = bounds
        glass.layer.cornerRadius = bounds.height / 2
        if #available(iOS 26.0, *) { glass.cornerConfiguration = .capsule() }
        baseLayer.frame = bounds
        whiteLayer.frame = bounds
        for i in titles.indices {
            let f = CGRect(x: inset + segment * CGFloat(i), y: 0, width: segment, height: bounds.height)
            baseLabels[i].frame = f
            whiteLabels[i].frame = f
        }
        placePill()
    }

    private var pillRect: CGRect {
        CGRect(x: inset + segment * shown, y: inset, width: segment, height: bounds.height - inset * 2)
    }

    private func placePill() {
        let frame = jelly.shape(pillRect)
        let scale: CGFloat = isDragging ? 1.06 : 1
        pill.bounds = CGRect(origin: .zero, size: frame.size)
        pill.center = CGPoint(x: frame.midX, y: frame.midY)
        pill.layer.cornerRadius = frame.height / 2
        pill.transform = CGAffineTransform(scaleX: scale, y: scale)
        whiteMask.bounds = pill.bounds
        whiteMask.center = pill.center
        whiteMask.layer.cornerRadius = frame.height / 2
        whiteMask.transform = pill.transform
    }

    /// 进度变化：手指带动（`animated == false`，逐帧直接定位）或点击 / 落位（弹簧过去）。
    private func apply(_ value: CGFloat, animated: Bool) {
        let moved = (value - shown) * segment
        shown = value
        if animated {
            let from = pill.layer.presentation()?.position.x ?? pill.center.x
            let state = jelly
            jelly = Jelly()
            stopTicking()
            for layer in [pill.layer, whiteMask.layer] { layer.removeWobble() }
            UIView.animate(withDuration: 0.6, delay: 0, usingSpringWithDamping: 0.68, initialSpringVelocity: 0.6,
                           options: [.allowUserInteraction, .beginFromCurrentState]) { self.placePill() }
            wobble(state, distance: pill.center.x - from)
        } else {
            pill.layer.removeAllAnimations()
            whiteMask.layer.removeAllAnimations()
            let now = CACurrentMediaTime()
            speed = moved / CGFloat(max(now - movedAt, 1.0 / 120))
            movedAt = now
            startTicking()
            placePill()
        }
    }

    // MARK: 果冻形变

    private func wobble(_ state: Jelly, distance: CGFloat) {
        // 弹簧参数和上面的 `UIView.animate` 大致对应。
        guard window != nil, !UIAccessibility.isReduceMotionEnabled,
              let shapes = state.shapes(sliding: pillRect, distance: distance, velocity: distance * 0.6,
                                        stiffness: 170, damping: 17.7) else { return }
        for layer in [pill.layer, whiteMask.layer] { layer.addWobble(shapes, rest: pillRect) }
    }

    private func startTicking() {
        guard ticker == nil, window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        ticker = link
    }

    private func stopTicking() {
        ticker?.invalidate()
        ticker = nil
    }

    /// 手指停住后没有进度回调了，回弹靠这里走完；停稳就撤掉。
    @objc private func tick(_ link: CADisplayLink) {
        let current = CACurrentMediaTime() - movedAt < 0.05 ? speed : 0
        let elapsed = CGFloat(min(max(link.targetTimestamp - link.timestamp, 0), 1.0 / 30))
        for _ in 0..<2 { jelly.advance(speed: current, by: elapsed / 2) }
        if current == 0, !jelly.isMoving {
            jelly = Jelly()
            stopTicking()
        }
        placePill()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopTicking(); jelly = Jelly() }
    }

    // MARK: 触摸：点击选择 / 按住拖动

    private func index(at x: CGFloat) -> Int {
        min(max(Int(((x - inset) / max(segment, 1)).rounded(.down)), 0), titles.count - 1)
    }

    @objc private func handle(_ g: UILongPressGestureRecognizer) {
        let x = g.location(in: self).x
        let maxIndex = CGFloat(titles.count - 1)
        switch g.state {
        case .began:
            startX = x
            isDragging = false
            lastHapticIndex = -1
            haptics.prepare()
        case .changed:
            if !isDragging, abs(x - startX) > 4 {
                isDragging = true
                UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.6, initialSpringVelocity: 0,
                               options: [.allowUserInteraction, .beginFromCurrentState]) { self.placePill() }
            }
            guard isDragging else { return }
            let raw = (x - inset - segment / 2) / max(segment, 1)
            let p: CGFloat = raw < 0 ? raw * 0.22 : raw > maxIndex ? maxIndex + (raw - maxIndex) * 0.22 : raw
            progress.set(p)                        // 逐帧直接定位（经 observer → apply(animated: false)）
            let nearest = min(max(Int(p.rounded()), 0), titles.count - 1)
            if nearest != lastHapticIndex { lastHapticIndex = nearest; haptics.selectionChanged() }
        case .ended, .cancelled, .failed:
            let target = isDragging ? min(max(Int(shown.rounded()), 0), titles.count - 1) : index(at: x)
            if !isDragging { haptics.selectionChanged() }
            isDragging = false
            progress.set(CGFloat(target), animated: true)
            onSelect(target)
        default: break
        }
    }

    override func accessibilityActivate() -> Bool { false }
}

extension CALayer {
    private static let wobbleKeys = ["jelly.width", "jelly.height", "jelly.radius"]

    /// 把 `Jelly.shapes` 算好的整段形变叠到胶囊滑块上（`rest` 是停稳时的大小，锚点须在中心）。
    func addWobble(_ shapes: [CGRect], rest: CGRect) {
        func keyframes(_ keyPath: String, additive: Bool, _ values: [CGFloat]) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath: keyPath)
            animation.values = values
            animation.isAdditive = additive
            animation.duration = CFTimeInterval(values.count - 1) / 60
            return animation
        }
        let animations = [keyframes("bounds.size.width", additive: true, shapes.map { $0.width - rest.width }),
                          keyframes("bounds.size.height", additive: true, shapes.map { $0.height - rest.height }),
                          keyframes("cornerRadius", additive: false, shapes.map { min($0.width, $0.height) / 2 })]
        for (key, animation) in zip(Self.wobbleKeys, animations) { add(animation, forKey: key) }
    }

    func removeWobble() { Self.wobbleKeys.forEach(removeAnimation(forKey:)) }
}

struct PagerRepresentable: UIViewControllerRepresentable {
    let pages: [AnyView]
    @Binding var selection: Int
    let progress: PagerProgress

    func makeUIViewController(context: Context) -> PagerController {
        let vc = PagerController(pages: pages)
        vc.onProgress = { value, animated in progress.set(value, animated: animated) }
        vc.onSettle = { index in if selection != index { selection = index } }
        return vc
    }

    func updateUIViewController(_ vc: PagerController, context: Context) {
        vc.onProgress = { value, animated in progress.set(value, animated: animated) }
        vc.onSettle = { index in if selection != index { selection = index } }
        vc.update(pages: pages)
        vc.show(index: selection, animated: true)
    }
}

/// 左右分页的滚动视图。从能横向滚动的条（栏目标签、选集、头像排）上开始的拖动只归那一条：
/// 甩得快、或滑到尽头继续拖，都不翻页，页面也不跟着晃；翻页从内容区滑，或点切换器。条内容放得下、滚不动时照常翻页。
/// 触摸落在这样的条上时直接停用分页滚动。只拦分页手势不够：iOS 17.4 起滚到头的内层会绕过手势推动外层；
/// 也不要拒收 `contentOffset`，系统以为外层接走了这段位移，条会自己往回弹、再跳回去。停用滚动后系统不把外层算作接手者。
final class PagingScrollView: UIScrollView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        // 翻页动画途中不改，免得停在两页中间。
        if !isDragging, !isDecelerating { isScrollEnabled = horizontalScroller(containing: hit) == nil }
        return hit
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer,
           horizontalScroller(containing: hitTest(gestureRecognizer.location(in: self), with: nil)) != nil { return false }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    private func horizontalScroller(containing hit: UIView?) -> UIScrollView? {
        var view = hit
        while let current = view, current !== self {
            if let scroller = current as? UIScrollView, scroller.isScrollEnabled,
               scroller.contentSize.width > scroller.bounds.width + 1,
               scroller.contentSize.height <= scroller.bounds.height + 1 { return scroller }
            view = current.superview
        }
        return nil
    }
}

final class PagerController: UIViewController, UIScrollViewDelegate {
    private let scroll = PagingScrollView()
    private var hosts: [UIHostingController<AnyView>]
    private var index = 0
    private var lastWidth: CGFloat = 0
    private var isProgrammaticScroll = false
    var onProgress: (CGFloat, Bool) -> Void = { _, _ in }
    var onSettle: (Int) -> Void = { _ in }
    private var pendingPages: [AnyView]?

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

    /// 分屏 / 旋转让分页器自己的安全区变了：页内的列表要按新的边距重排。
    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        func invalidate(_ v: UIView) {
            if let c = v as? UICollectionView { c.collectionViewLayout.invalidateLayout() }
            v.subviews.forEach(invalidate)
        }
        invalidate(view)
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

    /// 切换动画 / 手指拖动 / 惯性滚动期间不去重设页面内容（会让两页整棵 SwiftUI 树在动画的第一帧里重新 diff，
    /// 正是点击切换"前几帧卡住"的原因）；先记下，落位后再一次性应用。
    private var isInteracting: Bool { isProgrammaticScroll || scroll.isDragging || scroll.isDecelerating }

    func update(pages: [AnyView]) {
        if isInteracting { pendingPages = pages; return }
        for (host, page) in zip(hosts, pages) { host.rootView = page }
    }

    private func flushPending() {
        guard let pages = pendingPages else { return }
        pendingPages = nil
        for (host, page) in zip(hosts, pages) { host.rootView = page }
    }

    /// 外部（点切换器）要求显示某一页。使用系统原生 `setContentOffset(animated: true)`（120Hz CADisplayLink），
    /// 同时由 SwiftUI 弹簧驱动滑块 Q 弹移动；切忌用 `UIView.animate` 改 `contentOffset`（会与 UIScrollView 内部物理冲突掉帧）。
    func show(index target: Int, animated: Bool) {
        guard target != index, !scroll.isDragging, !scroll.isDecelerating, view.bounds.width > 0 else { return }
        index = target
        let targetX = view.bounds.width * CGFloat(target)
        if animated {
            isProgrammaticScroll = true
            onProgress(CGFloat(target), true)      // 滑块的弹簧由切换器自己（Core Animation）驱动
            scroll.setContentOffset(CGPoint(x: targetX, y: 0), animated: true)
        } else {
            scroll.contentOffset = CGPoint(x: targetX, y: 0)
            onProgress(CGFloat(target), false)
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        isProgrammaticScroll = false
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isProgrammaticScroll, view.bounds.width > 0 else { return }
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
        onProgress(p, false)
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle() }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        isProgrammaticScroll = false
        settle()
    }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { settle() } }

    private func settle() {
        guard view.bounds.width > 0 else { return }
        let i = Int((scroll.contentOffset.x / view.bounds.width).rounded())
        index = min(max(i, 0), hosts.count - 1)
        onSettle(index)
        flushPending()
    }
}

// MARK: - 吸顶标签页（头部 + 吸顶切换器 + 跟手左右分页）

/// 头部（标题、UP主、选集、简介）与下方双页列表作为一个整体纵向滚动；
/// 头部滚出画面后，标签切换器吸附在顶部（视频画面下方），同时两页仍支持跟手左右滑动切换。
struct StickyPagedTabs<Lead: View, Header: View, First: View, Second: View>: View {
    let titles: [String]
    @Binding var selection: Int
    /// 页头最上面高度会变的一段（标题 + 可展开的简介）。变高变矮时只裁切它、整块平移下面的内容，
    /// 全程是 Core Animation，不逐帧排版。
    let lead: Lead
    let header: Header
    let first: First
    let second: Second
    @StateObject private var state = PagerProgress()
    /// 页头和切换器右侧让位、最宽多少（居中）；分页铺满整宽，页面用同样的数让内容。
    var trailingInset: CGFloat = 0
    var maxWidth: CGFloat = .infinity
    /// 切换器滚进画面下方那一段时回调（用来收掉画面向下的微光）。
    var onRaisedChange: (Bool) -> Void = { _ in }

    init(
        titles: [String],
        selection: Binding<Int>,
        trailingInset: CGFloat = 0,
        maxWidth: CGFloat = .infinity,
        onRaisedChange: @escaping (Bool) -> Void = { _ in },
        @ViewBuilder lead: () -> Lead,
        @ViewBuilder header: () -> Header,
        @ViewBuilder first: () -> First,
        @ViewBuilder second: () -> Second
    ) {
        self.titles = titles
        _selection = selection
        self.trailingInset = trailingInset
        self.maxWidth = maxWidth
        self.onRaisedChange = onRaisedChange
        self.lead = lead()
        self.header = header()
        self.first = first()
        self.second = second()
    }

    var body: some View {
        StickyPagedTabsRepresentable(
            trailingInset: trailingInset,
            maxWidth: maxWidth,
            titles: titles,
            selection: $selection,
            state: state,
            lead: AnyView(lead),
            header: AnyView(header),
            pages: [AnyView(first), AnyView(second)],
            onRaisedChange: onRaisedChange
        )
        .onAppear { state.set(CGFloat(selection)) }
    }
}

/// 切换器上方的底色形状：从顶部一直铺到胶囊的垂直中线，并沿胶囊上半圆弧挖开，
/// 两个上角不会露出下面滚过的内容。`capsuleTop` 是胶囊顶边的 y，`left` / `right` 是胶囊离两边的距离。
private struct AboveCapsule: Shape {
    var capsuleTop: CGFloat
    var left: CGFloat
    var right: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = TabSwitcherView.height / 2, midY = capsuleTop + r
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: midY))
        p.addLine(to: CGPoint(x: rect.maxX - right, y: midY))
        p.addArc(center: CGPoint(x: rect.maxX - right - r, y: midY), radius: r,
                 startAngle: .degrees(0), endAngle: .degrees(-90), clockwise: true)
        p.addLine(to: CGPoint(x: rect.minX + left + r, y: capsuleTop))
        p.addArc(center: CGPoint(x: rect.minX + left + r, y: midY), radius: r,
                 startAngle: .degrees(-90), endAngle: .degrees(-180), clockwise: true)
        p.addLine(to: CGPoint(x: rect.minX, y: midY))
        p.closeSubpath()
        return p
    }
}

/// 切换器撑满时只铺它上方；宽屏上切换器靠右、左边是空的，整行铺实。
/// 总是铺满整宽，`leading` / `trailing` 只是切换器让开的距离：左右切换时另一页会从让开的那一条里经过，不能露出来。
private struct SwitcherBackdrop: View {
    let capsuleTop: CGFloat
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
    let color: Color

    var body: some View {
        GeometryReader { geo in
            if geo.size.width - leading - trailing - 28 >= TabSwitcher.wideThreshold { color }
            else { AboveCapsule(capsuleTop: capsuleTop, left: leading + 14, right: trailing + 14).fill(color) }
        }
    }
}

struct StickyTabBarWrapper: View {
    let titles: [String]
    let state: PagerProgress
    var topInset: CGFloat = 0
    /// 切换器所在的那一栏离左右边缘多远（右侧让开 iPad 标签栏、限制最宽时）；底色铺满整行。
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
    let onSelect: (Int) -> Void

    var body: some View {
        TabSwitcher(titles: titles, progress: state, onSelect: onSelect)
            .padding(.horizontal, 14)
            .padding(.top, 7 + topInset)
            .padding(.bottom, 7)
            .padding(.leading, leading)
            .padding(.trailing, trailing)
            // 纯色底只铺切换器上方（含两个上角）；切换器后面和下方照常透出列表。
            .background(SwitcherBackdrop(capsuleTop: 7 + topInset, leading: leading, trailing: trailing, color: Color(.systemBackground)))
    }
}

struct StickyHeaderWrapper: View {
    let content: AnyView
    let onHeightChange: (CGFloat) -> Void

    var body: some View {
        content
            // 头部的宿主视图高度是固定的（上一次量到的高度）：不按理想高度布局，里面的文字会被这个高度截断，
            // 展开简介时高度就永远长不出来。
            .fixedSize(horizontal: false, vertical: true)
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { onHeightChange(geo.size.height) }
                    .onChange(of: geo.size.height) { onHeightChange($0) }
            })
            // 宿主视图比内容高的瞬间（动画中）内容要贴顶，否则会被居中、从中间向上下两边"推开"。
            .frame(maxHeight: .infinity, alignment: .top)
    }
}

struct StickyPagedTabsRepresentable: UIViewControllerRepresentable {
    var pinInset: CGFloat = 0
    var trailingInset: CGFloat = 0
    var maxWidth: CGFloat = .infinity
    let titles: [String]
    @Binding var selection: Int
    let state: PagerProgress
    var lead: AnyView?
    let header: AnyView
    let pages: [AnyView]
    var onRaisedChange: (Bool) -> Void = { _ in }

    func makeUIViewController(context: Context) -> StickyPagedTabsController {
        let vc = StickyPagedTabsController(state: state, pages: pages)
        vc.pinInset = pinInset
        vc.maxWidth = maxWidth
        vc.trailingInset = trailingInset
        vc.onRaisedChange = onRaisedChange
        vc.onSelectTab = { index in
            if selection != index { selection = index }
        }
        vc.onSettle = { index in
            if selection != index { selection = index }
        }
        vc.update(titles: titles, lead: lead, header: header, pages: pages)
        return vc
    }

    func updateUIViewController(_ vc: StickyPagedTabsController, context: Context) {
        vc.pinInset = pinInset
        vc.maxWidth = maxWidth
        vc.trailingInset = trailingInset
        vc.onRaisedChange = onRaisedChange
        vc.onSelectTab = { index in
            if selection != index { selection = index }
        }
        vc.onSettle = { index in
            if selection != index { selection = index }
        }
        vc.update(titles: titles, lead: lead, header: header, pages: pages)
        vc.show(index: selection, animated: true)
    }
}

/// 允许外层纵向滚动视图与内层列表的纵向滚动视图同时识别手势，但不同时识别横向分页手势。
final class SimultaneousScrollView: UIScrollView, UIGestureRecognizerDelegate {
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

final class StickyPagedTabsController: UIViewController, UIScrollViewDelegate {
    private let outerScroll = SimultaneousScrollView()
    private let pagerScroll = PagingScrollView()
    private let leadHost = UIHostingController(rootView: AnyView(EmptyView()))
    private let headerHost = UIHostingController(rootView: AnyView(EmptyView()))
    private let tabBarHost = UIHostingController(rootView: AnyView(EmptyView()))
    private var pageHosts: [UIHostingController<AnyView>]
    private let state: PagerProgress

    private let tabBarHeight: CGFloat = 50
    /// 吸顶时切换器离屏幕顶的距离（状态栏高度）：状态栏透明，内容从它下面滚过。
    var pinInset: CGFloat = 0 { didSet { if pinInset != oldValue { view.setNeedsLayout() } } }
    /// 页头和切换器右侧让位、最宽多少；分页铺满整宽，滚动条贴着右边缘。
    var trailingInset: CGFloat = 0 { didSet { if trailingInset != oldValue { view.setNeedsLayout() } } }
    var maxWidth: CGFloat = .infinity
    private var column: (x: CGFloat, width: CGFloat) {
        let available = max(view.bounds.width - trailingInset, 0), width = min(available, maxWidth)
        return ((available - width) / 2, width)
    }
    /// 切换器 / 分页区在内容坐标里的 y：没吸顶时紧贴头部下方（上方 `pinInset` 是留给状态栏的透明区，与头部底部重叠）；
    /// 吸顶后跟着滚动偏移走（始终贴在屏幕顶）。头部要继续滚到完全离开屏幕，所以滚动上限仍是 `headerHeight`。
    private var stickyY: CGFloat { max(max(headerHeight - pinInset, 0), outerScroll.contentOffset.y) }

    var onRaisedChange: (Bool) -> Void = { _ in }
    private var isRaised = false

    private func updateStickyFrames() {
        // 微光向下照约 150pt：切换器进到这一段就算「升起」。
        let raised = outerScroll.contentOffset.y > max(headerHeight - 150, 8)
        if raised != isRaised {
            isRaised = raised
            DispatchQueue.main.async { [onRaisedChange] in onRaisedChange(raised) }
        }
        let w = view.bounds.width
        tabBarHost.view.frame = CGRect(x: 0, y: stickyY, width: w, height: tabBarHeight + pinInset)
        pagerScroll.frame = CGRect(x: 0, y: stickyY, width: w, height: pagerScroll.bounds.height)
    }
    private var hasLead = false
    private var leadHeight: CGFloat = 0
    private var restHeight: CGFloat = 0
    private var headerHeight: CGFloat { leadHeight + restHeight }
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

    init(state: PagerProgress, pages: [AnyView]) {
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

        for host in [leadHost, headerHost, tabBarHost] {
            addChild(host)
            host.view.backgroundColor = .clear
            // 头部高度变化时由 UIKit 动画推开下面的内容；超出当前高度的部分被裁掉，随高度逐步露出。
            if host !== tabBarHost { host.view.clipsToBounds = true }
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

    private var pendingUpdate: (titles: [String], lead: AnyView?, header: AnyView, pages: [AnyView])?
    private var appliedTitles: [String] = []
    private var titles: [String] = []
    private var appliedInsets: [CGFloat] = []

    /// 切换动画 / 拖动 / 惯性期间不重设内嵌 SwiftUI 内容（见 `PagerController.update`）；落位后一次性应用。
    private var isInteracting: Bool { isProgrammaticScroll || pagerScroll.isDragging || pagerScroll.isDecelerating }

    func update(titles: [String], lead: AnyView?, header: AnyView, pages: [AnyView]) {
        if isInteracting { pendingUpdate = (titles, lead, header, pages); return }
        apply(titles: titles, lead: lead, header: header, pages: pages)
    }

    private func apply(titles: [String], lead: AnyView?, header: AnyView, pages: [AnyView]) {
        hasLead = lead != nil
        if let lead {
            leadHost.rootView = AnyView(StickyHeaderWrapper(content: lead) { [weak self] h in
                self?.setHeight(h, for: \.leadHeight)
            })
        }
        headerHost.rootView = AnyView(StickyHeaderWrapper(content: header) { [weak self] h in
            self?.setHeight(h, for: \.restHeight)
        })
        self.titles = titles
        updateTabBar()
        for (host, page) in zip(pageHosts, pages) { host.rootView = page }
        view.setNeedsLayout()
    }

    /// 切换器自己是 UIKit 视图、直接观察进度：标题和位置没变就不需要重设（重设会打断它的弹簧动画）。
    private func updateTabBar() {
        let column = column, trailing = max(view.bounds.width - column.x - column.width, 0)
        let insets = [pinInset, column.x, trailing]
        guard titles != appliedTitles || insets != appliedInsets else { return }
        appliedTitles = titles
        appliedInsets = insets
        tabBarHost.rootView = AnyView(StickyTabBarWrapper(titles: titles, state: state, topInset: pinInset, leading: column.x, trailing: trailing) { [weak self] i in
            self?.onSelectTab(i)
        })
    }

    private func flushPending() {
        guard let u = pendingUpdate else { return }
        pendingUpdate = nil
        apply(titles: u.titles, lead: u.lead, header: u.header, pages: u.pages)
    }

    private func setHeight(_ newHeight: CGFloat, for part: ReferenceWritableKeyPath<StickyPagedTabsController, CGFloat>) {
        let rounded = ceil(newHeight)
        guard abs(rounded - self[keyPath: part]) > 0.5 else { return }
        let wasPinned = !outerCanScroll && headerHeight > 0
        let animated = self[keyPath: part] > 0 && view.window != nil && !UIAccessibility.isReduceMotionEnabled
        self[keyPath: part] = rounded
        view.setNeedsLayout()
        // 头部高度变化（展开简介、详情到了、选集出现等）：下面的列表整体顺着滑动，不跳（只向下推）。
        let relayout = { self.view.layoutIfNeeded() }
        if animated {
            UIView.animate(withDuration: VideoSummary.duration, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction],
                           animations: relayout)
        } else {
            relayout()
        }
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

        let column = column
        let fitting = CGSize(width: column.width, height: .greatestFiniteMagnitude)
        if hasLead, leadHeight == 0 { leadHeight = ceil(leadHost.sizeThatFits(in: fitting).height) }
        if restHeight == 0 { restHeight = ceil(headerHost.sizeThatFits(in: fitting).height) }

        outerScroll.frame = view.bounds
        outerScroll.contentSize = CGSize(width: w, height: headerHeight + h)

        leadHost.view.frame = CGRect(x: column.x, y: 0, width: column.width, height: leadHeight)
        headerHost.view.frame = CGRect(x: column.x, y: leadHeight, width: column.width, height: restHeight)
        updateTabBar()
        tabBarHost.view.frame = CGRect(x: 0, y: stickyY, width: w, height: tabBarHeight + pinInset)

        // 分页内容从 headerHeight 开始，顶部的 50pt 由列表自身留白，滚上去时内容直接透在悬浮液态玻璃标签下方。
        let pagerH = max(0, h)
        pagerScroll.frame = CGRect(x: 0, y: stickyY, width: w, height: pagerH)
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
            state.set(CGFloat(target), animated: true)
            pagerScroll.setContentOffset(CGPoint(x: targetX, y: 0), animated: true)
        } else {
            pagerScroll.contentOffset = CGPoint(x: targetX, y: 0)
            state.set(CGFloat(target))
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        if scrollView === pagerScroll { isProgrammaticScroll = false }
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
            state.set(p)
            return
        }

        guard scrollView === outerScroll, !isAdjusting else { return }
        defer { updateStickyFrames() }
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

    /// 把页头往上收最多 `distance`（键盘盖住了列表里的输入框时），返回收了多少。
    func raiseHeader(by distance: CGFloat) -> CGFloat {
        let amount = min(distance, max(headerHeight - outerScroll.contentOffset.y, 0))
        guard amount > 0.5 else { return 0 }
        let target = outerScroll.contentOffset.y + amount
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) {
            self.outerScroll.contentOffset.y = target
        }
        return amount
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
        if scrollView === pagerScroll {
            isProgrammaticScroll = false
            settle()
        }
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
        flushPending()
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


/// 任意页数的吸顶分页：头部随内容一起向上滚走，切换器吸在顶部，下面各页可跟手左右滑动。
struct StickyPager<Header: View>: View {
    let titles: [String]
    @Binding var selection: Int
    let header: Header
    let pages: [AnyView]
    @StateObject private var state: PagerProgress

    var pinInset: CGFloat = 0

    init(titles: [String], selection: Binding<Int>, pinInset: CGFloat = 0, pages: [AnyView], @ViewBuilder header: () -> Header) {
        self.pinInset = pinInset
        self.titles = titles
        _selection = selection
        self.pages = pages
        self.header = header()
        _state = StateObject(wrappedValue: PagerProgress(CGFloat(selection.wrappedValue)))
    }

    var body: some View {
        StickyPagedTabsRepresentable(pinInset: pinInset, titles: titles, selection: $selection, state: state,
                                     header: AnyView(header), pages: pages)
    }
}
