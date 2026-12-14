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
        VStack(spacing: 0) {
            TabSwitcher(titles: titles, progress: progress) { selection = $0 }
                .padding(.horizontal, 16).padding(.vertical, 8)
            PagerRepresentable(first: AnyView(first), second: AnyView(second),
                               selection: $selection, progress: $progress)
        }
    }
}

/// 分段切换器：一块选中底色跟着 `progress` 平移，文字颜色同步渐变（与 Mac 版分段控件一致的做法）。
struct TabSwitcher: View {
    let titles: [String]
    let progress: CGFloat
    let onSelect: (Int) -> Void
    private let inset: CGFloat = 2

    var body: some View {
        GeometryReader { geo in
            let count = max(titles.count, 1)
            let segment = (geo.size.width - inset * 2) / CGFloat(count)
            ZStack(alignment: .leading) {
                Capsule().fill(Color("AccentColor"))
                    .frame(width: segment, height: geo.size.height - inset * 2)
                    .offset(x: inset + segment * progress)
                HStack(spacing: 0) {
                    ForEach(titles.indices, id: \.self) { i in
                        // 离该页越近越白，越远越是主色。
                        let nearness = max(0, 1 - abs(progress - CGFloat(i)))
                        Button { onSelect(i) } label: {
                            Text(titles[i])
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color(UIColor.label).opacity(1 - nearness).mix(.white, nearness))
                                .frame(width: segment, height: geo.size.height)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, inset)
            }
            .background(Color.primary.opacity(0.08), in: Capsule())
        }
        .frame(height: 34)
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
    let first: AnyView
    let second: AnyView
    @Binding var selection: Int
    @Binding var progress: CGFloat

    func makeUIViewController(context: Context) -> PagerController {
        let vc = PagerController(pages: [first, second])
        vc.onProgress = { value in progress = value }
        vc.onSettle = { index in if selection != index { selection = index } }
        return vc
    }

    func updateUIViewController(_ vc: PagerController, context: Context) {
        vc.onProgress = { value in progress = value }
        vc.onSettle = { index in if selection != index { selection = index } }
        vc.update(pages: [first, second])
        vc.show(index: selection, animated: true)
    }
}

final class PagerController: UIViewController, UIScrollViewDelegate {
    private let scroll = UIScrollView()
    private var hosts: [UIHostingController<AnyView>]
    private var index = 0
    private var lastWidth: CGFloat = 0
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

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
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

    func update(pages: [AnyView]) {
        for (host, page) in zip(hosts, pages) { host.rootView = page }
    }

    /// 外部（点切换器）要求显示某一页。拖动 / 惯性滚动期间不打断。
    func show(index target: Int, animated: Bool) {
        guard target != index, !scroll.isDragging, !scroll.isDecelerating, view.bounds.width > 0 else { return }
        index = target
        scroll.setContentOffset(CGPoint(x: view.bounds.width * CGFloat(target), y: 0), animated: animated)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard view.bounds.width > 0 else { return }
        let p = min(max(scrollView.contentOffset.x / view.bounds.width, 0), CGFloat(hosts.count - 1))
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
