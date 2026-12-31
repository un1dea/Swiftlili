import SwiftUI

private struct ClassicControlsKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// 传统样式的控制栏：控件不带玻璃、不按画面取样。由 `PlayerControls` 设置。
    var isClassicControls: Bool {
        get { self[ClassicControlsKey.self] }
        set { self[ClassicControlsKey.self] = newValue }
    }
}

/// 播放器控件的外形。玻璃样式的表面和颜色都来自公共玻璃（`Theme/Glass.swift`），这里只管尺寸和按压反馈；
/// 传统样式平时没有底，悬停时浅浅亮一下。
/// 注意：玻璃 / 毛玻璃都会对下面的视频做实时合成；若全屏下再出现卡死，先查这里。
extension View {
    /// 分散单件的小浮片（圆形或胶囊）。
    /// - floating: 浮在画面上的面板（音量条），传统样式下要一直有底。
    func playerChip(_ shape: GlassShape, pressed: Bool = false, floating: Bool = false) -> some View {
        modifier(PlayerChip(shape: shape, pressed: pressed, floating: floating))
    }
}

private struct PlayerChip: ViewModifier {
    let shape: GlassShape
    let pressed: Bool
    let floating: Bool
    @Environment(\.isClassicControls) private var classic
    @State private var hovering = false

    func body(content: Content) -> some View {
        Group {
            if classic {
                content.background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(floating ? Color.black.opacity(0.8) : Color.white.opacity(hovering ? 0.16 : 0)))
                    .onHover { hovering = $0 }
            } else {
                content.glassSurface(.control, in: shape, interactive: true)
            }
        }
        .scaleEffect(pressed ? 0.94 : 1).animation(.easeOut(duration: 0.08), value: pressed)
    }
}

/// 控制条上的默认按钮：圆形玻璃小浮片。
struct PlayerChipButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.padding(2).playerChip(.circle, pressed: configuration.isPressed)
    }
}
