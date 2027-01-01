import Combine
import UIKit
import SwiftliliKit

/// 视频网格：首页、热门，以及资料库右侧的历史 / 稍后看 / 收藏夹。
@MainActor
final class FeedViewController: UIViewController, UICollectionViewDelegate {
    enum Source: Equatable { case recommended, popular, history, watchLater, favorites(Int64), live(Int), dynamic, user(mid: Int64, name: String) }

    private var source: Source?
    private let columns: Int
    private var videos: [String: Video] = [:]
    private var order: [String] = []
    private var page = 0
    private var cursor: Cursor = (0, 0, "")
    private var hasMore = true
    private var isLoading = false
    /// 换分类后，旧请求的结果丢掉。
    private var generation = 0

    private typealias Cursor = (max: Int64, viewAt: Int, business: String)

    private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: Self.layout(columns: columns) { [weak self] index in
        self?.dataSource?.sectionIdentifier(for: index) == Self.updateSection
    })
    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
    /// 首页网格上面的新版本提示条，单独一段。
    private static let updateSection = -1
    private static let updateItem = "update"
    private var updateObserver: AnyCancellable?
    private let message = UILabel()
    private let retry = UIButton(type: .system)

    init(source: Source?, columns: Int = 4) {
        self.source = source
        self.columns = columns
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        collection.frame = view.bounds
        collection.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collection.delegate = self
        collection.remembersLastFocusedIndexPath = true
        view.addSubview(collection)
        setContentScrollView(collection)

        let cell = UICollectionView.CellRegistration<VideoCell, String> { [weak self] cell, _, id in
            guard let self, let video = videos[id] else { return }
            // 单个 UP 主的投稿页里，每张卡片都写一遍名字是多余的。
            if case .user = source { cell.configure(video, showsCreator: false) } else { cell.configure(video) }
        }
        let banner = UICollectionView.CellRegistration<UpdateBannerCell, String> { cell, _, _ in
            cell.configure(version: UpdateReminder.shared.release?.version ?? "")
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collection) { view, index, id in
            id == Self.updateItem ? view.dequeueConfiguredReusableCell(using: banner, for: index, item: id) :
            view.dequeueConfiguredReusableCell(using: cell, for: index, item: id)
        }

        message.font = .preferredFont(forTextStyle: .headline)
        message.textColor = .secondaryLabel
        message.textAlignment = .center
        message.numberOfLines = 0
        retry.setTitle("重试", for: .normal)
        retry.addAction(UIAction { [weak self] _ in self?.reload() }, for: .primaryActionTriggered)
        let stack = UIStackView(arrangedSubviews: [message, retry])
        stack.axis = .vertical; stack.alignment = .center; stack.spacing = 30
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.7),
        ])
        if source == .dynamic {
            NotificationCenter.default.addObserver(self, selector: #selector(sessionChanged), name: Session.didChange, object: nil)
        }
        reload()
        if source == .recommended { observeUpdates() }
    }

    private func observeUpdates() {
        // `$release` 在赋值之前就发出，等这一轮结束再读。
        updateObserver = UpdateReminder.shared.$release.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] release in
            guard let self else { return }
            apply([], reset: false)
            #if DEBUG
            // 调试：`-debugUpdateOpen YES` 查到新版本就直接打开详情。
            if UserDefaults.standard.bool(forKey: "debugUpdateOpen"), let release { present(UpdateViewController(release: release), animated: false) }
            #endif
        }
        NotificationCenter.default.addObserver(self, selector: #selector(checkUpdate), name: UIApplication.didBecomeActiveNotification, object: nil)
        checkUpdate()
    }

    @objc private func checkUpdate() { Task { await UpdateReminder.shared.check() } }

    @objc private func sessionChanged() { reload() }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 看完视频回来，资料库要能看到最新记录。
        if source != nil, source != .recommended, source != .popular, !isLiveSource, !order.isEmpty { Task { await refresh() } }
    }

    private var isLiveSource: Bool { if case .live = source { true } else { false } }

    func show(_ source: Source?) {
        // 资料库的几个列表各留一份：切回来先原样显示，再静默刷新。
        if let old = self.source, !order.isEmpty, cacheable(old) {
            cache[String(describing: old)] = (order.compactMap { videos[$0] }, page, cursor, hasMore)
        }
        self.source = source
        loadViewIfNeeded()
        collection.setContentOffset(CGPoint(x: 0, y: -collection.adjustedContentInset.top), animated: false)
        guard let source, let saved = cache[String(describing: source)] else {
            if source == nil { cache = [:] }
            return reload()
        }
        generation += 1
        isLoading = false
        (page, cursor, hasMore) = (saved.page, saved.cursor, saved.hasMore)
        apply(saved.videos, reset: true)
        show(message: nil, canRetry: false)
        Task { await refresh() }
    }

    private var cache: [String: (videos: [Video], page: Int, cursor: Cursor, hasMore: Bool)] = [:]

    private func cacheable(_ source: Source) -> Bool {
        switch source {
        case .history, .watchLater, .favorites: true
        default: false
        }
    }

    private func reload() {
        generation += 1
        page = 0; cursor = (0, 0, ""); hasMore = true; isLoading = false
        apply([], reset: true)
        show(message: nil, canRetry: false)
        Task { await load() }
    }

    private func load() async {
        guard let source, !isLoading, hasMore else { return }
        if source == .dynamic, Session.shared.user == nil {
            show(message: Session.shared.isRestoring ? "正在恢复登录…" : "到「账号」扫码登录后查看关注的 UP 主的新视频", canRetry: false)
            return
        }
        isLoading = true
        let current = generation
        if order.isEmpty { show(message: "正在加载…", canRetry: false) }
        do {
            let result = try await fetch(source, page: page + 1, cursor: cursor)
            guard current == generation else { return }
            page += 1; cursor = result.cursor; hasMore = result.hasMore
            apply(result.videos, reset: false)
            show(message: order.isEmpty ? (isLiveSource ? "这个分区现在没有直播" : "这里还没有内容") : nil, canRetry: false)
        } catch {
            guard current == generation else { return }
            if order.isEmpty { show(message: error.localizedDescription, canRetry: true) }
        }
        isLoading = false
    }

    /// 只把第一页的新内容并到前面：不清空列表，焦点和已翻出的后续页都保留。
    private func refresh() async {
        guard let source, !isLoading else { return }
        let current = generation
        guard let result = try? await fetch(source, page: 1, cursor: (0, 0, "")), current == generation else { return }
        let old = order.compactMap { videos[$0] }
        // 只有一页时以新结果为准（取消收藏的条目会消失）。
        apply(page <= 1 ? result.videos : result.videos + old, reset: true)
        show(message: order.isEmpty ? "这里还没有内容" : nil, canRetry: false)
    }

    private func fetch(_ source: Source, page: Int, cursor: Cursor) async throws
        -> (videos: [Video], cursor: Cursor, hasMore: Bool) {
        var source = source
        #if DEBUG
        // 模拟器没登录：用热门数据代替稍后看和收藏夹，只为检查版式。
        if Session.shared.user == nil, Session.shared.isSignedIn { source = .popular }
        #endif
        switch source {
        case .recommended:
            let response = try await APIClient.shared.send(RecommendedEndpoint(page: page))
            guard response.code == 0, let data = response.data else { throw APIError.server(code: response.code, message: response.message) }
            return (data.item.map(Video.init), cursor, !data.item.isEmpty)
        case .popular:
            let response = try await APIClient.shared.send(PopularEndpoint(page: page))
            guard response.code == 0, let data = response.data else { throw APIError.server(code: response.code, message: response.message) }
            return (data.list.map(Video.init), cursor, !(data.noMore ?? false) && !data.list.isEmpty)
        case .history:
            await HistoryReports.settle()
            let response = try await APIClient.shared.send(HistoryEndpoint(
                max: cursor.max, viewAt: cursor.viewAt, business: cursor.business, type: "all"))
            guard response.code == 0, let data = response.data else { throw APIError.server(code: response.code, message: response.message) }
            let list = await HistoryReports.resolvingEpisodes(data.list).compactMap { item -> Video? in
                // 直播记录：点开进直播间。
                if item.history.business == "live", let room = item.history.oid {
                    var live = Video(id: "live:\(room)", title: item.title, creator: item.authorName,
                                     views: item.liveStatus == 1 ? "直播中" : "未开播",
                                     published: Formatters.relativeDate(item.viewAt), duration: "直播",
                                     thumbnailURL: Self.secureURL(item.cover), ownerID: item.authorMid)
                    live.liveRoomID = room
                    live.liveOffline = item.liveStatus != 1
                    return live
                }
                guard let bvid = item.history.bvid, !bvid.isEmpty else { return nil }
                let progress = HistoryReports.progress(bvid: item.history.bvid, server: item.progress, duration: item.duration, viewAt: item.viewAt)
                let seen = progress < 0 ? "已看完" : (progress > 0 ? "看到 \(Formatters.duration(progress))" : "")
                var video = Video(id: bvid, title: item.title, creator: item.authorName, views: seen,
                                  published: Formatters.relativeDate(item.viewAt), duration: Formatters.duration(item.duration),
                                  thumbnailURL: Self.secureURL(item.cover), ownerID: item.authorMid)
                if progress > 0 { video.resumeSeconds = progress }
                if progress < 0 { video.watchedFraction = 1 }
                else if progress > 0, item.duration > 0 { video.watchedFraction = min(1, Double(progress) / Double(item.duration)) }
                return video
            }
            return (list, (data.cursor.max, data.cursor.viewAt, data.cursor.business), !data.list.isEmpty)
        case .watchLater:
            let response = try await APIClient.shared.send(WatchLaterEndpoint())
            guard response.code == 0, let data = response.data else { throw APIError.server(code: response.code, message: response.message) }
            let list = data.list.map { item in
                Video(id: item.bvid, title: item.title, creator: item.owner.name,
                      views: "\(Formatters.count(item.stat.view))播放", published: "",
                      duration: Formatters.duration(item.duration), thumbnailURL: Self.secureURL(item.pic), ownerID: item.owner.mid)
            }
            return (list, cursor, false)
        case .favorites(let folder):
            let response = try await APIClient.shared.send(FavoriteResourcesEndpoint(folderID: folder, page: page))
            guard response.code == 0, let data = response.data else { throw APIError.server(code: response.code, message: response.message) }
            let medias = data.medias ?? []
            let list = medias.map { item in
                Video(id: item.bvid, title: item.title, creator: item.upper.name,
                      views: "\(Formatters.count(item.cntInfo.play))播放", published: "",
                      duration: Formatters.duration(item.duration), thumbnailURL: Self.secureURL(item.cover), ownerID: item.upper.mid)
            }
            return (list, cursor, data.hasMore && !medias.isEmpty)
        case .dynamic:
            let response = try await APIClient.shared.send(DynamicFeedEndpoint(
                offset: cursor.business, page: page, type: "video"))
            guard response.code == 0, let data = response.data else { throw APIError.server(code: response.code, message: response.message) }
            let list = data.items.compactMap { item -> Video? in
                guard let archive = item.modules.moduleDynamic.major?.archive else { return nil }
                let author = item.modules.moduleAuthor
                return Video(id: archive.bvid, title: archive.title, creator: author.name,
                             views: author.pubTime, published: "", duration: archive.durationText,
                             thumbnailURL: Self.secureURL(archive.cover), ownerID: author.mid)
            }
            let next = data.offset ?? ""
            return (list, (0, 0, next), data.hasMore && !next.isEmpty && next != cursor.business)
        case .user(let mid, let name):
            let signed = try await WBISigner.shared.sign(
                UserVideosEndpoint.parameters(mid: mid, page: page, order: .pubdate, keyword: nil))
            let response = try await APIClient.shared.send(UserVideosEndpoint(signedItems: signed))
            guard response.code == 0, let data = response.data else { throw APIError.server(code: response.code, message: response.message) }
            let list = data.list.vlist.map { item in
                Video(id: item.bvid, title: item.title, creator: name,
                      views: "\(Formatters.count(item.play))播放", published: Formatters.relativeDate(item.created),
                      duration: item.length, thumbnailURL: Self.secureURL(item.pic), ownerID: mid)
            }
            let total = data.page?.count ?? 0
            return (list, cursor, !list.isEmpty && (total > 0 ? page * 30 < total : list.count >= 30))
        case .live(let area):
            let response = try await APIClient.shared.send(LiveRoomListEndpoint(parentAreaID: area, page: page))
            guard response.code == 0, let rooms = response.data else { throw APIError.server(code: response.code, message: response.message) }
            let list = rooms.map { room in
                Video.live(roomID: room.roomID, title: room.title, anchor: room.anchorName, online: room.online,
                           area: room.areaName, cover: room.coverURL, uid: room.uid)
            }
            return (list, cursor, !rooms.isEmpty)
        }
    }

    private static func secureURL(_ raw: String) -> URL? {
        URL(string: raw.hasPrefix("//") ? "https:\(raw)" : raw.replacingOccurrences(of: "http://", with: "https://"))
    }

    private func apply(_ next: [Video], reset: Bool) {
        if reset { order = []; videos = [:] }
        // 追加前按 id 去重：diffable 数据源遇到重复 id 会崩溃。
        for video in next where videos[video.id] == nil {
            videos[video.id] = video
            order.append(video.id)
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        if source == .recommended, UpdateReminder.shared.release != nil {
            snapshot.appendSections([Self.updateSection])
            snapshot.appendItems([Self.updateItem])
        }
        snapshot.appendSections([0])
        snapshot.appendItems(order)
        let shown = Set(dataSource.snapshot().itemIdentifiers)
        snapshot.reconfigureItems(snapshot.itemIdentifiers.filter(shown.contains))
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func show(message text: String?, canRetry: Bool) {
        message.text = text
        message.isHidden = text == nil
        retry.isHidden = !canRetry
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if !(cell is UpdateBannerCell), indexPath.item >= order.count - 8 { Task { await load() } }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return }
        if id == Self.updateItem {
            if let release = UpdateReminder.shared.release { present(UpdateViewController(release: release), animated: true) }
            return
        }
        guard let video = videos[id] else { return }
        present(makePlayer(for: video, liveRooms: order.compactMap { videos[$0] }.filter { !$0.liveOffline }), animated: true)
    }

    /// HIG › Layout › tvOS › Grids：列间距 40，行间要留出焦点放大的空间。
    private static func layout(columns: Int, isUpdate: @escaping (Int) -> Bool) -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { index, environment in
            if isUpdate(index) {
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(104))
                let section = NSCollectionLayoutSection(group: .horizontal(layoutSize: size, subitems: [.init(layoutSize: size)]))
                section.contentInsets = .init(top: 40, leading: 0, bottom: 0, trailing: 0)
                return section
            }
            // 资料库右栏两侧留出焦点放大的空间，否则会被自身边界裁掉。
            let inset: CGFloat = columns == 4 ? 0 : 24
            let width = (environment.container.effectiveContentSize.width - inset * 2 - CGFloat(columns - 1) * 40) / CGFloat(columns)
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1 / CGFloat(columns)), heightDimension: .fractionalHeight(1)))
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(VideoCell.height(width: width))),
                repeatingSubitem: item, count: columns)
            group.interItemSpacing = .fixed(40)
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = 72
            section.contentInsets = .init(top: 40, leading: inset, bottom: 60, trailing: inset)
            return section
        }
    }
}

