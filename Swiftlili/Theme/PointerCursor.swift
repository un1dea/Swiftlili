import AppKit
import SwiftUI

/// 让可点击的元素在鼠标悬停时显示**手型光标**。
///
/// ## 为什么需要这个
///
/// macOS 上 SwiftUI 只会为"系统外观"的按钮自动换手型光标，而本项目几乎每个
/// 可点元素都用了 `.buttonStyle(.plain)` —— `.plain` 在去掉系统按钮外观的同时，
/// 也**去掉了系统那套光标管理**，于是鼠标移上去完全没有"这里能点"的反馈。
///
/// ## 实测结论：哪个回调真的会被调用
///
/// 装过**能区分两种回调**的计数器，实测（把光标在侧栏与卡片之间移动）：
///
/// ```
/// mouseEntered = 16   cursorUpdate = 0
/// ```
///
/// **`cursorUpdate` 从来不触发**，而且**与 `hitTest` 是否返回 `nil` 无关**
/// （做过对照实验：移除 `hitTest` 之后它仍然是 0）。所以真正可用的是
/// `mouseEntered`；`cursorUpdate` 留在这里只是保险，不指望它。
///
/// ## 光标怎么设：无状态的 `set()`，不用 `push()`/`pop()`
///
/// 压栈是**有状态**的：相邻可点元素之间来回移动时，旧元素的 `mouseExited`
/// 有可能在新元素的 `mouseEntered` **之后**才到 —— 那一次 `pop()` 就会把邻居
/// 刚压入的手型弹掉，表现正是"**在相邻卡片之间来回移动时有时不变**"。
///
/// `set()` 是"最后一次调用生效"，天然避免这类顺序问题。另外给"离开"加了
/// 50ms 宽限窗口（见 `updateCursor`）。
///
/// ## 为什么必须用 `mouseMoved`（用户实测出来的）
///
/// 用户观察到：**鼠标移动慢时一切正常，快起来就极可能失效**。
///
/// 这直接指向根因 —— `mouseEntered`/`mouseExited` 是**状态事件**，
/// 快速划过时一次事件就跨过了卡片边界，窗口服务器在两次事件之间已经按默认
/// 画好了箭头，事件驱动的写法**本质上跟不上快速移动**。
///
/// 修法是在 `mouseMoved` 里**持续**把光标设成手型：它在鼠标位于视图内时
/// 高频触发，漏掉几次 `mouseEntered` 也能立即纠正。
///
/// ## 另一个坑：跟踪区不能在 `updateTrackingAreas` 里重建
///
/// AppKit 规定那里**只能添加、不能移除**。而 `removeTrackingArea` 会触发
/// `mouseExited`，与紧接着的 `mouseEntered` 形成反馈环，同样会造成
/// "有时变有时不变"。见 `installTrackingAreaIfNeeded` 的说明。
private struct PointingCursorView: NSViewRepresentable {
    /// 该元素当前是否可点。不可点时（例如按钮被 disabled）不显示手型。
    var isEnabled: Bool
    /// 可选：鼠标进入 / 离开时回报（只在状态变化时调用）。
    ///
    /// 列表里大量重复的卡片用它**代替 SwiftUI 的 `onHover`**：同一个追踪区既管光标又管 hover，
    /// 每张卡片只有一套追踪；捲动时整个视图拿掉（见 `VideoCard.swift` 的 `ScrollActivity`），
    /// SwiftUI 自己的 hover 响应链就一点都不用跑。
    var onHoverChange: ((Bool) -> Void)?

    func makeNSView(context: Context) -> NSView {
        let view = CursorTrackingView()
        view.isEnabled = isEnabled
        view.onHoverChange = onHoverChange
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? CursorTrackingView else { return }
        view.isEnabled = isEnabled
        view.onHoverChange = onHoverChange
    }

    final class CursorTrackingView: NSView {
        var isEnabled = true
        var onHoverChange: ((Bool) -> Void)?
        private var lastReportedInside: Bool?

