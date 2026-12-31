import AppKit

/// 原生行里的网络图片：图层直接贴解码好的位图，没到时是一块灰。
final class RemoteImageLayerView: NSView {
    var onClick: (() -> Void)?
    private var url: URL?
    private var task: Task<Void, Never>?
    private(set) var image: NSImage?

    init(cornerRadius: CGFloat) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.contentsGravity = .resizeAspectFill
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        layer?.contents = image
    }

    func load(_ url: URL?, maximumPixelSize: Int) {
        guard url != self.url || image == nil else { return }
        task?.cancel()
        self.url = url
        image = url.flatMap { ImageRepository.shared.cachedImage(for: $0, maximumPixelSize: maximumPixelSize) }
        needsDisplay = true
        guard image == nil, let url else { return }
        task = Task { @MainActor [weak self] in
            let loaded = try? await ImageRepository.shared.image(for: url, maximumPixelSize: maximumPixelSize)
            guard !Task.isCancelled, self?.url == url else { return }
            self?.image = loaded
            self?.needsDisplay = true
        }
    }

    /// 在窗口里的位置（左上角原点），给看大图的转场用。
    var rectInWindow: CGRect? {
        guard let height = window?.contentView?.bounds.height else { return nil }
        let rect = convert(bounds, to: nil)
        return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }

    override func mouseDown(with event: NSEvent) { if onClick == nil { super.mouseDown(with: event) } }
    override func mouseUp(with event: NSEvent) {
        guard let onClick else { return super.mouseUp(with: event) }
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }
    override func resetCursorRects() { if onClick != nil { addCursorRect(bounds, cursor: .pointingHand) } }
}
