import SwiftUI

/// 播放器控件的外形。表面和颜色都来自公共玻璃（`Theme/Glass.swift`），这里只管尺寸和按压反馈。
/// 注意：玻璃 / 毛玻璃都会对下面的视频做实时合成；若全屏下再出现卡死，先查这里。
extension View {
    /// 分散单件的小浮片（圆形或胶囊）。
    func playerChip(_ shape: GlassShape, pressed: Bool = false) -> some View {
        glassSurface(.control, in: shape, interactive: true)
            .scaleEffect(pressed ? 0.94 : 1).animation(.easeOut(duration: 0.08), value: pressed)
    }
}

/// 控制条上的默认按钮：圆形玻璃小浮片。
struct PlayerChipButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.padding(2).playerChip(.circle, pressed: configuration.isPressed)
    }
}
