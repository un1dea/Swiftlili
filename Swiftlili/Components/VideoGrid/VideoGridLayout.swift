import AppKit

enum VideoGridMetrics {
    static let minItemWidth: CGFloat = 250
    static let spacing: CGFloat = 16
    static let lineSpacing: CGFloat = 14
    static let horizontalInset: CGFloat = 24
    static let bottomInset: CGFloat = 28
    static let topInset: CGFloat = 12
    static let thumbnailRadius: CGFloat = 10
    /// 封面下面的文字区：间距 + 两行标题 + 两行副信息。
    static let textBlockHeight: CGFloat = 82
}

/// 列数只取决于宽度，卡片宽度把整行铺满：窗口或侧栏动画期间卡片只是被拉伸，
/// 过了列数门槛才重新分列，不会出现右侧留一大块空白，也不会让文字在两种宽度间来回重排。
final class VideoGridLayout: NSCollectionViewFlowLayout {
    override func prepare() {
        if let collectionView {
            let available = collectionView.bounds.width - VideoGridMetrics.horizontalInset * 2
            let spacing = VideoGridMetrics.spacing
            let columns = max(1, Int(((available + spacing) / (VideoGridMetrics.minItemWidth + spacing)).rounded(.down)))
            let width = floor((available - spacing * CGFloat(columns - 1)) / CGFloat(columns))
            let size = NSSize(width: max(width, 1),
                              height: ceil(width * 9 / 16) + VideoGridMetrics.textBlockHeight)
            if itemSize != size { itemSize = size }
            minimumInteritemSpacing = spacing
            minimumLineSpacing = VideoGridMetrics.lineSpacing
            sectionInset = NSEdgeInsets(top: VideoGridMetrics.topInset, left: VideoGridMetrics.horizontalInset,
                                        bottom: VideoGridMetrics.bottomInset, right: VideoGridMetrics.horizontalInset)
        }
        super.prepare()
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        newBounds.width != collectionView?.bounds.width
    }
}
