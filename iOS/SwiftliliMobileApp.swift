import AVFoundation
import SwiftUI
import SwiftliliKit

@main
struct SwiftliliMobileApp: App {
    @StateObject private var session = SessionModel()

    init() {
        // 点播是"媒体播放"：即使静音开关打开也要出声，并允许画中画 / AirPlay。
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        // 分段控件选中态用哔哩哔哩粉（强调色），文字白色；液态玻璃滑块拖动经过目标时变为透明玻璃，
        // 把 highlighted 态文字设为粉色，避免白字叠在浅色轨道上看不清。
        let pink = UIColor(named: "AccentColor") ?? .systemPink
        let segmented = UISegmentedControl.appearance()
        segmented.selectedSegmentTintColor = pink
        segmented.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .selected)
        segmented.setTitleTextAttributes([.foregroundColor: pink], for: .highlighted)
        segmented.setTitleTextAttributes([.foregroundColor: pink], for: [.selected, .highlighted])
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                .task { await session.restore() }
        }
    }
}

/// 登录状态。与 macOS 版共用 `AuthService`（凭据存在应用沙盒里）。
@MainActor
final class SessionModel: ObservableObject {
    @Published var user: AuthenticatedUser?
    @Published var isRestoring = true

    func restore() async {
        defer { isRestoring = false }
        user = try? await AuthService.shared.restoreSession()
    }

    func logOut() {
        Task {
            try? await AuthService.shared.logout()
            user = nil
        }
    }
}
