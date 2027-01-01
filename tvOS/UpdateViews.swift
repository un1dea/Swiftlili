import UIKit
import SwiftliliKit

/// 首页网格上面的新版本提示条：能聚焦，按下才打开更新说明，不自动弹出。
final class UpdateBannerCell: UICollectionViewCell {
    private let icon = UIImageView(image: UIImage(systemName: "arrow.down.circle.fill"))
    private let title = UILabel()
    private let detail = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerRadius = 24
        contentView.layer.cornerCurve = .continuous
        icon.preferredSymbolConfiguration = .init(pointSize: 44, weight: .semibold)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        title.font = .systemFont(ofSize: 31, weight: .semibold)
        detail.font = .systemFont(ofSize: 25)
        detail.text = "看看更新了什么"
        detail.setContentHuggingPriority(.required, for: .horizontal)
        let stack = UIStackView(arrangedSubviews: [icon, title, detail])
        stack.alignment = .center; stack.spacing = 24
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -32),
            stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
        applyColors()
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(version: String) {
        title.text = "新版本 \(version) 来了"
        accessibilityLabel = "新版本 \(version)，看看更新了什么"
    }

    /// 主题粉 #FB7299。
    private static let pink = UIColor(red: 251 / 255, green: 114 / 255, blue: 153 / 255, alpha: 1)

    private func applyColors() {
        contentView.backgroundColor = isFocused ? .white : Self.pink.withAlphaComponent(0.28)
        icon.tintColor = Self.pink
        title.textColor = isFocused ? .black : .white
        detail.textColor = isFocused ? .darkGray : UIColor.white.withAlphaComponent(0.75)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations {
            self.applyColors()
            self.transform = self.isFocused ? CGAffineTransform(scaleX: 1.02, y: 1.02) : .identity
        }
    }
}

/// 新版本详情：左边更新说明，右边交流群二维码（电视上点不开链接，用手机扫）。
final class UpdateViewController: UIViewController {
    private let release: AppRelease
    private let done = UIButton(type: .system)
    private let skip = SkipButton(type: .system)

    init(release: AppRelease) {
        self.release = release
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [done] }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        overrideUserInterfaceStyle = .dark

        let title = label("Swiftlili \(release.version)", .title1)
        let subtitle = label("当前版本 \(AppRelease.currentVersion)", .headline, color: .secondaryLabel)
        let notes = ScrollingNotes(text: Self.text(release.noteLines), width: 960, maxHeight: 480)
        let hint = label("电视上不能直接更新：请用电脑打开 github.com/un1dea/Swiftlili 下载新版本，再重新安装。", .callout, color: .secondaryLabel)
        hint.numberOfLines = 0

