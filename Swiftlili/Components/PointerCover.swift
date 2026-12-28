import AppKit
import SwiftUI

/// 浮在页面上的小窗占住的区域。系统的鼠标跟踪不管视图是否被遮住，
/// 底下的列表处理悬停前要先问这里，否则隔着小窗也会有悬停效果。
struct PointerCover: NSViewRepresentable {
    private static weak var current: NSView?

    /// 窗口里的这个位置（窗口坐标）是不是被小窗挡住了。
    static func contains(_ point: NSPoint, in window: NSWindow?) -> Bool {
        guard let window, let view = current, view.window === window else { return false }
        return view.convert(view.bounds, to: nil).contains(point)
    }

    func makeNSView(context: Context) -> NSView {
        let view = CoverView()
        Self.current = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class CoverView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

extension NSView {
    /// 窗口里的这个位置被小窗挡住，或者在滚动区域顶部内缩的范围里（内容滚到了工具栏、固定页头下面）。
    func isPointerCovered(_ point: NSPoint) -> Bool {
        if PointerCover.contains(point, in: window) { return true }
        guard let scroll = enclosingScrollView as? VideoGridScrollView else { return false }
        return scroll.isUnderPinnedHeader(point)
    }

    /// 指针在自己范围内，而且没有被小窗挡住。
    func isPointerInside(_ event: NSEvent) -> Bool {
        bounds.contains(convert(event.locationInWindow, from: nil)) && !isPointerCovered(event.locationInWindow)
    }

    /// 指针此刻停在自己露出来的部分上，而且没有被小窗挡住。滚动时没有鼠标事件，用它判断。
    var isUnderPointer: Bool {
        guard let window, let point = Self.pointerLocation(in: window) else { return false }
        // macOS 14 起视图默认不裁切，`visibleRect` 会比自己大（能到整个窗口），必须和 bounds 取交集。
        return bounds.intersection(visibleRect).contains(convert(point, from: nil)) && !isPointerCovered(point)
    }

    #if DEBUG
    /// 遥控命令 `hover` 的位置（窗口坐标）：App 不在最前也按它判断，后台测试走的是同一段代码。
    static var debugPointer: NSPoint?
    #endif
    private static func pointerLocation(in window: NSWindow) -> NSPoint? {
        #if DEBUG
        if let debugPointer { return debugPointer }
        #endif
        return NSApp.isActive ? window.mouseLocationOutsideOfEventStream : nil
    }

    /// 所在的滚动区域滚动时调用 `action`。在 `viewDidMoveToWindow` 里调用，换窗口、移出时自动重新登记。
    ///
    /// 滚动时指针没动，系统不保证补发 mouseExited，滚走的行会一直亮着：有悬停效果的行都要用它按指针实际位置重算。
    func observeScrolling(_ action: Selector) {
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
        guard window != nil, let clip = enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: action, name: NSView.boundsDidChangeNotification, object: clip)
    }
}
