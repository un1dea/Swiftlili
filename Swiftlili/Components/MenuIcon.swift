import AppKit
import SwiftliliKit

/// 右键菜单的图标。同一个动作在各处菜单里用同一个，和 iOS 长按菜单一致；新增菜单项从这里取，不要在页面里写符号名。
enum MenuIcon: String, CaseIterable {
    case open = "play.rectangle"
    case details = "info.circle"
    case user = "person.crop.circle"
    case live = "dot.radiowaves.left.and.right"
    case browser = "safari"
    case watchLater = "clock"
    case removeWatchLater = "clock.badge.xmark"
    case favorite = "star"
    case unfavorite = "star.slash"
    case folder
    case privateFolder = "lock"
    case newFolder = "folder.badge.plus"
    case link
    case copy = "doc.on.doc"
    case delete = "trash"
    case dislike = "hand.thumbsdown"
    case dislikeContent = "rectangle.slash"
    case dislikeUser = "person.fill.xmark"
    case undo = "arrow.uturn.backward"
    case want = "bookmark"
    case watching = "play.circle"
    case watched = "checkmark.circle"
    case unfollow = "heart.slash"

    /// 系统里没有的换成相近的：`clock.badge.xmark` 要 macOS 13。
    var symbol: String {
        if self == .removeWatchLater, #unavailable(macOS 13) { return "minus.circle" }
        return rawValue
    }

}

extension NSMenuItem {
    /// 设置图标。macOS 27 起系统默认不显示菜单图标，要逐项声明，所以不要直接写 `image`。
    func setIcon(_ icon: MenuIcon) {
        image = NSImage(systemSymbolName: icon.symbol, accessibilityDescription: nil)
        if #available(macOS 27, *) { preferredImageVisibility = .visible }
    }
}

extension DislikeReason {
    var icon: MenuIcon { self == .content ? .dislikeContent : .dislikeUser }
}

extension BangumiFollowStatus {
    var icon: MenuIcon {
        switch self {
        case .want: return .want
        case .watching: return .watching
        case .watched: return .watched
        }
    }
}
