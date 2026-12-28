import SwiftUI

/// 固定页头 + 从它下面滚过的内容：页头连同工具栏一起铺毛玻璃。
/// 内容顶到窗口上沿（工具栏高度由滚动视图自己内缩），只需再让出页头的高度。
struct PinnedHeaderPage<Header: View, Content: View>: View {
    var topPadding: CGFloat = 6
    var bottomPadding: CGFloat = 10
    @ViewBuilder var header: () -> Header
    /// 参数：页头高度、工具栏高度、滚动回调。
    @ViewBuilder var content: (CGFloat, CGFloat, @escaping (Bool) -> Void) -> Content
    @State private var headerHeight: CGFloat = 0
    /// 没滚动时页头看起来就是页面本身：毛玻璃一直垫着，上面盖一层页面底色，滚动后只淡掉这层底色。
    /// 不能让毛玻璃自己从透明淡入，手快时内容会在淡入完成前就滚到页头后面，露出几帧透明。
    @State private var scrolled = false

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .top) {
                content(headerHeight, proxy.safeAreaInsets.top) { value in
                    if value != scrolled { scrolled = value }
                }
                header()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, topPadding).padding(.bottom, bottomPadding)
                .background(GeometryReader { geo in
                    Color.clear.preference(key: PinnedHeaderHeightKey.self, value: geo.size.height)
                })
                .padding(.top, proxy.safeAreaInsets.top)
                .background(AppTheme.background.opacity(scrolled ? 0 : 1))
                .glassSurface(.bar, in: .rectangle)
                .animation(.easeOut(duration: 0.15), value: scrolled)
            }
            .onPreferenceChange(PinnedHeaderHeightKey.self) { headerHeight = $0 }
            .ignoresSafeArea(.container, edges: .top)
        }
    }
}

private struct PinnedHeaderHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
