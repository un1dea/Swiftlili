import UIKit
import SwiftliliKit

/// 搜索标签页。HIG › Search fields › tvOS：系统搜索键盘在上、结果在下；
/// 遥控器打字费劲，所以要给联想词和最近搜索。
@MainActor
func makeSearchPage() -> UIViewController {
    let results = SearchResultsViewController()
    let search = UISearchController(searchResultsController: results)
    search.searchResultsUpdater = results
    search.searchBar.placeholder = "搜索视频、番剧、影视、直播间"
    search.searchBar.scopeButtonTitles = SearchResultsViewController.Scope.allCases.map(\.title)
    search.searchBar.delegate = results
    search.searchBar.showsScopeBar = true
    search.obscuresBackgroundDuringPresentation = false
    results.search = search
    // 外面要套一层导航控制器（苹果示例同样如此）：直接当标签页时，焦点停在标签上搜索界面是空的。
    return UINavigationController(rootViewController: UISearchContainerViewController(searchController: search))
}

@MainActor
final class SearchResultsViewController: UIViewController, UICollectionViewDelegate, UISearchResultsUpdating, UISearchBarDelegate {
    enum Scope: Int, CaseIterable {
        case video, bangumi, film, live
        var title: String {
            switch self {
            case .video: "视频"
            case .bangumi: "番剧"
            case .film: "影视"
            case .live: "直播间"
            }
        }
    }

    weak var search: UISearchController?

    private var scope = Scope.video
    private var query = ""
    private var videos: [String: Video] = [:]
    private var cards: [String: BangumiCard] = [:]
    private var order: [String] = []
    private var page = 0
    private var hasMore = true
    private var isLoading = false
    private var generation = 0
    private var typing: Task<Void, Never>?

