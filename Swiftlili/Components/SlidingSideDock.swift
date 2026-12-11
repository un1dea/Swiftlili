import SwiftUI

/// 右侧的浮动卡片容器：固定时一直显示；收起后躲到窗口右边缘，只露出一条小边，
/// 鼠标移上去滑出来，移开约半秒后缩回去。
///
/// 视频页的"评论 / 相关推荐"卡片和直播间的"直播消息"卡片共用它，
/// 所以两个页面的收起、展开、滑出动效与交互完全一致。
///
/// 是否固定由外部决定（`isPinned`）；这里只管"没固定时"的滑出 / 缩回。
/// 固定状态被取消的那一刻会立刻躲起来，哪怕鼠标还停在卡片上。
struct SlidingSideDock<Content: View>: View {
    let isPinned: Bool
    let width: CGFloat
    let trailingMargin: CGFloat
    let content: Content
    /// 在 `PlayerOverlayExclusion` 里登记用的名字（一个页面一张卡片）。
    private let exclusionKey = "side-dock"

    @State private var isPeeking = false
    @State private var hideTask: Task<Void, Never>?
    /// 鼠标是否在卡片上 / 在卡片右边那条空隙上。**两块区域各记各的**，合起来才算"在卡片上"。
    /// 不能让两块区域各自直接决定"缩回"：鼠标从空隙走进卡片时，先收到卡片的"进入"、
    /// 再收到空隙的"离开"，后者会把前者刚取消的缩回又排上，结果鼠标明明在卡片上，卡片还是缩回去了。
    @State private var cardHovered = false
    @State private var gapHovered = false

    /// 躲起来之后露在外面的宽度（只是视觉上的一条小边，不是感应区）。
    private let peekWidth: CGFloat = 14
    /// 感应区宽度：鼠标贴到窗口最右边这么宽的一条时才滑出来。
    /// 比露出的小边窄得多，免得操作靠右的控件（倍速菜单等）时误触发。
    private let triggerWidth: CGFloat = 14

    init(isPinned: Bool, width: CGFloat, trailingMargin: CGFloat, @ViewBuilder content: () -> Content) {
        self.isPinned = isPinned
        self.width = width
        self.trailingMargin = trailingMargin
        self.content = content()
    }

    private var isOut: Bool { isPinned || isPeeking }

    var body: some View {
        ZStack(alignment: .leading) {
            content
                .frame(width: width)
                .opacity(isOut ? 1 : 0)

            // 躲起来时露出的那条小边上的"把手"。
            Capsule()
                .fill(AppTheme.secondaryText.opacity(0.55))
                .frame(width: 4, height: 38)
                .padding(.leading, 5)
                .opacity(isOut ? 0 : 1)
        }
        .frame(width: width)
        // 量卡片当前的位置（要放在 offset 里面，量到的才是滑动之后的实际位置），
        // 登记给播放画面：卡片盖在画面上时，滚轮和点击要给卡片，不能被画面截走。
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { PlayerOverlayExclusion.set(proxy.frame(in: .global), for: exclusionKey) }
                    .onChange(of: proxy.frame(in: .global)) { frame in
                        PlayerOverlayExclusion.set(frame, for: exclusionKey)
                    }
            }
        }
        // 躲着的时候，只有窗口最右边那一条窄缝（`triggerWidth`）能让卡片滑出来。
        //
        // **必须放在 `.offset` 里面**：`background` 跟的是布局位置，`offset` 只挪绘制位置。
        // 放在 offset 外面，感应条就留在卡片"没躲起来时"的位置（离窗口边缘 300pt 远），
        // 在窗口边缘怎么动都触发不了。
        .background(alignment: .leading) {
            if !isOut {
                EdgeHoverTrigger(onHoverChange: handleEdgeHover)
                    .frame(width: triggerWidth)
                    .offset(x: peekWidth - triggerWidth)
            }
        }
        .floatingCard()
        // 卡片右边到窗口边缘还有 `trailingMargin` 的空隙。鼠标停在这个空隙里，对卡片来说算"移出"，
        // 卡片就会排队缩回去；缩回去后鼠标又正好落在窗口最右边的感应条上，于是又滑出来 ——
        // 来回循环，看起来就是卡片在抽动。所以把这块空隙也算作卡片的一部分。
        // （放在 `.offset` 里面，跟着卡片一起动。）
        .overlay(alignment: .trailing) {
            Color.clear
                .frame(width: trailingMargin)
                .contentShape(Rectangle())
                .offset(x: trailingMargin)
                .onHover { inside in
                    gapHovered = inside
                    refreshHover()
                }
        }
        .offset(x: isOut ? 0 : width + trailingMargin - peekWidth)
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: isOut)
        // 滑出来之后：鼠标在卡片上就保持，移开约 0.45 秒后缩回去。
        .onHover { inside in
            cardHovered = inside
            refreshHover()
        }
        .onDisappear { PlayerOverlayExclusion.set(nil, for: exclusionKey) }
        .onChange(of: isPinned) { pinned in
            // 取消固定：立刻躲起来（鼠标还停在卡片上也要躲，下次移出再移入才会滑出）。
            if !pinned {
                hideTask?.cancel()
                isPeeking = false
            }
        }
    }

    /// 躲着时：鼠标进入最右边的窄缝 → 滑出来。
    private func handleEdgeHover(_ inside: Bool) {
        guard !isPinned else { return }
        if inside {
            hideTask?.cancel()
            isPeeking = true
        } else {
            // 鼠标快速擦过边缘、卡片还没滑到鼠标底下就离开了：也要能缩回去。
            refreshHover()
        }
    }

    /// 滑出来之后：鼠标在卡片或右边空隙上就保持，都不在了约 0.45 秒后缩回去。
    /// 躲着时卡片露出的那条 14pt 小边不是感应区，不会让它滑出来。
    private func refreshHover() {
        guard !isPinned, isOut else { return }
        hideTask?.cancel()
        if !(cardHovered || gapHovered) { scheduleHide() }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            isPeeking = false
        }
    }
}

/// 只负责"鼠标进入 / 离开"的感应条：用 AppKit 的跟踪区，`hitTest` 返回 nil，
/// 点击和滚轮全部穿透到下面的视图。
private struct EdgeHoverTrigger: NSViewRepresentable {
    let onHoverChange: (Bool) -> Void

    func makeNSView(context: Context) -> TriggerView {
        let view = TriggerView()
        view.onHoverChange = onHoverChange
        return view
    }

    func updateNSView(_ nsView: TriggerView, context: Context) {
        nsView.onHoverChange = onHoverChange
    }

    final class TriggerView: NSView {
        var onHoverChange: ((Bool) -> Void)?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            addTrackingArea(NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

        override func mouseEntered(with event: NSEvent) { onHoverChange?(true) }
        override func mouseExited(with event: NSEvent) { onHoverChange?(false) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
