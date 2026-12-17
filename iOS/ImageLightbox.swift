import Photos
import SwiftUI
import UIKit

/// 图片大图预览：全屏黑底，左右翻页，双指缩放 / 双击放大，从缩略图放大进入、缩回缩略图退出，下拉或点一下关闭，长按图片保存 / 分享。
/// 评论配图、动态图片共用。用 UIKit 呈现（评论列表在 `UIHostingController` 里，SwiftUI 的 `fullScreenCover` 够不到外层）。
@MainActor
enum ImageLightbox {
    /// `sourceID`：缩略图所在的那组图（配合 `lightboxSource(_:index:)`）。给了就从缩略图放大进入。
    static func present(urls: [URL], index: Int, sourceID: String? = nil) {
        guard !urls.isEmpty, let top = topViewController() else { return }
        let vc = LightboxController(urls: urls, index: index, sourceID: sourceID)
        vc.modalPresentationStyle = .overFullScreen
        // 转场由控制器自己做（需要知道缩略图的位置和图片比例）。
        top.present(vc, animated: false)
    }

    private struct WeakView { weak var view: UIView? }
    private static var anchors: [String: WeakView] = [:]

    fileprivate static func register(_ view: UIView, key: String) {
        anchors = anchors.filter { $0.value.view != nil }
        anchors[key] = WeakView(view: view)
    }

    /// 当前仍在屏幕上的缩略图占位视图。
    fileprivate static func anchor(_ sourceID: String?, _ index: Int) -> UIView? {
        guard let sourceID, let view = anchors["\(sourceID)|\(index)"]?.view, let window = view.window,
              window.bounds.intersects(view.convert(view.bounds, to: window)) else { return nil }
        return view
    }

    /// B 站图床按宽度缩小（不裁剪，比例不变）：列表里只下小图，大图预览再取原图。
    static func thumbnail(_ url: URL, width: Int) -> URL {
        guard url.host?.contains("hdslb.com") == true, !url.absoluteString.contains("@") else { return url }
        return URL(string: url.absoluteString + "@\(width)w.webp") ?? url
    }

    private static func topViewController() -> UIViewController? {
        var top = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}

/// 盖在缩略图上的透明占位：记录位置；预览打开时临时盖住原图，看起来像图片"飞走了"。
private struct LightboxAnchor: UIViewRepresentable {
    let key: String
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.layer.cornerRadius = 8
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { ImageLightbox.register(view, key: key) }
}

extension View {
    func lightboxSource(_ sourceID: String, index: Int) -> some View {
        overlay { LightboxAnchor(key: "\(sourceID)|\(index)").allowsHitTesting(false) }
    }
}

private final class LightboxController: UIViewController, UIScrollViewDelegate {
    private let urls: [URL]
    private var index: Int
    private let pager = UIScrollView()
    private var pages: [ZoomPage] = []
    private let counter = UILabel()
    private let closeButton = UIButton(type: .system)
    private let toast = UILabel()
    private var dragStart: CGFloat = 0

    private let sourceID: String?
    private let backdrop = UIView()
    private weak var hiddenSource: UIView?
    private var didAppearAnimate = false
    private var isClosing = false
    private var chrome: [UIView] { [closeButton, counter] }

