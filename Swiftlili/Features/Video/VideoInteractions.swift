import AppKit
import SwiftUI

/// 视频页的互动项（与 iOS 同一套：图标在上、数字在下；长按点赞 = 一键三连）。

struct VideoActionItem: View {
    static let width: CGFloat = 56

    let asset: String?
    var symbol = ""
    let label: String
    let active: Bool
    var ring: CGFloat = 0
    var ringDone = false

    var body: some View {
        VStack(spacing: 2) {
            Group {
                if let asset {
                    Image(asset).renderingMode(.template).resizable().scaledToFit().frame(width: 21, height: 21)
                } else {
                    Image(systemName: symbol).font(.system(size: 18, weight: .medium))
                }
            }
            // 图标区和圆环一样高：圆环不会压到下面的数字。
            .frame(height: TripleRing.size)
            .overlay { TripleRing(progress: ring, done: ringDone) }
            Text(label).font(.system(size: 11).monospacedDigit()).lineLimit(1)
        }
        .foregroundStyle(active ? Color.accentColor : Color.secondary)
        .frame(width: Self.width)
        .contentShape(Rectangle())
    }
}

struct TripleRing: View {
    static let size: CGFloat = 36
    let progress: CGFloat
    var done = false
    private let style = StrokeStyle(lineWidth: 2.5, lineCap: .round)

    var body: some View {
        // 圆环一直留在视图树里，出现时才能从 0 长起来。
        ZStack {
            Circle().stroke(Color.accentColor.opacity(progress > 0 ? 0.18 : 0), style: style)
            Circle().trim(from: 0, to: progress)
                .stroke(Color.accentColor, style: style)
                .rotationEffect(.degrees(-90))
                .opacity(progress > 0 ? 1 : 0)
        }
        .padding(1.25)
        .frame(width: Self.size, height: Self.size)
        .scaleEffect(done ? 1.35 : 1)
        .opacity(done ? 0 : 1)
        .allowsHitTesting(false)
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

    var body: some View {
        VideoActionItem(asset: isLiked ? "IconActionLikeFill" : "IconActionLike", label: countText,
                        active: isLiked, ring: progress, ringDone: done)
            .overlay(alignment: .top) { if burst > 0 { ConfettiBurst().id(burst).frame(height: TripleRing.size) } }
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
            .help("点赞（长按一键三连）")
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
        burst += 1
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
