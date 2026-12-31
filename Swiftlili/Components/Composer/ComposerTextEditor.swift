import AppKit
import SwiftUI
import SwiftliliKit

/// 从外面操作输入框：插入表情和 @、放光标，并记下焦点。
@MainActor
final class ComposerEditorController: ObservableObject {
    @Published var isFocused = false
    /// 正在开着表情、@ 或选图面板：输入栏保持展开。
    @Published var isPicking = false
    weak var textView: NSTextView?
    /// 整个编辑区。点在这里面（工具按钮、缩略图）不算点到外面。
    weak var area: NSView?

    func focus() {
        DispatchQueue.main.async { [weak self] in (self?.textView as? ComposerNSTextView)?.focus() }
    }

    func resign() { textView?.window?.makeFirstResponder(nil) }

    /// 插到光标处。`replacingAt`：光标前刚敲的那个「@」一并换掉。
    func insert(_ string: String, replacingAt: Bool = false) {
        insert(NSAttributedString(string: string, attributes: Self.attributes), replacingAt: replacingAt)
    }

    func insertEmote(_ text: String, url: String) {
        insert(ComposerRichText.emote(text, url: url, font: Self.font, attributes: Self.attributes))
    }

    func insertMention(_ name: String, replacingAt: Bool) {
        insert(ComposerRichText.mention("@\(name) ", font: Self.font, attributes: Self.attributes), replacingAt: replacingAt)
    }

    static let font = NSFont.systemFont(ofSize: 13)
    static var attributes: [NSAttributedString.Key: Any] { [.font: font, .foregroundColor: NSColor.labelColor] }

    private func insert(_ string: NSAttributedString, replacingAt: Bool = false) {
        guard let textView, let storage = textView.textStorage else { return }
        textView.unmarkText()
        var range = textView.selectedRange()
        if replacingAt, range.length == 0, range.location > 0,
           (textView.string as NSString).substring(with: NSRange(location: range.location - 1, length: 1)) == "@" {
            range = NSRange(location: range.location - 1, length: 1)
        }
        guard textView.shouldChangeText(in: range, replacementString: string.string) else { return }
        storage.replaceCharacters(in: range, with: string)
        textView.setSelectedRange(NSRange(location: range.location + string.length, length: 0))
        textView.typingAttributes = Self.attributes
        textView.didChangeText()
        ComposerRichText.loadImages(in: storage)
    }
}

/// 输入框本体。占位符自己画，输入法选字阶段也会隐藏。
struct ComposerTextEditor: NSViewRepresentable {
    @Binding var text: String
    /// 只读它记下的 @ 和表情，用来还原内容。
    let model: ComposerModel
    let controller: ComposerEditorController
    let placeholder: String
    let label: String
    let isEditable: Bool
    var onCancel: () -> Void = {}
    /// 敲了一个「@」。
    var onAt: () -> Void = {}
    /// 粘贴或拖进来的图片。nil = 这里不能发图。
    var onImages: (([Data]) -> Void)?
    /// 有它就是单行输入框：回车发送，长了横向滚动。
    var onSubmit: (() -> Void)?

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextEditor
        init(parent: ComposerTextEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView, let storage = textView.textStorage else { return }
            parent.text = ComposerRichText.plain(storage)
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString string: String?) -> Bool {
            // 敲邮箱（字母数字后面的 @）不弹。
            if string == "@", !textView.hasMarkedText() {
                let before = range.location > 0
                    ? (textView.string as NSString).substring(with: NSRange(location: range.location - 1, length: 1)) : ""
                if before.range(of: "[A-Za-z0-9]", options: .regularExpression) == nil {
                    DispatchQueue.main.async { [weak self] in self?.parent.onAt() }
                }
            }
            return true
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if let submit = parent.onSubmit, selector == #selector(NSResponder.insertNewline(_:)) {
                submit()
                return true
            }
            guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            parent.onCancel()
            // 弹层里的 ⎋ 交给弹层关闭。
            guard textView.window?.sheetParent == nil else { return false }
            textView.window?.makeFirstResponder(nil)
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    private final class EditorScrollView: NSScrollView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        var isSingleLine = false
        /// 单行时文字框随内容变宽，但至少铺满可见区域，空白处也能点进去。
        override func tile() {
            super.tile()
            guard isSingleLine, let textView = documentView as? NSTextView else { return }
            textView.minSize = contentSize
            textView.sizeToFit()
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        // 尺寸和表情面板一致，面板里看得到的图在内存缓存里直接有。
        ComposerRichText.cachedImage = { ImageRepository.shared.cachedImage(for: $0, maximumPixelSize: 120) }
        ComposerRichText.loadImage = { try? await ImageRepository.shared.image(for: $0, maximumPixelSize: 120) }
        let scrollView = EditorScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false

        let textView = ComposerNSTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.textColor = .labelColor
        textView.insertionPointColor = .controlAccentColor
        textView.font = ComposerEditorController.font
        textView.textContainerInset = NSSize(width: 13, height: 8)
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.setAccessibilityLabel(label)
        if onSubmit != nil {
            scrollView.isSingleLine = true
            textView.isHorizontallyResizable = true
            textView.autoresizingMask = []
            textView.textContainer?.widthTracksTextView = false
            textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
        scrollView.documentView = textView
        controller.textView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? ComposerNSTextView else { return }
        context.coordinator.parent = self
        controller.textView = textView
        textView.onFocusChange = { [weak controller] focused in
            if let controller, controller.isFocused != focused { controller.isFocused = focused }
        }
        textView.areaProvider = { [weak controller] in controller?.area }
        textView.onImages = onImages
        textView.isEditable = isEditable
        textView.placeholder = placeholder
        textView.model = model
        // 清空、还原草稿这类从外面改的内容才整段重排；正在打字（含输入法选字）时两边本来就一致。
        if let storage = textView.textStorage, ComposerRichText.plain(storage) != text {
            storage.setAttributedString(ComposerRichText.attributed(
                text, mentions: model.mentions, emoteURLs: model.emoteURLs,
                font: ComposerEditorController.font, attributes: ComposerEditorController.attributes))
            textView.typingAttributes = ComposerEditorController.attributes
            textView.needsDisplay = true
            ComposerRichText.loadImages(in: storage)
        }
    }
}

final class ComposerNSTextView: NSTextView {
    var placeholder = "" { didSet { if placeholder != oldValue { needsDisplay = true } } }
    var onFocusChange: (Bool) -> Void = { _ in }
    var areaProvider: () -> NSView? = { nil }
    var onImages: (([Data]) -> Void)?
    var model: ComposerModel?
    private var outsideClickMonitor: Any?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 正在由 `focus()` 或读屏软件放入光标。
    private var isFocusing = false

