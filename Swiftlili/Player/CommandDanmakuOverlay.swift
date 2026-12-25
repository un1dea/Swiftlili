import SwiftUI
import SwiftliliKit

/// 播放到指定时间时叠在画面上的评分 / 投票卡片。
struct CommandDanmakuOverlay: View {
    @ObservedObject var controller: PlaybackController
    let bottomInset: CGFloat

    var body: some View {
        CommandDanmakuStage(controller: controller, clock: controller.clock, bottomInset: bottomInset)
    }
}

/// 单独观察 `clock`，进度刷新不牵连整个播放器。
private struct CommandDanmakuStage: View {
    @ObservedObject var controller: PlaybackController
    @ObservedObject var clock: PlaybackClock
    let bottomInset: CGFloat
    @State private var dismissed: Set<String> = []
    /// 正在显示的卡片和它还剩多少秒；鼠标停在卡片上、或视频暂停时不倒数。
    @State private var activeID: String?
    @State private var remaining = 0.0
    @State private var lastTime = 0.0
    @State private var hovered = false
    @State private var seekGeneration = 0

    private var current: CommandDanmaku? {
        controller.commands.first { $0.id == activeID }
    }

    private func advance(to time: Double) {
        let delta = time - lastTime
        lastTime = time
        // 快进快退 / 拖进度条：时间一跳，直接换成新位置该有的状态，不做动画。
        // 播放器此时正忙着定位，再叠一层缩放淡入淡出会明显掉帧。
        let jumped = seekGeneration != controller.playbackSeekGeneration || delta < -0.5 || delta > 1.5
        seekGeneration = controller.playbackSeekGeneration

        var id = activeID
        var left = remaining
        if jumped {
            id = nil
        } else if id != nil {
            if !hovered { left -= max(0, delta) }
            if left <= 0 { id = nil }
        }
        if id == nil, let item = controller.commands.first(where: {
            !dismissed.contains($0.id) && time >= $0.start && time < $0.start + $0.duration - 0.2
        }) {
            id = item.id
            left = item.start + item.duration - time
        }

        var transaction = Transaction(animation: id == activeID ? nil : .easeOut(duration: 0.18))
        transaction.disablesAnimations = jumped
        if jumped { transaction.animation = nil }
        withTransaction(transaction) {
            if id != activeID { hovered = false }
            activeID = id
            remaining = left
        }
    }

    private func close() {
        withAnimation(.easeOut(duration: 0.18)) {
            activeID = nil
            hovered = false
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let item = current
            ZStack {
                if let item {
                    CommandDanmakuCard(item: item, controller: controller,
                                       fraction: max(0, min(1, remaining / item.duration))) {
                        dismissed.insert(item.id)
                        close()
                    }
                    .onHover { hovered = $0 }
                    .id(item.id)
                    .modifier(CommandPlacement(x: item.x, y: item.y, stage: proxy.size, bottomInset: bottomInset))
                    .transition(.opacity)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .onChange(of: clock.timeSeconds) { advance(to: $0) }
        .onChange(of: controller.cid) { _ in dismissed = []; close() }
    }
}

/// 以接口给的百分比为卡片中心，并保证整张卡片留在画面内、让开控制栏。
private struct CommandPlacement: ViewModifier {
    let x: Double
    let y: Double
    let stage: CGSize
    let bottomInset: CGFloat
    @State private var size: CGSize = .zero

    func body(content: Content) -> some View {
        content
            .background(GeometryReader { proxy in
                Color.clear
                    .onAppear { size = proxy.size }
                    .onChange(of: proxy.size) { size = $0 }
            })
            .offset(x: clamp(stage.width * x - size.width / 2, stage.width - size.width - 12),
                    y: clamp(stage.height * y - size.height / 2, stage.height - size.height - max(bottomInset, 12)))
    }

    private func clamp(_ value: CGFloat, _ maximum: CGFloat) -> CGFloat { max(12, min(value, maximum)) }
}

private struct CommandDanmakuCard: View {
    let item: CommandDanmaku
    let controller: PlaybackController
    /// 自动收起倒计时剩余比例。
    let fraction: Double
    let close: () -> Void
    @State private var hoveredStar = 0
    @State private var hoveredOption = 0
    @State private var busy = false
    @State private var error: String?

    private static let gold = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 1, green: 0.77, blue: 0.24, alpha: 1) : NSColor(srgbRed: 0.72, green: 0.44, blue: 0, alpha: 1)
    })
    private var answered: Bool { item.mine > 0 }

