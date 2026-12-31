import AppKit
import SwiftUI

/// 全 App 的文字按钮样式：胶囊形，与 `FullWidthSegmented`、`FilterMenu` 同高、同底色、同悬停反馈。
/// 不用系统的 `.bordered` / `.borderedProminent`：它们的圆角、底色随系统版本变化，和自绘控件放在一起不统一。
/// - `.pill`：普通操作；`.pillProminent`：一组里的主操作；`.pillDestructive`：破坏性操作；`.pillTile`：带图标的方块选项。
/// 尺寸跟随 `.controlSize`：small 24、regular 28、large 36。
struct PillButtonStyle: ButtonStyle {
    enum Kind { case normal, prominent, destructive, tile }
    var kind: Kind = .normal
    /// 与别的控件排在一起时指定高度，不跟随 `.controlSize`。
    var fixedHeight: CGFloat?
    var fill: Color = .glassFill
    /// 外形跟下拉框走（`ControlCorner`）：选项、菜单按钮和它两边的翻页按钮，以及 UP 主主页的关注按钮、关注页的「打开主页」。
    var isSelector = false

    func makeBody(configuration: Configuration) -> some View { Pill(configuration: configuration, kind: kind, fixedHeight: fixedHeight, fill: fill, isSelector: isSelector) }

    private struct Pill: View {
        let configuration: Configuration
        let kind: Kind
        let fixedHeight: CGFloat?
        let fill: Color
        let isSelector: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.controlSize) private var controlSize
        @State private var hovering = false

        private var height: CGFloat {
            if let fixedHeight { return fixedHeight }
            switch controlSize {
            case .mini, .small: return 24
            case .regular: return 28
            default: return 36
            }
        }
        private var padding: CGFloat { height == 24 ? 11 : height == 28 ? 14 : height == 32 ? 16 : 18 }
        private var shape: RoundedRectangle {
            RoundedRectangle(cornerRadius: kind == .tile ? 12 : isSelector ? ControlCorner.radius(height) : height / 2, style: .continuous)
        }
        private var foreground: Color {
            switch kind {
            case .prominent: return .glassOnHighlight
            case .destructive: return .red
            case .normal, .tile: return .glassPrimary
            }
        }
        /// 悬停和按下叠加的一层；主操作底色深，用黑色压暗。
        private var feedback: Color {
            guard isEnabled, hovering || configuration.isPressed else { return .clear }
            if kind == .prominent { return .black.opacity(configuration.isPressed ? 0.16 : 0.07) }
            return configuration.isPressed ? .glassFill : .glassHover
        }

        var body: some View {
            configuration.label
                .font(.system(size: height == 24 ? 12 : 13, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(foreground)
                .padding(.horizontal, kind == .tile ? 0 : padding)
                .frame(height: kind == .tile ? nil : height)
                .background(feedback, in: shape)
                .background(kind == .prominent ? Color.glassHighlight : fill, in: shape)
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.15), value: hovering)
        }
    }
}

extension ButtonStyle where Self == PillButtonStyle {
    static var pill: PillButtonStyle { .init() }
    static var pillSelector: PillButtonStyle { .init(isSelector: true) }
    static var pillProminent: PillButtonStyle { .init(kind: .prominent) }
    static var pillDestructive: PillButtonStyle { .init(kind: .destructive) }
    static var pillTile: PillButtonStyle { .init(kind: .tile) }
}

/// 原生列表单元格里用的同款胶囊按钮（单元格不塞 `NSHostingView`）。设了 `pullDownMenu` 时点击弹出菜单，并带一个向下的箭头。
final class PillNSButton: NSButton {
    var pullDownMenu: NSMenu? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }

    init(title: String) {
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        focusRingType = .default
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    private var text: NSAttributedString {
        NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                                                       .foregroundColor: NSColor.glassPrimary])
    }
    private static let arrowSpace: CGFloat = 13

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(text.size().width) + 28 + (pullDownMenu == nil ? 0 : Self.arrowSpace), height: 28)
    }

    override var isHighlighted: Bool { didSet { needsDisplay = true } }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func viewDidHide() { super.viewDidHide(); hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.cgContext.setAlpha(isEnabled ? 1 : 0.4)
        let shape = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor.glassFill.setFill(); shape.fill()
        if isEnabled, isHighlighted || hovering {
            (isHighlighted ? NSColor.glassFill : .glassHover).setFill(); shape.fill()
        }
        let size = text.size()
        text.draw(at: NSPoint(x: 14, y: (bounds.height - size.height) / 2))
        guard pullDownMenu != nil else { return }
        let x = bounds.maxX - 14 - 7, y = bounds.midY, down: CGFloat = isFlipped ? 1 : -1
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: x, y: y - 1.75 * down))
        arrow.line(to: NSPoint(x: x + 3.5, y: y + 1.75 * down))
        arrow.line(to: NSPoint(x: x + 7, y: y - 1.75 * down))
        arrow.lineWidth = 1.6; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
        NSColor.glassSecondary.setStroke(); arrow.stroke()
    }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
    override var focusRingMaskBounds: NSRect { bounds }

    override func mouseDown(with event: NSEvent) {
        if pullDownMenu != nil { if isEnabled { showMenu() } } else { super.mouseDown(with: event) }
    }
    override func performClick(_ sender: Any?) {
        if pullDownMenu != nil { if isEnabled { showMenu() } } else { super.performClick(sender) }
    }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        performClick(nil); return true
    }
    private func showMenu() {
        isHighlighted = true
        pullDownMenu?.popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.maxY + 4 : -4), in: self)
        isHighlighted = false
        hovering = false
    }
}