    init(urls: [URL], index: Int, sourceID: String?) {
        self.sourceID = sourceID
        self.urls = urls
        self.index = min(max(index, 0), urls.count - 1)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        backdrop.backgroundColor = .black
        backdrop.alpha = 0
        view.addSubview(backdrop)
        pager.alpha = 0
        pager.isPagingEnabled = true
        pager.showsHorizontalScrollIndicator = false
        pager.delegate = self
        view.addSubview(pager)
        for url in urls {
            // 原图没到之前先显示列表里已经缓存的小图。
            let placeholder = [720, 1080, 360].lazy
                .compactMap { ImageCache.shared.cachedImage(for: ImageLightbox.thumbnail(url, width: $0)) }.first
            let page = ZoomPage(url: url, placeholder: placeholder)
            page.onSingleTap = { [weak self] in self?.close() }
            page.onSave = { [weak self] image in self?.save(image) }
            page.onShare = { [weak self] image, rect in self?.share(image, from: rect) }
            pager.addSubview(page)
            pages.append(page)
        }

        counter.textColor = .white
        counter.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        view.addSubview(counter)

        func style(_ b: UIButton, _ symbol: String) {
            b.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)), for: .normal)
            b.tintColor = .white
            b.backgroundColor = UIColor.white.withAlphaComponent(0.16)
            b.layer.cornerRadius = 22
        }
        style(closeButton, "xmark")
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.accessibilityLabel = "关闭"
        view.addSubview(closeButton)
        toast.textColor = .white
        toast.font = .systemFont(ofSize: 15, weight: .semibold)
        toast.textAlignment = .center
        toast.backgroundColor = UIColor(white: 0.2, alpha: 0.92)
        toast.layer.cornerRadius = 18
        toast.layer.masksToBounds = true
        toast.alpha = 0
        view.addSubview(toast)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        view.addGestureRecognizer(pan)
        updateCounter()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let b = view.bounds
        backdrop.frame = b
        pager.frame = b
        pager.contentSize = CGSize(width: b.width * CGFloat(pages.count), height: b.height)
        for (i, page) in pages.enumerated() { page.frame = CGRect(x: b.width * CGFloat(i), y: 0, width: b.width, height: b.height) }
        if !didInitialScroll { didInitialScroll = true; pager.contentOffset = CGPoint(x: b.width * CGFloat(index), y: 0) }
        let inset = view.safeAreaInsets
        closeButton.frame = CGRect(x: 16, y: inset.top + 8, width: 44, height: 44)
        placeToast()
        counter.sizeToFit()
        counter.center = CGPoint(x: b.midX, y: inset.top + 30)
    }
    private var didInitialScroll = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didAppearAnimate else { return }
        didAppearAnimate = true
        animateIn()
    }

    // MARK: 转场

    private func flyer(_ image: UIImage, frame: CGRect, radius: CGFloat) -> UIImageView {
        let v = UIImageView(image: image)
        v.contentMode = .scaleAspectFill
        v.clipsToBounds = true
        v.frame = frame
        v.layer.cornerRadius = radius
        v.layer.cornerCurve = .continuous
        view.insertSubview(v, aboveSubview: pager)
        return v
    }

    private func hide(_ source: UIView?) {
        hiddenSource?.backgroundColor = .clear
        hiddenSource = source
        source?.backgroundColor = .secondarySystemBackground
    }

    private func fittedRect(_ size: CGSize, in bounds: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return bounds }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }

    private func animateIn() {
        chrome.forEach { $0.alpha = 0 }
        let finish = {
            self.pager.alpha = 1
            self.chrome.forEach { $0.alpha = 1 }
            self.backdrop.alpha = 1
        }
        guard !UIAccessibility.isReduceMotionEnabled, let source = ImageLightbox.anchor(sourceID, index),
              let image = pages[index].currentImage else {
            UIView.animate(withDuration: 0.25, animations: finish)
            return
        }
        let moving = flyer(image, frame: source.convert(source.bounds, to: view), radius: 8)
        hide(source)
        UIView.animate(withDuration: 0.38, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0) {
            moving.frame = self.fittedRect(image.size, in: self.view.bounds)
            moving.layer.cornerRadius = 0
            self.backdrop.alpha = 1
            self.chrome.forEach { $0.alpha = 1 }
        } completion: { _ in
            self.pager.alpha = 1
            moving.removeFromSuperview()
        }
    }

    private func updateCounter() {
        counter.text = urls.count > 1 ? "\(index + 1) / \(urls.count)" : ""
        counter.sizeToFit()
        counter.center = CGPoint(x: view.bounds.midX, y: view.safeAreaInsets.top + 30)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === pager, view.bounds.width > 0 else { return }
        let i = Int((scrollView.contentOffset.x / view.bounds.width).rounded())
        let clamped = min(max(i, 0), pages.count - 1)
        if clamped != index {
            index = clamped; updateCounter(); pages.forEach { $0.resetZoom() }
            if didAppearAnimate, !isClosing { hide(ImageLightbox.anchor(sourceID, index)) }
        }
    }

    @objc private func closeTapped() { close() }
    private func close() {
        guard !isClosing else { return }
        isClosing = true
        let page = pages[index]
        let done: (Bool) -> Void = { _ in
            self.hide(nil)
            self.dismiss(animated: false)
        }
        // 缩略图还在屏幕上就缩回原位，否则（翻到了没露出来的那张）淡出。
        guard !UIAccessibility.isReduceMotionEnabled, let source = ImageLightbox.anchor(sourceID, index),
              let image = page.currentImage else {
            UIView.animate(withDuration: 0.25, animations: { self.view.alpha = 0 }, completion: done)
            return
        }
        hide(source)
        let moving = flyer(image, frame: page.imageFrame(in: view), radius: 0)
        pager.alpha = 0
        UIView.animate(withDuration: 0.34, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0, animations: {
            moving.frame = source.convert(source.bounds, to: self.view)
            moving.layer.cornerRadius = 8
            self.backdrop.alpha = 0
            self.chrome.forEach { $0.alpha = 0 }
        }, completion: done)
    }

    private func share(_ image: UIImage, from rect: CGRect) {
        let sheet = UIActivityViewController(activityItems: [image], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = rect
        present(sheet, animated: true)
    }

    private func save(_ image: UIImage) {
        // 相册在自己的队列上执行这两个闭包：必须标 `@Sendable`，否则继承主线程隔离，一调用就崩。
        PHPhotoLibrary.shared().performChanges { @Sendable in
            PHAssetChangeRequest.creationRequestForAsset(from: image)
        } completionHandler: { @Sendable [weak self] ok, _ in
            Task { @MainActor in
                UINotificationFeedbackGenerator().notificationOccurred(ok ? .success : .error)
                let denied = PHPhotoLibrary.authorizationStatus(for: .addOnly) == .denied
                self?.showToast(ok ? "已保存到相册" : (denied ? "没有相册权限，请到「设置」里允许" : "保存失败"))
            }
        }
    }

    private func placeToast() {
        let size = toast.sizeThatFits(CGSize(width: view.bounds.width - 64, height: 36))
        toast.bounds = CGRect(x: 0, y: 0, width: size.width + 32, height: 36)
        toast.center = CGPoint(x: view.bounds.midX, y: view.bounds.height - view.safeAreaInsets.bottom - 48)
    }

    private func showToast(_ text: String) {
        toast.text = text
        placeToast()
        UIAccessibility.post(notification: .announcement, argument: text)
        toast.layer.removeAllAnimations()
        toast.alpha = 1
        UIView.animate(withDuration: 0.3, delay: 1.6, options: [], animations: { self.toast.alpha = 0 })
    }

    /// 下拉关闭：未放大时向下拖，背景渐淡，松手超过阈值就关。
    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        let page = pages[index]
        let t = g.translation(in: view)
        switch g.state {
        case .changed:
            let progress = min(1, max(0, t.y / 400))
            let scale = 1 - progress * 0.35
            page.transform = CGAffineTransform(translationX: t.x * 0.6, y: max(0, t.y)).scaledBy(x: scale, y: scale)
            backdrop.alpha = 1 - progress * 0.8
            chrome.forEach { $0.alpha = 1 - min(1, progress * 3) }
        case .ended, .cancelled:
            if t.y > 100 || g.velocity(in: view).y > 900 {
                close()
            } else {
                UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0) {
                    page.transform = .identity
                    self.backdrop.alpha = 1
                    self.chrome.forEach { $0.alpha = 1 }
                }
            }
        default: break
        }
    }
}

