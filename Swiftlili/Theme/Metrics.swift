import CoreGraphics

enum Metrics {
    static let sidebarExpanded: CGFloat = 200
    static let sidebarCollapsed: CGFloat = 72
    /// 视频页右侧栏（评论 / 相关推荐）宽度，两个标签共用。
    static let videoSidePaneWidth: CGFloat = 260
    /// 右侧卡片距窗口右缘的边距。
    static let sidePaneTrailingMargin: CGFloat = 12
    static let toolbarHeight: CGFloat = 60
    static let windowControlsInset: CGFloat = 52
    /// 侧边栏展开时，红绿灯下面放 Logo 字标多出来的一行高度。
    static let sidebarLogoRowHeight: CGFloat = 32
    static let pagePadding: CGFloat = 24
    static let cardSpacing: CGFloat = 14
    static let thumbnailRadius: CGFloat = 9
    static let videoThumbnailAspectRatio: CGFloat = 16.0 / 9.0
}
