import UIKit
import SwiftliliKit

/// 本机记住每部番剧看到哪一集、哪个位置（登录与否都能续播）。
enum BangumiProgress {
    private static func key(_ seasonID: Int64) -> String { "bangumi.progress.\(seasonID)" }

    static func save(seasonID: Int64, epID: Int64, seconds: Int) {
        UserDefaults.standard.set([Int(epID), seconds], forKey: key(seasonID))
    }

    static func load(seasonID: Int64) -> (epID: Int64, seconds: Int)? {
        guard let value = UserDefaults.standard.array(forKey: key(seasonID)) as? [Int], value.count == 2 else { return nil }
        return (Int64(value[0]), value[1])
    }
}

extension BangumiEpisode {
    var displayTitle: String { showTitle.isEmpty ? "第\(number)话 \(longTitle)" : showTitle }
    /// 按钮上用的短名："第3话" / "SP1"。
    var shortName: String { Int(number) == nil ? number : "第\(number)话" }

    var asVideo: Video {
        Video(id: bvid, title: displayTitle, creator: "", views: badge, published: "",
              duration: Formatters.duration(durationSeconds), thumbnailURL: cover, ownerID: nil)
    }
}

/// 番剧详情：海报 + 信息 + 播放按钮，下面是选集和系列其它季两条货架。
@MainActor
final class BangumiDetailViewController: UIViewController, UICollectionViewDelegate {
    private enum Section: Int { case header, episodes, seasons }
    private struct Item: Hashable { let section: Int; let id: Int64 }