/// 视频卡片：封面（系统焦点放大效果）+ 两行标题 + 一行信息。
final class VideoCell: UICollectionViewCell {
    private let cover = UIImageView()
    private let title = UILabel()
    private let detail = UILabel()
    private let badge = BadgeLabel()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private var progressWidth: NSLayoutConstraint?
    private var url: URL?

    override init(frame: CGRect) {
        super.init(frame: frame)
        cover.contentMode = .scaleAspectFill
        // 不能开 clipsToBounds：焦点放大和视差会被裁掉。圆角交给焦点效果按内容遮罩。
        CoverStyle.configure(cover, radius: 12)
        title.font = .systemFont(ofSize: 29, weight: .semibold)
        title.numberOfLines = 2
        detail.font = .systemFont(ofSize: 24)
        detail.textColor = .secondaryLabel
        for view in [cover, title, detail] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        badge.translatesAutoresizingMaskIntoConstraints = false
        CoverStyle.overlayHost(of: cover).addSubview(badge)
        // 观看进度条也放进浮动层，跟着封面放大；四周内缩，不被圆角切掉。
        progressTrack.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        progressFill.backgroundColor = UIColor(red: 0.98, green: 0.45, blue: 0.6, alpha: 1)
        for view in [progressTrack, progressFill] {
            view.layer.cornerRadius = 4
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        CoverStyle.overlayHost(of: cover).addSubview(progressTrack)
        progressTrack.addSubview(progressFill)
        NSLayoutConstraint.activate([
            progressTrack.leadingAnchor.constraint(equalTo: CoverStyle.overlayHost(of: cover).leadingAnchor, constant: 14),
            progressTrack.trailingAnchor.constraint(equalTo: CoverStyle.overlayHost(of: cover).trailingAnchor, constant: -14),
            progressTrack.bottomAnchor.constraint(equalTo: CoverStyle.overlayHost(of: cover).bottomAnchor, constant: -12),
            progressTrack.heightAnchor.constraint(equalToConstant: 8),
            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
            badge.topAnchor.constraint(equalTo: CoverStyle.overlayHost(of: cover).topAnchor, constant: 10),
            badge.leadingAnchor.constraint(equalTo: CoverStyle.overlayHost(of: cover).leadingAnchor, constant: 10),
            cover.topAnchor.constraint(equalTo: contentView.topAnchor),
            cover.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            cover.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            cover.heightAnchor.constraint(equalTo: cover.widthAnchor, multiplier: 9.0 / 16),
            title.topAnchor.constraint(equalTo: cover.bottomAnchor, constant: 22),
            title.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            title.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
            detail.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    /// 封面放大时文字跟着下移，避免被盖住。
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations { [self] in
            CoverStyle.applyFocus(cover, focused: isFocused)
            let shift = isFocused ? CGAffineTransform(translationX: 0, y: 16) : .identity
            title.transform = shift
            detail.transform = shift
        }
    }

    /// 16:9 封面 + 两行标题 + 一行信息。
    static func height(width: CGFloat) -> CGFloat { (width * 9 / 16).rounded(.up) + 132 }

    func configure(_ video: Video, isCurrent: Bool = false, showsCreator: Bool = true) {
        title.text = video.title
        // 选集里正在播的那一集：粉色角标 + 粉色描边，一眼能认出来。
        badge.isHidden = !(isCurrent || (video.isLive && !video.liveOffline))
        badge.text = isCurrent ? "正在观看" : "直播"
        cover.layer.borderWidth = isCurrent ? 5 : 0
        cover.layer.borderColor = UIColor(red: 0.98, green: 0.45, blue: 0.6, alpha: 1).cgColor
        progressWidth?.isActive = false
        progressTrack.isHidden = video.watchedFraction == nil
        progressWidth = progressFill.widthAnchor.constraint(equalTo: progressTrack.widthAnchor, multiplier: max(0.02, min(1, video.watchedFraction ?? 0)))
        progressWidth?.isActive = true
        let parts = video.isLive ? [video.creator, video.published, video.views]
            : showsCreator ? [video.creator, video.duration, video.views] : [video.duration, video.views, video.published]
        detail.text = parts.filter { !$0.isEmpty }.joined(separator: " · ")
        url = video.thumbnailURL.flatMap { URL(string: $0.absoluteString + "@672w_378h_1c.jpg") }
        cover.image = url.flatMap { Thumbnails.cache.object(forKey: $0 as NSURL) }
        guard cover.image == nil, let url else { return }
        Task { [weak self] in
            guard let image = await Thumbnails.load(url), let self, self.url == url else { return }
            self.cover.image = image
        }
    }
}

@MainActor
enum Thumbnails {
    static let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 300
        return cache
    }()

    static func load(_ url: URL) async -> UIImage? {
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let image = await UIImage(data: data)?.byPreparingForDisplay() else { return nil }
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}
