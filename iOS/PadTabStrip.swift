import SwiftUI
import UIKit
import SwiftliliKit

/// iPad 标签栏的本体（`PadTabBar` 里那条胶囊）：点按切换，也可以按住高亮块滑到别的栏目，松手切换；滑出标签栏再松手则取消。
///
/// 用 UIKit 而不是 SwiftUI：高亮块的动画交给系统渲染进程，换页时主线程再忙也不会停；旧系统毛玻璃的投影是一张预先画好的图，不用每帧重算。
struct PadTabStrip: UIViewRepresentable {
    @Binding var selection: AppSection
    let isSide: Bool
    /// 点了当前标签。
    let onReselect: () -> Void

    func makeUIView(context: Context) -> PadTabStripView {
        let view = PadTabStripView(selection: selection, isSide: isSide)
        update(view)
        return view
    }

    func updateUIView(_ view: PadTabStripView, context: Context) {
        update(view)
        view.isSide = isSide
        view.show(selection)
    }

    private func update(_ view: PadTabStripView) {
        view.onSelect = { selection = $0 }
        view.onReselect = onReselect
    }
}

final class PadTabStripView: UIView, UIPointerInteractionDelegate {
    var onSelect: (AppSection) -> Void = { _ in }
    var onReselect: () -> Void = {}
    var isSide: Bool { didSet { if isSide != oldValue {
        items.forEach { $0.showsTitle = !isSide }
        if #unavailable(iOS 26.0) { shadow.image = Self.shadowImage(diameter: isSide ? 48 : 56) }
        setNeedsLayout()
    } } }

    private static let inset: CGFloat = 4
    private let sections = AppSection.allCases
    private let items: [Item]
    private let glass: UIVisualEffectView
    private let pill = UIView()
    private lazy var shadow = UIImageView(image: Self.shadowImage(diameter: isSide ? 48 : 56))

    private static let shadowMargin: CGFloat = 16
    /// 胶囊外圈的投影，中间挖空：毛玻璃是半透明的，投影垫在下面会让它发灰。
    private static func shadowImage(diameter: CGFloat) -> UIImage {
        let side = diameter + shadowMargin * 2
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { context in
            let circle = UIBezierPath(ovalIn: CGRect(x: shadowMargin, y: shadowMargin, width: diameter, height: diameter))
            context.cgContext.setShadow(offset: CGSize(width: 0, height: 2), blur: 12, color: UIColor.black.withAlphaComponent(0.08).cgColor)
            UIColor.black.setFill()
            circle.fill()
            context.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
            circle.fill(with: .clear, alpha: 1)
        }
        let cap = side / 2 - 0.5
        return image.resizableImage(withCapInsets: UIEdgeInsets(top: cap, left: cap, bottom: cap, right: cap), resizingMode: .stretch)
    }

    /// 已经选中的栏目；`highlighted` 是高亮块此刻所在的（滑动时跟着手指走）。
    private var selected: Int
    private var highlighted: Int
    private var isTracking = false
    private var isDragging = false
    private var start: CGPoint = .zero

    // 果冻形变。跟手时由 `ticker` 逐帧推进；松手、点击时整段预先算好。
    private var jelly = Jelly()
    private var ticker: CADisplayLink?
    private var speed: CGFloat = 0
    private var movedAt: CFTimeInterval = 0
    /// 上一次手指移动到的栏目位置。
    private var fingerPosition: CGFloat = 0

    init(selection: AppSection, isSide: Bool) {
        self.isSide = isSide
        items = AppSection.allCases.map(Item.init)
        selected = AppSection.allCases.firstIndex(of: selection) ?? 0
        highlighted = selected
        if #available(iOS 26.0, *) {
            glass = UIVisualEffectView(effect: UIGlassEffect())
            glass.cornerConfiguration = .capsule()
        } else {
            glass = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
            glass.clipsToBounds = true
            glass.layer.borderWidth = 1
        }
        super.init(frame: .zero)
        if #unavailable(iOS 26.0) { addSubview(shadow) }
        addSubview(glass)
        pill.backgroundColor = UIColor.label.withAlphaComponent(0.08)
        glass.contentView.addSubview(pill)
        for (i, item) in items.enumerated() {
            item.showsTitle = !isSide
            item.setHighlighted(i == selected)
            item.onActivate = { [weak self] in self?.commit(i) }
            glass.contentView.addSubview(item)
            item.addInteraction(UIPointerInteraction(delegate: self))
            item.addInteraction(UILargeContentViewerInteraction())
        }

