import AppKit
import SwiftUI

// 玻璃表面和它上面的颜色，全 App 只在这里维护。
//
// 用法：
//   SwiftUI   内容.glassSurface(.panel, in: .capsule)
//   AppKit    FloatingGlassView(shape:)，内容放进 contentView，文字用 NSColor.glassPrimary 等
//
// 里面的内容会拿到匹配的深 / 浅外观，所以只要用下面这组颜色，各种表面、两种外观都不用单独判断。

// MARK: - 用哪种表面

/// 当前的玻璃表面。所有公共方法都看它，页面里不要判断系统版本或开关。
enum GlassStyle {
    /// macOS 26+ 液态玻璃。
    case liquid
    /// 更早系统的毛玻璃。
    case frosted
    /// 设置里关掉了「玻璃效果」：浅色或深色的半透明纯色，跟随 App 外观。
    case solid

    static var current: GlassStyle {
        if GlassPreference.isSolid { return .solid }
        return GlassAdaptation.isSupported ? .liquid : .frosted
    }
}

/// 设置里的「玻璃效果」开关。存的是「关闭」，默认打开。
enum GlassPreference {
    static let key = "disableBlur"
    static let changed = Notification.Name("GlassPreferenceChanged")
    static var isSolid: Bool { UserDefaults.standard.bool(forKey: key) }

    /// 「玻璃适应画面」：液态玻璃要不要取样身后的画面 / 图片来定深浅，默认打开。
    static let samplingKey = "glassSampling"
    static var samples: Bool { UserDefaults.standard.object(forKey: samplingKey) as? Bool ?? true }

    /// 开关变了：玻璃视图换表面，原生列表里按表面取色的文字重新取色。SwiftUI 部分靠 `@AppStorage` 自己更新。
    @MainActor static func notifyChanged() {
        NotificationCenter.default.post(name: changed, object: nil)
        func refresh(_ view: NSView) {
            view.viewDidChangeEffectiveAppearance()
            view.needsLayout = true
            view.subviews.forEach(refresh)
        }
        NSApp.windows.compactMap(\.contentView).forEach(refresh)
    }
}

/// 视频画面 / 图片上的玻璃怎么定深浅，只在这里判断：
/// - 液态玻璃很透，会被身后的画面带着变：固定深色玻璃 + 浅色文字，身后亮时再加深。
///   这要取样画面，可以在设置里关掉（「玻璃适应画面」），关掉后跟随 App 的深 / 浅外观，垫一层同色的底保证可读。
/// - 毛玻璃和纯色本身够实，不受画面影响：直接跟随 App 的深 / 浅外观，不取样。
enum GlassAdaptation {
    /// 系统有没有液态玻璃。
    static let isSupported: Bool = {
        if #available(macOS 26.0, *) { return true }
        return false
    }()
    static var followsBackdrop: Bool { GlassStyle.current == .liquid && GlassPreference.samples }
}

// MARK: - 颜色

extension NSColor {
    /// 主要文字 / 图标。
    static let glassPrimary = glass(light: .black, 0.95, dark: .white, 1)
    /// 次要文字、占位符。
    static let glassSecondary = glass(light: .black, 0.6, dark: .white, 0.72)
    /// 悬停底色。
    static let glassHover = glass(light: .black, 0.08, dark: .white, 0.14)
    /// 控件凹槽、滑轨、次级按钮的底色。
    static let glassFill = glass(light: .black, 0.08, dark: .white, 0.18)
    /// 比 `glassFill` 淡一档：直接放在页面上、成排出现的胶囊按钮。
    static let glassFillQuiet = glass(light: .black, 0.055, dark: .white, 0.14)
    /// 边缘描线。
    static let glassStroke = glass(light: .black, 0.12, dark: .white, 0.18)
    /// 高亮：选中、进度、主按钮。上面的文字用 `glassOnHighlight`。
    static let glassHighlight = NSColor.controlAccentColor
    static let glassOnHighlight = NSColor.white
    /// 高亮色的文字（直接写在玻璃上，不是压在高亮底上）。品牌粉在浅色玻璃上太淡，浅色下换深一档。
    static let glassHighlightText = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .controlAccentColor : NSColor(srgbRed: 0.80, green: 0.16, blue: 0.37, alpha: 1)
    }
    /// 有正文的玻璃面板里薄薄垫一层，背后画面明暗不定时文字才稳定可读。
    /// 不能再厚：垫厚了会把液态玻璃的通透和折射盖掉。
    static let glassUnderlay = glass(light: .white, 0.3, dark: NSColor(white: 0.15, alpha: 1), 0.35)

    /// 深色玻璃压在亮画面 / 亮图片上时垫的底。不用玻璃自带的 tint：窗口不在最前时系统会丢掉它。
    static let glassOverBright = NSColor.black.withAlphaComponent(0.55)
    /// 不取样时，液态玻璃压在画面 / 图片上垫的底：深浅跟随 App，不管身后是亮是暗文字都要可读。
    static let glassOverPicture = glass(light: .white, 0.6, dark: .black, 0.5)
    /// 关掉「玻璃效果」后所有玻璃表面换成的底。
    static let glassSolid = glass(light: .white, 0.86, dark: NSColor(white: 0.09, alpha: 1), 0.82)
    /// 关掉「玻璃效果」时角标的底。
    static let glassBadge = glass(light: .white, 0.82, dark: .black, 0.62)

    private static func glass(light: NSColor, _ lightAlpha: CGFloat, dark: NSColor, _ darkAlpha: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            // 「提高对比度」：半透明的颜色统一加深一档。
            let boost: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 1.35 : 1
            return isDark ? dark.withAlphaComponent(min(darkAlpha * boost, 1))
                          : light.withAlphaComponent(min(lightAlpha * boost, 1))
        }
    }
}

