import SwiftUI
import UIKit

/// 垫在内嵌输入框（不在弹层里、系统不会替它让键盘的那种，目前是评论区顶部的发评论框）背后：
/// 输入时键盘盖住了它就把列表往上推；点它以外的地方收起键盘。
/// 推完仍然放不下（矮屏、方形画面下面只剩一条）就调 `onBlocked`，由使用方换成弹层输入。
struct KeyboardAvoider: UIViewRepresentable {
    /// 里面的输入框正在输入。
    var active: Bool
    var onBlocked: (() -> Void)?

    func makeUIView(context: Context) -> KeyboardAvoiderView { KeyboardAvoiderView() }
    func updateUIView(_ view: KeyboardAvoiderView, context: Context) {
        view.onBlocked = onBlocked
        view.isActive = active
    }
}

final class KeyboardAvoiderView: UIView, UIGestureRecognizerDelegate {
    /// 键盘现在（或即将）在屏幕上的位置。聚焦和键盘通知谁先到不一定，一直记着。
    private static var keyboardFrame: CGRect = .zero
    private static let tracker: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main
    ) { note in
        guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        MainActor.assumeIsolated { keyboardFrame = frame }
    }
    /// 输入框和键盘之间留的空。
    private static let gap: CGFloat = 8

    private var tap: UITapGestureRecognizer?
    private weak var list: UIScrollView?
    private var addedInset: CGFloat = 0
    private var verification: DispatchWorkItem?
    var onBlocked: (() -> Void)?

    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            if isActive { begin() } else { end() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        _ = Self.tracker
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoved),
                                               name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func begin() {
        let recognizer = UITapGestureRecognizer(target: self, action: #selector(tappedOutside))
        // 只是顺带收键盘：点到的按钮、卡片照常响应。
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = self
        window?.addGestureRecognizer(recognizer)
        tap = recognizer
        scheduleReveal()
    }

    private func end() {
        verification?.cancel()
        tap.map { $0.view?.removeGestureRecognizer($0) }
        tap = nil
        if let list, addedInset > 0 {
            let inset = addedInset
            UIView.animate(withDuration: 0.25) { list.contentInset.bottom -= inset }
        }
        addedInset = 0
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        // 列表滚走、页面离开时输入框不在了，手势不能留在窗口上。
        if newWindow == nil { isActive = false }
    }

    /// 多行输入框换行会变高。
    override func layoutSubviews() {
        super.layoutSubviews()
        if isActive { scheduleReveal() }
    }

    @objc private func keyboardMoved() {
        if isActive { scheduleReveal() }
    }

    /// 等这一轮排版做完再量位置。
    private func scheduleReveal() {
        DispatchQueue.main.async { [weak self] in self?.reveal() }
    }

    private func reveal() {
        guard isActive, let window, Self.keyboardFrame.height > 0 else { return }
        let keyboard = window.convert(Self.keyboardFrame, from: window.screen.coordinateSpace)
        // 浮动键盘、停靠在别处的键盘不推内容。
        guard keyboard.maxY >= window.bounds.maxY - 1, keyboard.width >= window.bounds.width - 1 else { return }
        scheduleVerification()
        var overlap = convert(bounds, to: window).maxY + Self.gap - keyboard.minY
        guard overlap > 0.5 else { return }

        var scroll: UIScrollView?, pager: StickyPagedTabsController?
        var responder: UIResponder? = next
        while let current = responder {
            if scroll == nil, let found = current as? UIScrollView { scroll = found }
            if let found = current as? StickyPagedTabsController { pager = found; break }
            responder = current.next
        }
        // 吸顶分页里列表要等页头收上去才能滚：先收页头。
        if let pager { overlap -= pager.raiseHeader(by: overlap) }
        guard overlap > 0.5, let scroll else { return }
        // 内容不够长时垫一段底部留白，才滚得上去。
        let room = scroll.contentSize.height + scroll.contentInset.bottom - scroll.bounds.height - scroll.contentOffset.y
        if room < overlap {
            list = scroll
            addedInset += overlap - room
            scroll.contentInset.bottom += overlap - room
        }
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y + overlap), animated: true)
    }

    /// 等页头收起、列表滚动的动画走完，再看输入框是不是真的整个露出来了。
    private func scheduleVerification() {
        guard onBlocked != nil else { return }
        verification?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.verify() }
        verification = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func verify() {
        guard isActive, let window, Self.keyboardFrame.height > 0 else { return }
        let keyboard = window.convert(Self.keyboardFrame, from: window.screen.coordinateSpace)
        let frame = convert(bounds, to: window)
        var responder: UIResponder? = next
        while let current = responder, !(current is UIScrollView) { responder = current.next }
        // 被键盘盖住，或者为了让开键盘滚到了列表上沿以外（钻进切换器下面）。
        let top = (responder as? UIScrollView).map { $0.convert($0.bounds, to: window).minY } ?? 0
        if frame.maxY > keyboard.minY + 1 || frame.minY < top - 1 { onBlocked?() }
    }

    @objc private func tappedOutside() { dismissKeyboard() }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // 点在这块输入区里（含发送、取消）不收。
        if bounds.contains(touch.location(in: self)) { return false }
        // 只管页面里的触摸：文字的复制 / 粘贴菜单挂在页面之外，点它时收键盘会让操作落空。
        var controller: UIViewController?
        var responder: UIResponder? = next
        while let current = responder {
            if let found = current as? UIViewController {
                controller = found
                // 弹层的下一个响应者是弹出它的页面，不能再往上找。
                if found.parent == nil { break }
            }
            responder = current.next
        }
        guard let page = controller?.view, let view = touch.view, view.isDescendant(of: page) else { return false }
        return !(view is UITextInput)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