        let press = UILongPressGestureRecognizer(target: self, action: #selector(handle(_:)))
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude
        addGestureRecognizer(press)
        accessibilityLabel = "标签栏"
        accessibilityTraits = .tabBar
        accessibilityContainerType = .semanticGroup
        updateBorder()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        updateBorder()
    }

    /// `CGColor` 不会跟着深浅色变。
    private func updateBorder() {
        if #unavailable(iOS 26.0) {
            glass.layer.borderColor = UIColor.label.withAlphaComponent(0.08).resolvedColor(with: traitCollection).cgColor
        }
    }

    // MARK: 布局

    private var step: CGFloat {
        ((isSide ? bounds.height : bounds.width) - Self.inset * 2) / CGFloat(sections.count)
    }

    private func frame(at position: CGFloat) -> CGRect {
        let inset = Self.inset
        return isSide
            ? CGRect(x: inset, y: inset + step * position, width: bounds.width - inset * 2, height: step)
            : CGRect(x: inset + step * position, y: inset, width: step, height: bounds.height - inset * 2)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glass.frame = bounds
        let radius = min(bounds.width, bounds.height) / 2
        if #unavailable(iOS 26.0) {
            glass.layer.cornerRadius = radius
            shadow.frame = bounds.insetBy(dx: -Self.shadowMargin, dy: -Self.shadowMargin)
        }
        for (i, item) in items.enumerated() { item.frame = frame(at: CGFloat(i)) }
        if !isDragging { placePill(CGFloat(highlighted)) }
    }

    private func placePill(_ position: CGFloat) {
        let target = frame(at: position)
        pill.center = CGPoint(x: target.midX, y: target.midY)
        shapePill(target)
    }

    /// 只改大小和圆角，不碰位置：正在追手指的动画照常走。
    private func shapePill(_ target: CGRect) {
        let shape = jelly.shape(target, vertical: isSide)
        pill.bounds = CGRect(origin: .zero, size: shape.size)
        pill.layer.cornerRadius = min(shape.width, shape.height) / 2
    }

    // MARK: 果冻形变

    private func finger(movedTo position: CGFloat) {
        let now = CACurrentMediaTime()
        speed = (position - fingerPosition) * step / CGFloat(max(now - movedAt, 1.0 / 120))
        fingerPosition = position
        movedAt = now
        guard ticker == nil, window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        ticker = link
    }

    private func stopTicking() {
        ticker?.invalidate()
        ticker = nil
    }

    /// 手指停住后没有回调了，回弹靠这里走完；停稳就撤掉。
    @objc private func tick(_ link: CADisplayLink) {
        let current = CACurrentMediaTime() - movedAt < 0.05 ? speed : 0
        let elapsed = CGFloat(min(max(link.targetTimestamp - link.timestamp, 0), 1.0 / 30))
        for _ in 0..<2 { jelly.advance(speed: current, by: elapsed / 2) }
        if current == 0, !jelly.isMoving {
            jelly = Jelly()
            stopTicking()
        }
        shapePill(frame(at: fingerPosition))
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopTicking(); jelly = Jelly() }
    }

    // MARK: 选中

    /// 外部改了栏目（快捷键、页面里的跳转）。
    func show(_ section: AppSection) {
        guard let index = sections.firstIndex(of: section), index != selected else { return }
        selected = index
        if !isTracking { settle(on: index) }
    }

    private func highlight(_ index: Int) {
        guard index != highlighted else { return }
        items[highlighted].setHighlighted(false)
        items[index].setHighlighted(true)
        highlighted = index
    }

    private func settle(on index: Int) {
        highlight(index)
        let from = pill.layer.presentation()?.position ?? pill.center
        let state = jelly
        jelly = Jelly()
        stopTicking()
        pill.layer.removeWobble()
        animate(duration: 0.4, damping: 0.8) { self.placePill(CGFloat(index)) }
        // 弹簧参数和上面的 `UIView.animate` 大致对应。
        let rest = frame(at: CGFloat(index))
        let distance = isSide ? rest.midY - from.y : rest.midX - from.x
        guard window != nil, !UIAccessibility.isReduceMotionEnabled,
              let shapes = state.shapes(sliding: rest, distance: distance, velocity: 0,
                                        stiffness: 210, damping: 23, vertical: isSide) else { return }
        pill.layer.addWobble(shapes, rest: rest)
    }

    private func animate(duration: TimeInterval, damping: CGFloat, _ changes: @escaping () -> Void) {
        guard window != nil, !UIAccessibility.isReduceMotionEnabled else { return changes() }
        UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: damping, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState], animations: changes)
    }

    private func commit(_ index: Int) {
        settle(on: index)
        guard index != selected else { return onReselect() }
        selected = index
        // 换页要占住主线程一小会儿：先把高亮块的动画交出去，画面有了反应再换。
        CATransaction.flush()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.selected == index else { return }
            self.onSelect(self.sections[index])
        }
    }

    // MARK: 触摸

    @objc private func handle(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: self)
        let raw = ((isSide ? point.y : point.x) - Self.inset) / max(step, 1) - 0.5
        let position = min(max(raw, 0), CGFloat(sections.count - 1))
        switch gesture.state {
        case .began:
            isTracking = true
            isDragging = false
            start = point
            fingerPosition = CGFloat(highlighted)
            movedAt = CACurrentMediaTime()
        case .changed:
            if !isDragging {
                guard hypot(point.x - start.x, point.y - start.y) > 8 else { return }
                isDragging = true
            }
            // 每次移动都用很短的动画追过去：起手时高亮块滑到手指下面，之后贴着手指走。
            highlight(Int(position.rounded()))
            finger(movedTo: position)
            animate(duration: 0.18, damping: 1) { self.placePill(position) }
        case .ended:
            isTracking = false
            let dragged = isDragging
            isDragging = false
            if !bounds.insetBy(dx: -60, dy: -60).contains(point) { settle(on: selected) }
            else if dragged, Int(position.rounded()) == selected { settle(on: selected) }   // 滑回原处不算再点一次
            else { commit(Int(position.rounded())) }
        case .cancelled, .failed:
            isTracking = false
            isDragging = false
            settle(on: selected)
        default: break
        }
    }

    // MARK: 指针

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        guard let item = interaction.view else { return nil }
        let shape = UIBezierPath(roundedRect: item.frame, cornerRadius: min(item.bounds.width, item.bounds.height) / 2)
        return UIPointerStyle(effect: .highlight(UITargetedPreview(view: item)), shape: .path(shape))
    }

    // MARK: 一格

    private final class Item: UIView {
        var onActivate: () -> Void = {}
        var showsTitle = false { didSet { label.isHidden = !showsTitle; setNeedsLayout() } }
        private let line: UIImageView
        private let fill: UIImageView
        private let label = UILabel()

        init(_ section: AppSection) {
            // 线框和实心两张叠着，切换只改透明度。
            line = UIImageView(image: UIImage(named: section.icon)?.withRenderingMode(.alwaysTemplate))
            fill = UIImageView(image: UIImage(named: section.iconFill)?.withRenderingMode(.alwaysTemplate))
            super.init(frame: .zero)
            line.tintColor = .label
            fill.tintColor = UIColor(named: "AccentColor")
            for image in [line, fill] { image.contentMode = .scaleAspectFit; addSubview(image) }
            label.text = section.title
            label.font = .systemFont(ofSize: 10, weight: .medium)
            label.textAlignment = .center
            label.isHidden = true
            addSubview(label)
            isAccessibilityElement = true
            accessibilityLabel = section.title
            showsLargeContentViewer = true
            largeContentTitle = section.title
            largeContentImage = fill.image
            scalesLargeContentImage = true
        }

        required init?(coder: NSCoder) { fatalError() }

        func setHighlighted(_ on: Bool) {
            line.alpha = on ? 0 : 1
            fill.alpha = on ? 1 : 0
            label.textColor = on ? UIColor(named: "AccentColor") : .label
            accessibilityTraits = on ? [.button, .selected] : .button
        }

        override func accessibilityActivate() -> Bool { onActivate(); return true }

        override func layoutSubviews() {
            super.layoutSubviews()
            let textHeight: CGFloat = showsTitle ? 12 : 0, gap: CGFloat = showsTitle ? 2 : 0
            let top = (bounds.height - 24 - gap - textHeight) / 2
            line.frame = CGRect(x: (bounds.width - 24) / 2, y: top, width: 24, height: 24)
            fill.frame = line.frame
            label.frame = CGRect(x: 0, y: top + 24 + gap, width: bounds.width, height: textHeight)
        }
    }
}
