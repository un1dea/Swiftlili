import UIKit
import SwiftliliKit

/// 资料库：左侧选分类（历史 / 稍后看 / 收藏夹），右侧看内容。
/// 和系统 TV App 的「资料库」同一种结构（HIG › Tab bars › tvOS：分栏页里标签栏保持固定）。
@MainActor
final class LibraryViewController: UIViewController, UITableViewDelegate {
    private enum Row: Hashable { case history, watchLater, folder(Int64) }

    private let table = UITableView(frame: .zero, style: .grouped)
    private let feed = FeedViewController(source: nil, columns: 3)
    private let message = UILabel()
    private var dataSource: UITableViewDiffableDataSource<Int, Row>!
    private var folders: [Int64: FavoriteFolder] = [:]
    private var folderOrder: [Int64] = []
    private var selected: Row = .history
    private var pending: Task<Void, Never>?
    /// 从标签栏往下时，焦点先到左侧列表（按几何位置会直接落进网格）。
    private let entryGuide = UIFocusGuide()

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [table] }

    override func viewDidLoad() {
        super.viewDidLoad()
        table.delegate = self
        table.remembersLastFocusedIndexPath = true
        table.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        dataSource = SectionedDataSource(tableView: table) { [weak self] table, index, row in
            let cell = table.dequeueReusableCell(withIdentifier: "row", for: index)
            var content = cell.defaultContentConfiguration()
            switch row {
            case .history: content.text = "历史记录"; content.image = UIImage(systemName: "clock")
            case .watchLater: content.text = "稍后看"; content.image = UIImage(systemName: "bookmark")
            case .folder(let id):
                content.text = self?.folders[id]?.title
                content.secondaryText = self?.folders[id].map { "\($0.mediaCount)" }
                content.image = UIImage(systemName: "folder")
                content.prefersSideBySideTextAndSecondaryText = true
            }
            cell.contentConfiguration = content
            // 焦点移到右侧后，当前分类仍保留浅色底。
            cell.configurationUpdateHandler = { [weak self] cell, state in
                var background = UIBackgroundConfiguration.listGroupedCell().updated(for: state)
                if !state.isFocused {
                    background.backgroundColor = self?.selected == row ? UIColor.white.withAlphaComponent(0.2) : .clear
                }
                cell.backgroundConfiguration = background
            }
            return cell
        }

        addChild(feed)
        message.font = .preferredFont(forTextStyle: .headline)
        message.textColor = .secondaryLabel
        message.textAlignment = .center
        for view in [table, feed.view!, message] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            self.view.addSubview(view)
        }
        feed.didMove(toParent: self)
        let safe = view.safeAreaLayoutGuide
        view.addLayoutGuide(entryGuide)
        entryGuide.preferredFocusEnvironments = [table]
        NSLayoutConstraint.activate([
            entryGuide.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            entryGuide.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            entryGuide.topAnchor.constraint(equalTo: safe.topAnchor),
            entryGuide.heightAnchor.constraint(equalToConstant: 10),
            table.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            table.topAnchor.constraint(equalTo: entryGuide.bottomAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            table.widthAnchor.constraint(equalToConstant: 400),
            feed.view.leadingAnchor.constraint(equalTo: table.trailingAnchor, constant: 36),
            feed.view.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            feed.view.topAnchor.constraint(equalTo: entryGuide.bottomAnchor),
            feed.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            message.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: Session.didChange, object: nil)
        reload()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 手机上刚收藏的内容，切回这个标签就能看到。
        loadFolders()
    }

    @objc private func reload() {
        let signedIn = Session.shared.isSignedIn
        table.isHidden = !signedIn
        feed.view.isHidden = !signedIn
        message.isHidden = signedIn
        message.text = Session.shared.isRestoring ? "正在恢复登录…" : "到「账号」扫码登录后查看历史记录、稍后看和收藏夹"
        if !signedIn { folders = [:]; folderOrder = []; selected = .history; feed.show(nil); return }
        apply()
        feed.show(source(for: selected))
        loadFolders()
    }

    private func loadFolders() {
        guard let user = Session.shared.user else {
            #if DEBUG
            if Session.shared.isSignedIn { apply() }
            #endif
            return
        }
        Task {
            guard let response = try? await APIClient.shared.send(FavoriteFoldersEndpoint(mid: user.id)),
                  response.code == 0, let list = response.data?.list, Session.shared.user != nil else { return }
            var seen = Set<Int64>()
            folderOrder = list.map(\.id).filter { seen.insert($0).inserted }
            folders = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            apply()
        }
    }

    private func apply() {
        var snapshot = NSDiffableDataSourceSnapshot<Int, Row>()
        snapshot.appendSections([0])
        snapshot.appendItems([.history, .watchLater])
        if !folderOrder.isEmpty {
            snapshot.appendSections([1])
            snapshot.appendItems(folderOrder.map(Row.folder))
            snapshot.reconfigureItems(folderOrder.map(Row.folder).filter { dataSource.snapshot().indexOfItem($0) != nil })
        }
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func source(for row: Row) -> FeedViewController.Source {
        switch row {
        case .history: .history
        case .watchLater: .watchLater
        case .folder(let id): .favorites(id)
        }
    }

    private func select(_ row: Row) {
        guard row != selected else { return }
        selected = row
        table.visibleCells.forEach { $0.setNeedsUpdateConfiguration() }
        feed.show(source(for: row))
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        // 焦点已经在本页内时关掉引导，让「向上」能正常回到标签栏。
        entryGuide.isEnabled = !(context.nextFocusedView?.isDescendant(of: view) ?? false)
    }

    /// 焦点停在哪一项就显示哪一项；稍等片刻，快速划过时不逐个请求。
    func tableView(_ tableView: UITableView, didUpdateFocusIn context: UITableViewFocusUpdateContext,
                   with coordinator: UIFocusAnimationCoordinator) {
        pending?.cancel()
        guard let index = context.nextFocusedIndexPath, let row = dataSource.itemIdentifier(for: index) else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            if !Task.isCancelled { self?.select(row) }
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if let row = dataSource.itemIdentifier(for: indexPath) { select(row) }
    }

    private final class SectionedDataSource: UITableViewDiffableDataSource<Int, Row> {
        override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
            section == 1 ? "收藏夹" : nil
        }
    }
}
