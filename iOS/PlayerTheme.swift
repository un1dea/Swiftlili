import SwiftUI

/// 播放器的视觉规范（一处定义，播放器里所有控件 / 提示 / 状态共用）。
///
/// 设计原则（HIG `materials.md` / `color.md` / `motion.md`）：
/// - 播放器永远压在视频上，所以始终「深色玻璃 + 浅色前景」，不随画面亮度或系统外观切换（不采样画面亮度）。
/// - 浮层现在用深色玻璃（见 `playerChip`），层级只有三种：
///   1. 裸图标（顶栏、底栏）：白色，压在上下渐变压暗层上；
///   2. 浮层（中央按钮、手势提示、倍速提示、状态提示）：深色玻璃 + 白色前景；
///   3. 强调色（粉）：只用于进度条已播放段，其它地方不用。
/// - 字体：时间 / 数字一律 `monospacedDigit`；提示文字 `subheadline semibold`；说明文字 `footnote`。
/// - 圆角：圆钮用 `Circle`，横向提示用 `Capsule`，竖向条用 `Capsule`，不混用其它圆角。
enum PlayerTheme {
    static let chipFill = Color.black.opacity(0.52)
    static let chipStroke = Color.white.opacity(0.14)
    static let scrimTop = Color.black.opacity(0.5)
    static let scrimBottom = Color.black.opacity(0.58)
    static let secondary = Color.white.opacity(0.72)
    static let track = Color.white.opacity(0.28)
}

extension View {
    /// 播放器浮层底：**始终是深色玻璃**（不随画面亮度 / 系统外观变化），上面配浅色图标和文字。
    /// iOS 26 用 Liquid Glass + 黑色着色并强制深色外观；更早的系统用深色超薄材质 + 一层压暗 + 细描边。
    func playerChip<S: InsettableShape>(_ shape: S) -> some View {
        modifier(PlayerGlass(shape: shape))
    }
}

struct PlayerGlass<S: InsettableShape>: ViewModifier {
    let shape: S

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular.tint(Color.black.opacity(0.4)), in: shape)
                .environment(\.colorScheme, .dark)
        } else {
            content
                .background {
                    shape.fill(.ultraThinMaterial)
                        .environment(\.colorScheme, .dark)
                }
                .background(shape.fill(Color.black.opacity(0.3)))
                .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
        }
    }
}

/// 播放器的转圈：一圈淡轨道 + 一段白色弧线。时间驱动旋转，不受外层 `.transaction` 影响。
struct PlayerSpinner: View {
    var size: CGFloat = 36
    var lineWidth: CGFloat = 3

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.22), lineWidth: lineWidth)
            TimelineView(.animation) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                Circle()
                    .trim(from: 0, to: 0.28)
                    .stroke(Color.white, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees((t / 0.9).truncatingRemainder(dividingBy: 1) * 360))
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel("正在加载")
    }
}

/// 播放区域里的整块状态：加载中 / 出错 / 未开播，共用同一个版式（图标或转圈 + 一行说明 + 可选按钮）。
struct PlayerStatusView: View {
    enum Kind { case loading(String?), message(symbol: String?, text: String, action: (title: String, run: () -> Void)?) }
    let kind: Kind

    var body: some View {
        VStack(spacing: 12) {
            switch kind {
            case .loading(let text):
                PlayerSpinner(size: 34)
                if let text { Text(text).font(.footnote).foregroundStyle(PlayerTheme.secondary) }
            case .message(let symbol, let text, let action):
                if let symbol { Image(systemName: symbol).font(.system(size: 30, weight: .light)) }
                Text(text).font(.subheadline).multilineTextAlignment(.center)
                if let action {
                    Button(action: action.run) {
                        Text(action.title)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 20).frame(height: 36)
                            .playerChip(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 播放器按钮的按压反馈：略缩小 + 变淡，所有浮层按钮一致。
struct PlayerPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
