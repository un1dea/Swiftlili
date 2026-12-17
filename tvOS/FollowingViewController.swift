import UIKit
import SwiftliliKit

/// 关注：左侧是关注的 UP 主，右侧是当前选中那位的投稿。和「资料库」同一种分栏结构。
@MainActor
final class FollowingViewController: UIViewController, UITableViewDelegate {
    private let table = UITableView(frame: .zero, style: .grouped)
    private let feed = FeedViewController(source: nil, columns: 3)
    private let message = UILabel()
    private let retry = UIButton(type: .system)
    private var dataSource: UITableViewDiffableDataSource<Int, Int64>!
    private var users: [Int64: FollowingUser] = [:]
    private var order: [Int64] = []
    private var selected: Int64?
    private var owner: Int64?
    private var page = 0
    private var hasMore = true
    private var isLoading = false
    private var loadedAt = Date.distantPast
    private var pending: Task<Void, Never>?
    private let entryGuide = UIFocusGuide()

    override var preferredFocusEnvironments: [UIFocusEnvironment] { order.isEmpty ? [retry] : [table] }

    override func viewDidLoad() {
        super.viewDidLoad()
        table.delegate = self
        table.remembersLastFocusedIndexPath = true
        table.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        dataSource = UITableViewDiffableDataSource(tableView: table) { [weak self] table, index, mid in
            let cell = table.dequeueReusableCell(withIdentifier: "row", for: index)
            self?.configure(cell, mid: mid)
            return cell
        }

        addChild(feed)
        message.font = .preferredFont(forTextStyle: .headline)
        message.textColor = .secondaryLabel
        message.textAlignment = .center
        message.numberOfLines = 0
        retry.setTitle("重试", for: .normal)
        retry.addAction(UIAction { [weak self] _ in self?.restart() }, for: .primaryActionTriggered)
        let stack = UIStackView(arrangedSubviews: [message, retry])
        stack.axis = .vertical; stack.alignment = .center; stack.spacing = 30
        for view in [table, feed.view!, stack] as [UIView] {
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
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(sessionChanged), name: Session.didChange, object: nil)
        restart()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 手机上新关注的人，过几分钟切回来能看到；太频繁地重拉会丢掉列表里的位置。
        if Date().timeIntervalSince(loadedAt) > 300, !order.isEmpty { restart() }
    }

    @objc private func sessionChanged() {
        if Session.shared.user?.id != owner || order.isEmpty { restart() }
    }

    private func restart() {
        owner = Session.shared.user?.id
        users = [:]; order = []; page = 0; hasMore = true; isLoading = false; selected = nil
        pending?.cancel()
        apply()
        feed.show(nil)
        table.isHidden = owner == nil
        feed.view.isHidden = owner == nil
        if owner == nil {
            show(Session.shared.isRestoring ? "正在恢复登录…" : "到「账号」扫码登录后查看关注的 UP 主")
        } else {
            show("正在加载…")
            loadMore()
        }
    }

    private func show(_ text: String?, canRetry: Bool = false) {
        message.text = text
        message.isHidden = text == nil
        retry.isHidden = !canRetry
    }

    private func loadMore() {
        guard let owner, hasMore, !isLoading else { return }
        isLoading = true
        let next = page + 1
        Task {
            do {
                let response = try await APIClient.shared.send(FollowingsEndpoint(mid: owner, page: next))
                guard owner == self.owner else { return }
                guard response.code == 0, let data = response.data else {
                    throw APIError.server(code: response.code, message: response.message)
                }
                // 翻页时顺序可能变动，按 mid 去重。
                for user in data.list where users[user.mid] == nil {
                    users[user.mid] = user
                    order.append(user.mid)
                }
                page = next
                hasMore = !data.list.isEmpty && order.count < data.total
                loadedAt = Date()
                apply()
                show(order.isEmpty ? "还没有关注任何 UP 主" : nil)
                if selected == nil, let first = order.first { select(first) }
            } catch {
                guard owner == self.owner else { return }
                if order.isEmpty {
                    table.isHidden = true
                    show(error.localizedDescription, canRetry: true)
                }
            }
            isLoading = false
        }
    }

    private func apply() {
        var snapshot = NSDiffableDataSourceSnapshot<Int, Int64>()
        snapshot.appendSections([0])
        snapshot.appendItems(order)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func configure(_ cell: UITableViewCell, mid: Int64) {
        guard let user = users[mid] else { return }
        let url = URL(string: user.face.replacingOccurrences(of: "http://", with: "https://") + "@128w_128h_1c.jpg")
        let avatar = url.flatMap { Thumbnails.cache.object(forKey: $0 as NSURL) }
        var content = cell.defaultContentConfiguration()
        content.text = user.uname
        content.textProperties.numberOfLines = 1
        content.image = avatar ?? UIImage(systemName: "person.crop.circle.fill")
        content.imageProperties.maximumSize = CGSize(width: 56, height: 56)
        content.imageProperties.reservedLayoutSize = CGSize(width: 56, height: 56)
        content.imageProperties.cornerRadius = 28
        cell.contentConfiguration = content
        // 焦点移到右侧后，当前 UP 主仍保留浅色底。
        cell.configurationUpdateHandler = { [weak self] cell, state in
            var background = UIBackgroundConfiguration.listGroupedCell().updated(for: state)
            if !state.isFocused {
                background.backgroundColor = self?.selected == mid ? UIColor.white.withAlphaComponent(0.2) : .clear
            }
            cell.backgroundConfiguration = background
        }
        guard avatar == nil, let url else { return }
        Task { [weak self] in
            guard await Thumbnails.load(url) != nil, let self else { return }
            var snapshot = dataSource.snapshot()
            guard snapshot.indexOfItem(mid) != nil else { return }
            snapshot.reconfigureItems([mid])
            await dataSource.apply(snapshot, animatingDifferences: false)
        }
    }

    private func select(_ mid: Int64) {
        guard mid != selected, let user = users[mid] else { return }
        selected = mid
        table.visibleCells.forEach { $0.setNeedsUpdateConfiguration() }
        feed.show(.user(mid: mid, name: user.uname))
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        // 焦点已经在本页内时关掉引导，让「向上」能正常回到标签栏。
        entryGuide.isEnabled = !(context.nextFocusedView?.isDescendant(of: view) ?? false)
    }

    /// 焦点停在谁身上就显示谁的投稿；稍等片刻，快速划过时不逐个请求。
    func tableView(_ tableView: UITableView, didUpdateFocusIn context: UITableViewFocusUpdateContext,
                   with coordinator: UIFocusAnimationCoordinator) {
        pending?.cancel()
        guard let index = context.nextFocusedIndexPath, let mid = dataSource.itemIdentifier(for: index) else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            if !Task.isCancelled { self?.select(mid) }
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if let mid = dataSource.itemIdentifier(for: indexPath) { select(mid) }
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        if indexPath.row >= order.count - 5 { loadMore() }
    }
}
