import SwiftUI

/// 视频页、直播间的大标题：逐行填满再换行。
/// 系统默认为了避免末行太短，会把上一行末尾的字提前挪下来，中文标题右边就空出一大截；
/// SwiftUI 的 `Text` 关不掉这个策略，所以用 `UILabel`。
struct PageTitle: UIViewRepresentable {
    let text: String
    var lines = 0

    init(_ text: String, lines: Int = 0) {
        self.text = text
        self.lines = lines
    }

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.lineBreakStrategy = []
        label.lineBreakMode = .byTruncatingTail
        label.font = UIFontMetrics(forTextStyle: .title3).scaledFont(for: .systemFont(ofSize: 20, weight: .semibold))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.accessibilityTraits = .header
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        label.numberOfLines = lines
        label.text = text
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let fit = uiView.sizeThatFits(CGSize(width: width ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        return CGSize(width: width ?? ceil(fit.width), height: ceil(fit.height))
    }
}
