import UIKit
import SwiftliliKit

/// 直播标签页：左侧选分区，右侧是按人气排的直播间。
/// HIG › Segmented controls › tvOS：内容筛选优先用分栏而不是分段控件；和「资料库」同一种结构。
@MainActor
final class LiveViewController: UIViewController, UITableViewDelegate {
    private let table = UITableView(frame: .zero, style: .grouped)
    private let feed = FeedViewController(source: nil, columns: 3)
    private var dataSource: UITableViewDiffableDataSource<Int, LiveParentArea>!
    private var selected = LiveParentArea.all[0]
    private var pending: Task<Void, Never>?
    private var shownAt = Date()
    private let entryGuide = UIFocusGuide()

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [table] }

    override func viewDidLoad() {
        super.viewDidLoad()
        table.delegate = self
        table.remembersLastFocusedIndexPath = true
        table.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        dataSource = UITableViewDiffableDataSource(tableView: table) { [weak self] table, index, area in
            let cell = table.dequeueReusableCell(withIdentifier: "row", for: index)
            var content = cell.defaultContentConfiguration()
            content.text = area.title
            cell.contentConfiguration = content
            // 焦点移到右侧后，当前分区仍保留浅色底。
            cell.configurationUpdateHandler = { [weak self] cell, state in
                var background = UIBackgroundConfiguration.listGroupedCell().updated(for: state)
                if !state.isFocused {
                    background.backgroundColor = self?.selected == area ? UIColor.white.withAlphaComponent(0.2) : .clear
                }
                cell.backgroundConfiguration = background
            }
            return cell
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, LiveParentArea>()
        snapshot.appendSections([0])
        snapshot.appendItems(LiveParentArea.all)
        dataSource.apply(snapshot, animatingDifferences: false)

        addChild(feed)
        for view in [table, feed.view!] as [UIView] {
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
        ])
        feed.show(.live(selected.id))
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 直播列表过几分钟就旧了；看完一场马上回来则保持原位。
        if isViewLoaded, Date().timeIntervalSince(shownAt) > 180 { load(selected) }
    }

    private func load(_ area: LiveParentArea) {
        selected = area
        shownAt = Date()
        table.visibleCells.forEach { $0.setNeedsUpdateConfiguration() }
        feed.show(.live(area.id))
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        entryGuide.isEnabled = !(context.nextFocusedView?.isDescendant(of: view) ?? false)
    }

    /// 焦点停在哪个分区就显示哪个；稍等片刻，快速划过时不逐个请求。
    func tableView(_ tableView: UITableView, didUpdateFocusIn context: UITableViewFocusUpdateContext,
                   with coordinator: UIFocusAnimationCoordinator) {
        pending?.cancel()
        guard let index = context.nextFocusedIndexPath, let area = dataSource.itemIdentifier(for: index) else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            if !Task.isCancelled, let self, area != selected { load(area) }
        }
    }

    /// 按确认键刷新当前分区。
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if let area = dataSource.itemIdentifier(for: indexPath) { load(area) }
    }
}

extension Video {
    /// 直播间 → 视频卡。
    static func live(roomID: Int64, title: String, anchor: String, online: Int, area: String, cover: URL?, uid: Int64?) -> Video {
        var video = Video(id: "live:\(roomID)", title: title.isEmpty ? "（无标题）" : title, creator: anchor,
                          views: "\(Formatters.count(online))人气", published: area, duration: "直播",
                          thumbnailURL: cover, ownerID: uid)
        video.liveRoomID = roomID
        return video
    }
}

/// 点开一张卡片：直播进直播间，其它进视频播放页。
@MainActor
func makePlayer(for video: Video, liveRooms: [Video] = []) -> UIViewController {
    video.isLive ? LivePlayerViewController(room: video, rooms: liveRooms) : PlayerViewController(video: video)
}