extension LightboxController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let v = pan.velocity(in: view)
        return v.y > abs(v.x) * 1.4 && pages[index].isAtMinimumZoom
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }
}

/// 一张可缩放的图：双指缩放、双击在"适应 / 2.5 倍"之间切换，单击回调关闭。
private final class ZoomPage: UIView, UIScrollViewDelegate, @preconcurrency UIEditMenuInteractionDelegate {
    private let scroll = UIScrollView()
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let retryButton = UIButton(type: .system)
    private let url: URL
    var onSingleTap: () -> Void = {}
    var onSave: (UIImage) -> Void = { _ in }
    var onShare: (UIImage, CGRect) -> Void = { _, _ in }
    /// 原图到手之前只有列表小图，这时不提供保存。
    private var hasOriginal = false
    private lazy var editMenu = UIEditMenuInteraction(delegate: self)
    var currentImage: UIImage? { imageView.image }
    var isAtMinimumZoom: Bool { scroll.zoomScale <= scroll.minimumZoomScale + 0.01 }

    /// 图片实际显示的矩形（考虑缩放和下拉时的位移）。
    func imageFrame(in target: UIView) -> CGRect {
        guard let size = imageView.image?.size, size.width > 0, size.height > 0 else { return convert(bounds, to: target) }
        let box = imageView.bounds
        let k = min(box.width / size.width, box.height / size.height)
        let w = size.width * k, h = size.height * k
        return imageView.convert(CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h), to: target)
    }

    init(url: URL, placeholder: UIImage?) {
        self.url = url
        super.init(frame: .zero)
        imageView.image = placeholder
        scroll.delegate = self
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 4
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        addSubview(scroll)
        imageView.contentMode = .scaleAspectFit
        scroll.addSubview(imageView)
        spinner.color = .white
        addSubview(spinner)
        spinner.startAnimating()

        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
        double.numberOfTapsRequired = 2
        addGestureRecognizer(double)
        let single = UITapGestureRecognizer(target: self, action: #selector(singleTap))
        single.require(toFail: double)
        addGestureRecognizer(single)
        addInteraction(editMenu)
        addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(longPress(_:))))

        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "arrow.clockwise")
        config.title = "加载失败，点按重试"
        config.imagePadding = 8
        config.baseForegroundColor = .white
        retryButton.configuration = config
        retryButton.isHidden = true
        retryButton.addTarget(self, action: #selector(retry), for: .touchUpInside)
        addSubview(retryButton)
        load()
    }

    @objc private func retry() { load() }

    private func load() {
        retryButton.isHidden = true
        spinner.startAnimating()
        Task { [weak self] in
            guard let self else { return }
            let image = await ImageCache.shared.load(self.url)
            self.spinner.stopAnimating()
            if let image {
                self.imageView.image = image
                self.hasOriginal = true
                self.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "保存图片") { [weak self] _ in
                    self?.onSave(image)
                    return true
                }]
            }
            self.retryButton.isHidden = self.imageView.image != nil
            if image == nil, ImageCache.shared.isGone(self.url) {
                // 原图已删除：重试没有意义，只说明情况。
                self.retryButton.configuration?.title = "图片已失效"
                self.retryButton.configuration?.image = UIImage(systemName: "photo")
                self.retryButton.isUserInteractionEnabled = false
            }
            self.setNeedsLayout()
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
        retryButton.sizeToFit()
        retryButton.center = CGPoint(x: bounds.midX, y: bounds.midY)
        guard scroll.zoomScale == 1 else { return }
        imageView.frame = bounds
        scroll.contentSize = bounds.size
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        // 缩放时让图片保持居中。
        let offsetX = max((scrollView.bounds.width - scrollView.contentSize.width) / 2, 0)
        let offsetY = max((scrollView.bounds.height - scrollView.contentSize.height) / 2, 0)
        imageView.center = CGPoint(x: scrollView.contentSize.width / 2 + offsetX, y: scrollView.contentSize.height / 2 + offsetY)
    }

    func resetZoom() { scroll.setZoomScale(1, animated: false) }

    @objc private func singleTap() { onSingleTap() }

    @objc private func longPress(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, hasOriginal else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        editMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: g.location(in: self)))
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let image = imageView.image, let window else { return nil }
        let anchor = CGRect(origin: convert(configuration.sourcePoint, to: window), size: CGSize(width: 1, height: 1))
        return UIMenu(children: [
            UIAction(title: "保存图片") { [weak self] _ in self?.onSave(image) },
            UIAction(title: "分享…") { [weak self] _ in self?.onShare(image, anchor) }
        ])
    }

    @objc private func doubleTap(_ g: UITapGestureRecognizer) {
        if scroll.zoomScale > 1.01 {
            scroll.setZoomScale(1, animated: true)
        } else {
            let point = g.location(in: imageView)
            let scale: CGFloat = 2.5
            let size = CGSize(width: scroll.bounds.width / scale, height: scroll.bounds.height / scale)
            scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }
}