    /// 参与人数和结果写在标题下面一行。
    private var detail: String {
        var parts = ["\(item.count) 人参与"]
        if case .grade(_, let average) = item.kind, answered {
            if average > 0 { parts.append(String(format: "均分 %.1f", average)) }
        }
        if answered { parts.insert(item.isGrade ? "已评分" : "已投票", at: 0) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.system(size: 14, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(detail).font(.system(size: 11, weight: .medium).monospacedDigit())
                }
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.glassFill))
                        .overlay(
                            Circle()
                                .trim(from: 0, to: fraction)
                                .stroke(Color.glassHighlight, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .padding(-3)
                                .animation(.linear(duration: 0.1), value: fraction)
                        )
                        .padding(3)
                        .contentShape(Circle())
                }
                .accessibilityLabel("关闭")
            }
            switch item.kind {
            case .grade: stars
            case .vote(_, let options): choices(options)
            }
            if let error {
                Text(error).font(.system(size: 11, weight: .medium)).foregroundStyle(Self.gold)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(.plain)
        .padding(14)
        .frame(width: 248)
        .glassSurface(.panel, in: .rounded(18))
    }

    private var stars: some View {
        HStack(spacing: 0) {
            ForEach(1...5, id: \.self) { star in
                let lit = star <= (answered ? item.mine : hoveredStar)
                Button { submit(star) } label: {
                    Image(systemName: lit ? "star.fill" : "star")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(lit ? Self.gold : Color.glassPrimary)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .contentShape(Rectangle())
                }
                .onHover { inside in hoveredStar = inside ? star : 0 }
                .accessibilityLabel("\(star) 星")
            }
        }
        // 不用 `disabled`：它会把已点亮的星星整个压淡。
        .allowsHitTesting(!busy && !answered)
    }

    private func choices(_ options: [CommandDanmaku.Option]) -> some View {
        let total = max(1, options.reduce(0) { $0 + $1.count })
        return VStack(spacing: 6) {
            ForEach(options) { option in
                let share = Double(option.count) / Double(total)
                let chosen = item.mine == option.id
                Button { submit(option.id) } label: {
                    HStack(spacing: 6) {
                        Text(option.title).lineLimit(1)
                        if chosen { Image(systemName: "checkmark.circle.fill") }
                        Spacer(minLength: 0)
                        if answered { Text("\(Int((share * 100).rounded()))%").monospacedDigit() }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12).frame(height: 32)
                    .background(
                        GeometryReader { proxy in
                            Rectangle().fill(chosen ? Color.glassHighlight : Color.glassFill)
                                .frame(width: answered ? proxy.size.width * share : 0)
                        }, alignment: .leading)
                    .background(!answered && hoveredOption == option.id ? Color.glassFill : Color.glassHover)
                    .clipShape(Capsule())
                    .contentShape(Capsule())
                }
                .onHover { inside in hoveredOption = inside ? option.id : 0 }
            }
        }
        .allowsHitTesting(!busy && !answered)
    }

    private func submit(_ value: Int) {
        busy = true
        error = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await controller.submitCommand(item, value: value) }
            catch { self.error = error.localizedDescription }
        }
    }
}

private extension CommandDanmaku {
    var isGrade: Bool { if case .grade = kind { return true } else { return false } }
}