    private let seasonID: Int64
    private var season: BangumiSeason?
    private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: layout())
    private var dataSource: UICollectionViewDiffableDataSource<Int, Item>!
    private let status = StatusView()
    private let backdrop = UIImageView()
    private weak var header: HeaderCell?

    init(seasonID: Int64) {
        self.seasonID = seasonID
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }
    required init?(coder: NSCoder) { fatalError() }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        header.map { [$0.play] } ?? [collection]
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        installBackdrop()
        collection.backgroundColor = .clear
        collection.frame = view.bounds
        collection.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collection.delegate = self
        view.addSubview(collection)

        let headerCell = UICollectionView.CellRegistration<HeaderCell, Item> { [weak self] cell, _, _ in
            guard let self, let season else { return }
            header = cell
            cell.configure(season, target: resumeTarget(season))
            cell.onPlay = { [weak self] in self?.playResume() }
            cell.onInfo = { [weak self] in self?.showInfo() }
        }
        let episodeCell = UICollectionView.CellRegistration<VideoCell, Item> { [weak self] cell, _, item in
            if let episode = self?.season?.episodes.first(where: { $0.epID == item.id }) { cell.configure(episode.asVideo) }
        }
        let seasonCell = UICollectionView.CellRegistration<PosterCell, Item> { [weak self] cell, _, item in
            guard let ref = self?.season?.seasons.first(where: { $0.seasonID == item.id }) else { return }
            cell.configure(BangumiCard(seasonID: ref.seasonID, title: ref.title, cover: ref.cover, horizontalCover: nil,
                                       subtitle: ref.seasonID == self?.seasonID ? "当前" : "", badge: ref.badge,
                                       score: "", follow: "", rank: nil))
        }
        let shelfTitle = UICollectionView.SupplementaryRegistration<ShelfHeader>(elementKind: UICollectionView.elementKindSectionHeader) { [weak self] view, _, index in
            let section = self?.dataSource.sectionIdentifier(for: index.section)
            view.label.text = section == Section.episodes.rawValue ? "选集" : "系列"
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collection) { view, index, item in
            switch Section(rawValue: item.section)! {
            case .header: view.dequeueConfiguredReusableCell(using: headerCell, for: index, item: item)
            case .episodes: view.dequeueConfiguredReusableCell(using: episodeCell, for: index, item: item)
            case .seasons: view.dequeueConfiguredReusableCell(using: seasonCell, for: index, item: item)
            }
        }
        dataSource.supplementaryViewProvider = { view, _, index in
            view.dequeueConfiguredReusableSupplementary(using: shelfTitle, for: index)
        }
        status.install(in: view) { [weak self] in self?.load() }
        load()
    }

    /// 封面放大后做模糊，固定铺在内容后面；材质和蒙层都跟随深浅色，文字保持可读。
    private func installBackdrop() {
        let dynamic = { (dark: UIColor, light: UIColor) in
            UIColor { $0.userInterfaceStyle == .dark ? dark : light }
        }
        view.backgroundColor = dynamic(.black, .white)
        backdrop.contentMode = .scaleAspectFill
        backdrop.clipsToBounds = true
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .regular))
        let dim = UIView()
        dim.backgroundColor = dynamic(UIColor.black.withAlphaComponent(0.5), UIColor.white.withAlphaComponent(0.4))
        for layer in [backdrop, blur, dim] as [UIView] {
            layer.frame = view.bounds
            layer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(layer)
        }
    }

    private func loadBackdrop(_ cover: URL?) {
        // 和海报用同一张缩略图，走缓存；反正要模糊，不需要更大的尺寸。
        guard let url = cover.flatMap({ URL(string: $0.absoluteString + "@480w_640h_1c.jpg") }) else { return }
        Task { [weak self] in
            guard let image = await Thumbnails.load(url), let self else { return }
            UIView.transition(with: backdrop, duration: 0.3, options: .transitionCrossDissolve) {
                self.backdrop.image = image
            }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 看完回来，按钮要指向最新看到的那一集。
        if let season { header?.configure(season, target: resumeTarget(season)) }
    }

    private func load() {
        status.show("正在加载…")
        Task {
            do {
                let response = try await APIClient.shared.send(BangumiSeasonEndpoint(seasonID: seasonID))
                guard response.code == 0, let result = response.result else {
                    throw APIError.server(code: response.code, message: response.message)
                }
                season = result
                adoptAccountProgress(result)
                status.show(nil)
                loadBackdrop(result.cover)
                render(result)
            } catch {
                status.show(error.localizedDescription, canRetry: true)
            }
        }
    }

    private func render(_ season: BangumiSeason) {
        var snapshot = NSDiffableDataSourceSnapshot<Int, Item>()
        snapshot.appendSections([Section.header.rawValue])
        snapshot.appendItems([Item(section: Section.header.rawValue, id: 0)])
        func add(_ section: Section, _ ids: [Int64]) {
            guard !ids.isEmpty else { return }
            var seen = Set<Int64>()
            snapshot.appendSections([section.rawValue])
            snapshot.appendItems(ids.filter { seen.insert($0).inserted }.map { Item(section: section.rawValue, id: $0) })
        }
        add(.episodes, season.episodes.map(\.epID))
        add(.seasons, season.seasons.count > 1 ? season.seasons.map(\.seasonID) : [])
        dataSource.apply(snapshot, animatingDifferences: false) { [weak self] in
            self?.setNeedsFocusUpdate()
            self?.updateFocusIfNeeded()
        }
    }

    /// 登录后以账号里的进度为准（手机上看过的也能接着看）。
    private func adoptAccountProgress(_ season: BangumiSeason) {
        guard let progress = season.accountProgress,
              let index = season.episodes.firstIndex(where: { $0.epID == progress.epID }) else { return }
        if progress.seconds >= 0 {
            BangumiProgress.save(seasonID: seasonID, epID: progress.epID, seconds: progress.seconds)
        } else { // 这一集看完了：从下一集开头接着看。
            let next = season.episodes.indices.contains(index + 1) ? season.episodes[index + 1] : season.episodes[index]
            BangumiProgress.save(seasonID: seasonID, epID: next.epID, seconds: 0)
        }
    }

    private func resumeTarget(_ season: BangumiSeason) -> (episode: BangumiEpisode?, seconds: Int) {
        #if DEBUG
        // 检查连播用：`-debugSeek` 让“播放”直接从第一集的指定位置开始。
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-debugSeek"), args.indices.contains(i + 1), let seconds = Int(args[i + 1]) {
            return (season.episodes.first, seconds)
        }
        #endif
        if let saved = BangumiProgress.load(seasonID: seasonID),
           let episode = season.episodes.first(where: { $0.epID == saved.epID }) {
            return (episode, saved.seconds)
        }
        return (season.episodes.first, 0)
    }

    private func playResume() {
        guard let season else { return }
        let target = resumeTarget(season)
        if let episode = target.episode { play(episode, at: target.seconds) }
    }

    private func play(_ episode: BangumiEpisode, at seconds: Int) {
        guard let season else { return }
        var video = episode.asVideo
        if seconds > 0 { video.resumeSeconds = seconds }
        present(PlayerViewController(video: video, season: season), animated: true)
    }

    private func showInfo() {
        guard let season else { return }
        let text = [season.evaluate, season.actors.isEmpty ? "" : "声优\n" + season.actors, season.staff]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        present(InfoViewController(title: season.title, text: text), animated: true)
    }

    func collectionView(_ collectionView: UICollectionView, canFocusItemAt indexPath: IndexPath) -> Bool {
        // 头部整格不抢焦点，让里面的按钮可选。
        dataSource.itemIdentifier(for: indexPath)?.section != Section.header.rawValue
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath), let season else { return }
        if item.section == Section.episodes.rawValue, let episode = season.episodes.first(where: { $0.epID == item.id }) {
            let saved = BangumiProgress.load(seasonID: seasonID)
            play(episode, at: saved?.epID == episode.epID ? saved?.seconds ?? 0 : 0)
        } else if item.section == Section.seasons.rawValue, item.id != seasonID {
            present(BangumiDetailViewController(seasonID: item.id), animated: true)
        }
    }

    private func layout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] index, _ in
            let kind = self?.dataSource?.sectionIdentifier(for: index).flatMap(Section.init) ?? .header
            let size: NSCollectionLayoutSize = switch kind {
            case .header: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(560))
            case .episodes: .init(widthDimension: .absolute(360), heightDimension: .absolute(VideoCell.height(width: 360)))
            case .seasons: .init(widthDimension: .absolute(260), heightDimension: .absolute(PosterCell.height(width: 260)))
            }
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .fractionalHeight(1)))
            let section = NSCollectionLayoutSection(group: .horizontal(layoutSize: size, subitems: [item]))
            section.contentInsets = .init(top: kind == .header ? 0 : 30, leading: 0, bottom: 50, trailing: 0)
            if kind != .header {
                section.orthogonalScrollingBehavior = .continuous
                section.interGroupSpacing = 40
                section.boundarySupplementaryItems = [.init(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(46)),
                    elementKind: UICollectionView.elementKindSectionHeader, alignment: .top)]
            }
            return section
        }
    }
}

