import AppKit
import SwiftUI

private struct VideoActionsFillWidthKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// 窄窗口里互动胶囊单独占一行：等宽铺满，内容居中。
    var videoActionsFillWidth: Bool {
        get { self[VideoActionsFillWidthKey.self] }
        set { self[VideoActionsFillWidthKey.self] = newValue }
    }
}

/// 视频页的互动按钮：图标 + 数字的胶囊；已操作时是淡粉底、粉色字。
/// 长按点赞 = 一键三连，胶囊背景就是进度条：主题色从左往右填满，填到的地方图标和数字变白。
struct VideoActionItem: View {
    static let height: CGFloat = 32
    static let inset: CGFloat = 12
    static let iconSize: CGFloat = 16

    let asset: String
    let label: String
    let active: Bool
    var progress: CGFloat = 0
    var progressDone = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.videoActionsFillWidth) private var fillsWidth

    var body: some View {
        content
            .foregroundStyle(active ? Color.accentColor : Color.primary)
            .background(hovering ? Color.glassHover : .clear, in: Capsule())
            .background(active ? Color.accentColor.opacity(0.14) : Color.glassFillQuiet, in: Capsule())
            .overlay {
                // 一直留在视图树里，出现时才能从 0 长起来。
                content
                    .foregroundStyle(Color.glassOnHighlight)
                    .background(Color.glassHighlight, in: Capsule())
                    .mask(LeadingFill(progress: progress))
                    .opacity(progressDone ? 0 : 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .contentShape(Capsule())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.15), value: hovering)
            .animation(.easeOut(duration: 0.2), value: active)
    }

    private var content: some View {
        HStack(spacing: 5) {
            Image(asset).renderingMode(.template).resizable().scaledToFit()
                .frame(width: Self.iconSize, height: Self.iconSize)
                .scaleEffect(progressDone && !reduceMotion ? 1.25 : 1)
                .animation(.spring(response: 0.3, dampingFraction: 0.5), value: progressDone)
            Text(label).font(.system(size: 13, weight: .medium).monospacedDigit()).lineLimit(1)
        }
        .padding(.horizontal, Self.inset)
        .frame(maxWidth: fillsWidth ? .infinity : nil)
        .frame(height: Self.height)
    }
}

/// 复制链接：与互动胶囊同高的圆钮，复制成功后图标变成对勾，1.5 秒后还原。
struct CopyLinkButton: View {
    /// 返回是否复制成功。
    let action: () -> Bool
    @State private var copied = false
    @State private var hovering = false
    @State private var reset: Task<Void, Never>?

    var body: some View {
        Button {
            guard action() else { return }
            copied = true
            reset?.cancel()
            reset = Task { @MainActor in
                do { try await Task.sleep(nanoseconds: 1_500_000_000) } catch { return }
                copied = false
            }
        } label: {
            ZStack {
                icon("IconActionLink").opacity(copied ? 0 : 1)
                icon("IconActionLinkCopied").opacity(copied ? 1 : 0)
            }
            .frame(width: VideoActionItem.height, height: VideoActionItem.height)
            .background(hovering ? Color.glassHover : .clear, in: Circle())
            .background(Color.glassFillQuiet, in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.easeOut(duration: 0.15), value: copied)
        .pageHelp("复制链接")
        .accessibilityLabel("复制链接")
    }

    private func icon(_ name: String) -> some View {
        Image(name).renderingMode(.template).resizable().scaledToFit()
            .frame(width: VideoActionItem.iconSize, height: VideoActionItem.iconSize)
    }
}

/// 从左边起占 `progress` 比例的矩形。
private struct LeadingFill: Shape {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width * min(max(progress, 0), 1), height: rect.height))
    }
}

/// 点赞：单击点赞 / 取消；按住 0.2 秒后开始蓄力，1 秒蓄满触发一键三连。移开指针即作废。
struct LikeTripleButton: View {
    let isLiked: Bool
    let countText: String
    let isDisabled: Bool
    @Binding var progress: CGFloat
    @Binding var done: Bool
    let onTap: () -> Void
    let onTriple: () -> Void

