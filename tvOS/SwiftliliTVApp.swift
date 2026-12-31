import AVFoundation
import SwiftUI
import UIKit
import SwiftliliKit

@main
struct SwiftliliTVApp: App {
    var body: some Scene {
        WindowGroup { RootTabs().ignoresSafeArea() }
    }
}

/// 整个界面是 UIKit：tvOS 的焦点引擎、标签栏随滚动收起都是现成的，长列表用 `UICollectionView`。
private struct RootTabs: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UITabBarController {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        let pages: [(String, UIViewController)] = [
            ("首页", FeedViewController(source: .recommended)),
            ("热门", FeedViewController(source: .popular)),
            ("动态", FeedViewController(source: .dynamic)),
            ("关注", FollowingViewController()),
            ("直播", LiveViewController()),
            ("番剧", BangumiViewController()),
            ("资料库", LibraryViewController()),
            ("搜索", makeSearchPage()),
            ("账号", AccountViewController()),
        ]
        let tabs = UITabBarController()
        tabs.viewControllers = pages.map { title, page in
            // 搜索按系统惯例用放大镜图标。系统给的默认尺寸比旁边的文字小一圈，按标签文字的大小给。
            page.tabBarItem = title == "搜索"
                ? UITabBarItem(title: nil, image: UIImage(systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .semibold)), selectedImage: nil)
                : UITabBarItem(title: title, image: nil, selectedImage: nil)
            if title == "搜索" { page.tabBarItem.accessibilityLabel = title }
            return page
        }
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-debugSeason"), args.indices.contains(i + 1), let id = Int64(args[i + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { tabs.present(BangumiDetailViewController(seasonID: id), animated: false) }
        }
        if let i = args.firstIndex(of: "-debugTab"), args.indices.contains(i + 1), let n = Int(args[i + 1]) { tabs.selectedIndex = n }
        if args.contains("-debugAbout") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { tabs.present(AboutViewController(), animated: false) }
        }
        if let i = args.firstIndex(of: "-debugOpenVideo"), args.indices.contains(i + 1) {
            var video = Video(id: args[i + 1], title: "", creator: "", views: "", published: "", duration: "", thumbnailURL: nil, ownerID: nil)
            if let j = args.firstIndex(of: "-debugSeek"), args.indices.contains(j + 1) { video.resumeSeconds = Int(args[j + 1]) }
            let target = video
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { tabs.present(PlayerViewController(video: target), animated: false) }
        }
        if let i = args.firstIndex(of: "-debugOpenLive"), args.indices.contains(i + 1), let id = Int64(args[i + 1]) {
            let room = Video.live(roomID: id, title: "", anchor: "", online: 0, area: "", cover: nil, uid: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { tabs.present(LivePlayerViewController(room: room, rooms: []), animated: false) }
        }
        #endif
        Task { await Session.shared.restore() }
        return tabs
    }

    func updateUIViewController(_ controller: UITabBarController, context: Context) {}
}

/// 登录状态。变化时发通知，历史页和账号页据此刷新。
@MainActor
final class Session {
    static let shared = Session()
    static let didChange = Notification.Name("SessionDidChange")
    private(set) var isRestoring = true
    private(set) var user: AuthenticatedUser? {
        didSet { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }

    var isSignedIn: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-debugFakeLibrary") { return true }
        #endif
        return user != nil
    }

    func restore() async {
        let restored = try? await AuthService.shared.restoreSession()
        isRestoring = false
        user = restored
    }

    func signedIn(_ user: AuthenticatedUser) { self.user = user }

    func logOut() {
        Task {
            try? await AuthService.shared.logout()
            user = nil
        }
    }
}
