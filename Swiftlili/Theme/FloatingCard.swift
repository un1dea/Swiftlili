import SwiftUI

extension View {
    /// 浮起来的圆角卡片：实色底 + 发丝描边 + 两层很轻的投影（一层贴边、一层柔散）。
    ///
    /// 内容先按圆角裁切，再在**外面**铺底板和投影 —— 顺序反过来，投影会被一起裁掉。
    /// 直播间的消息卡片、视频页右侧栏共用这一套，两个页面的卡片才是同一种质感。
    func floatingCard(cornerRadius: CGFloat = 24) -> some View {
        clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(AppTheme.cardBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(AppTheme.separator.opacity(0.55), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.05), radius: 3, y: 1)
                    .shadow(color: .black.opacity(0.08), radius: 24, y: 10)
            }
    }
}