extension Color {
    static let glassPrimary = Color(nsColor: .glassPrimary)
    static let glassSecondary = Color(nsColor: .glassSecondary)
    static let glassHover = Color(nsColor: .glassHover)
    static let glassFill = Color(nsColor: .glassFill)
    static let glassFillQuiet = Color(nsColor: .glassFillQuiet)
    static let glassStroke = Color(nsColor: .glassStroke)
    static let glassHighlight = AppTheme.accent
    static let glassOnHighlight = Color(nsColor: .glassOnHighlight)
    static let glassHighlightText = Color(nsColor: .glassHighlightText)
    static let glassUnderlay = Color(nsColor: .glassUnderlay)
    static let glassBadge = Color(nsColor: .glassBadge)
    static let glassSolid = Color(nsColor: .glassSolid)
    static let glassOverBright = Color(nsColor: .glassOverBright)
    static let glassOverPicture = Color(nsColor: .glassOverPicture)
}

// MARK: - 表面

/// 表面的用途。默认跟随 App 的深 / 浅外观；压在视频画面和图片上的固定深色玻璃，身后亮时再加深（`BackdropSampler`、`imageGlass()`）。
enum GlassRole {
    /// 固定在顶部的整条页头。它上面还有工具栏的玻璃按钮，玻璃不叠玻璃，所以各版本都用材质。
    case bar
    /// 浮着的按钮、输入框：纯玻璃，不垫底。
    case control
    /// 浮着的提示条、卡片、面板：有正文要读，薄垫一层底。
    case panel
    /// 画面上单独一枚的小标签（大图页码、拖动进度的预览）。列表封面不用玻璃，见 `CoverStyle`。
    case badge
    /// 玻璃或深色画面上的次级按钮、标签：一层淡填充，本身不是玻璃。
    case fill
}

enum GlassShape: Equatable {
    case rectangle, circle, capsule
    case rounded(CGFloat)

    /// 切换器和下拉框的玻璃底，见 `ControlCorner`。
    static func control(height: CGFloat) -> GlassShape {
        GlassAdaptation.isSupported ? .capsule : .rounded(ControlCorner.radius(height))
    }

    /// nil = 完全圆角。
    var cornerRadius: CGFloat? {
        switch self {
        case .rectangle: return 0
        case .circle, .capsule: return nil
        case .rounded(let r): return r
        }
    }
}

// MARK: - 切换器和下拉框的外形

/// 胶囊形是 macOS 26 随液态玻璃引入的样式，更早的系统上分段切换器、下拉框和输入框用小圆角矩形，和系统控件一致。
/// 只用于这几类（含下拉弹层里的选项、它们在工具栏里的底和骨架）、UP 主主页的关注按钮、关注页的「打开主页」，其它按钮仍是胶囊。
enum ControlCorner {
    /// - height: 控件短边。
    static func radius(_ height: CGFloat) -> CGFloat {
        if GlassAdaptation.isSupported { return height / 2 }
        return min(max((height * 0.22).rounded(), 5), 12)
    }
}

/// SwiftUI 里代替 `Capsule()`。玻璃表面传 `GlassShape.control(height:)`。
struct ControlShape: InsettableShape {
    var inset: CGFloat = 0

    func inset(by amount: CGFloat) -> ControlShape { ControlShape(inset: inset + amount) }

