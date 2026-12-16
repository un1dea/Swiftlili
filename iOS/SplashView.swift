import SwiftUI

/// 启动页：粉底 + 白色哔哩哔哩小电视，天线弹出、眼睛睁开、眨眼、微笑。
///
/// 小电视的每个部件都是独立的 SVG（Assets 里的 `TV*`，同一个 48×48 画布，叠在一起正好拼成完整的小电视），
/// 这样才能各自动：天线绕根部摆动、眼睛绕中心眨眼、嘴巴弹出。
/// 底色和系统启动画面（`UILaunchScreen` → `LaunchBackground`）一致，系统启动画面消失后无缝接上这一页。
struct SplashView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var bodyIn = false
    @State private var antennaeOut = false
    @State private var eyesOpen = false
    @State private var blink = false
    @State private var mouthIn = false
    @State private var wiggle = false

    private let size: CGFloat = 148

    var body: some View {
        ZStack {
            Color("LaunchBackground")
            tv
                .frame(width: size, height: size)
                .offset(y: -size * 0.06)
        }
        .ignoresSafeArea()
        .onAppear(perform: play)
        .accessibilityHidden(true)
    }

    private var tv: some View {
        ZStack {
            layer("TVBody")
                .scaleEffect(bodyIn ? 1 : 0.55)
                .opacity(bodyIn ? 1 : 0)

            // 天线：从根部长出来，带一点过冲；之后轻轻来回摆。
            layer("TVAntennaLeft")
                .scaleEffect(antennaeOut ? 1 : 0.01, anchor: UnitPoint(x: 20.5 / 48, y: 12 / 48))
                .rotationEffect(.degrees((antennaeOut ? 0 : 28) + (wiggle ? -7 : 3)), anchor: UnitPoint(x: 20.5 / 48, y: 12 / 48))
            layer("TVAntennaRight")
                .scaleEffect(antennaeOut ? 1 : 0.01, anchor: UnitPoint(x: 27.5 / 48, y: 12 / 48))
                .rotationEffect(.degrees((antennaeOut ? 0 : -28) + (wiggle ? 7 : -3)), anchor: UnitPoint(x: 27.5 / 48, y: 12 / 48))

            // 眼睛：睁开（竖向展开），眨眼时快速压扁再弹回。
            layer("TVEyes")
                .scaleEffect(x: 1, y: eyesOpen ? (blink ? 0.12 : 1) : 0.02, anchor: UnitPoint(x: 0.5, y: 27 / 48))
                .opacity(eyesOpen ? 1 : 0)

            layer("TVMouth")
                .scaleEffect(mouthIn ? 1 : 0.2, anchor: UnitPoint(x: 0.5, y: 35.9 / 48))
                .opacity(mouthIn ? 1 : 0)
        }
        .foregroundStyle(.white)
    }

    private func layer(_ name: String) -> some View {
        Image(name).renderingMode(.template).resizable().scaledToFit()
    }

    /// 每一步动画配一下不同力度、不同质感的触感：机身落下最重，天线弹出清脆，眼睛睁开轻，嘴巴柔和，眨眼最轻，最后一记「成功」收尾。
    private func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle, _ intensity: CGFloat, after delay: Double) {
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.prepare()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { generator.impactOccurred(intensity: intensity) }
    }

    private func playHaptics() {
        haptic(.heavy, 0.85, after: 0.12)       // 机身落定
        haptic(.rigid, 0.7, after: 0.42)        // 天线弹出
        haptic(.light, 0.55, after: 0.66)       // 眼睛睁开
        haptic(.soft, 0.9, after: 0.92)         // 嘴巴弹出
        haptic(.light, 0.35, after: 1.14)       // 眨眼
        let done = UINotificationFeedbackGenerator()
        done.prepare()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { done.notificationOccurred(.success) }
    }

    private func play() {
        guard !reduceMotion else {
            bodyIn = true; antennaeOut = true; eyesOpen = true; mouthIn = true
            return
        }
        playHaptics()
        withAnimation(.spring(response: 0.5, dampingFraction: 0.62).delay(0.05)) { bodyIn = true }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.5).delay(0.38)) { antennaeOut = true }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.7).delay(0.62)) { eyesOpen = true }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.55).delay(0.86)) { mouthIn = true }
        // 眨眼
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.12) {
            withAnimation(.easeIn(duration: 0.07)) { blink = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.6)) { blink = false }
            }
        }
        // 天线摆动
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            withAnimation(.easeInOut(duration: 0.38).repeatForever(autoreverses: true)) { wiggle = true }
        }
    }
}
