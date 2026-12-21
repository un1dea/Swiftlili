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

/// 玻璃面：支持液态玻璃就用液态玻璃，否则降级为毛玻璃。
struct PlayerGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    var interactive = true

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            content
                .background(shape.fill(.ultraThinMaterial))
                .background(shape.fill(Color.black.opacity(0.18)))
                .overlay(shape.strokeBorder(PlayerChrome.highlight, lineWidth: 0.75))
                .shadow(color: .black.opacity(0.25), radius: 7, y: 3)
        }
    }
}

extension View {
    /// 分散单件的小浮片（圆形或胶囊）。
    func playerChip<S: InsettableShape>(_ shape: S, pressed: Bool = false) -> some View {
        modifier(PlayerGlass(shape: shape)).scaleEffect(pressed ? 0.94 : 1).animation(.easeOut(duration: 0.08), value: pressed)
    }
    /// 画面上的小提示（音量、快进中、加载中）：不可交互的玻璃。
    func playerHUDSurface() -> some View { modifier(PlayerGlass(shape: Capsule(), interactive: false)) }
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