    func path(in rect: CGRect) -> Path {
        let box = rect.insetBy(dx: inset, dy: inset)
        if GlassAdaptation.isSupported { return Capsule().path(in: box) }
        // 和毛玻璃的轮廓用同一种画法：macOS 12 上系统形状的填充和描边对不齐。
        let radius = ControlCorner.radius(min(rect.width, rect.height))
        return GlassOutline(cornerRadius: max(radius - inset, 0)).path(in: box)
    }
}

extension View {
    /// 给内容铺上玻璃表面，并让内容拿到与之匹配的外观和默认文字色。
    /// - interactive: 只给按钮用；文字输入框、提示条传 false，否则会随鼠标泛光。
    /// - visible: 需要淡入淡出的表面用它控制，别在外面套 opacity，否则内容外观会对不上。
    /// - behind: 内容里有视频画面时传 true，玻璃垫在后面，不参与内容合成。
    func glassSurface(_ role: GlassRole, in shape: GlassShape, interactive: Bool = false,
                      visible: Bool = true, behind: Bool = false) -> some View {
        modifier(GlassSurface(role: role, shape: shape, interactive: interactive, visible: visible, behind: behind))
    }

    /// 系统弹层（`.popover` / `NSPopover`）里的内容都要套这个：弹层自带玻璃，这里只垫底、配色。
    /// 颜色和弹出它的按钮一致：普通界面跟随 App，播放控制条上跟随控制条。
    func glassPopover() -> some View {
        foregroundStyle(Color.glassPrimary).modifier(PopoverBackdrop())
    }
}

/// 玻璃身后是什么。压在视频画面和图片上的玻璃固定深色 + 浅色文字，身后亮时再加深，否则玻璃透出亮底，只剩文字是浅色的。
/// 从播放控制条弹出的菜单会继承这个值，所以和按钮同色。
enum GlassScene {
    /// 普通界面：跟随 App 外观。
    case app
    case overDark, overBright
    /// 在画面 / 图片上，但不取样：跟随 App 外观。
    case overPicture

    var isDark: Bool { self == .overDark || self == .overBright }
    /// 液态玻璃下面垫的底；nil = 按表面用途决定。
    fileprivate var underlay: Color? {
        switch self {
        case .overBright: return .glassOverBright
        case .overPicture: return .glassOverPicture
        case .app, .overDark: return nil
        }
    }
}
private struct GlassSceneKey: EnvironmentKey { static let defaultValue = GlassScene.app }
extension EnvironmentValues {
    var glassScene: GlassScene {
        get { self[GlassSceneKey.self] }
        set { self[GlassSceneKey.self] = newValue }
    }
}

// MARK: 图片上的玻璃

/// 当前这块区域铺着的图片。
struct GlassImage {
    var luma: ImageLuma?
    var size: CGSize
    fileprivate static let space = "glassImage"
}
private struct GlassImageKey: EnvironmentKey { static let defaultValue: GlassImage? = nil }
extension EnvironmentValues {
    var glassImage: GlassImage? {
        get { self[GlassImageKey.self] }
        set { self[GlassImageKey.self] = newValue }
    }
}

extension View {
    /// 铺在画面上的玻璃的深浅：液态玻璃固定深色，`bright` 时加深；不取样、毛玻璃和纯色时跟随 App。
    func glassOverPicture(bright: Bool = false) -> some View { modifier(GlassOverPicture(bright: bright)) }

    /// 声明这块区域铺着一张「居中填满」的图片，里面的玻璃用 `imageGlass()` 按它决定深浅。
    func glassImage(_ luma: ImageLuma?, size: CGSize) -> some View {
        coordinateSpace(name: GlassImage.space).environment(\.glassImage, GlassImage(luma: luma, size: size))
    }

    /// 图片上的单个玻璃控件：深色玻璃 + 浅色文字，压着的那块图片亮就加深。套在 `glassSurface` 外面。
    func imageGlass() -> some View { modifier(ImageGlass()) }
}

private struct GlassOverPicture: ViewModifier {
    let bright: Bool
    @AppStorage(GlassPreference.key) private var solid = false
    @AppStorage(GlassPreference.samplingKey) private var samples = true
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let isLiquid = GlassAdaptation.isSupported && !solid
        let adapts = isLiquid && samples
        content
            .environment(\.glassScene, adapts ? (bright ? .overBright : .overDark) : isLiquid ? .overPicture : .app)
            .environment(\.colorScheme, adapts ? .dark : scheme)
    }
}

private struct ImageGlass: ViewModifier {
    @Environment(\.glassImage) private var image
    @State private var frame = CGRect.zero

