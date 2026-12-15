import AVFoundation
import SwiftUI
import SwiftliliKit

@main
struct SwiftliliMobileApp: App {
    @StateObject private var session = SessionModel()
    @StateObject private var settings = MobileSettings.shared

    init() {
        // 点播是"媒体播放"：即使静音开关打开也要出声，并允许画中画 / AirPlay。
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        // 分段控件选中态用哔哩哔哩粉（强调色），文字白色；拖动滑块时的变色由 `TrackingSegmentedControl` 处理。
        let pink = UIColor(named: "AccentColor") ?? .systemPink
        let segmented = UISegmentedControl.appearance()
        segmented.selectedSegmentTintColor = pink
        segmented.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .selected)
    }

    @MainActor static func applyAppearance(_ mode: MobileAppearance) {
        let style: UIUserInterfaceStyle = switch mode { case .system: .unspecified; case .light: .light; case .dark: .dark }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows { window.overrideUserInterfaceStyle = style }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                .environmentObject(settings)
                .task { await session.restore() }
                // 外观：直接设窗口的 `overrideUserInterfaceStyle`，UIKit 承载的部分（列表、标签）也跟着变。
                .onAppear { Self.applyAppearance(settings.appearance) }
                .onChange(of: settings.appearance) { Self.applyAppearance($0) }
        }
    }
}

/// 登录状态。与 macOS 版共用 `AuthService`（凭据存在应用沙盒里）。
@MainActor
final class SessionModel: ObservableObject {
    @Published var user: AuthenticatedUser?
    @Published var isRestoring = true
    /// 供不在 SwiftUI 视图树里的代码（卡片长按菜单）读取登录状态。
    static weak var current: SessionModel?

    init() { Self.current = self }

    func restore() async {
        defer { isRestoring = false }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-debugFakeUser") {   // DBGFAKE
            user = AuthenticatedUser(id: 1, name: "调试用户", avatarURL: nil, vipStatus: 1, vipType: 2, vipDueDate: nil)
            return
        }
        #endif
        user = try? await AuthService.shared.restoreSession()
    }

    func logOut() {
        Task {
            try? await AuthService.shared.logout()
            user = nil
        }
    }
}

/// 原生 `UISegmentedControl` 包装：保留 iOS 26 液态玻璃拖动特效，同时在手指按住拖动滑块期间
/// 把选中项文字切为粉色（避免透明玻璃滑块经过时出现白底白字），松手落位后恢复粉底白字。
struct BiliSegmentedPicker<Item: Hashable>: UIViewRepresentable {
    let items: [Item]
    let title: (Item) -> String
    @Binding var selection: Item

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> TrackingSegmentedControl {
        let control = TrackingSegmentedControl(items: items.map(title))
        let pink = UIColor(named: "AccentColor") ?? .systemPink
        control.selectedSegmentTintColor = pink
        control.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .selected)
        if let idx = items.firstIndex(of: selection) {
            control.selectedSegmentIndex = idx
        }
        control.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        return control
    }

    func updateUIView(_ control: TrackingSegmentedControl, context: Context) {
        context.coordinator.parent = self
        if let idx = items.firstIndex(of: selection), control.selectedSegmentIndex != idx {
            control.selectedSegmentIndex = idx
        }
    }

    final class Coordinator: NSObject {
        var parent: BiliSegmentedPicker
        init(parent: BiliSegmentedPicker) { self.parent = parent }

        @objc func changed(_ sender: UISegmentedControl) {
            let idx = sender.selectedSegmentIndex
            guard parent.items.indices.contains(idx) else { return }
            let chosen = parent.items[idx]
            if parent.selection != chosen {
                parent.selection = chosen
            }
        }
    }
}

final class TrackingSegmentedControl: UISegmentedControl, UIGestureRecognizerDelegate {
    private let accent = UIColor(named: "AccentColor") ?? .systemPink
    private var startPoint: CGPoint = .zero
    private var isDragging = false

    override init(items: [Any]?) {
        super.init(items: items)
        installTouchObserver()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        installTouchObserver()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func installTouchObserver() {
        let touch = UILongPressGestureRecognizer(target: self, action: #selector(handleTouch(_:)))
        touch.minimumPressDuration = 0
        touch.cancelsTouchesInView = false
        touch.delaysTouchesBegan = false
        touch.delaysTouchesEnded = false
        touch.delegate = self
        addGestureRecognizer(touch)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    @objc private func handleTouch(_ gr: UILongPressGestureRecognizer) {
        let point = gr.location(in: self)
        switch gr.state {
        case .began:
            startPoint = point
            isDragging = false
        case .changed:
            if !isDragging, abs(point.x - startPoint.x) > 4 {
                isDragging = true
                setDraggingAppearance(true)
            }
        case .ended, .cancelled, .failed:
            if isDragging {
                isDragging = false
                setDraggingAppearance(false)
            }
        default:
            break
        }
    }

    private func setDraggingAppearance(_ dragging: Bool) {
        setTitleTextAttributes([.foregroundColor: dragging ? accent : UIColor.white], for: .selected)
    }
}

func dismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// 液态玻璃胶囊（功能层控件专用，遵循 `liquid-glass.md`：iOS 26 用 `.glassEffect`，低版本回退毛玻璃）。
struct FloatingGlassCapsule: ViewModifier {
    var interactive: Bool = false
    /// 最通透的一档（`Glass.clear`）：压在视频上的提示用。
    var clear: Bool = false

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if clear { content.glassEffect(interactive ? .clear.interactive() : .clear, in: Capsule()) }
            else { content.glassEffect(interactive ? .regular.interactive() : .regular, in: Capsule()) }
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
                .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
        }
    }
}

/// 液态玻璃圆角浮层（用于居中提示等悬浮功能层元素）。
struct FloatingGlassRounded: ViewModifier {
    var cornerRadius: CGFloat = 16

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.1)))
                .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
        }
    }
}