private final class HeaderCell: UICollectionViewCell {
    let play = UIButton(type: .system)
    private let info = UIButton(type: .system)
    private let poster = UIImageView()
    private let title = UILabel()
    private let meta = UILabel()
    private let summary = UILabel()
    private var url: URL?
    var onPlay: () -> Void = {}
    var onInfo: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        poster.contentMode = .scaleAspectFill
        poster.clipsToBounds = true
        poster.layer.cornerRadius = 16
        poster.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        title.font = .preferredFont(forTextStyle: .title2)
        title.numberOfLines = 2
        meta.font = .preferredFont(forTextStyle: .callout)
        meta.textColor = .secondaryLabel
        meta.numberOfLines = 2
        summary.font = .preferredFont(forTextStyle: .body)
        summary.numberOfLines = 4
        info.setTitle("详情", for: .normal)
        // 系统按钮未聚焦时默认白字，浅色背景上看不清。
        for button in [play, info] {
            button.setTitleColor(.label, for: .normal)
            button.setTitleColor(.black, for: .focused)
        }
        play.addAction(UIAction { [weak self] _ in self?.onPlay() }, for: .primaryActionTriggered)
        info.addAction(UIAction { [weak self] _ in self?.onInfo() }, for: .primaryActionTriggered)
        let buttons = UIStackView(arrangedSubviews: [play, info])
        buttons.spacing = 30
        let column = UIStackView(arrangedSubviews: [title, meta, summary, buttons])
        column.axis = .vertical; column.alignment = .leading; column.spacing = 24
        column.setCustomSpacing(40, after: summary)
        for view in [poster, column] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        NSLayoutConstraint.activate([
            poster.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            poster.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 20),
            poster.widthAnchor.constraint(equalToConstant: 390),
            poster.heightAnchor.constraint(equalToConstant: 520),
            column.leadingAnchor.constraint(equalTo: poster.trailingAnchor, constant: 80),
            column.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -80),
            column.centerYAnchor.constraint(equalTo: poster.centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ season: BangumiSeason, target: (episode: BangumiEpisode?, seconds: Int)) {
        title.text = season.title
        let score = season.score.map { String(format: "%.1f分", $0) } ?? ""
        meta.text = [score, season.areas.joined(separator: "/"), season.styles.joined(separator: " "),
                     season.pubTimeShow, season.newEpDesc, season.followText]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        summary.text = season.evaluate
        if let episode = target.episode {
            let resuming = target.seconds > 0 || episode.epID != season.episodes.first?.epID
            play.setTitle("\(resuming ? "继续播放" : "播放") \(episode.shortName)", for: .normal)
            play.isHidden = false
        } else {
            play.isHidden = true // 还没开播
        }
        url = season.cover.flatMap { URL(string: $0.absoluteString + "@480w_640h_1c.jpg") }
        guard let url else { return }
        Task { [weak self] in
            guard let image = await Thumbnails.load(url), let self, self.url == url else { return }
            poster.image = image
        }
    }
}

/// 长简介和制作名单：弹窗放不下（HIG › Alerts），用可滚动的覆盖页，按返回键关闭。
private final class InfoViewController: UIViewController {
    private let textView = UITextView()
    private let heading: String
    private let text: String

    init(title: String, text: String) {
        heading = title
        self.text = text
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
        blur.frame = view.bounds
        blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(blur)

        let title = UILabel()
        title.text = heading
        title.font = .preferredFont(forTextStyle: .title2)
        textView.text = text
        textView.font = .preferredFont(forTextStyle: .body)
        textView.textColor = .label
        textView.isSelectable = true // tvOS 上可选中才能获得焦点、用触控板滑动
        textView.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        for view in [title, textView] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            blur.contentView.addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 40),
            title.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            title.trailingAnchor.constraint(equalTo: textView.trailingAnchor),
            textView.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 30),
            textView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            textView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            textView.widthAnchor.constraint(equalToConstant: 1200),
        ])
    }

    /// 遥控器上下键（点按）不会自动滚动文本，这里补上。
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let step: CGFloat
        switch presses.first?.type {
        case .upArrow: step = -300
        case .downArrow: step = 300
        default: return super.pressesBegan(presses, with: event)
        }
        let limit = max(0, textView.contentSize.height - textView.bounds.height)
        textView.setContentOffset(CGPoint(x: 0, y: min(limit, max(0, textView.contentOffset.y + step))), animated: true)
    }
}