    private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: Self.videoLayout())
    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
    private let status = StatusView()
    /// 结果只有一两个时都靠左，从中间的分类条按下键正下方没有东西，焦点下不来；这条引导把它接到结果上。
    private let resultsGuide = UIFocusGuide()

    private static let historyKey = "tv.search.history"
    private var history: [String] { UserDefaults.standard.stringArray(forKey: Self.historyKey) ?? [] }

    override func viewDidLoad() {
        super.viewDidLoad()
        collection.frame = view.bounds
        collection.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collection.delegate = self
        collection.remembersLastFocusedIndexPath = true
        view.addSubview(collection)
        // 往下看结果时键盘跟着滚出屏幕。
        search?.searchControllerObservedScrollView = collection

        let video = UICollectionView.CellRegistration<VideoCell, String> { [weak self] cell, _, id in
            if let video = self?.videos[id] { cell.configure(video) }
        }
        let poster = UICollectionView.CellRegistration<PosterCell, String> { [weak self] cell, _, id in
            if let card = self?.cards[id] { cell.configure(card) }
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collection) { [weak self] view, index, id in
            self?.cards[id] == nil
                ? view.dequeueConfiguredReusableCell(using: video, for: index, item: id)
                : view.dequeueConfiguredReusableCell(using: poster, for: index, item: id)
        }
        view.addLayoutGuide(resultsGuide)
        resultsGuide.preferredFocusEnvironments = [collection]
        NSLayoutConstraint.activate([
            resultsGuide.topAnchor.constraint(equalTo: view.topAnchor),
            resultsGuide.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            resultsGuide.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            resultsGuide.heightAnchor.constraint(equalToConstant: 2),
        ])
        status.install(in: view) { [weak self] in self?.restart() }
        showHint()
        updateSuggestions([], icon: "clock")
        #if DEBUG
        // 模拟器的屏幕键盘没法脚本打字：`-debugSearch 关键词 [bangumi|film|live]` 直接填进去。
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-debugSearch"), args.indices.contains(i + 1) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, let search else { return }
                if let scope = args.contains("bangumi") ? Scope.bangumi : args.contains("film") ? .film : args.contains("live") ? .live : nil {
                    search.searchBar.selectedScopeButtonIndex = scope.rawValue
                    searchBar(search.searchBar, selectedScopeButtonIndexDidChange: scope.rawValue)
                }
                search.searchBar.text = args[i + 1]
                updateSearchResults(for: search)
            }
        }
        #endif
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        // 焦点在结果里时撤掉，否则往上回分类条会又被引回来。
        resultsGuide.isEnabled = context.nextFocusedView?.isDescendant(of: collection) != true
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 搜索栏还没上屏时设置的建议会被系统丢掉，出现后再给一次最近搜索。
        if query.isEmpty { updateSuggestions([], icon: "clock") }
    }

    // MARK: 输入

    func updateSearchResults(for searchController: UISearchController) {
        let text = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != query || (text.isEmpty && searchController.searchSuggestions?.isEmpty != false) else { return }
        query = text
        typing?.cancel()
        loadViewIfNeeded()
        if text.isEmpty {
            clear()
            showHint()
            updateSuggestions([], icon: "clock")
            return
        }
        // 边打边搜，停顿一下再发请求。
        typing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.restart()
            guard let response = try? await APIClient.shared.send(SearchSuggestionEndpoint(keyword: text)),
                  !Task.isCancelled, response.code == 0 else { return }
            var seen = Set<String>()
            self?.updateSuggestions((response.result?.tag ?? []).map(\.value).filter { seen.insert($0).inserted },
                                    icon: "magnifyingglass")
        }
    }

    func updateSearchResults(for searchController: UISearchController, selecting suggestion: any UISearchSuggestion) {
        guard let text = suggestion.localizedSuggestion else { return }
        searchController.searchBar.text = text
        record(text)
        updateSearchResults(for: searchController)
    }

    /// 没输入时是最近搜索，输入中是联想词。
    private func updateSuggestions(_ words: [String], icon: String) {
        let list = query.isEmpty ? history : words
        search?.searchSuggestions = list.prefix(8).map {
            UISearchSuggestionItem(localizedSuggestion: $0, localizedDescription: nil,
                                   iconImage: UIImage(systemName: icon))
        }
    }

    private func record(_ text: String) {
        guard !text.isEmpty else { return }
        let list = [text] + history.filter { $0 != text }
        UserDefaults.standard.set(Array(list.prefix(8)), forKey: Self.historyKey)
    }

    func searchBar(_ searchBar: UISearchBar, selectedScopeButtonIndexDidChange selectedScope: Int) {
        guard let next = Scope(rawValue: selectedScope), next != scope else { return }
        scope = next
        collection.setCollectionViewLayout(next == .bangumi || next == .film ? PosterGrid.layout() : Self.videoLayout(), animated: false)
        if query.isEmpty { showHint() } else { restart() }
    }

    // MARK: 加载

    private func showHint() {
        status.show("输入关键词搜索\(scope.title)")
    }

    private func clear() {
        generation += 1
        page = 0; hasMore = true; isLoading = false
        order = []; videos = [:]; cards = [:]
        apply()
    }

    private func restart() {
        clear()
        status.show("正在搜索…")
        Task { await load() }
    }

    private func load() async {
        guard !query.isEmpty, !isLoading, hasMore else { return }
        isLoading = true
        let current = generation, keyword = query, scope = scope
        do {
            var fresh = 0
            switch scope {
            case .video:
                let response = try await APIClient.shared.send(SearchEndpoint(keyword: keyword, page: page + 1))
                guard current == generation else { return }
                guard response.code == 0, let data = response.data else {
                    throw APIError.server(code: response.code, message: response.message)
                }
                // 追加前按 id 去重：diffable 数据源遇到重复 id 会崩溃。
                for video in data.videos.map(Video.init) where videos[video.id] == nil {
                    videos[video.id] = video; order.append(video.id); fresh += 1
                }
            case .bangumi, .film:
                // 影视（电影、电视剧、纪录片等）和番剧是同一套条目，只是搜索类型不同。
                let signed = try await WBISigner.shared.sign([
                    "search_type": scope == .film ? "media_ft" : "media_bangumi", "keyword": keyword, "page": String(page + 1),
                    "platform": "pc", "highlight": "1", "web_location": "1430654",
                ])
                let response = try await APIClient.shared.send(BangumiSearchEndpoint(signedItems: signed))
                guard current == generation else { return }
                guard response.code == 0, let data = response.data else {
                    throw APIError.server(code: response.code, message: response.message)
                }
                for card in data.cards {
                    let id = "ss\(card.seasonID)"
                    if cards[id] == nil { cards[id] = card; order.append(id); fresh += 1 }
                }
            case .live:
                let signed = try await WBISigner.shared.sign([
                    "search_type": "live_room", "keyword": keyword, "page": String(page + 1),
                    "order": "online", "platform": "pc", "highlight": "1", "web_location": "1430654",
                ])
                let response = try await APIClient.shared.send(LiveSearchEndpoint(signedItems: signed))
                guard current == generation else { return }
                guard response.code == 0, let data = response.data else {
                    throw APIError.server(code: response.code, message: response.message)
                }
                // 只列正在直播的房间。
                for room in data.rooms where room.liveStatus == 1 {
                    let cover = (room.userCover.flatMap { $0.isEmpty ? nil : $0 } ?? room.cover).flatMap(LiveURL.secure)
                    let video = Video.live(roomID: room.roomid, title: Formatters.plainTitle(room.title),
                                           anchor: Formatters.plainTitle(room.uname), online: room.online ?? 0,
                                           area: Formatters.plainTitle(room.areaName ?? ""), cover: cover, uid: room.uid)
                    if videos[video.id] == nil { videos[video.id] = video; order.append(video.id); fresh += 1 }
                }
            }
            page += 1
            hasMore = fresh > 0
            apply()
            // 未登录时直播间搜索偶尔被风控拦下：返回成功但没有数据，和「真的没有」分不开，给个重试。
            if order.isEmpty, scope == .live, !Session.shared.isSignedIn {
                status.show("没有找到相关直播间。未登录时搜索可能被风控拦截，可以重试。", canRetry: true)
            } else {
                status.show(order.isEmpty ? "没有找到相关\(scope.title)" : nil)
            }
        } catch {
            guard current == generation else { return }
            hasMore = false
            if order.isEmpty { status.show(error.localizedDescription, canRetry: true) }
        }
        isLoading = false
    }

    private func apply() {
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(order)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if indexPath.item >= order.count - 8 { Task { await load() } }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return }
        record(query)
        if let card = cards[id] {
            present(BangumiDetailViewController(seasonID: card.seasonID), animated: true)
        } else if let video = videos[id] {
            present(makePlayer(for: video, liveRooms: order.compactMap { videos[$0] }), animated: true)
        }
    }

    private static func videoLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { _, environment in
            let width = (environment.container.effectiveContentSize.width - 3 * 40) / 4
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1 / 4), heightDimension: .fractionalHeight(1)))
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(VideoCell.height(width: width))),
                repeatingSubitem: item, count: 4)
            group.interItemSpacing = .fixed(40)
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = 72
            section.contentInsets = .init(top: 40, leading: 0, bottom: 60, trailing: 0)
            return section
        }
    }
}
