import UIKit

/// 关于页（账号页的按钮弹出）。电视上点不开链接，群组和赞助都用手机扫码。
final class AboutViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        overrideUserInterfaceStyle = .dark

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let title = label("Swiftlili \(version)", .title1)
        let subtitle = label("非官方第三方哔哩哔哩客户端 · github.com/un1dea/Swiftlili", .headline, color: .secondaryLabel)

        let codes = UIStackView(arrangedSubviews: [
            card("QRTelegram", title: "Telegram 群组", hint: "用手机扫码加入"),
            card("QRWeChat", title: "赞助支持", hint: "用微信扫一扫，完全自愿"),
        ])
        codes.spacing = 200

        let done = UIButton(type: .system)
        done.setTitle("完成", for: .normal)
        done.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .primaryActionTriggered)

        let stack = UIStackView(arrangedSubviews: [title, subtitle, codes, done])
        stack.axis = .vertical; stack.alignment = .center; stack.spacing = 20
        stack.setCustomSpacing(70, after: subtitle)
        stack.setCustomSpacing(70, after: codes)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }

    private func label(_ text: String, _ style: UIFont.TextStyle, color: UIColor = .label) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: style)
        label.textColor = color
        return label
    }

    private func card(_ name: String, title: String, hint: String) -> UIView {
        let image = UIImageView(image: UIImage(named: name))
        image.contentMode = .scaleAspectFit
        image.backgroundColor = .white
        image.layer.cornerRadius = 20
        image.clipsToBounds = true
        image.isAccessibilityElement = true
        image.accessibilityLabel = title + "二维码"
        NSLayoutConstraint.activate([
            image.widthAnchor.constraint(equalToConstant: 400),
            image.heightAnchor.constraint(equalToConstant: 400),
        ])
        let stack = UIStackView(arrangedSubviews: [label(title, .headline), image, label(hint, .body, color: .secondaryLabel)])
        stack.axis = .vertical; stack.alignment = .center; stack.spacing = 24
        return stack
    }
}
