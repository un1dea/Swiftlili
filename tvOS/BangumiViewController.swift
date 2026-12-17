import Combine
import UIKit
import SwiftliliKit

/// 番剧首页：几条横向货架，最后是进「全部番剧」索引的入口。
/// HIG › Collections / Layout › tvOS：横向滚动的货架，卡片间距 40，货架之间留出焦点放大的空间。
@MainActor
final class BangumiViewController: UIViewController, UICollectionViewDelegate {
    private enum Shelf: Int, CaseIterable {
        case rank, today, hot, score, recent, all
        var title: String {
            switch self {
            case .rank: "热门排行"
            case .today: "今日更新"
            case .hot: "追番最多"
            case .score: "高分佳作"
            case .recent: "最近更新"
            case .all: ""
            }
        }
    }
    private struct Item: Hashable { let shelf: Int; let id: Int64 }

    private let model = BangumiViewModel()
    private var cards: [Item: BangumiCard] = [:]
    private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: Self.layout())
    private var dataSource: UICollectionViewDiffableDataSource<Int, Item>!
    private let status = StatusView()
    private var loading: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        collection.frame = view.bounds
        collection.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collection.delegate = self
        collection.remembersLastFocusedIndexPath = true
        view.addSubview(collection)
        setContentScrollView(collection)

        let poster = UICollectionView.CellRegistration<PosterCell, Item> { [weak self] cell, _, item in
            if let card = self?.cards[item] { cell.configure(card, showsRank: item.shelf == Shelf.rank.rawValue) }
        }
        let more = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { cell, _, _ in
            var content = cell.defaultContentConfiguration()
            content.text = "浏览全部番剧"
            content.textProperties.alignment = .center
            cell.contentConfiguration = content
        }
        let header = UICollectionView.SupplementaryRegistration<ShelfHeader>(elementKind: UICollectionView.elementKindSectionHeader) { [weak self] view, _, index in
            guard let section = self?.dataSource.sectionIdentifier(for: index.section) else { return }
            view.label.text = Shelf(rawValue: section)?.title
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collection) { view, index, item in
            item.shelf == Shelf.all.rawValue
                ? view.dequeueConfiguredReusableCell(using: more, for: index, item: item)
                : view.dequeueConfiguredReusableCell(using: poster, for: index, item: item)
        }
        dataSource.supplementaryViewProvider = { view, _, index in
            view.dequeueConfiguredReusableSupplementary(using: header, for: index)
        }
        status.install(in: view) { [weak self] in self?.load() }
        load()
    }

    private func load() {
        guard loading == nil else { return }
        status.show("正在加载…")
        loading = Task {
            async let discover: Void = model.loadDiscover()
            async let timeline: Void = model.loadTimeline()
            _ = await (discover, timeline)
            loading = nil
            render()
        }
    }

    private func render() {
        let today = (model.days.first(where: \.isToday)?.episodes ?? []).map {
            BangumiCard(seasonID: $0.seasonID, title: $0.title, cover: $0.cover, horizontalCover: nil,
                        subtitle: [$0.pubTime, $0.pubIndex].filter { !$0.isEmpty }.joined(separator: " · "),
                        badge: "", score: "", follow: "", rank: nil)
        }
        let shelves: [(Shelf, [BangumiCard])] = [
            (.rank, model.rank), (.today, today), (.hot, model.hotShelf), (.score, model.scoreShelf), (.recent, model.recentShelf),
        ]
        var snapshot = NSDiffableDataSourceSnapshot<Int, Item>()
        cards = [:]
        for (shelf, list) in shelves where !list.isEmpty {
            snapshot.appendSections([shelf.rawValue])
            var items: [Item] = []
            for card in list.prefix(30) {
                let item = Item(shelf: shelf.rawValue, id: card.seasonID)
                if cards[item] == nil { cards[item] = card; items.append(item) }
            }
            snapshot.appendItems(items)
        }
        if cards.isEmpty {
            status.show(model.discoverError ?? "暂时没有内容", canRetry: true)
        } else {
            status.show(nil)
            snapshot.appendSections([Shelf.all.rawValue])
            snapshot.appendItems([Item(shelf: Shelf.all.rawValue, id: 0)])
        }
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        if item.shelf == Shelf.all.rawValue {
            present(BangumiIndexViewController(), animated: true)
        } else {
            present(BangumiDetailViewController(seasonID: item.id), animated: true)
        }
    }

    private static func layout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { index, _ in
            // 「全部番剧」总是最后一个分区；它前面的货架数量不固定，按高度区分不出来，交给数据源决定单元格类型即可。
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .fractionalHeight(1)))
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .absolute(260), heightDimension: .absolute(PosterCell.height(width: 260))), subitems: [item])
            let section = NSCollectionLayoutSection(group: group)
            section.orthogonalScrollingBehavior = .continuous
            section.interGroupSpacing = 40
            section.contentInsets = .init(top: 30, leading: 0, bottom: 50, trailing: 0)
            section.boundarySupplementaryItems = [.init(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(46)),
                elementKind: UICollectionView.elementKindSectionHeader, alignment: .top)]
            return section
        }
    }
}

