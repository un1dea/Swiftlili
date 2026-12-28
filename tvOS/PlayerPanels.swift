import AVKit
import UIKit
import SwiftliliKit

/// 播放器面板进入标签内容时不按位置找，而是逐层问「默认焦点在哪」；不指定就会取第一张露出来的卡片。
private final class EntryView: UIView {
    weak var entry: UIView?
    override var preferredFocusEnvironments: [UIFocusEnvironment] { entry.map { [$0] } ?? super.preferredFocusEnvironments }
}

private final class EntryCollectionView: UICollectionView {
    /// 从外面进来时要停的那一项；nil 用系统默认。
    var entryIndex: IndexPath?
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        guard let entryIndex else { return super.preferredFocusEnvironments }
        // 焦点已经在列表里时保持不动。
        guard let cell = visibleCells.first(where: \.isFocused) ?? cellForItem(at: entryIndex) else { return super.preferredFocusEnvironments }
        return [cell]
    }
}

/// 下滑出现的「相关推荐」内容标签（HIG › Playing video：补充信息和推荐放在自定义内容标签页里）。
@MainActor
final class RelatedViewController: UIViewController, UICollectionViewDelegate {
    var onSelect: (Video) -> Void = { _ in }
    private var videos: [String: Video] = [:]
    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
    private let collection: EntryCollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = CGSize(width: 360, height: VideoCell.height(width: 360))
        layout.minimumLineSpacing = 40
        layout.sectionInset = UIEdgeInsets(top: 24, left: 0, bottom: 24, right: 0)
        return EntryCollectionView(frame: .zero, collectionViewLayout: layout)
    }()

    /// 选集时打开面板要停在正在看的这一集。
    private var currentIndex: IndexPath?
    private var currentID: String?

    init(title: String) {
        super.init(nibName: nil, bundle: nil)
        self.title = title
        preferredContentSize = CGSize(width: 0, height: VideoCell.height(width: 360) + 48)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = EntryView()
        root.entry = collection
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // 面板背景随画面深浅变，动态文字色会在浅色外观下变成深色字，看不清；固定深色外观。
        overrideUserInterfaceStyle = .dark
        collection.frame = view.bounds
        collection.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collection.delegate = self
        collection.clipsToBounds = false
        collection.remembersLastFocusedIndexPath = true
        view.addSubview(collection)
        let cell = UICollectionView.CellRegistration<VideoCell, String> { [weak self] cell, _, id in
            if let self, let video = videos[id] { cell.configure(video, isCurrent: id == currentID) }
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collection) { view, index, id in
            view.dequeueConfiguredReusableCell(using: cell, for: index, item: id)
        }
    }

    func show(_ list: [Video], current: String? = nil) {
        loadViewIfNeeded()
        currentID = current
        var order: [String] = []
        videos = [:]
        for video in list where videos[video.id] == nil { videos[video.id] = video; order.append(video.id) }
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(order)
        let shown = Set(dataSource.snapshot().itemIdentifiers)
        snapshot.reconfigureItems(order.filter(shown.contains))
        dataSource.apply(snapshot, animatingDifferences: false)
        currentIndex = current.flatMap { order.firstIndex(of: $0) }.map { IndexPath(item: $0, section: 0) }
        collection.entryIndex = currentIndex
        // 有当前集时由 `EntryView` / `EntryCollectionView` 指定从哪进来，不记上次停留的位置。
        collection.remembersLastFocusedIndexPath = currentIndex == nil
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if collection.bounds.width > 0, !collection.visibleCells.contains(where: \.isFocused) { aimAtCurrent() }
    }

    // MARK: 选集的焦点：每次从外面进来都落在正在看的这一集

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [collection] }

    /// 滚回当前集：卡片在屏幕上才存在，才能被指定为焦点，所以不做滚动动画。
    private func aimAtCurrent() {
        guard let currentIndex else { return }
        collection.scrollToItem(at: currentIndex, at: .left, animated: false)
        collection.layoutIfNeeded()
    }

    func collectionView(_ collectionView: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                        with coordinator: UIFocusAnimationCoordinator) {
        if context.nextFocusedIndexPath == nil { aimAtCurrent() }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if let id = dataSource.itemIdentifier(for: indexPath), let video = videos[id] { onSelect(video) }
    }
}

/// 快播完时的「即将播放」：画面缩到一旁，右侧给出下一个视频；不操作就自动接着播，按返回取消。
final class NextUpViewController: AVContentProposalViewController {
    override var preferredPlayerViewFrame: CGRect { CGRect(x: 80, y: 270, width: 960, height: 540) }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [play] }

    private let play = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        let image = UIImageView(image: contentProposal?.previewImage)
        image.contentMode = .scaleAspectFill
        image.clipsToBounds = true
        image.layer.cornerRadius = 12
        image.isHidden = contentProposal?.previewImage == nil
        let caption = UILabel()
        caption.text = "即将播放"
        caption.font = .preferredFont(forTextStyle: .headline)
        caption.textColor = .secondaryLabel
        let name = UILabel()
        name.text = contentProposal?.title
        name.font = .preferredFont(forTextStyle: .title3)
        name.numberOfLines = 3
        play.setTitle("立即播放", for: .normal)
        play.addAction(UIAction { [weak self] _ in
            self?.dismissContentProposal(for: .accept, animated: true, completion: nil)
        }, for: .primaryActionTriggered)
        let cancel = UIButton(type: .system)
        cancel.setTitle("取消", for: .normal)
        cancel.addAction(UIAction { [weak self] _ in
            self?.dismissContentProposal(for: .reject, animated: true, completion: nil)
        }, for: .primaryActionTriggered)
        let buttons = UIStackView(arrangedSubviews: [play, cancel])
        buttons.spacing = 40
        let stack = UIStackView(arrangedSubviews: [caption, image, name, buttons])
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = 30
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 1120),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -80),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 480),
            image.heightAnchor.constraint(equalToConstant: 270),
        ])
    }
}
