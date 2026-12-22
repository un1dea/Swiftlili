import SwiftUI

/// 播放器"外衣"：控制浮片、画面提示的统一材质（遵循 `liquid-glass.md`：功能层用玻璃，内容层不用）。
///
/// macOS 26+ 用系统液态玻璃（`glassEffect`），更低版本回退到毛玻璃（`.ultraThinMaterial` + 高光描边）。
/// 注意：玻璃 / 毛玻璃都会对下面的视频做实时合成；若全屏下再出现卡死，先查这里（见 `PlayerControlSurface` 旧注释）。
enum PlayerChrome {
    static let fill = Color(white: 0.09, opacity: 0.74)
    static let highlight = LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.06), .white.opacity(0.12)],
                                          startPoint: .top, endPoint: .bottom)
}

/// 玻璃面：支持液态玻璃就用液态玻璃，否则降级为纯毛玻璃。
/// `cornerRadius` 只给降级路径用：nil = 完全圆角（圆 / 胶囊），否则是圆角矩形的半径。
struct PlayerGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    var interactive = true
    var cornerRadius: CGFloat?
    /// 固定的底色：液态玻璃默认跟随系统外观和下面画面的明暗变化，传了它就始终是深色。
    var tint: Color?

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(interactive ? .regular.tint(tint).interactive() : .regular.tint(tint), in: shape)
        } else {
            // 纯毛玻璃：没有额外填充、没有投影（投影透过半透明面会在边缘内侧形成脏边）。
            // 用 AppKit 的 NSVisualEffectView 并以 maskImage 裁出圆角——SwiftUI 的 Material 在 macOS 12 上
            // 对形状裁剪不稳，边缘会出锯齿 / 露出矩形。
            content
                .background(FrostedGlass(cornerRadius: cornerRadius))
                .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
        }
    }
}

/// 毛玻璃背景（macOS 26 以下）。圆角由 `maskImage` 在 AppKit 里裁，尺寸变化时重建。
private struct FrostedGlass: NSViewRepresentable {
    var cornerRadius: CGFloat?

    func makeNSView(context: Context) -> FrostedView {
        let v = FrostedView()
        v.material = .hudWindow
        v.blendingMode = .withinWindow
        v.state = .active
        v.appearance = NSAppearance(named: .darkAqua)
        v.cornerRadius = cornerRadius
        return v
    }

    func updateNSView(_ v: FrostedView, context: Context) {
        if v.cornerRadius != cornerRadius { v.cornerRadius = cornerRadius; v.needsLayout = true }
    }

    final class FrostedView: NSVisualEffectView {
        var cornerRadius: CGFloat?
        private var maskedSize: CGSize = .zero
        private var maskedRadius: CGFloat = -1

        override func layout() {
            super.layout()
            let size = bounds.size
            guard size.width > 0, size.height > 0 else { return }
            let r = min(cornerRadius ?? .greatestFiniteMagnitude, min(size.width, size.height) / 2)
            guard size != maskedSize || r != maskedRadius else { return }
            maskedSize = size; maskedRadius = r
            maskImage = NSImage(size: size, flipped: false) { rect in
                NSColor.black.setFill()
                NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
                return true
            }
        }
    }
}

extension View {
    /// 分散单件的小浮片（圆形或胶囊）。
    func playerChip<S: InsettableShape>(_ shape: S, pressed: Bool = false) -> some View {
        modifier(PlayerGlass(shape: shape)).scaleEffect(pressed ? 0.94 : 1).animation(.easeOut(duration: 0.08), value: pressed)
    }
    /// 画面上的小提示（音量、快进中、加载中）：不可交互的玻璃。
    func playerHUDSurface() -> some View {
        modifier(PlayerGlass(shape: Capsule(), interactive: false, tint: .black.opacity(0.55)))
            .environment(\.colorScheme, .dark)
    }
}

/// 控制条上的默认按钮：圆形玻璃小浮片。
struct PlayerChipButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.padding(2).playerChip(Circle(), pressed: configuration.isPressed)
    }
}


extension View {
    /// 菜单按钮的玻璃外观：菜单（系统 NSMenu）本身没有出场动画，这里只负责外观，沿用统一的玻璃浮片。
    @ViewBuilder
    func playerMenuChip(circle: Bool) -> some View {
        if circle {
            self.fixedSize().frame(width: 32, height: 32).playerChip(Circle())
        } else {
            self.fixedSize().padding(.horizontal, 10).frame(height: 32).playerChip(Capsule())
        }
    }
}