/// 「全部番剧」：上面一排排序 / 筛选菜单按钮，下面六列海报。
@MainActor
final class BangumiIndexViewController: UIViewController, UICollectionViewDelegate {
    private let model = BangumiViewModel()
    private var cards: [Int64: BangumiCard] = [:]
    private let bar = UIStackView()
    private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: Self.layout())
    private var dataSource: UICollectionViewDiffableDataSource<Int, Int64>!
    private let status = StatusView()
    private var subscriptions = Set<AnyCancellable>()

    init() {
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        bar.spacing = 30
        let scroll = UIScrollView()
        scroll.clipsToBounds = false
        for view in [scroll, collection] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            self.view.addSubview(view)
        }
        bar.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(bar)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safe.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 90),
            bar.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 10),
            bar.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -10),
            bar.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 70),
            collection.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10),
            collection.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            collection.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        collection.delegate = self
        collection.remembersLastFocusedIndexPath = true

        let poster = UICollectionView.CellRegistration<PosterCell, Int64> { [weak self] cell, _, id in
            if let card = self?.cards[id] { cell.configure(card) }
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collection) { view, index, id in
            view.dequeueConfiguredReusableCell(using: poster, for: index, item: id)
        }
        status.install(in: view) { [weak self] in
            guard let self else { return }
            Task { await self.model.loadMoreIndex() }
        }

        // @Published 在赋值前发出，推到下一轮再读最新状态。
        model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.render() }.store(in: &subscriptions)
        rebuildBar()
        Task {
            await model.loadCondition()
            rebuildBar()
            await model.loadMoreIndex()
        }
    }

    private func render() {
        cards = Dictionary(model.indexCards.map { ($0.seasonID, $0) }, uniquingKeysWith: { a, _ in a })
        var snapshot = NSDiffableDataSourceSnapshot<Int, Int64>()
        snapshot.appendSections([0])
        snapshot.appendItems(model.indexCards.map(\.seasonID))
        dataSource.apply(snapshot, animatingDifferences: false)
        if !model.indexCards.isEmpty {
            status.show(nil)
        } else if let error = model.indexError {
            status.show(error, canRetry: true)
        } else {
            status.show(model.isLoadingIndex || model.hasMoreIndex ? "正在加载…" : "没有符合条件的番剧")
        }
    }

    private func rebuildBar() {
        guard let condition = model.condition else { return }
        if bar.arrangedSubviews.isEmpty {
            for _ in 0...condition.filters.count {
                let button = UIButton(type: .system)
                button.showsMenuAsPrimaryAction = true
                bar.addArrangedSubview(button)
            }
        }
        let buttons = bar.arrangedSubviews.compactMap { $0 as? UIButton }
        guard buttons.count == condition.filters.count + 1 else { return }

        // 按钮只改标题和菜单、不重建，焦点才能留在原处。
        let orderName = condition.orders.first { $0.field == model.order }?.name ?? "排序"
        buttons[0].setTitle(orderName, for: .normal)
        buttons[0].menu = UIMenu(title: "排序", children: condition.orders.map { order in
            UIAction(title: order.name, state: order.field == model.order ? .on : .off) { [weak self] _ in
                self?.model.order = order.field
                self?.rebuildBar()
            }
        })
        for (button, filter) in zip(buttons.dropFirst(), condition.filters) {
            let current = model.selectedFilters[filter.field] ?? "-1"
            let name = filter.values.first { $0.keyword == current }?.name
            button.setTitle(current == "-1" ? filter.name : name ?? filter.name, for: .normal)
            // 番剧分区没有国创，服务端会忽略「国产」这个条件，列出来只会让人以为筛选坏了。
            let values = filter.values.filter { !(filter.field == "area" && $0.keyword == "1,6,7") }
            button.menu = UIMenu(title: filter.name, children: values.map { value in
                UIAction(title: value.name, state: value.keyword == current ? .on : .off) { [weak self] _ in
                    self?.model.setFilter(filter.field, keyword: value.keyword)
                    self?.rebuildBar()
                }
            })
        }
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if indexPath.item >= model.indexCards.count - 12, model.indexError == nil { Task { await model.loadMoreIndex() } }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if let id = dataSource.itemIdentifier(for: indexPath) {
            present(BangumiDetailViewController(seasonID: id), animated: true)
        }
    }

    private static func layout() -> UICollectionViewLayout { PosterGrid.layout() }
}

/// 六列海报网格（索引页和番剧搜索结果共用）。
@MainActor
enum PosterGrid {
    static func layout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { _, environment in
            let width = (environment.container.effectiveContentSize.width - 5 * 40) / 6
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1 / 6), heightDimension: .fractionalHeight(1)))
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(PosterCell.height(width: width))),
                repeatingSubitem: item, count: 6)
            group.interItemSpacing = .fixed(40)
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = 60
            section.contentInsets = .init(top: 30, leading: 0, bottom: 60, trailing: 0)
            return section
        }
    }
}

final class ShelfHeader: UICollectionReusableView {
    let label = UILabel()
    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .preferredFont(forTextStyle: .headline)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.topAnchor.constraint(equalTo: topAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// 居中的加载 / 空 / 出错提示，带可选的重试按钮。
@MainActor
final class StatusView: UIStackView {
    private let label = UILabel()
    private let retry = UIButton(type: .system)
    private var onRetry: () -> Void = {}

    func install(in view: UIView, onRetry: @escaping () -> Void) {
        self.onRetry = onRetry
        label.font = .preferredFont(forTextStyle: .headline)
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.numberOfLines = 0
        retry.setTitle("重试", for: .normal)
        retry.addAction(UIAction { [weak self] _ in self?.onRetry() }, for: .primaryActionTriggered)
        addArrangedSubview(label)
        addArrangedSubview(retry)
        axis = .vertical; alignment = .center; spacing = 30
        translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(self)
        NSLayoutConstraint.activate([
            centerXAnchor.constraint(equalTo: view.centerXAnchor),
            centerYAnchor.constraint(equalTo: view.centerYAnchor),
            widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.7),
        ])
        show(nil)
    }

    func show(_ text: String?, canRetry: Bool = false) {
        label.text = text
        isHidden = text == nil
        retry.isHidden = !canRetry
    }
}