    func body(content: Content) -> some View {
        content
            .glassOverPicture(bright: isBright)
            .background(GeometryReader { geo in
                let rect = geo.frame(in: .named(GlassImage.space))
                Color.clear.onAppear { frame = rect }.onChange(of: rect) { frame = $0 }
            })
    }

    private var isBright: Bool {
        guard let image, let luma = image.luma else { return true }
        return luma.isBright(under: frame, in: image.size)
    }
}

private struct GlassSurface: ViewModifier {
    let role: GlassRole
    let shape: GlassShape
    let interactive: Bool
    let visible: Bool
    let behind: Bool
    /// 只为了开关变化时重算；用哪种表面看 `GlassStyle`。
    @AppStorage(GlassPreference.key) private var solid = false
    @Environment(\.glassScene) private var scene
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        surfaced(content.foregroundStyle(Color.glassPrimary))
    }

    /// 整条工具栏 / 页头的底：毛玻璃加底边一条细线。深色模式不垫底色；浅色模式垫 40% 页面底色，
    /// 压在暗的画面上不至于发灰。
    private var barFill: some View {
        ZStack(alignment: .bottom) {
            if solid { Color.glassSolid } else { Rectangle().fill(.regularMaterial) }
            AppTheme.background.opacity(solid ? 0.75 : scheme == .dark ? 0 : 0.4)
            // 一个物理像素，和访达工具栏底边一样细；系统的 `Divider` 在这里画成 1pt，太重。
            Color(nsColor: .separatorColor).frame(height: 1 / displayScale)
        }
    }

    @ViewBuilder private func surfaced<C: View>(_ content: C) -> some View {
        switch role {
        case .bar:
            content.background(barFill.opacity(visible ? 1 : 0))
        case .fill:
            content.background(outline.fill(Color.glassFill).opacity(visible ? 1 : 0))
        case .badge:
            if #available(macOS 26.0, *), !solid { liquid(content.background(underlay)) }
            else { content.background(badgeFill.opacity(visible ? 1 : 0)) }
        case .control, .panel:
            if solid {
                content.background(outline.fill(Color.glassSolid).opacity(visible ? 1 : 0))
                    .overlay(stroke.opacity(visible ? 1 : 0).allowsHitTesting(false))
            } else if #available(macOS 26.0, *) {
                if behind { content.background(liquid(underlay)) } else { liquid(content.background(underlay)) }
            } else {
                content.background(outline.fill(underlayColor).opacity(visible ? 1 : 0))
                    .background(FrostedBackdrop(shape: shape).opacity(visible ? 1 : 0))
                    .overlay(stroke.opacity(visible ? 1 : 0).allowsHitTesting(false))
            }
        }
    }

    private var underlayColor: Color {
        if let underlay = scene.underlay { return underlay }
        if role == .panel || role == .badge { return .glassUnderlay }
        return .clear
    }
    private var underlay: some View { filled(underlayColor).opacity(visible ? 1 : 0) }

    /// 形状逐个写开：系统的液态玻璃对自带形状有专门的渲染，包成自定义形状会丢掉。
    @available(macOS 26.0, *)
    @ViewBuilder private func liquid<C: View>(_ content: C) -> some View {
        let glass: Glass = visible ? .regular.interactive(interactive) : .identity
        switch shape {
        case .rectangle: content.glassEffect(glass, in: .rect)
        case .circle: content.glassEffect(glass, in: .circle)
        case .capsule: content.glassEffect(glass, in: .capsule)
        case .rounded(let r): content.glassEffect(glass, in: .rect(cornerRadius: r))
        }
    }

    @ViewBuilder private func filled(_ color: Color) -> some View {
        switch shape {
        case .rectangle: color
        case .circle: Circle().fill(color)
        case .capsule: Capsule().fill(color)
        case .rounded(let r): RoundedRectangle(cornerRadius: r, style: .continuous).fill(color)
        }
    }

    @ViewBuilder private var badgeFill: some View {
        if solid { outline.fill(Color.glassBadge) } else { FrostedBackdrop(shape: shape).overlay(stroke) }
    }

    private var outline: GlassOutline { GlassOutline(cornerRadius: shape.cornerRadius) }

    @ViewBuilder private var stroke: some View {
        if shape != .rectangle {
            GlassOutline(cornerRadius: shape.cornerRadius, inset: 0.25).stroke(Color.glassStroke, lineWidth: 0.5)
        }
    }
}

