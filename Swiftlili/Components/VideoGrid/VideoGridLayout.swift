import AppKit
import SwiftliliKit

enum VideoRowMetrics {
    static let height: CGFloat = 88
    static let gap: CGFloat = 2
    static let inset: CGFloat = 8
    static let topInset: CGFloat = 4
    static let coverWidth: CGFloat = 128
}

enum VideoGridMetrics {
    static let minItemWidth: CGFloat = 250
    static let spacing: CGFloat = 16
    static let lineSpacing: CGFloat = 14
    static let horizontalInset: CGFloat = 24
    static let bottomInset: CGFloat = 28
    static let topInset: CGFloat = 12
    static let thumbnailRadius: CGFloat = 10
    /// 封面下面的文字区：间距 + 两行标题 + 两行副信息。
    static let textBlockHeight: CGFloat = 66
}

/// 自适应网格：列数由宽度决定，卡片宽度把整行铺满，间距恒定。
///
/// 不用 `NSCollectionViewFlowLayout`：它把 `itemSize` 缓存在内部，在 `prepare()` 里改 `itemSize`
/// 之后，窗口 / 侧栏动画中实际渲染的仍可能是旧宽度的卡片（日志里算出 3 列，画出来是旧的 2 列，
/// 卡片之间一大片空白）。这里每个卡片的位置都由当前宽度直接算出来，没有任何中间缓存。
final class VideoGridLayout: NSCollectionViewLayout {
    private var preparedWidth: CGFloat = -1
    private var columns = 1
    private var itemWidth: CGFloat = 1
    private var itemHeight: CGFloat = 1
    private var contentHeight: CGFloat = 0
    private var itemCount = 0
    /// 网格上方的页头区域高度（页面自己的控件：搜索框、分区切换、UP 主资料等），跟网格一起滚动。
    /// 单列行模式（相关推荐）：每行固定高度，整行宽度。
    var rowMode = false { didSet { if rowMode != oldValue { invalidateLayout() } } }
    var headerHeight: CGFloat = 0 { didSet { if headerHeight != oldValue { invalidateLayout() } } }

    /// 以外层 clip view 的宽度为准：集合视图自己的 bounds 在窗口 / 侧栏动画里总是慢一步。
    private var currentWidth: CGFloat {
        collectionView?.enclosingScrollView?.contentView.bounds.width ?? collectionView?.bounds.width ?? 0
    }

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        let width = currentWidth
        preparedWidth = width
        itemCount = collectionView.numberOfSections > 0 ? collectionView.numberOfItems(inSection: 0) : 0

        if rowMode {
            columns = 1
            itemWidth = max(width - VideoRowMetrics.inset * 2, 1)
            itemHeight = VideoRowMetrics.height
        } else {
            let available = max(width - VideoGridMetrics.horizontalInset * 2, 1)
            let gap = VideoGridMetrics.spacing
            columns = max(1, Int(((available + gap) / (VideoGridMetrics.minItemWidth + gap)).rounded(.down)))
            itemWidth = max(floor((available - gap * CGFloat(columns - 1)) / CGFloat(columns)), 1)
            itemHeight = ceil(itemWidth * 9 / 16) + VideoGridMetrics.textBlockHeight
        }

        let rows = (itemCount + columns - 1) / columns
        contentHeight = headerHeight + topInset + bottomInset
            + (rows > 0 ? CGFloat(rows) * itemHeight + CGFloat(rows - 1) * lineGap : 0)
    }

    override var collectionViewContentSize: NSSize {
        NSSize(width: preparedWidth, height: contentHeight)
    }

    private var leftInset: CGFloat { rowMode ? VideoRowMetrics.inset : VideoGridMetrics.horizontalInset }
    private var topInset: CGFloat { rowMode ? VideoRowMetrics.topInset : VideoGridMetrics.topInset }
    private var bottomInset: CGFloat { rowMode ? VideoRowMetrics.inset : VideoGridMetrics.bottomInset }
    private var lineGap: CGFloat { rowMode ? VideoRowMetrics.gap : VideoGridMetrics.lineSpacing }

    private func frame(forItem index: Int) -> CGRect {
        let row = index / columns, column = index % columns
        return CGRect(
            x: leftInset + CGFloat(column) * (itemWidth + VideoGridMetrics.spacing),
            y: headerHeight + topInset + CGFloat(row) * (itemHeight + lineGap),
            width: itemWidth, height: itemHeight)
    }

    private func attributes(forItem index: Int) -> NSCollectionViewLayoutAttributes {
        let a = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: index, section: 0))
        a.frame = frame(forItem: index)
        return a
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        guard itemCount > 0 else { return [] }
        let stride = itemHeight + lineGap
        let origin = headerHeight + topInset
        let firstRow = max(0, Int(floor((rect.minY - origin) / stride)))
        let lastRow = Int(floor((rect.maxY - origin) / stride))
        guard lastRow >= firstRow else { return [] }
        let first = firstRow * columns
        let last = min(itemCount - 1, (lastRow + 1) * columns - 1)
        guard first <= last else { return [] }
        return (first...last).map(attributes(forItem:))
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard indexPath.item < itemCount else { return nil }
        return attributes(forItem: indexPath.item)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        abs(newBounds.width - preparedWidth) > 0.5
    }

    /// 宽度与上次排版不一致就让布局失效（由滚动视图的尺寸变化通知调用）。
    func invalidateIfWidthChanged() {
        if abs(currentWidth - preparedWidth) > 0.5 { invalidateLayout() }
    }
}
