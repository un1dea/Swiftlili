import Combine
import CoreImage.CIFilterBuiltins
import UIKit
import SwiftliliKit

/// 视频快结束时的「接下来播放」提示，默认开。
enum UpNextSetting {
    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: "showsUpNext") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "showsUpNext") }
    }
}

/// 「我的」：没登录时显示扫码二维码，登录后显示账号和退出按钮。
@MainActor
final class AccountViewController: UIViewController {
    private let login = LoginViewModel()
    private var observers = Set<AnyCancellable>()
    private let image = UIImageView()
    private let avatar = UIImageView()
    private var avatarURL: URL?
    private let heading = UILabel()
    private let subtitle = UILabel()
    private let vipBadge = VIPBadge()
    private let button = UIButton(type: .system)
    private let upNext = UIButton(type: .system)
    private let about = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        image.contentMode = .scaleAspectFit
        image.layer.magnificationFilter = .nearest
        image.backgroundColor = .white
        image.layer.cornerRadius = 20
        image.clipsToBounds = true
        avatar.contentMode = .scaleAspectFill
        avatar.layer.cornerRadius = 120
        avatar.clipsToBounds = true
        avatar.tintColor = .secondaryLabel
        heading.font = .preferredFont(forTextStyle: .title2)
        subtitle.font = .preferredFont(forTextStyle: .headline)
        subtitle.textColor = .secondaryLabel
        button.addAction(UIAction { [weak self] _ in self?.primaryAction() }, for: .primaryActionTriggered)
        showUpNextTitle()
        upNext.addAction(UIAction { [weak self] _ in
            UpNextSetting.isOn.toggle()
            self?.showUpNextTitle()
        }, for: .primaryActionTriggered)
        about.setTitle("关于 Swiftlili", for: .normal)
        about.addAction(UIAction { [weak self] _ in self?.present(AboutViewController(), animated: true) }, for: .primaryActionTriggered)
        // 并成一排：竖着放，登录二维码过期多出一个按钮时会顶到标签栏。
        let options = UIStackView(arrangedSubviews: [upNext, about])
        options.spacing = 40
        let stack = UIStackView(arrangedSubviews: [image, avatar, heading, subtitle, vipBadge, button, options])
        stack.axis = .vertical; stack.alignment = .center; stack.spacing = 30
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 420),
            image.heightAnchor.constraint(equalToConstant: 420),
            avatar.widthAnchor.constraint(equalToConstant: 240),
            avatar.heightAnchor.constraint(equalToConstant: 240),
        ])
        login.$qrContent.receive(on: DispatchQueue.main).sink { [weak self] content in
            guard let self, Session.shared.user == nil else { return }
            image.image = content.flatMap(Self.qrCode)
        }.store(in: &observers)
        login.$state.receive(on: DispatchQueue.main).sink { [weak self] state in
            guard let self, Session.shared.user == nil else { return }
            subtitle.text = state.message
            switch state {
            case .expired, .failure: button.isHidden = false
            default: button.isHidden = true
            }
        }.store(in: &observers)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: Session.didChange, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        refresh()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        login.stop()
    }

    @objc private func refresh() {
        let user = Session.shared.user
        if let user {
            login.stop()
            heading.text = user.name
            subtitle.text = user.vipTitle
            // 会员用粉底胶囊（与 Mac 端一致）代替灰字。
            vipBadge.text = user.vipTitle
            vipBadge.isHidden = !user.isVIP
            subtitle.isHidden = user.isVIP
            button.setTitle("退出登录", for: .normal)
            button.isHidden = false
            image.isHidden = true
            avatar.isHidden = false
            showAvatar(user.avatarURL)
        } else {
            avatar.isHidden = true
            vipBadge.isHidden = true
            subtitle.isHidden = false
            avatarURL = nil
            heading.text = "扫码登录"
            button.setTitle("刷新二维码", for: .normal)
            image.isHidden = false
            if Session.shared.isRestoring { subtitle.text = "正在恢复登录…"; button.isHidden = true }
            else if viewIfLoaded?.window != nil { startLogin() }
        }
    }

    private func showAvatar(_ source: URL?) {
        let url = source.flatMap {
            URL(string: $0.absoluteString.replacingOccurrences(of: "http://", with: "https://") + "@480w_480h_1c.jpg")
        }
        guard url != avatarURL || url == nil else { return }
        avatarURL = url
        avatar.image = UIImage(systemName: "person.crop.circle.fill")
        guard let url else { return }
        Task { [weak self] in
            let loaded = await Thumbnails.load(url)
            guard let self, avatarURL == url else { return }
            // 没拉到就清掉记录，下次进页面再试。
            if let loaded { avatar.image = loaded } else { avatarURL = nil }
        }
    }

    private func showUpNextTitle() {
        upNext.setTitle("“接下来播放”提示：\(UpNextSetting.isOn ? "开" : "关")", for: .normal)
    }

    private func startLogin() {
        login.start { Session.shared.signedIn($0) }
    }

    private func primaryAction() {
        guard Session.shared.user != nil else { return startLogin() }
        // 遥控器上容易误按，退出后要重新扫码，先确认一下。
        let alert = UIAlertController(title: "退出登录？", message: "再次使用需要重新扫码。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "退出登录", style: .destructive) { _ in Session.shared.logOut() })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private static func qrCode(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(output, from: output.extent.insetBy(dx: -20, dy: -20)) else { return nil }
        return UIImage(cgImage: cg)
    }
}

private final class VIPBadge: UILabel {
    override init(frame: CGRect) {
        super.init(frame: frame)
        font = .preferredFont(forTextStyle: .headline)
        textColor = .white
        textAlignment = .center
        backgroundColor = UIColor(red: 0.98, green: 0.45, blue: 0.6, alpha: 1)   // 主题色 #FB7299（tvOS 没有 AccentColor 资源）
        clipsToBounds = true
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + 36, height: size.height + 12)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}
