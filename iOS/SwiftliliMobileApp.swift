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
    }

    @MainActor static func applyAppearance(_ mode: MobileAppearance) {
        let style: UIUserInterfaceStyle = switch mode { case .system: .unspecified; case .light: .light; case .dark: .dark }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows { window.overrideUserInterfaceStyle = style }
        }
    }

    var body: some Scene {
        WindowGroup {
            LaunchGate {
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
}

/// 启动页（`SplashView`）：粉底小电视动画，约 1.7 秒后淡出，露出下面的内容。
/// 状态放在这个视图自己里（而不是 `App` 结构体的 @State），收起才可靠。
private struct LaunchGate<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @State private var showSplash = true

    var body: some View {
        ZStack {
            content()
            if showSplash {
                SplashView()
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .task {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-debugSplashHold") { return }   // 调试：一直停在启动页
            #endif
            try? await Task.sleep(nanoseconds: 1_700_000_000)
            withAnimation(.easeInOut(duration: 0.4)) { showSplash = false }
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
        await DebugSlowLoad.wait()
        #endif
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

/// 分段选择器（不带分页内容）：和各页的标签切换器是同一个自绘组件 `TabSwitcher`（玻璃轨道 + 粉色胶囊滑块 + 弹簧），
/// 项目里不再使用系统的 `UISegmentedControl` / `.pickerStyle(.segmented)`。
struct BiliSegmentedPicker<Item: Hashable>: View {
    let items: [Item]
    let title: (Item) -> String
    @Binding var selection: Item
    @StateObject private var progress: PagerProgress

    init(items: [Item], title: @escaping (Item) -> String, selection: Binding<Item>) {
        self.items = items
        self.title = title
        self._selection = selection
        _progress = StateObject(wrappedValue: PagerProgress(CGFloat(items.firstIndex(of: selection.wrappedValue) ?? 0)))
    }

    var body: some View {
        TabSwitcher(titles: items.map(title), progress: progress) { index in
            if items.indices.contains(index), items[index] != selection { selection = items[index] }
        }
        .frame(height: TabSwitcherView.height)
        // 外部改了选中项（不是点这个控件）：滑块也跟过去。
        .onChange(of: selection) { value in
            guard let index = items.firstIndex(of: value), abs(progress.value - CGFloat(index)) > 0.01 else { return }
            progress.set(CGFloat(index), animated: true)
        }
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


/// 按窗口实际尺寸区分"手机大小"与"大屏"：iPhone Duo 展开后设备类型仍是 phone，但要按大屏排版。
@MainActor
enum DeviceLayout {
    static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow
    }
    static var isSmallPhone: Bool {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return false }
        guard let size = window?.bounds.size else { return true }
        return min(size.width, size.height) < 600
    }
}

/// 窗口安全区或尺寸变化时回调。SwiftUI 的 `geo.size` 变化早于安全区更新（旋转 180° 时尺寸甚至不变），
/// 页面里缓存的安全区会停在旧值，所以直接在窗口上挂一个铺满的探针来听。
struct SafeAreaObserver: UIViewRepresentable {
    let onChange: () -> Void

    final class Sentinel: UIView {
        var onChange: (() -> Void)?
        override func safeAreaInsetsDidChange() { super.safeAreaInsetsDidChange(); report() }
        override func layoutSubviews() { super.layoutSubviews(); report() }
        private func report() { DispatchQueue.main.async { [weak self] in self?.onChange?() } }
    }

    final class Anchor: UIView {
        let sentinel = Sentinel()
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window else { sentinel.removeFromSuperview(); return }
            sentinel.isUserInteractionEnabled = false
            sentinel.frame = window.bounds
            sentinel.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            window.insertSubview(sentinel, at: 0)
        }
    }

    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ view: Anchor, context: Context) { view.sentinel.onChange = onChange }
    static func dismantleUIView(_ view: Anchor, coordinator: ()) { view.sentinel.removeFromSuperview() }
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
        guard let window = DeviceLayout.window else { return 0 }
        let top = window.safeAreaInsets.top
        // iPhone Duo 的状态栏竖排在侧边，顶部安全区是 0：竖直空间够高时自己留一点边距，内容不贴着屏幕上沿。
        return top < 1 && window.bounds.height >= 600 ? 16 : top
    }
    /// iPhone Duo：状态栏竖排在侧边（顶部安全区为 0），视频 / 直播画面可以直接顶到上沿和右沿。
    static var hasSideStatusBar: Bool {
        guard UIDevice.current.userInterfaceIdiom == .phone, let window = DeviceLayout.window else { return false }
        return window.safeAreaInsets.top < 1 && window.safeAreaInsets.right > 0 && window.bounds.height >= 600
    }
    /// 内联播放器顶到屏幕右上角时（Duo 合上），顶栏要避开右侧的摄像头 / 状态栏。展开是左右分栏，画面不碰右沿。
    static func playerTopBarTrailing(fullscreen: Bool) -> CGFloat {
        guard !fullscreen, hasSideStatusBar, let window = DeviceLayout.window, window.bounds.width < 900 else { return 0 }
        return window.safeAreaInsets.right
    }
    /// 右侧安全区：iPhone Duo 的竖排状态栏 / 标签栏在这一侧（与左侧不对称）。
    static var right: CGFloat { DeviceLayout.window?.safeAreaInsets.right ?? 0 }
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

/// 自绘顶部的二级页面：iPhone Duo 状态栏在侧边时把返回交给系统工具栏（系统会放进右侧竖栏），
/// 页面自己的返回按钮应按 `sideBar` 隐藏；其它情况仍隐藏导航栏。
private struct DuoSystemBack: ViewModifier {
    @Binding var sideBar: Bool
    let enabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        let show = sideBar && enabled
        content
            .background(SafeAreaObserver { sideBar = SafeInsets.hasSideStatusBar })
            .onAppear { sideBar = SafeInsets.hasSideStatusBar }
            .navigationBarBackButtonHidden(true)
            .toolbar(show ? .visible : .hidden, for: .navigationBar)
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if show {
                        Button(action: action) { Label("返回", systemImage: "chevron.backward") }
                            .tint(.primary)
                    }
                }
            }
    }
}

extension View {
    func duoSystemBack(_ sideBar: Binding<Bool>, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        modifier(DuoSystemBack(sideBar: sideBar, enabled: enabled, action: action))
    }
}