        private func report(_ inside: Bool) {
            guard lastReportedInside != inside else { return }
            lastReportedInside = inside
            onHoverChange?(inside)
        }

        /// 视图刚挂上来时鼠标可能已经停在它里面（例如捲动停下之后重新挂上），
        /// 这时不会再有 `mouseEntered`，要自己按当前鼠标位置补报一次。
        private func reportCurrentPointerState() {
            guard onHoverChange != nil, let window else { return }
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            report(bounds.contains(point) && visibleRect.contains(point)
                   && !isPointerCovered(window.mouseLocationOutsideOfEventStream))
        }

        /// 「离开」的宽限窗口。
        ///
        /// 相邻元素之间切换时，旧元素的 `mouseExited` 可能在**新元素的
        /// `mouseEntered` 之后**才到 —— 那时若无条件把光标设回箭头，就会把
        /// 新元素刚设好的手型覆盖掉，表现正是
        /// **"在相邻卡片之间来回移动时有时不变"**。
        /// 只要刚刚有元素报告过进入，就认为光标仍落在可点区域内。
        private static var lastEnterAt = Date.distantPast

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            installTrackingAreaIfNeeded()
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            installTrackingAreaIfNeeded()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            installTrackingAreaIfNeeded()
            if onHoverChange != nil { observeScrolling(#selector(pageScrolled)) }
            // 等这一轮布局完成、视图有了真实的 frame 再判断。
            DispatchQueue.main.async { [weak self] in self?.reportCurrentPointerState() }
        }

        /// 滚动时指针没动，系统不保证补发进入 / 离开，按指针实际位置重算。
        @objc private func pageScrolled() {
            let inside = isUnderPointer
            guard inside != (lastReportedInside ?? false) else { return }
            if inside { Self.lastEnterAt = Date() }
            updateCursor(inside)
            report(inside)
        }

        /// 跟踪区**只安装一次**（`.inVisibleRect` 会自动跟随视图尺寸，
        /// 所以尺寸变化也不需要重建）。
        private func installTrackingAreaIfNeeded() {
            guard trackingAreas.isEmpty else { return }
            addTrackingArea(NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
        }

        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

        /// **关键**：快速移动时只有 `mouseMoved` 跟得上。
        ///
        /// `mouseEntered` / `mouseExited` 是"状态事件"，鼠标快速划过时，
        /// 光标在两次事件之间已经跨过卡片边界，窗口服务器早已按默认画了箭头 ——
        /// 这就是"**慢速正常、快速失效**"的原因。
        ///
        /// `mouseMoved` 在鼠标位于本视图内时高频触发，每次都把光标设成手型，
        /// 因此即便漏掉几次 `mouseEntered` 也能立刻纠正回来。
        override func mouseMoved(with event: NSEvent) {
            if isPointerCovered(event.locationInWindow) {
                if lastReportedInside == true { mouseExited(with: event) }
                return
            }
            Self.lastEnterAt = Date()
            updateCursor(true)
            report(true)
        }

        override func cursorUpdate(with event: NSEvent) {
            if !isPointerCovered(event.locationInWindow) { updateCursor(true) }
        }

        override func mouseExited(with event: NSEvent) {
            updateCursor(false)
            report(false)
        }

        private func updateCursor(_ inside: Bool) {
            guard isEnabled else { return }
            if inside {
                NSCursor.pointingHand.set()
            } else if Date().timeIntervalSince(Self.lastEnterAt) > 0.05 {
                // 刚有别的可点元素接手，就别把光标抢回箭头。
                NSCursor.arrow.set()
            }
        }

        /// 让事件**穿透**到下面的 SwiftUI 按钮 —— 这层只负责光标，不参与点击。
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

extension View {
    /// 悬停时显示手型光标。用于所有自定义外观的可点元素。
    func pointerCursor(_ isEnabled: Bool = true, onHoverChange: ((Bool) -> Void)? = nil) -> some View {
        overlay {
            PointingCursorView(isEnabled: isEnabled, onHoverChange: onHoverChange)
                .allowsHitTesting(false)
        }
    }
}