/// 毛玻璃和纯色表面的轮廓：底和描边都用它，圆角和 `FrostedBackdropView` 的遮罩一样是正圆弧。
/// 不能用系统的 Capsule / RoundedRectangle：macOS 12 上它们填充和描边的圆角曲线不一样，拐角处会露出两层边。
private struct GlassOutline: Shape {
    /// nil = 完全圆角。
    let cornerRadius: CGFloat?
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let full = min(rect.width, rect.height) / 2
        let r = max(min(cornerRadius ?? full, full) - inset, 0)
        let box = rect.insetBy(dx: inset, dy: inset)
        guard box.width > 0, box.height > 0 else { return Path() }
        var path = Path()
        path.move(to: CGPoint(x: box.minX + r, y: box.minY))
        path.addArc(tangent1End: CGPoint(x: box.maxX, y: box.minY), tangent2End: CGPoint(x: box.maxX, y: box.maxY), radius: r)
        path.addArc(tangent1End: CGPoint(x: box.maxX, y: box.maxY), tangent2End: CGPoint(x: box.minX, y: box.maxY), radius: r)
        path.addArc(tangent1End: CGPoint(x: box.minX, y: box.maxY), tangent2End: CGPoint(x: box.minX, y: box.minY), radius: r)
        path.addArc(tangent1End: CGPoint(x: box.minX, y: box.minY), tangent2End: CGPoint(x: box.maxX, y: box.minY), radius: r)
        path.closeSubpath()
        return path
    }
}

/// 毛玻璃底（macOS 26 以前）。用 AppKit 的 `NSVisualEffectView`：SwiftUI 的 Material 在 macOS 12 上
/// 对形状裁剪不稳，边缘会出锯齿 / 露出矩形。
private struct FrostedBackdrop: NSViewRepresentable {
    let shape: GlassShape

    /// 外观由所在位置决定（播放控制条和 App 外观可能不同）。
    private func appearance(_ context: Context) -> NSAppearance? {
        NSAppearance(named: context.environment.colorScheme == .dark ? .darkAqua : .aqua)
    }

    func makeNSView(context: Context) -> FrostedBackdropView {
        FrostedBackdropView(material: .menu, cornerRadius: shape.cornerRadius, appearance: appearance(context))
    }
    func updateNSView(_ view: FrostedBackdropView, context: Context) {
        view.cornerRadius = shape.cornerRadius
        let target = appearance(context)
        if view.appearance?.name != target?.name { view.appearance = target }
    }
}

// MARK: - 弹出面板

/// 弹层的液态玻璃很透，背后的封面、文字会透上来干扰阅读，垫一层半透明底。
/// 只在 macOS 26+ 垫：更低版本上垫的底盖不到系统画的小箭头，会出现接缝；那里的毛玻璃本来就够实。
private struct PopoverBackdrop: ViewModifier {
    @Environment(\.glassScene) private var scene

    @AppStorage(GlassPreference.key) private var solid = false

    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !solid {
            // 连同箭头一起铺满，否则箭头颜色和主体不一样。
            content.background((scene.underlay ?? .glassUnderlay).ignoresSafeArea())
                .background(PopoverAppearance(isDark: scene.isDark))
                .environment(\.colorScheme, scene.isDark ? .dark : appScheme)
        } else {
            // 弹层可能是从固定浅色文字的区域（进度条上的章节名）里弹出来的，换回 App 的外观。
            content.background(PopoverAppearance(isDark: false, solid: solid))
                .environment(\.colorScheme, appScheme)
        }
    }

    private var appScheme: ColorScheme {
        NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }
}

/// 弹层的底由系统画在它自己的窗口里：深浅要改窗口外观，纯色要垫在窗口的边框视图里（连同小箭头一起盖住）。
private struct PopoverAppearance: NSViewRepresentable {
    let isDark: Bool
    var solid = false

    final class Probe: NSView {
        var isDark = false, solid = false
        private weak var fill: SolidFillView?

        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); apply() }

        func apply() {
            guard let window else { return }
            let target = isDark ? NSAppearance(named: .darkAqua) : nil
            if window.appearance?.name != target?.name { window.appearance = target }
            if !solid { fill?.removeFromSuperview() }
            else if fill == nil, let content = window.contentView, let frame = content.superview {
                let view = SolidFillView(frame: frame.bounds)
                view.autoresizingMask = [.width, .height]
                frame.addSubview(view, positioned: .below, relativeTo: content)
                fill = view
            }
        }
    }
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.isDark = isDark; view.solid = solid; view.apply() }
}

/// 一块 `glassSolid` 纯色。
final class SolidFillView: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.glassSolid.cgColor }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }
}
