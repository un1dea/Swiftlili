import AppKit

/// 榜单版式：每个格子的位置由当前宽度直接算出来。
///
/// 不用 `NSCollectionViewCompositionalLayout`：列表在拿到尺寸之前就会装数据，宽度为 0 时它的排版器会一直算不完。
final class ChartLayout: NSCollectionViewLayout {
    var style = ChartStyle.trend { didSet { if style != oldValue { invalidateLayout() } } }

    private var frames: [[CGRect]] = []
    private var preparedWidth: CGFloat = -1
    private var contentHeight: CGFloat = 0

    private var currentWidth: CGFloat {
        collectionView?.enclosingScrollView?.contentView.bounds.width ?? collectionView?.bounds.width ?? 0
    }

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        preparedWidth = currentWidth
        let margin = ChartMetrics.margin, gap = ChartMetrics.gap
        let width = max(preparedWidth - margin * 2, 1)
        // 固定页头的高度由滚动视图的内边距让开，这里不用再算。
        var y: CGFloat = style == .feature ? VideoGridMetrics.topInset : 8
        frames = []
        for section in 0..<collectionView.numberOfSections {
            let count = collectionView.numberOfItems(inSection: section)
            if section == 0, style == .podium {
                // 第一名占三分之二宽，第二、三名上下叠在右边。
                let height = ChartMetrics.podiumHeight(width)
                let first = (width * 0.66).rounded()
                let small = (height - gap) / 2
                let slots = [CGRect(x: margin, y: y, width: first, height: height),
                             CGRect(x: margin + first + gap, y: y, width: width - first - gap, height: small),
                             CGRect(x: margin + first + gap, y: y + small + gap, width: width - first - gap, height: small)]
                frames.append(Array(slots.prefix(count)))
                y += height + 12
            } else if section == 0, style == .music {
                frames.append(count > 0 ? [CGRect(x: margin, y: y, width: width, height: ChartMetrics.bannerHeight)] : [])
                y += ChartMetrics.bannerHeight + 12
            } else {
                let columns: Int, rowGap: CGFloat
                switch style {
                case .feature: columns = ChartMetrics.featureColumns(width); rowGap = VideoGridMetrics.lineSpacing
                case .quote: columns = ChartMetrics.quoteColumns(width); rowGap = 12
                default: columns = ChartMetrics.rowColumns(width); rowGap = 2
                }
                let itemWidth = max(floor((width - gap * CGFloat(columns - 1)) / CGFloat(columns)), 1)
                let height = switch style {
                case .feature: ChartMetrics.featureHeight(itemWidth: itemWidth)
                case .quote: ChartMetrics.quoteHeight
                default: ChartMetrics.rowHeight
                }
                frames.append((0..<count).map { index in
                    CGRect(x: margin + CGFloat(index % columns) * (itemWidth + gap),
                           y: y + CGFloat(index / columns) * (height + rowGap), width: itemWidth, height: height)
                })
                let rows = (count + columns - 1) / columns
                if rows > 0 { y += CGFloat(rows) * (height + rowGap) - rowGap }
            }
        }
        contentHeight = y + 28
    }

    override var collectionViewContentSize: NSSize { NSSize(width: max(preparedWidth, 0), height: contentHeight) }

    private func attributes(_ item: Int, _ section: Int) -> NSCollectionViewLayoutAttributes {
        let a = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: item, section: section))
        a.frame = frames[section][item]
        return a
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        var result: [NSCollectionViewLayoutAttributes] = []
        for (section, items) in frames.enumerated() {
            for (item, frame) in items.enumerated() where frame.intersects(rect) { result.append(attributes(item, section)) }
        }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard indexPath.section < frames.count, indexPath.item < frames[indexPath.section].count else { return nil }
        return attributes(indexPath.item, indexPath.section)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        abs(newBounds.width - preparedWidth) > 0.5
    }

    func invalidateIfWidthChanged() {
        if abs(currentWidth - preparedWidth) > 0.5 { invalidateLayout() }
    }
}
