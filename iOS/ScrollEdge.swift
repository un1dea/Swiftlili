import SwiftUI
import UIKit

/// 首页列表与浮在它上面的搜索框之间的连线。
@MainActor
final class ScrollEdgeLink: ObservableObject {
    weak var scrollView: UIScrollView? { didSet { onChange?() } }
    var onChange: (() -> Void)?
}

/// iOS 26 的系统滚动边缘效果：告诉系统「这块区域浮在列表上面」，模糊由系统画。
///
/// 用在首页和 UP 主页（单个列表、上面没有横条）：效果绑在某一个列表上，分页页面翻到一半会缺半边，
/// 那些页面用 `TopScrim` 的固定毛玻璃。
@available(iOS 26.0, *)
struct ScrollEdgeElement: UIViewRepresentable {
    let link: ScrollEdgeLink

    func makeUIView(context: Context) -> Container {
        let view = Container()
        view.attach(link)
        return view
    }

    func updateUIView(_ view: Container, context: Context) {}

    final class Container: UIView {
        private let interaction = UIScrollEdgeElementContainerInteraction()
        /// 系统按容器里的元素决定效果范围：放一个铺满的空白标签。
        private let element = UILabel()

        func attach(_ link: ScrollEdgeLink) {
            isUserInteractionEnabled = false
            element.text = " "
            addSubview(element)
            interaction.edge = .top
            interaction.scrollView = link.scrollView
            addInteraction(interaction)
            link.onChange = { [weak self, weak link] in self?.interaction.scrollView = link?.scrollView }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            element.frame = bounds
        }
    }
}
