import AppKit
import SwiftUI

/// 盖在小窗上的拖拽区：左边、上边和左上角能拖，其余位置的点击照常交给下面。右下角不动，画面保持 16:9。
struct MiniPlayerResizer: NSViewRepresentable {
    /// 拖拽区伸出小窗边缘的距离，由外面用负边距让出来。
    static let outset: CGFloat = 4

    let width: CGFloat
    let onResize: (CGFloat) -> Void
    let onEnd: () -> Void

    func makeNSView(context: Context) -> ResizerView { ResizerView() }
    func updateNSView(_ view: ResizerView, context: Context) { view.resizer = self }

    final class ResizerView: NSView {
        private enum Edge {
            case left, top, corner

            @MainActor var cursor: NSCursor {
                switch self {
                case .left: ResizeCursor.horizontal
                case .top: ResizeCursor.vertical
                case .corner: ResizeCursor.diagonal
                }
            }
        }

        private static let thickness = MiniPlayerResizer.outset + 5
        private static let cornerSide = MiniPlayerResizer.outset + 16

        var resizer: MiniPlayerResizer?
        private var drag: (edge: Edge, origin: NSPoint, width: CGFloat)?
        /// 指针现在是不是这里设的，离开时才还原。
        private var ownsCursor = false

        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override init(frame: NSRect) {
            super.init(frame: frame)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }
        required init?(coder: NSCoder) { fatalError() }

        private func edge(at point: NSPoint) -> Edge? {
            guard bounds.contains(point) else { return nil }
            if point.x < Self.cornerSide, point.y < Self.cornerSide { return .corner }
            if point.x < Self.thickness { return .left }
            return point.y < Self.thickness ? .top : nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            edge(at: convert(point, from: superview)) == nil ? nil : self
        }

        private func updateCursor(_ event: NSEvent) {
            guard drag == nil else { return }
            if let edge = edge(at: convert(event.locationInWindow, from: nil)) {
                edge.cursor.set()
                ownsCursor = true
            } else {
                releaseCursor()
            }
        }

        private func releaseCursor() {
            guard ownsCursor else { return }
            ownsCursor = false
            NSCursor.arrow.set()
        }

        override func mouseEntered(with event: NSEvent) { updateCursor(event) }
        override func mouseMoved(with event: NSEvent) { updateCursor(event) }
        override func cursorUpdate(with event: NSEvent) { updateCursor(event) }
        override func mouseExited(with event: NSEvent) { if drag == nil { releaseCursor() } }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil { drag = nil; releaseCursor() }
        }

        override func mouseDown(with event: NSEvent) {
            guard let resizer, let edge = edge(at: convert(event.locationInWindow, from: nil)) else { return }
            drag = (edge, event.locationInWindow, resizer.width)
            edge.cursor.set()
            ownsCursor = true
        }

        override func mouseDragged(with event: NSEvent) {
            guard let drag else { return }
            drag.edge.cursor.set()
            // 往左、往上是放大。
            let dx = drag.origin.x - event.locationInWindow.x
            let dy = event.locationInWindow.y - drag.origin.y
            let change: CGFloat
            switch drag.edge {
            case .left: change = dx
            case .top: change = dy * 16 / 9
            // 角上取指针在 16:9 对角线上的投影，斜着、横着、竖着拖都跟手。
            case .corner: change = (dx * 16 + dy * 9) * 16 / (16 * 16 + 9 * 9)
            }
            resizer?.onResize(drag.width + change)
        }

        override func mouseUp(with event: NSEvent) {
            guard drag != nil else { return }
            drag = nil
            resizer?.onEnd()
            updateCursor(event)
        }
    }
}
