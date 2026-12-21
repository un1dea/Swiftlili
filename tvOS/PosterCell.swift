import UIKit
import SwiftliliKit


/// tvOS 26 起，封面的圆角 / 放大不再交给旧的焦点图片效果（`adjustsImageWhenAncestorFocused` +
/// `masksFocusEffectToContents`）：那套按内容遮罩的圆角在 26 上不生效，卡片是方的，
/// 焦点状态也会残留。26 上改为自己裁圆角、自己做放大；旧系统保持原样（视差效果更好）。
enum CoverStyle {
    static var usesCustomFocus: Bool {
        if #available(tvOS 26.0, *) { return true }
        return false
    }

    static func configure(_ cover: UIImageView, radius: CGFloat) {
        cover.layer.cornerRadius = radius
        cover.layer.cornerCurve = .continuous
        cover.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        if usesCustomFocus {
            cover.clipsToBounds = true
            cover.adjustsImageWhenAncestorFocused = false
        } else {
            cover.masksFocusEffectToContents = true
            cover.adjustsImageWhenAncestorFocused = true
        }
    }

    /// 角标 / 进度条的承载层：旧系统放进浮动层跟着放大，26 直接放在（已裁圆角的）封面上。
    static func overlayHost(of cover: UIImageView) -> UIView {
        usesCustomFocus ? cover : CoverStyle.overlayHost(of: cover)
    }

    static func applyFocus(_ cover: UIImageView, focused: Bool) {
        guard usesCustomFocus else { return }
        cover.transform = focused ? CGAffineTransform(scaleX: 1.1, y: 1.1) : .identity
    }
}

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
        CoverStyle.configure(cover, radius: 12)
        title.font = .systemFont(ofSize: 29, weight: .semibold)
        detail.font = .systemFont(ofSize: 24)
        detail.textColor = .secondaryLabel
        for view in [cover, title, detail] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        // 角标放进浮动层，跟着封面一起放大。
        badge.translatesAutoresizingMaskIntoConstraints = false
        CoverStyle.overlayHost(of: cover).addSubview(badge)
        NSLayoutConstraint.activate([
            cover.topAnchor.constraint(equalTo: contentView.topAnchor),
            cover.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            cover.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            cover.heightAnchor.constraint(equalTo: cover.widthAnchor, multiplier: 4.0 / 3),
            badge.topAnchor.constraint(equalTo: CoverStyle.overlayHost(of: cover).topAnchor, constant: 10),
            badge.trailingAnchor.constraint(equalTo: CoverStyle.overlayHost(of: cover).trailingAnchor, constant: -10),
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
            CoverStyle.applyFocus(cover, focused: isFocused)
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
