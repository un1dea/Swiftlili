import AppKit
import SwiftUI

/// 鼠标在视图上的水平位置（移出时给 nil）。
///
/// 追踪区域挂在窗口的根视图上，而不是自己身上：SwiftUI 会在这个视图上面叠绘制层
/// （有章节的视频就会），系统便认为指针到了别的视图上，鼠标还在进度条内就报“移出”。
/// 根视图是所有内容的祖先，不会被谁盖住。
struct HoverTracker: NSViewRepresentable {
    let onMove: (CGFloat?) -> Void

    func makeNSView(context: Context) -> TrackingView { TrackingView() }
    func updateNSView(_ view: TrackingView, context: Context) {
        view.onMove = onMove
        view.syncTrackingArea()
    }
    static func dismantleNSView(_ view: TrackingView, coordinator: ()) { view.removeArea() }

    final class TrackingView: NSView {
        var onMove: ((CGFloat?) -> Void)?
        private var area: NSTrackingArea?
        private weak var host: NSView?
        /// 上次报的是在里面，还欠一次“移出”。
        private var isInside = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); syncTrackingArea(); observeScrolling(#selector(pageScrolled)) }
        // 几何变化（窗口缩放、页面滚动、布局变化）时系统会调这几个。
        override func updateTrackingAreas() { super.updateTrackingAreas(); syncTrackingArea() }
        override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); syncTrackingArea() }
        override func setFrameOrigin(_ newOrigin: NSPoint) { super.setFrameOrigin(newOrigin); syncTrackingArea() }

        /// 矩形没变就什么都不做，所以可以放心地多调。
        func syncTrackingArea() {
            guard let root = window?.contentView, !bounds.isEmpty else { removeArea(); return }
            let rect = convert(bounds, to: root)
            if let area, host === root, area.rect == rect { return }
            removeArea()
            let new = NSTrackingArea(rect: rect, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp], owner: self)
            root.addTrackingArea(new)
            area = new
            host = root
        }

        func removeArea() {
            if let area { host?.removeTrackingArea(area) }
            area = nil
        }

        override func mouseEntered(with event: NSEvent) { report(event) }
        override func mouseMoved(with event: NSEvent) { report(event) }
        override func mouseExited(with event: NSEvent) { leave() }
        private func report(_ event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            // 滚动途中送到的事件可能已经过时，位置不在里面就不算。
            guard bounds.contains(point) else { leave(); return }
            isInside = true
            onMove?(point.x)
        }
        private func leave() {
            guard isInside else { return }
            isInside = false
            onMove?(nil)
        }

        /// 页面滚动时指针没动，不会有“移出”：追踪区域跟着挪，指针已经不在里面就主动收起。
        @objc private func pageScrolled() {
            syncTrackingArea()
            if isInside, !isUnderPointer { leave() }
        }
    }
}