        done.setTitle("知道了", for: .normal)
        done.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .primaryActionTriggered)
        skip.setTitle("不再提醒这个版本", for: .normal)
        skip.addAction(UIAction { [weak self] _ in
            self?.dismiss(animated: true) { UpdateReminder.shared.skip() }
        }, for: .primaryActionTriggered)
        let buttons = UIStackView(arrangedSubviews: [done, skip])
        buttons.spacing = 40

        let left = UIStackView(arrangedSubviews: [title, subtitle, notes, hint, buttons])
        left.axis = .vertical; left.alignment = .leading; left.spacing = 12
        left.setCustomSpacing(40, after: subtitle)
        left.setCustomSpacing(32, after: notes)
        left.setCustomSpacing(44, after: hint)

        let code = UIImageView(image: UIImage(named: "QRTelegram"))
        code.contentMode = .scaleAspectFit
        code.backgroundColor = .white
        code.layer.cornerRadius = 20
        code.clipsToBounds = true
        code.isAccessibilityElement = true
        code.accessibilityLabel = "Swiftlili 交流群二维码"
        let logo = UIImageView(image: UIImage(named: "IconTelegram"))
        let name = UIStackView(arrangedSubviews: [logo, label("Swiftlili 交流群", .headline)])
        name.alignment = .center; name.spacing = 16
        let right = UIStackView(arrangedSubviews: [name, code, label("用手机扫码加入", .body, color: .secondaryLabel)])
        right.axis = .vertical; right.alignment = .center; right.spacing = 24

        let stack = UIStackView(arrangedSubviews: [left, right])
        stack.alignment = .center; stack.spacing = 160
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            left.widthAnchor.constraint(equalToConstant: 960),
            code.widthAnchor.constraint(equalToConstant: 400),
            code.heightAnchor.constraint(equalToConstant: 400),
            logo.widthAnchor.constraint(equalToConstant: 44),
            logo.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        // 从说明往下先到「知道了」：按位置算会落到「不再提醒」上，容易误按。
        skip.acceptsFocus = !(context.nextFocusedView is ScrollingNotes)
    }

    private func label(_ text: String, _ style: UIFont.TextStyle, color: UIColor = .label) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: style)
        label.textColor = color
        return label
    }

    private static func text(_ lines: [AppRelease.NoteLine]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 4
            style.paragraphSpacing = 12
            var text = line.text
            if line.kind == .item {
                text = "•\t" + text
                style.tabStops = [NSTextTab(textAlignment: .left, location: 30)]
                style.headIndent = 30
            }
            if line.kind == .heading || line.kind == .group, index > 0 { style.paragraphSpacingBefore = 16 }
            result.append(NSAttributedString(string: (index == 0 ? "" : "\n") + text, attributes: [
                .font: UIFont.systemFont(ofSize: line.kind == .heading ? 27 : 31, weight: line.kind == .heading || line.kind == .group ? .semibold : .regular),
                .foregroundColor: line.kind == .heading ? UIColor.secondaryLabel : .label,
                .paragraphStyle: style,
            ]))
        }
        return result
    }
}

private final class SkipButton: UIButton {
    var acceptsFocus = true
    override var canBecomeFocused: Bool { acceptsFocus && super.canBecomeFocused }
}

/// 高度跟着内容走；超过上限才能聚焦，上下键先滚文字，滚到头焦点再离开。
private final class ScrollingNotes: UITextView {
    private let overflows: Bool

    init(text: NSAttributedString, width: CGFloat, maxHeight: CGFloat) {
        let measure = UITextView()
        measure.textContainerInset = .zero
        measure.textContainer.lineFragmentPadding = 0
        measure.attributedText = text
        let height = ceil(measure.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        overflows = height > maxHeight
        super.init(frame: .zero, textContainer: nil)
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        attributedText = text
        backgroundColor = .clear
        isSelectable = overflows
        isScrollEnabled = true
        isUserInteractionEnabled = overflows   // tvOS 上默认关着，不开就聚焦不了
        panGestureRecognizer.allowedTouchTypes = [UITouch.TouchType.indirect.rawValue as NSNumber]
        isHidden = text.length == 0
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            heightAnchor.constraint(equalToConstant: min(height, maxHeight)),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override var canBecomeFocused: Bool { overflows }

    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        guard context.previouslyFocusedItem === self else { return super.shouldUpdateFocus(in: context) }
        let bottom = max(0, contentSize.height - bounds.height)
        let step = bounds.height * 0.6
        if context.focusHeading.contains(.down), contentOffset.y < bottom - 1 {
            setContentOffset(CGPoint(x: 0, y: min(bottom, contentOffset.y + step)), animated: true)
            return false
        }
        if context.focusHeading.contains(.up), contentOffset.y > 1 {
            setContentOffset(CGPoint(x: 0, y: max(0, contentOffset.y - step)), animated: true)
            return false
        }
        return super.shouldUpdateFocus(in: context)
    }

    /// 聚焦时右侧滚动条闪一下，提示下面还有内容。
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = isFocused
        coordinator.addCoordinatedAnimations { self.backgroundColor = focused ? UIColor.white.withAlphaComponent(0.08) : .clear }
        if focused { flashScrollIndicators() }
    }
}
