import AppKit
import SwiftliliKit

struct SearchUserRow: Identifiable, Equatable {
    let user: SearchUser
    var id: Int64 { user.mid }
    static func == (a: Self, b: Self) -> Bool {
        a.user.mid == b.user.mid && a.user.uname == b.user.uname && a.user.usign == b.user.usign
            && a.user.upic == b.user.upic && a.user.fans == b.user.fans && a.user.videos == b.user.videos
    }
}

/// UP 主搜索结果的一行：头像 + 名字 / 简介 / 粉丝与视频数。
final class SearchUserRowView: RowCellView, RowListCell {
    private let avatar = NSView()
    private let name = NSTextField(labelWithString: "")
    private let sign = NSTextField(labelWithString: "")
    private let stats = NSTextField(labelWithString: "")
    private let chevron = NSImageView()
    private var avatarURL: URL?
    private var imageTask: Task<Void, Never>?

    static func height(of item: SearchUserRow, width: CGFloat) -> CGFloat { 76 }

    required init(frame: NSRect) {
        super.init(frame: frame)
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        avatar.wantsLayer = true
        avatar.layer?.cornerRadius = 26
        avatar.layer?.masksToBounds = true
        avatar.layer?.contentsGravity = .resizeAspectFill
        name.font = .systemFont(ofSize: 13, weight: .bold)
        sign.font = .systemFont(ofSize: 11)
        stats.font = .systemFont(ofSize: 10)
        sign.textColor = .secondaryLabelColor
        stats.textColor = .secondaryLabelColor
        for label in [name, sign, stats] { label.lineBreakMode = .byTruncatingTail }
        chevron.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        chevron.contentTintColor = .tertiaryLabelColor
        [avatar, name, sign, stats, chevron].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ item: SearchUserRow) {
        let user = item.user
        name.stringValue = user.uname
        sign.stringValue = user.usign?.isEmpty == false ? user.usign! : "暂无简介"
        stats.stringValue = "\(user.fans ?? 0) 粉丝 · \(user.videos ?? 0) 视频"
        setAccessibilityLabel("\(user.uname)，\(stats.stringValue)")
        let raw = user.upic
        loadAvatar(URL(string: raw.hasPrefix("//") ? "https:\(raw)" : raw.replacingOccurrences(of: "http://", with: "https://")))
    }

    private func loadAvatar(_ url: URL?) {
        guard url != avatarURL else { return }
        imageTask?.cancel()
        avatarURL = url
        avatar.layer?.contents = url.flatMap { ImageRepository.shared.cachedImage(for: $0, maximumPixelSize: 128) }
        guard let url, avatar.layer?.contents == nil else { return }
        imageTask = Task { [weak self] in
            guard let image = try? await ImageRepository.shared.image(for: url, maximumPixelSize: 128),
                  !Task.isCancelled, let self, self.avatarURL == url else { return }
            self.avatar.layer?.contents = image
        }
    }

    override func recycle() {
        super.recycle()
        imageTask?.cancel()
        avatarURL = nil
        avatar.layer?.contents = nil
    }

    override func layout() {
        super.layout()
        avatar.frame = NSRect(x: 12, y: 12, width: 52, height: 52)
        chevron.frame = NSRect(x: bounds.width - 26, y: bounds.midY - 8, width: 14, height: 16)
        let width = max(chevron.frame.minX - 78 - 10, 0)
        name.frame = NSRect(x: 76, y: 12, width: width, height: 17)
        sign.frame = NSRect(x: 76, y: 32, width: width, height: 15)
        stats.frame = NSRect(x: 76, y: 50, width: width, height: 14)
    }

    override func hoverChanged() { needsDisplay = true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(hovering ? 0.08 : 0.05).cgColor
        avatar.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
    }
}
