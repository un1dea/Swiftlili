import AppKit
import SwiftUI
import SwiftliliKit

struct CommentRowActions {
    var openUser: (String) -> Void = { _ in }
    var like: (Comment) -> Void = { _ in }
    var reply: (Comment) -> Void = { _ in }
    var delete: (Comment) -> Void = { _ in }
    var picture: ([URL], Int, CGRect?, NSImage?) -> Void = { _, _, _, _ in }
    var note: (String, String) -> Void = { _, _ in }
    var more: (Comment) -> Void = { _ in }
}

/// 一行评论。**一个 NSView，所有内容在 `draw(_:)` 里一次画完**（背景块、头像、文字、行内表情、配图、图标），
/// 层级是 layer-backed：画一次变成位图，滚动时只是搬运这张位图，没有任何子视图要遍历、布局、更新追踪区域。
final class CommentRowView: NSView {
    private(set) var rowLayout: CommentRowLayout?
    var actions = CommentRowActions()
    private var tasks: [Task<Void, Never>] = []
    private var pressed: Int?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    // MARK: 配置

    func configure(_ layout: CommentRowLayout) {
        cancelTasks()
        self.rowLayout = layout
        // 内存缓存里已有的图同步放上，滚回来不闪占位。
        for item in allImages(layout) where layout.loadedImages[item.url] == nil {
            if let img = ImageRepository.shared.cachedImage(for: item.url, maximumPixelSize: item.pixelSize) {
                layout.loadedImages[item.url] = img; layout.version += 1
            }
        }
        needsDisplay = true
        loadMissing(layout)
    }

    func recycle() {
        cancelTasks()
        rowLayout = nil
    }

    private func allImages(_ l: CommentRowLayout) -> [CommentRowLayout.ImageItem] {
        (l.avatar.map { [$0] } ?? []) + l.images
    }

    private func cancelTasks() {
        tasks.forEach { $0.cancel() }; tasks.removeAll()
        spinners.values.forEach { $0.stopAnimation(nil); $0.removeFromSuperview() }
        spinners.removeAll()
    }

    /// 配图加载中的转圈（头像太小不转）。
    private var spinners: [URL: NSProgressIndicator] = [:]

    private func showSpinner(for item: CommentRowLayout.ImageItem) {
        guard item.radius < item.rect.width / 2, item.rect.width >= 60, spinners[item.url] == nil else { return }
        let indicator = NSProgressIndicator()
        indicator.style = .spinning
        indicator.controlSize = .small
        indicator.isIndeterminate = true
        indicator.sizeToFit()
        indicator.frame.origin = CGPoint(x: item.rect.midX - indicator.frame.width / 2, y: item.rect.midY - indicator.frame.height / 2)
        addSubview(indicator)
        indicator.startAnimation(nil)
        spinners[item.url] = indicator
    }

    private func hideSpinner(for url: URL) {
        spinners[url]?.stopAnimation(nil)
        spinners[url]?.removeFromSuperview()
        spinners[url] = nil
    }

    private func loadMissing(_ l: CommentRowLayout) {
        for item in allImages(l) where l.loadedImages[item.url] == nil && !l.failedImages.contains(item.url) {
            showSpinner(for: item)
            tasks.append(Task { [weak self] in
                let image = try? await ImageRepository.shared.image(for: item.url, maximumPixelSize: item.pixelSize)
                guard !Task.isCancelled, let self, self.rowLayout === l else { return }
                self.hideSpinner(for: item.url)
                if let image { l.loadedImages[item.url] = image } else { l.failedImages.insert(item.url) }
                l.version += 1
                self.needsDisplay = true
            })
        }
        for (attachment, url, points) in l.attachments where !((attachment as? EmoteAttachment)?.isLoaded ?? false) {
            tasks.append(Task { [weak self] in
                let result = try? await ImageRepository.shared.image(for: url, maximumPixelSize: Int(points * 3))
                guard let loaded = result,
                      !Task.isCancelled, let self, self.rowLayout === l else { return }
                let sized = (loaded.copy() as? NSImage) ?? loaded
                sized.size = NSSize(width: points, height: points)
                (attachment as? EmoteAttachment)?.isLoaded = true
                for t in l.texts { t.box?.apply(image: sized, for: url) }
                l.version += 1
                self.needsDisplay = true
            })
        }
    }

