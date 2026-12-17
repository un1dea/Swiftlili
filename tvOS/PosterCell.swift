import UIKit
import SwiftliliKit

/// 番剧海报卡片（2:3，服务端给的封面是 3:4 左右，裁切填充）：角标 + 标题 + 一行进度/评分。
final class PosterCell: UICollectionViewCell {
    private let cover = UIImageView()
    private let badge = BadgeLabel()
    private let title = UILabel()
    private let detail = UILabel()
    private var url: URL?

    override init(frame: CGRect) {
        super.init(frame: frame)
        cover.contentMode = .scaleAspectFill
        cover.layer.cornerRadius = 12
        cover.masksFocusEffectToContents = true
        cover.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        cover.adjustsImageWhenAncestorFocused = true
        title.font = .systemFont(ofSize: 29, weight: .semibold)
        detail.font = .systemFont(ofSize: 24)
        detail.textColor = .secondaryLabel
        for view in [cover, title, detail] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        // 角标放进浮动层，跟着封面一起放大。
        badge.translatesAutoresizingMaskIntoConstraints = false
        cover.overlayContentView.addSubview(badge)
        NSLayoutConstraint.activate([
            cover.topAnchor.constraint(equalTo: contentView.topAnchor),
            cover.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            cover.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            cover.heightAnchor.constraint(equalTo: cover.widthAnchor, multiplier: 4.0 / 3),
            badge.topAnchor.constraint(equalTo: cover.overlayContentView.topAnchor, constant: 10),
            badge.trailingAnchor.constraint(equalTo: cover.overlayContentView.trailingAnchor, constant: -10),
            title.topAnchor.constraint(equalTo: cover.bottomAnchor, constant: 22),
            title.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            title.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
            detail.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations { [self] in
            let shift = isFocused ? CGAffineTransform(translationX: 0, y: 20) : .identity
            title.transform = shift
            detail.transform = shift
        }
    }

    static func height(width: CGFloat) -> CGFloat { (width * 4 / 3).rounded(.up) + 100 }

    func configure(_ card: BangumiCard, showsRank: Bool = false) {
        title.text = showsRank ? card.rank.map { "\($0). \(card.title)" } ?? card.title : card.title
        let score = card.score.isEmpty ? "" : (card.score.hasSuffix("分") ? card.score : card.score + "分")
        detail.text = [score, card.subtitle].filter { !$0.isEmpty }.joined(separator: " · ")
        badge.text = card.badge
        badge.isHidden = card.badge.isEmpty
        url = card.cover.flatMap { URL(string: $0.absoluteString + "@480w_640h_1c.jpg") }
        cover.image = url.flatMap { Thumbnails.cache.object(forKey: $0 as NSURL) }
        guard cover.image == nil, let url else { return }
        Task { [weak self] in
            guard let image = await Thumbnails.load(url), let self, self.url == url else { return }
            self.cover.image = image
        }
    }
}

final class BadgeLabel: UILabel {
    override init(frame: CGRect) {
        super.init(frame: frame)
        font = .systemFont(ofSize: 22, weight: .semibold)
        textColor = .white
        textAlignment = .center
        backgroundColor = UIColor(red: 0.98, green: 0.45, blue: 0.6, alpha: 1)
        layer.cornerRadius = 8
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + 20, height: size.height + 8)
    }
}
