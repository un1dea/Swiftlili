import SwiftUI
import UIKit

/// 所有页面共用的顶部渐变，与 macOS 首页工具栏下面的淡出是同一种效果：
/// 内容滚到标题、切换器、状态栏后面时渐渐融进页面背景。
/// - 只是一条静态的纯色渐变，没有毛玻璃，也不用系统的滚动边缘效果。
/// - 最深处也只有 80% 的底色，后面的内容隐约透得出来。
/// - 过渡拉得很长，曲线两端没有折角，封面上看不出从哪里开始变淡。
/// - 停在页面顶部时完全不显示，滚过 `ramp` 之后才完全显现，第一排内容不会被洗白。
///
/// 列表（`TopAnchoredCollectionView`）自带，高度取列表的顶部留白，页面什么都不用写；
/// 用 SwiftUI `ScrollView` 的页面放一个 `TopFade`。
final class TopFadeView: UIView {
    /// 从控件底边往上这么多开始变淡。
    private static let lead: CGFloat = 28
    /// 控件底边往下这么多才完全透明。封面越大过渡越长：手机 88，Duo 展开约 114，iPad 横屏约 144。
    static var currentTail: CGFloat { min(max((DeviceLayout.window?.bounds.width ?? 0) * 0.12, 88), 144) }
    private static let ramp: CGFloat = 32
    private static let peak: CGFloat = 0.8
    private static let steps = 24

    override class var layerClass: AnyClass { CAGradientLayer.self }

    /// 最下面一行控件的底边。
    var controlsBottom: CGFloat = -1 { didSet { if controlsBottom != oldValue { rebuild() } } }
    var tail: CGFloat = 88 { didSet { if tail != oldValue { rebuild() } } }
    var length: CGFloat { controlsBottom + tail }

    static func strength(scrolled: CGFloat) -> CGFloat { min(max(scrolled / ramp, 0), 1) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        layer.zPosition = 50   // 压在格子上面
    }
    required init?(coder: NSCoder) { fatalError() }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previous) { rebuild() }
    }

    private func rebuild() {
        guard controlsBottom >= 0, let gradient = layer as? CAGradientLayer else { return }
        let start = max(controlsBottom - Self.lead, 0) / length
        let color = UIColor.systemBackground.resolvedColor(with: traitCollection)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.locations = (0...Self.steps).map { NSNumber(value: Double(start + (1 - start) * CGFloat($0) / CGFloat(Self.steps))) }
        gradient.colors = (0...Self.steps).map { i in
            let x = CGFloat(i) / CGFloat(Self.steps)
            return color.withAlphaComponent(Self.peak * (1 - x * x * (3 - 2 * x))).cgColor   // smoothstep，与 macOS 相同
        }
        CATransaction.commit()
    }
}

/// 整块均匀的毛玻璃页头，用在顶上有几行文字和控件的页面（关注、我的、榜单）：到控件下面为止，没有渐变和分隔线。
/// 停在顶部时没有，内容滚到后面才出现（与 macOS 番剧索引的页头相同）。
///
/// 出现和消失只跟滚动距离走，不按时间播动画：毛玻璃一离开顶部就整块在位，上面盖一层页面底色，随距离淡掉。
/// 按时间淡入的话，甩得快时内容已经滚到标题后面，毛玻璃还没出来。
final class TopFrostView: UIVisualEffectView {
    /// 滚过这么多，底色完全淡掉。要短于第一排内容到控件的间距。
    private static let ramp: CGFloat = 16
    var bottom: CGFloat = 0
    private let cover = UIView()

    init() {
        super.init(effect: UIBlurEffect(style: .systemChromeMaterial))
        isUserInteractionEnabled = false
        isHidden = true
        layer.zPosition = 50
        cover.backgroundColor = .systemBackground
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.frame = contentView.bounds
        contentView.addSubview(cover)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// `scrolled` 是离顶部的距离。停在顶部和下拉时整个不在，不挡下拉刷新。
    func update(scrolled: CGFloat) {
        isHidden = scrolled <= 0.5
        cover.alpha = 1 - min(max(scrolled / Self.ramp, 0), 1)
    }
}

/// 给 SwiftUI `ScrollView` 的页面用。`scrolled` 是离顶部的距离。
struct TopFade: View {
    let controlsBottom: CGFloat
    let scrolled: CGFloat

    var body: some View {
        let tail = TopFadeView.currentTail
        Gradient(controlsBottom: controlsBottom, tail: tail)
            .frame(height: controlsBottom + tail)
            .frame(maxWidth: .infinity)
            .opacity(TopFadeView.strength(scrolled: scrolled))
            // 左右也铺出安全区：iPhone Duo 的系统竖栏、iPad 的标签栏占右侧一列，不能在那里断开。
            .ignoresSafeArea(edges: [.top, .horizontal])
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private struct Gradient: UIViewRepresentable {
        let controlsBottom: CGFloat
        let tail: CGFloat
        func makeUIView(context: Context) -> TopFadeView { TopFadeView() }
        func updateUIView(_ view: TopFadeView, context: Context) { view.tail = tail; view.controlsBottom = controlsBottom }
    }
}

extension View {
    /// 自己放 `TopFade` 的 `ScrollView` 关掉 iOS 26 自带的顶部边缘效果，免得两层叠在一起。
    @ViewBuilder func hidesSystemTopEdge() -> some View {
        if #available(iOS 26.0, *) { scrollEdgeEffectHidden(true, for: .top) } else { self }
    }
}

@MainActor final class ScrollOffset: ObservableObject {
    @Published var value: CGFloat = 0
}

/// 单独观察滚动距离，滚动时不重算整页。
struct ScrollTopFade: View {
    @ObservedObject var offset: ScrollOffset
    let controlsBottom: CGFloat
    var body: some View { TopFade(controlsBottom: controlsBottom, scrolled: offset.value) }
}

/// 放在滚动内容里，往上找到承载它的 `UIScrollView`：iPad 上让滚动条贴屏幕右边缘，需要时报告滚动距离。
struct ScrollProbe: UIViewRepresentable {
    var onScroll: ((CGFloat) -> Void)?

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.onScroll = onScroll }

    final class Probe: UIView {
        var onScroll: ((CGFloat) -> Void)?
        private var observation: NSKeyValueObservation?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            isUserInteractionEnabled = false
            observation = nil
            guard window != nil else { return }
            var view = superview
            while let v = view, !(v is UIScrollView) { view = v.superview }
            guard let scroll = view as? UIScrollView else { return }
            // 和其它列表一样：滚动条不跟着内容让开标签栏。
            if UIDevice.current.userInterfaceIdiom == .pad { scroll.automaticallyAdjustsScrollIndicatorInsets = false }
            guard onScroll != nil else { return }
            observation = scroll.observe(\.contentOffset) { [weak self] scroll, _ in
                // 排版过程中也会触发，推迟一拍再改 SwiftUI 状态。
                DispatchQueue.main.async { self?.onScroll?(max(scroll.contentOffset.y + scroll.adjustedContentInset.top, 0)) }
            }
        }
    }
}