    func focus() {
        isFocusing = true
        defer { isFocusing = false }
        window?.makeFirstResponder(self)
    }

    /// 弹层打开时系统会自动选中第一个输入框，输入栏会一上来就展开；只在点它、按 Tab 或明确要求时才接受光标。
    override var acceptsFirstResponder: Bool {
        guard super.acceptsFirstResponder else { return false }
        if isFocusing || window?.firstResponder === self { return true }
        guard let event = NSApp.currentEvent, event.window === window else { return false }
        switch event.type {
        case .leftMouseDown, .rightMouseDown: return bounds.contains(convert(event.locationInWindow, from: nil))
        case .keyDown: return event.keyCode == 48
        default: return false
        }
    }

    override func setAccessibilityFocused(_ focused: Bool) {
        isFocusing = focused
        defer { isFocusing = false }
        super.setAccessibilityFocused(focused)
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { focusChanged(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { focusChanged(false) }
        return accepted
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { stopMonitoring() }
    }

    private func focusChanged(_ focused: Bool) {
        stopMonitoring()
        if focused {
            // 列表、画面都不接管键盘焦点，点到编辑区外面时自己让出来。
            outsideClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window, event.window === window,
                          let area = self.areaProvider() ?? self.enclosingScrollView,
                          !area.bounds.contains(area.convert(event.locationInWindow, from: nil)) else { return }
                    window.makeFirstResponder(nil)
                }
                return event
            }
        }
        // 可能正在 SwiftUI 更新途中，晚一拍再改状态。
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onFocusChange(self.window?.firstResponder === self)
        }
    }

    private func stopMonitoring() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
    }

    // MARK: 粘贴图片

    private func pasteboardImages(_ pasteboard: NSPasteboard) -> [Data] {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingContentsConformToTypes: ["public.image"]]) as? [URL],
           !urls.isEmpty {
            return urls.compactMap { try? Data(contentsOf: $0) }
        }
        // 有文字时按文字粘贴（网页里复制的内容常常两样都带）。
        guard pasteboard.string(forType: .string) == nil,
              let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) else { return [] }
        return [data]
    }

    override func paste(_ sender: Any?) {
        if let onImages {
            let images = pasteboardImages(.general)
            if !images.isEmpty { onImages(images); return }
        }
        guard isEditable, let string = NSPasteboard.general.string(forType: .string), let model, let storage = textStorage else {
            super.paste(sender)
            return
        }
        // 剪切、拷贝出去的表情和 @ 贴回来仍是原样。
        let rich = ComposerRichText.attributed(string, mentions: model.mentions, emoteURLs: model.emoteURLs,
                                               font: ComposerEditorController.font, attributes: ComposerEditorController.attributes)
        let range = selectedRange()
        guard shouldChangeText(in: range, replacementString: rich.string) else { return }
        storage.replaceCharacters(in: range, with: rich)
        setSelectedRange(NSRange(location: range.location + rich.length, length: 0))
        didChangeText()
        ComposerRichText.loadImages(in: storage)
    }

    /// 表情和 @ 是附件，拷出去时换回文字。
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let storage = textStorage else { return false }
        pboard.clearContents()
        return pboard.setString(ComposerRichText.plain(storage, range: selectedRange()), forType: .string)
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        onImages == nil ? super.readablePasteboardTypes : super.readablePasteboardTypes + [.fileURL, .png, .tiff]
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let onImages {
            let images = pasteboardImages(sender.draggingPasteboard)
            if !images.isEmpty { onImages(images); return true }
        }
        return super.performDragOperation(sender)
    }

    // MARK: 占位符

    /// 占位符不归文字排版管，拼音出现和消失时要整块重画。
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        needsDisplay = true
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
        (placeholder as NSString).draw(at: NSPoint(x: textContainerInset.width, y: textContainerInset.height), withAttributes: [
            .font: font ?? .systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor])
    }
}
