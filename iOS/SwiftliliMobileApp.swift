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

/// 原生 `UISegmentedControl` 包装：保留 iOS 26 液态玻璃拖动特效，同时在手指按住拖动滑块期间
/// 把选中项文字切为粉色（避免透明玻璃滑块经过时出现白底白字），松手落位后恢复粉底白字。
struct BiliSegmentedPicker<Item: Hashable>: UIViewRepresentable {
    let items: [Item]
    let title: (Item) -> String
    @Binding var selection: Item

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> TrackingSegmentedControl {
        let control = TrackingSegmentedControl(items: items.map(title))
        let pink = UIColor(named: "AccentColor") ?? .systemPink
        control.selectedSegmentTintColor = pink
        control.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .selected)
        control.setTitleTextAttributes([.foregroundColor: pink], for: .highlighted)
        control.setTitleTextAttributes([.foregroundColor: pink], for: [.selected, .highlighted])
        if let idx = items.firstIndex(of: selection) {
            control.selectedSegmentIndex = idx
        }
        control.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        return control
    }

    func updateUIView(_ control: TrackingSegmentedControl, context: Context) {
        context.coordinator.parent = self
        if let idx = items.firstIndex(of: selection), control.selectedSegmentIndex != idx {
            control.selectedSegmentIndex = idx
        }
    }

    final class Coordinator: NSObject {
        var parent: BiliSegmentedPicker
        init(parent: BiliSegmentedPicker) { self.parent = parent }

        @objc func changed(_ sender: UISegmentedControl) {
            let idx = sender.selectedSegmentIndex
            guard parent.items.indices.contains(idx) else { return }
            let chosen = parent.items[idx]
            if parent.selection != chosen {
                parent.selection = chosen
            }
        }
    }
}

final class TrackingSegmentedControl: UISegmentedControl, UIGestureRecognizerDelegate {
    private let accent = UIColor(named: "AccentColor") ?? .systemPink

    override init(items: [Any]?) {
        super.init(items: items)
        installTouchObserver()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        installTouchObserver()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func installTouchObserver() {
        let touch = UILongPressGestureRecognizer(target: self, action: #selector(handleTouch(_:)))
        touch.minimumPressDuration = 0
        touch.cancelsTouchesInView = false
        touch.delaysTouchesBegan = false
        touch.delaysTouchesEnded = false
        touch.delegate = self
        addGestureRecognizer(touch)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    @objc private func handleTouch(_ gr: UILongPressGestureRecognizer) {
        switch gr.state {
        case .began, .changed:
            setDraggingAppearance(true)
        case .ended, .cancelled, .failed:
            setDraggingAppearance(false)
        default:
            break
        }
    }

    private func setDraggingAppearance(_ dragging: Bool) {
        let selectedColor: UIColor = dragging ? accent : .white
        setTitleTextAttributes([.foregroundColor: selectedColor], for: .selected)
        setTitleTextAttributes([.foregroundColor: accent], for: .highlighted)
        setTitleTextAttributes([.foregroundColor: accent], for: [.selected, .highlighted])
    }
}

func dismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}