    @State private var hold: Task<Void, Never>?
    @State private var pressedAt: Date?
    @State private var cancelled = false
    @State private var burst = 0
    @Environment(\.videoActionsFillWidth) private var fillsWidth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VideoActionItem(asset: isLiked ? "IconActionLikeFill" : "IconActionLike", label: countText,
                        active: isLiked, progress: progress, progressDone: done)
            // 彩带从图标的位置散开。
            .overlay(alignment: fillsWidth ? .center : .leading) {
                if burst > 0 {
                    ConfettiBurst().id(burst)
                        .frame(width: VideoActionItem.iconSize, height: VideoActionItem.iconSize)
                        .padding(.leading, fillsWidth ? 0 : VideoActionItem.inset)
                }
            }
            .opacity(isDisabled ? 0.5 : 1)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !isDisabled, !cancelled else { return }
                        if hypot(value.translation.width, value.translation.height) > 10 {
                            cancelled = true
                            stop()
                        } else if pressedAt == nil {
                            start()
                        }
                    }
                    .onEnded { _ in
                        // hold 为 nil 表示三连已经触发过，松手不再当单击。
                        let tapped = !cancelled && hold != nil && Date().timeIntervalSince(pressedAt ?? .distantPast) < 0.35
                        stop()
                        pressedAt = nil; cancelled = false
                        if tapped { onTap() }
                    }
            )
            .onDisappear { stop() }
            .pageHelp("点赞（长按一键三连）")
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("\(isLiked ? "取消点赞" : "点赞")，\(countText)")
            .accessibilityAction { onTap() }
            .accessibilityAction(named: "一键三连") { onTriple() }
    }

    private func start() {
        pressedAt = Date()
        done = false
        hold = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 200_000_000)
                withAnimation(.linear(duration: 1)) { progress = 1 }
                try await Task.sleep(nanoseconds: 1_000_000_000)
            } catch { return }
            hold = nil
            fire()
        }
    }

    private func stop() {
        guard let task = hold else { return }
        task.cancel()
        hold = nil
        withAnimation(.easeOut(duration: 0.2)) { progress = 0 }
    }

    private func fire() {
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        if !reduceMotion { burst += 1 }
        withAnimation(.easeOut(duration: 0.4)) { done = true }
        onTriple()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            progress = 0
            done = false
        }
    }
}

/// 三连时在点赞按钮上喷出的彩带。
private struct ConfettiBurst: View {
    private struct Piece: Identifiable {
        let id: Int
        let angle: Double, distance: CGFloat, spin: Double, color: Color, size: CGSize, round: Bool
    }
    private let pieces: [Piece] = {
        let colors: [Color] = [.accentColor, .yellow, .blue, .orange, .green, .purple, .red]
        return (0..<26).map { i in
            Piece(id: i,
                  angle: Double.random(in: (-.pi * 0.95)...(-.pi * 0.05)),
                  distance: CGFloat.random(in: 46...120),
                  spin: Double.random(in: 180...720),
                  color: colors[i % colors.count],
                  size: CGSize(width: CGFloat.random(in: 4...8), height: CGFloat.random(in: 7...12)),
                  round: i % 4 == 0)
        }
    }()
    @State private var go = false

    var body: some View {
        ZStack {
            ForEach(pieces) { p in
                Group {
                    if p.round { Circle().fill(p.color).frame(width: p.size.width, height: p.size.width) }
                    else { Rectangle().fill(p.color).frame(width: p.size.width, height: p.size.height) }
                }
                .rotationEffect(.degrees(go ? p.spin : 0))
                .offset(x: go ? cos(p.angle) * p.distance : 0, y: go ? sin(p.angle) * p.distance + 46 : 0)
                .opacity(go ? 0 : 1)
                .animation(.easeOut(duration: 0.95), value: go)
            }
        }
        .allowsHitTesting(false)
        .onAppear { go = true }
    }
}
