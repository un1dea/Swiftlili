import SwiftUI
import SwiftliliKit

/// 播放到指定时间时叠在画面上的评分 / 投票卡片。
struct CommandDanmakuOverlay: View {
    @ObservedObject var playback: PlaybackState
    /// 控制层是否压在画面上（笔记本姿态下控件在下半屏）。
    var controlsOverlapVideo = true

    @State private var dismissed: Set<String> = []
    /// 正在显示的卡片和它还剩多少秒；视频暂停时不倒数。
    @State private var activeID: String?
    @State private var remaining = 0.0
    @State private var lastTime = 0.0
    @State private var seekGeneration = 0
    @State private var size: CGSize = .zero

    private var current: CommandDanmaku? { playback.commands.first { $0.id == activeID } }

    var body: some View {
        GeometryReader { proxy in
            let stage = proxy.size
            let compact = stage.height < 320
            ZStack(alignment: .topLeading) {
                Color.clear.allowsHitTesting(false)
                if let item = current {
                    let inset: CGFloat = controlsOverlapVideo && playback.controlsVisible ? (compact ? 44 : 96) : 8
                    CommandDanmakuCard(item: item, playback: playback, compact: compact,
                                       fraction: max(0, min(1, remaining / item.duration))) {
                        dismissed.insert(item.id)
                        close()
                    }
                    .background(GeometryReader { card in
                        Color.clear
                            .onAppear { size = card.size }
                            .onChange(of: card.size) { size = $0 }
                    })
                    .id(item.id)
                    .offset(x: clamp(stage.width * item.x - size.width / 2, stage.width - size.width - 8),
                            y: clamp(stage.height * item.y - size.height / 2, stage.height - size.height - inset))
                    .transition(.opacity)
                }
            }
        }
        .onChange(of: playback.currentTime) { advance(to: $0) }
    }

    private func clamp(_ value: CGFloat, _ maximum: CGFloat) -> CGFloat { max(8, min(value, maximum)) }

    private func advance(to time: Double) {
        let delta = time - lastTime
        lastTime = time
        // 快进快退 / 拖进度条：直接换成新位置该有的状态，不做动画。
        let jumped = seekGeneration != playback.seekGeneration || delta < -0.5 || delta > 1.5
        seekGeneration = playback.seekGeneration

        var id = activeID
        var left = remaining
        if jumped {
            id = nil
        } else if id != nil {
            left -= max(0, delta)
            if left <= 0 { id = nil }
        }
        if id == nil, let item = playback.commands.first(where: {
            !dismissed.contains($0.id) && time >= $0.start && time < $0.start + $0.duration - 0.3
        }) {
            id = item.id
            left = item.start + item.duration - time
        }

        var transaction = Transaction(animation: jumped || id == activeID ? nil : .easeOut(duration: 0.18))
        transaction.disablesAnimations = jumped
        withTransaction(transaction) {
            activeID = id
            remaining = left
        }
    }

    private func close() {
        withAnimation(.easeOut(duration: 0.18)) { activeID = nil }
    }
}

private struct CommandDanmakuCard: View {
    let item: CommandDanmaku
    let playback: PlaybackState
    /// 竖屏内嵌播放器很矮，用小一号的排版。
    let compact: Bool
    /// 自动收起倒计时剩余比例。
    let fraction: Double
    let close: () -> Void
    @State private var busy = false
    @State private var error: String?

    private static let gold = Color(red: 1, green: 0.77, blue: 0.24)
    private var answered: Bool { item.mine > 0 }

    private var detail: String {
        var parts = ["\(item.count) 人参与"]
        switch item.kind {
        case .grade(_, let average):
            if answered {
                parts.insert("已评分", at: 0)
                if average > 0 { parts.append(String(format: "均分 %.1f", average)) }
            }
        case .vote:
            if answered { parts.insert("已投票", at: 0) }
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 12) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.system(size: compact ? 13 : 15, weight: .semibold))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Text(detail).font(.system(size: 11, weight: .medium).monospacedDigit())
                }
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(.white.opacity(0.18)))
                        .overlay(
                            Circle()
                                .trim(from: 0, to: fraction)
                                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .padding(-3)
                                .animation(.linear(duration: 0.25), value: fraction)
                        )
                        // 视觉 22pt，点按区域放大。
                        .padding(8)
                        .contentShape(Rectangle())
                }
                .padding(-5)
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
        .foregroundStyle(.white)
        .padding(compact ? 10 : 14)
        .frame(width: compact ? 224 : 260)
        .modifier(CommandCardGlass())
        .environment(\.colorScheme, .dark)
    }

    private var stars: some View {
        HStack(spacing: 0) {
            ForEach(1...5, id: \.self) { star in
                let lit = star <= item.mine
                Button { submit(star) } label: {
                    Image(systemName: lit ? "star.fill" : "star")
                        .font(.system(size: compact ? 20 : 24, weight: .medium))
                        .foregroundStyle(lit ? Self.gold : .white)
                        .frame(maxWidth: .infinity, minHeight: compact ? 34 : 40)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("\(star) 星")
            }
        }
        // 不用 `disabled`：它会把已点亮的星星整个压淡。
        .allowsHitTesting(!busy && !answered)
    }

    private func choices(_ options: [CommandDanmaku.Option]) -> some View {
        let total = max(1, options.reduce(0) { $0 + $1.count })
        return VStack(spacing: compact ? 4 : 6) {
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
                    .font(.system(size: compact ? 12 : 14, weight: .semibold))
                    .padding(.horizontal, 12).frame(height: compact ? 28 : 36)
                    .background(
                        GeometryReader { proxy in
                            Rectangle().fill(chosen ? Color.accentColor : .white.opacity(0.2))
                                .frame(width: answered ? proxy.size.width * share : 0)
                        }, alignment: .leading)
                    .background(Color.white.opacity(0.14))
                    .clipShape(Capsule())
                    .contentShape(Capsule())
                }
            }
        }
        .allowsHitTesting(!busy && !answered)
    }

    private func submit(_ value: Int) {
        busy = true
        error = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await playback.submitCommand(item, value: value) }
            catch { self.error = error.localizedDescription }
        }
    }
}

/// iOS 26+ 液态玻璃；更早用深色毛玻璃。
private struct CommandCardGlass: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.tint(.black.opacity(0.7)), in: shape)
        } else {
            content
                .background(shape.fill(Color.black.opacity(0.5)))
                .background(.ultraThinMaterial, in: shape)
        }
    }
}
