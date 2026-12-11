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
    /// 上一次排版用的宽度。
    ///
    /// 判断"要不要重排"必须和它比，不能和 `collectionView.bounds.width` 比：
    /// 系统问"这次 bounds 变化要不要失效布局"时，集合视图的 bounds 往往已经是新宽度了，
    /// 两边相等 → 返回 false → 布局沿用旧的卡片宽度（侧栏收起后窗口变宽，却还是旧的 3 列、
    /// 旧的卡片宽，只好把卡片之间的间距撑得很大）。
    private var preparedWidth: CGFloat = -1

    override func prepare() {
        if let collectionView {
            // 以外层 clip view 的宽度为准：集合视图自己的 bounds 在窗口 / 侧栏动画里总是慢一步。
            let boundsWidth = currentWidth
            preparedWidth = boundsWidth
            let available = boundsWidth - VideoGridMetrics.horizontalInset * 2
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

    private var currentWidth: CGFloat {
        collectionView?.enclosingScrollView?.contentView.bounds.width ?? collectionView?.bounds.width ?? 0
    }

    /// 宽度与上次排版不一致就让布局失效（由滚动视图的尺寸变化通知调用）。
    func invalidateIfWidthChanged() {
        if abs(currentWidth - preparedWidth) > 0.5 { invalidateLayout() }
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        newBounds.width != preparedWidth
    }
}
