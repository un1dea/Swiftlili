import SwiftUI
import UIKit

/// 图片大图预览：全屏黑底，左右翻页，双指缩放 / 双击放大，下拉或点一下关闭，右下角分享 / 存图。
/// 评论配图、动态图片共用。用 UIKit 呈现（评论列表在 `UIHostingController` 里，SwiftUI 的 `fullScreenCover` 够不到外层）。
@MainActor
enum ImageLightbox {
    static func present(urls: [URL], index: Int) {
        guard !urls.isEmpty, let top = topViewController() else { return }
        let vc = LightboxController(urls: urls, index: index)
        vc.modalPresentationStyle = .overFullScreen
        vc.modalTransitionStyle = .crossDissolve
        top.present(vc, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        var top = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}

private final class LightboxController: UIViewController, UIScrollViewDelegate {
    private let urls: [URL]
    private var index: Int
    private let pager = UIScrollView()
    private var pages: [ZoomPage] = []
    private let counter = UILabel()
    private let closeButton = UIButton(type: .system)
    private let shareButton = UIButton(type: .system)
    private var dragStart: CGFloat = 0

    init(urls: [URL], index: Int) {
        self.urls = urls
        self.index = min(max(index, 0), urls.count - 1)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        pager.isPagingEnabled = true
        pager.showsHorizontalScrollIndicator = false
        pager.delegate = self
        view.addSubview(pager)
        for url in urls {
            let page = ZoomPage(url: url)
            page.onSingleTap = { [weak self] in self?.close() }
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
        style(shareButton, "square.and.arrow.up")
        shareButton.addTarget(self, action: #selector(shareTapped), for: .touchUpInside)
        shareButton.accessibilityLabel = "分享图片"
        view.addSubview(closeButton)
        view.addSubview(shareButton)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        view.addGestureRecognizer(pan)
        updateCounter()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let b = view.bounds
        pager.frame = b
        pager.contentSize = CGSize(width: b.width * CGFloat(pages.count), height: b.height)
        for (i, page) in pages.enumerated() { page.frame = CGRect(x: b.width * CGFloat(i), y: 0, width: b.width, height: b.height) }
        if !didInitialScroll { didInitialScroll = true; pager.contentOffset = CGPoint(x: b.width * CGFloat(index), y: 0) }
        let inset = view.safeAreaInsets
        closeButton.frame = CGRect(x: 16, y: inset.top + 8, width: 44, height: 44)
        shareButton.frame = CGRect(x: b.width - 60, y: b.height - inset.bottom - 60, width: 44, height: 44)
        counter.sizeToFit()
        counter.center = CGPoint(x: b.midX, y: inset.top + 30)
    }
    private var didInitialScroll = false

    private func updateCounter() {
        counter.text = urls.count > 1 ? "\(index + 1) / \(urls.count)" : ""
        counter.sizeToFit()
        counter.center = CGPoint(x: view.bounds.midX, y: view.safeAreaInsets.top + 30)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === pager, view.bounds.width > 0 else { return }
        let i = Int((scrollView.contentOffset.x / view.bounds.width).rounded())
        let clamped = min(max(i, 0), pages.count - 1)
        if clamped != index { index = clamped; updateCounter(); pages.forEach { $0.resetZoom() } }
    }

    @objc private func closeTapped() { close() }
    private func close() { dismiss(animated: true) }

    @objc private func shareTapped() {
        guard let image = pages[index].currentImage else { return }
        let sheet = UIActivityViewController(activityItems: [image], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = shareButton
        present(sheet, animated: true)
    }

    /// 下拉关闭：未放大时向下拖，背景渐淡，松手超过阈值就关。
    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        let page = pages[index]
        let t = g.translation(in: view)
        switch g.state {
        case .changed:
            let progress = min(1, max(0, t.y / 400))
            page.transform = CGAffineTransform(translationX: t.x * 0.4, y: max(0, t.y))
            view.backgroundColor = UIColor.black.withAlphaComponent(1 - progress * 0.7)
        case .ended, .cancelled:
            if t.y > 120 || g.velocity(in: view).y > 900 {
                dismiss(animated: true)
            } else {
                UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0) {
                    page.transform = .identity
                    self.view.backgroundColor = .black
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
private final class ZoomPage: UIView, UIScrollViewDelegate {
    private let scroll = UIScrollView()
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let retryButton = UIButton(type: .system)
    private let url: URL
    var onSingleTap: () -> Void = {}
    var currentImage: UIImage? { imageView.image }
    var isAtMinimumZoom: Bool { scroll.zoomScale <= scroll.minimumZoomScale + 0.01 }

    init(url: URL) {
        self.url = url
        super.init(frame: .zero)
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
            self.imageView.image = image
            self.retryButton.isHidden = image != nil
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
