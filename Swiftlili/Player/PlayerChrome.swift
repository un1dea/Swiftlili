import SwiftUI

/// 播放区的圆角。画面、黑底、封面、渐变**各自带圆角**，不在最外层统一裁一刀：
/// 那样画面每变一次，整块内容（连同弹幕）都要先离屏合成一遍，窗口播放时显卡占用会翻倍。
/// 播放区里新增铺到边角的层时要加 `.stageCorners()`，否则会露出直角。
struct StageCorners: Shape {
    var radius: CGFloat = 0
    /// 小窗下面接着标题，只圆上面两角。
    var bottom = true
    var top = true

    func path(in rect: CGRect) -> Path {
        // 不用圆的那一边往外延伸，圆角落在画面外。
        let extra = radius * 2
        let area = CGRect(x: rect.minX, y: rect.minY - (top ? 0 : extra), width: rect.width,
                          height: rect.height + (top ? 0 : extra) + (bottom ? 0 : extra))
        return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: area)
    }
}

private struct StageCornersKey: EnvironmentKey { static let defaultValue = StageCorners() }
extension EnvironmentValues {
    /// 由 `PlayerStage` 设置；全屏时半径是 0。
    var stageCorners: StageCorners {
        get { self[StageCornersKey.self] }
        set { self[StageCornersKey.self] = newValue }
    }
}

private struct StageCornersModifier: ViewModifier {
    let top: Bool
    @Environment(\.stageCorners) private var corners
    func body(content: Content) -> some View {
        content.clipShape(StageCorners(radius: corners.radius, bottom: corners.bottom, top: corners.top && top))
    }
}

extension View {
    /// `top: false`：只贴着播放区底边的层（控制栏的渐变）。
    func stageCorners(top: Bool = true) -> some View { modifier(StageCornersModifier(top: top)) }
}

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