    // MARK: 绘制

    /// 行内容画成一张位图贴在图层上，并缓存在排版结果里：行被回收后再滚回来，直接换上缓存，不重画。
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let l = rowLayout, let layer else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let key = "\(l.version)|\(scale)|\(dark)"
        let image: CGImage?
        if let cached = l.bitmaps[key] { image = cached } else {
            image = render(l, scale: scale)
            l.bitmaps.removeAll(keepingCapacity: true)       // 只留当前这一份
            if let image { l.bitmaps[key] = image }
        }
        layer.contentsScale = scale
        layer.contentsGravity = .topLeft
        layer.contents = image
    }

    private func render(_ l: CommentRowLayout, scale: CGFloat) -> CGImage? {
        let pw = Int(ceil(l.width * scale)), ph = Int(ceil(l.height * scale))
        guard pw > 0, ph > 0,
              let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        // 自上而下的坐标系（y 向下），与排版时一致。
        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: scale, y: -scale)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        defer { NSGraphicsContext.current = previous }
        effectiveAppearance.performAsCurrentDrawingAppearance { drawContent(l, ctx: ctx) }
        return ctx.makeImage()
    }

    private func drawContent(_ l: CommentRowLayout, ctx: CGContext) {
        for f in l.fills {
            f.color.nsColor.setFill()
            NSBezierPath(roundedRect: f.rect, xRadius: f.radius, yRadius: f.radius).fill()
        }
        if let a = l.avatar { drawImage(a, circle: true, ctx: ctx, l) }
        for item in l.images { drawImage(item, circle: false, ctx: ctx, l) }

        for t in l.texts {
            if let box = t.box { box.draw(at: t.rect.origin) }
            else { t.string.draw(with: t.rect, options: [.usesLineFragmentOrigin, .usesFontLeading]) }
        }
        for s in l.symbols { drawSymbol(s, ctx: ctx) }
    }

    private func drawSymbol(_ s: CommentRowLayout.SymbolItem, ctx: CGContext) {
        if s.isAsset {
            guard let image = NSImage(named: s.name) else { return }
            // 模板图：先画形状，再整个换成颜色（颜色可能半透明，不能盖在黑色图形上）。
            ctx.beginTransparencyLayer(in: s.rect, auxiliaryInfo: nil)
            image.draw(in: s.rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            s.color.nsColor.setFill()
            s.rect.fill(using: .sourceIn)
            ctx.endTransparencyLayer()
            return
        }
        let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            .applying(.init(paletteColors: [s.color.nsColor]))
        guard let base = NSImage(systemSymbolName: s.name, accessibilityDescription: nil),
              let icon = base.withSymbolConfiguration(config), icon.size.width > 0, icon.size.height > 0 else { return }
        let scale = min(s.rect.width / icon.size.width, s.rect.height / icon.size.height)
        let size = CGSize(width: icon.size.width * scale, height: icon.size.height * scale)
        icon.draw(in: CGRect(x: s.rect.midX - size.width / 2, y: s.rect.midY - size.height / 2, width: size.width, height: size.height),
                  from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func drawImage(_ item: CommentRowLayout.ImageItem, circle: Bool, ctx: CGContext, _ l: CommentRowLayout) {
        let path = circle ? NSBezierPath(ovalIn: item.rect)
                          : NSBezierPath(roundedRect: item.rect, xRadius: item.radius, yRadius: item.radius)
        guard let image = l.loadedImages[item.url] else {
            CommentColor.imagePlaceholder.nsColor.setFill(); path.fill()
            if !circle, l.failedImages.contains(item.url), item.rect.width >= 60 {
                // 加载失败：占位里画「重试」图标和说明，点一下重新加载。
                let config = NSImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
                    .applying(.init(paletteColors: [NSColor.secondaryLabelColor]))
                if let base = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil),
                   let icon = base.withSymbolConfiguration(config) {
                    let size = icon.size
                    icon.draw(in: CGRect(x: item.rect.midX - size.width / 2, y: item.rect.midY - size.height - 2, width: size.width, height: size.height))
                }
                let text = NSAttributedString(string: "加载失败，点击重试", attributes: [
                    .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
                let w = text.size().width
                text.draw(at: CGPoint(x: item.rect.midX - w / 2, y: item.rect.midY + 6))
            }
            return
        }
        ctx.saveGState()
        path.addClip()
        // 铺满裁切（aspect fill）。
        let size = image.size
        let scale = max(item.rect.width / size.width, item.rect.height / size.height)
        let w = size.width * scale, h = size.height * scale
        let target = CGRect(x: item.rect.midX - w / 2, y: item.rect.midY - h / 2, width: w, height: h)
        image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        ctx.restoreGState()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: 交互

    private func hitIndex(at point: NSPoint) -> Int? {
        guard let l = rowLayout else { return nil }
        return l.hits.lastIndex { $0.rect.contains(point) }
    }

    /// 这一点上有没有可点的东西（光标由列表统一设置，行自己不加 cursor rect —— 每个 cursor rect 都是一个
    /// 追踪区域，滚动时 AppKit 要逐个重算，实测占主线程约 10%）。
    func isInteractive(at point: NSPoint) -> Bool { hitIndex(at: point) != nil }

    override func mouseDown(with event: NSEvent) {
        pressed = hitIndex(at: convert(event.locationInWindow, from: nil))
        if pressed == nil { super.mouseDown(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        guard let l = rowLayout, let p = pressed, p == hitIndex(at: convert(event.locationInWindow, from: nil)) else { return }
        switch l.hits[p].hit {
        case .user(let mid): actions.openUser(mid)
        case .like(let c): actions.like(c)
        case .reply(let c): actions.reply(c)
        case .delete(let c): actions.delete(c)
        case .picture(let urls, let index):
            // 这张图加载失败：点它 = 重试，不开大图。
            if urls.indices.contains(index), l.failedImages.contains(urls[index]) {
                l.failedImages.remove(urls[index]); l.version += 1
                loadMissing(l); needsDisplay = true
            } else { let thumb = l.images.first { $0.url == urls[index] }.flatMap { ImageRepository.shared.cachedImage(for: $0.url, maximumPixelSize: $0.pixelSize) }
                actions.picture(urls, index, mainWindowRect(of: l.hits[p].rect), thumb) }
        case .note(let cvid, let fallback): actions.note(cvid, fallback)
        case .more(let c): actions.more(c)
        }
    }

    /// 缩略图在主窗口里的位置（左上角原点）：图片预览放大 / 缩回时用。评论在 sheet 里时，按屏幕坐标折算到主窗口。
    private func mainWindowRect(of rect: CGRect) -> CGRect? {
        guard let window else { return nil }
        let main = window.sheetParent ?? window
        let screenRect = window.convertToScreen(convert(rect, to: nil))
        return CGRect(x: screenRect.minX - main.frame.minX, y: main.frame.maxY - screenRect.maxY,
                      width: screenRect.width, height: screenRect.height)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let l = rowLayout else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        guard let message = l.messages.first(where: { $0.rect.insetBy(dx: -6, dy: -4).contains(point) })?.text else { return nil }
        let menu = NSMenu()
        let item = NSMenuItem(title: "复制评论", action: #selector(copyMessage(_:)), keyEquivalent: "")
        item.target = self
        item.setIcon(.copy)
        item.representedObject = message
        menu.addItem(item)
        return menu
    }

    @objc private func copyMessage(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: 无障碍

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? {
        guard let l = rowLayout else { return nil }
        return l.messages.map(\.text).joined(separator: "；")
    }
}

final class CommentRowItem: NSCollectionViewItem {
    var row: CommentRowView { view as! CommentRowView }
    override func loadView() { view = CommentRowView() }
    override func prepareForReuse() { super.prepareForReuse(); row.recycle() }
}


/// 整个列表只有一个鼠标追踪：指针在可点击的位置上变手型。
final class CommentCollectionView: NSCollectionView {
    private var showsHand = false
    /// 每次排版之后（页脚跟着内容末尾走）。
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        var interactive = false
        if let path = indexPathForItem(at: point), let item = item(at: path) as? CommentRowItem {
            interactive = item.row.isInteractive(at: item.row.convert(event.locationInWindow, from: nil))
        }
        if interactive { NSCursor.pointingHand.set(); showsHand = true }
        else if showsHand { NSCursor.arrow.set(); showsHand = false }
        super.mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        if showsHand { NSCursor.arrow.set(); showsHand = false }
    }
}