/// 状态栏高度（刘海 / 灵动岛）。各页让内容从状态栏**下面**滚过（状态栏透明、不挡内容），
/// 顶部悬浮控件和首屏留白自己加上这段高度。
@MainActor
enum SafeInsets {
    /// 横屏时刘海 / 圆角占用的左右安全距离（竖屏为 0）。
    static var horizontal: CGFloat {
        let insets = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow?.safeAreaInsets
        return max(insets?.left ?? 0, insets?.right ?? 0)
    }
    static var top: CGFloat {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow?.safeAreaInsets.top ?? 0
    }
    /// 顶栏控件（切换器、搜索框）距屏幕顶的间距。iPad 上与左上角 44pt 的侧栏按钮（系统按钮 / 我们的悬浮按钮）
    /// 同一条水平中线：按钮中心在安全区顶 + 20pt，任何高度的控件都按这条线垂直居中。iPhone 保持原样。
    static func barTop(height: CGFloat) -> CGFloat {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return 8 + top }
        return top + 20 - height / 2
    }
}


/// 顶部渐变遮罩：状态栏和悬浮控件后面铺一层"背景色 → 透明"的渐变，内容从下面滚过时不会和文字 / 头像叠在一起看不清，
/// 又没有生硬的通栏边界（`liquid-glass.md`：功能层悬浮、内容层保持连续）。
struct TopScrim: View {
    var height: CGFloat
    var color: Color = Color(.systemBackground)

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: color.opacity(0.97), location: 0),
                .init(color: color.opacity(0.92), location: 0.45),
                .init(color: color.opacity(0.55), location: 0.78),
                .init(color: color.opacity(0), location: 1)
            ],
            startPoint: .top, endPoint: .bottom
        )
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
    }
}


/// 液态玻璃圆形按钮底（播放器中央的后退 / 播放 / 快进）。iOS 26 用系统液态玻璃（可交互：按下有回弹高光），低版本回退毛玻璃。
struct FloatingGlassCircle: ViewModifier {
    /// `true`：最通透的一档（`Glass.clear`，几乎不染色，压在视频上时视频透出来最多）。低版本用更薄的材质 + 细描边。
    var clear = false

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if clear {
                content.glassEffect(.clear.interactive(), in: Circle())
            } else {
                content.glassEffect(.regular.interactive(), in: Circle())
            }
        } else if clear {
            content
                .background(Circle().fill(Color.white.opacity(0.10)))
                .background(.ultraThinMaterial.opacity(0.35), in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.6))
        } else {
            content
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
        }
    }
}


extension View {
    /// 下拉刷新：把刷新放进一个独立的 `Task`。
    /// 刷新过程中列表内容会变（清空、加载态），SwiftUI 会因此**取消**正在跑的 `refreshable` 任务，
    /// 请求被取消后界面就出现"已取消 / 重试"。独立的 `Task` 不受这个取消影响，会跑完。
    func shieldedRefreshable(_ action: @escaping @MainActor () async -> Void) -> some View {
        refreshable { await Task { @MainActor in await action() }.value }
    }
}


/// 压在视频上的最通透玻璃（圆角矩形）。iOS 26：`Glass.clear`；更早：很薄的材质 + 细描边。
struct ClearGlassRounded: ViewModifier {
    var cornerRadius: CGFloat = 22
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26.0, *) {
            content.glassEffect(.clear, in: shape)
        } else {
            content
                .background(shape.fill(Color.white.opacity(0.10)))
                .background(.ultraThinMaterial.opacity(0.4), in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.28), lineWidth: 0.6))
        }
    }
}

extension View {
    /// 玻璃上的图标 / 文字颜色。
    /// iOS 26：用层级色 `.primary`——系统会按玻璃底下的内容亮度自动在深 / 浅之间切换（和系统自带控件一样）；
    /// 前提是外层没有强行写死颜色。更早的系统没有这种自适应，用白色（压在视频上最稳）。
    @ViewBuilder func glassForeground() -> some View {
        if #available(iOS 26.0, *) { self.foregroundStyle(.primary) } else { self.foregroundStyle(.white) }
    }
}

/// 加载指示：玻璃圆盘 + 一圈转动的弧线（代替裸的 `ProgressView`），可带一行说明。
struct GlassLoadingView: View {
    var text: String? = nil

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle().strokeBorder(Color.primary.opacity(0.14), lineWidth: 3)
                // 用时间驱动旋转：不受外层 `.transaction` / 动画关闭的影响，也不会因视图重建停住。
                TimelineView(.animation) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    Circle()
                        .trim(from: 0, to: 0.28)
                        .stroke(style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees((t / 0.9).truncatingRemainder(dividingBy: 1) * 360))
                }
            }
            .frame(width: 26, height: 26)
            .glassForeground()
            .frame(width: 64, height: 64)
            .modifier(ClearGlassRounded(cornerRadius: 32))
            if let text {
                Text(text)
                    .font(.footnote.weight(.medium))
                    .glassForeground()
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .modifier(FloatingGlassCapsule(clear: true))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text ?? "正在加载")
    }
}
