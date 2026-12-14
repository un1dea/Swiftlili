import AVKit
import Combine
import SwiftUI
import SwiftliliKit

/// 视频页的数据：详情 + 取流 + 播放器。取流 / 本机 HLS 桥与 macOS 版是同一份代码（`SwiftliliKit`）。
@MainActor
final class VideoPageModel: ObservableObject {
    let bvid: String
    @Published var detail: VideoDetailPayload?
    @Published var player: AVPlayer?
    @Published var pageIndex = 0
    /// 画面宽高比：按视频本身的比例排版，4:3 的老视频就不会左右留黑边。
    @Published var aspectRatio: CGFloat = 16 / 9
    let danmaku = DanmakuSession()
    @Published var errorMessage: String?
    @Published var isPreparing = false
    private var statusObserver: AnyCancellable?

    init(bvid: String) { self.bvid = bvid }

    func load() async {
        // 切到别的标签再回来：详情还在、播放器没了（或没起来）→ 只需要重新取流，不用重新拉详情。
        if detail != nil {
            if player == nil, !isPreparing { await play(pageIndex: pageIndex) }
            return
        }
        do {
            let response = try await APIClient.shared.send(VideoDetailEndpoint(bvid: bvid))
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            detail = data
            await play(pageIndex: 0)
        } catch is CancellationError {
            // 切标签 / 离开页面会取消正在进行的取流：不是错误，回来时 `load()` 会重新开始。
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func play(pageIndex index: Int) async {
        guard let detail, detail.pages.indices.contains(index) else { return }
        pageIndex = index
        isPreparing = true; errorMessage = nil
        defer { isPreparing = false }
        do {
            let cid = detail.pages[index].cid
            let streams = try await PlaybackService.shared.streamCandidates(bvid: bvid, cid: cid, quality: 80)
            guard let (video, audio) = streams.first else {
                throw APIError.server(code: -1, message: "没有可用的播放地址")
            }
            if let stream = CodecSelector.video(from: streams.payload.dash.video, quality: streams.payload.quality),
               let w = stream.width, let h = stream.height, w > 0, h > 0 {
                aspectRatio = min(max(CGFloat(w) / CGFloat(h), 1.0), 2.4)
            }
            let master = try await LocalHLSBridge.shared.prepare(video: video, audio: audio, headers: Self.streamHeaders())
            let item = AVPlayerItem(asset: AVURLAsset(url: master))
            statusObserver = item.publisher(for: \.status).sink { [weak self] status in
                guard status == .failed else { return }
                Task { @MainActor in self?.errorMessage = item.error?.localizedDescription ?? "播放失败" }
            }
            player?.pause()
            let next = AVPlayer(playerItem: item)
            player = next
            danmaku.start(cid: cid, duration: TimeInterval(detail.pages[index].duration), player: next)
            next.play()
        } catch is CancellationError {
            // 切标签 / 离开页面会取消正在进行的取流：不是错误，回来时 `load()` 会重新开始。
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 离开页面（切标签、被盖住）：只暂停，回来时进度还在。
    func pause() { player?.pause() }

    func stop() {
        danmaku.stop()
        player?.pause()
        player = nil
        statusObserver = nil
    }

    /// 取流要带会话 Cookie（登录态下是高码率流，服务端会校验）。只带 bilibili 域，且值里有逗号就不带。
    private static func streamHeaders() -> [String: String] {
        let cookies = (HTTPCookieStorage.shared.cookies ?? []).filter { $0.domain.hasSuffix("bilibili.com") }
        // CDN 要求 Referer / User-Agent（与 macOS 版 `AVPlayerCore` 一致），登录态下再带 Cookie。
        var headers = [
            "Referer": "https://www.bilibili.com/",
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
        ]
        let value = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        if !cookies.isEmpty, !value.contains(",") { headers["Cookie"] = value }
        return headers
    }
}

struct VideoScreen: View {
    let video: Video
    @StateObject private var model: VideoPageModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dismiss) private var dismiss

    init(video: Video) {
        self.video = video
        _model = StateObject(wrappedValue: VideoPageModel(bvid: video.bvid))
    }

    var body: some View {
        VStack(spacing: 0) {
            playerArea
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    info
                    if let detail = model.detail, detail.pages.count > 1 { pages(detail) }
                    if let desc = model.detail?.desc, !desc.isEmpty, desc != "-" {
                        Text(desc).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .padding(16)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        // 画面顶到状态栏下沿：导航栏留着但完全透明（返回按钮用叠在画面上的自绘按钮），
        // 这样页面外观仍跟随设备；状态栏压在黑色画面上，文字用浅色。
        .ignoresSafeArea(.container, edges: .top)
        .navigationBarBackButtonHidden(true)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .background(LightStatusBar())
        .task { await model.load() }
        .onDisappear { model.pause() }
    }

    /// 状态栏（灵动岛 / 刘海）高度：播放器要从它的下沿开始，上面这一条也涂黑。
    private static var topInset: CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.keyWindow?.safeAreaInsets.top ?? 0
    }

    private var backButton: some View {
        Button { model.stop(); dismiss() } label: {
            Image(systemName: "chevron.left")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.black.opacity(0.4), in: Circle())
        }
        .padding(10)
        .accessibilityLabel("返回")
    }

    private var danmakuMenu: some View { DanmakuMenu(danmaku: model.danmaku) }

    private var playerArea: some View {
        ZStack {
            Color.black
            if let player = model.player {
                SystemPlayerView(player: player, overlay: model.danmaku.canvas)
            }
            if model.isPreparing || (model.player == nil && model.errorMessage == nil) {
                ProgressView().tint(.white)
            }
            if let message = model.errorMessage {
                VStack(spacing: 8) {
                    Text(message).font(.callout).foregroundStyle(.white).multilineTextAlignment(.center)
                    Button("重试") {
                        Task { await model.play(pageIndex: model.pageIndex) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
            }
        }
        .aspectRatio(model.aspectRatio, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .padding(.top, Self.topInset)
        .background(Color.black)
        .animation(.easeOut(duration: 0.2), value: model.aspectRatio)
        .overlay(alignment: .topLeading) { backButton.padding(.top, Self.topInset).padding(.leading, sizeClass == .regular ? 52 : 0) }
        .overlay(alignment: .topTrailing) { danmakuMenu.padding(.top, Self.topInset) }
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.detail?.title ?? video.title).font(.title3.weight(.semibold))
            HStack(spacing: 8) {
                if let face = model.detail.flatMap({ URL(string: $0.owner.face.replacingOccurrences(of: "http://", with: "https://")) }) {
                    AsyncImage(url: face) { $0.resizable().scaledToFill() } placeholder: { Color.secondary.opacity(0.2) }
                        .frame(width: 28, height: 28).clipShape(Circle())
                }
                Text(model.detail?.owner.name ?? video.creator).font(.subheadline)
            }
            if let stat = model.detail?.stat {
                Text("\(Formatters.count(stat.view))播放 · \(Formatters.count(stat.danmaku))弹幕 · \(Formatters.count(stat.reply))评论")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(video.statsLine).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func pages(_ detail: VideoDetailPayload) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("选集").font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(detail.pages.indices, id: \.self) { index in
                        Button { Task { await model.play(pageIndex: index) } } label: {
                            Text("P\(detail.pages[index].page) \(detail.pages[index].part)")
                                .font(.footnote).lineLimit(1)
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(index == model.pageIndex ? Color.accentColor : Color.secondary.opacity(0.15), in: Capsule())
                                .foregroundStyle(index == model.pageIndex ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

/// 系统播放器：进度条 / 倍速 / 全屏 / 画中画 / AirPlay 都由系统提供。
struct SystemPlayerView: UIViewControllerRepresentable {
    let player: AVPlayer
    /// 叠在画面上的视图（弹幕）。放进 `contentOverlayView`，全屏时也跟着画面。
    let overlay: UIView

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        controller.entersFullScreenWhenPlaybackBegins = false
        controller.videoGravity = .resizeAspect
        if let host = controller.contentOverlayView {
            overlay.frame = host.bounds
            overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            host.addSubview(overlay)
        }
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }
}


/// 状态栏压在黑色画面上时要浅色文字，但页面本身仍跟随设备外观，所以不能用 `preferredColorScheme`。
/// 做法见 `StatusBarStyleCenter`：进入页面时要求浅色状态栏，离开时还原。
struct LightStatusBar: UIViewControllerRepresentable {
    final class Controller: UIViewController {
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            StatusBarStyleCenter.shared.set(.lightContent)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            StatusBarStyleCenter.shared.set(.default)
        }
    }

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}
}

/// SwiftUI 没有"这一页的状态栏用浅色文字、页面外观不变"的接口。
/// 这里把窗口的根控制器包进一层容器，由容器提供 `preferredStatusBarStyle`。
@MainActor
final class StatusBarStyleCenter {
    static let shared = StatusBarStyleCenter()
    private weak var container: StatusBarContainer?
    private var style: UIStatusBarStyle = .default

    func set(_ newStyle: UIStatusBarStyle) {
        style = newStyle
        container?.style = newStyle
    }

    /// 把窗口当前的根控制器（SwiftUI 的 hosting controller）装进容器；只做一次。
    func install(in window: UIWindow?) {
        guard let window, container == nil, let hosting = window.rootViewController,
              !(hosting is StatusBarContainer) else { return }
        let box = StatusBarContainer(child: hosting)
        box.style = style
        container = box
        window.rootViewController = box
    }
}

final class StatusBarContainer: UIViewController {
    var style: UIStatusBarStyle = .default { didSet { setNeedsStatusBarAppearanceUpdate() } }
    private let child: UIViewController

    init(child: UIViewController) {
        self.child = child
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(child)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(child.view)
        child.didMove(toParent: self)
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { style }
}

/// 放在根视图背景里，拿到所在窗口后装上状态栏容器。
struct StatusBarContainerInstaller: UIViewControllerRepresentable {
    final class Controller: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            StatusBarStyleCenter.shared.install(in: view.window)
        }
    }

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}
}

/// 隐藏导航栏后系统会关掉"边缘右滑返回"；把它重新打开。
extension UINavigationController: UIGestureRecognizerDelegate {
    open override func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}

/// 弹幕开关与外观。系统播放器（iOS）的控制栏没有可挂自定义按钮的位置，所以放在画面右上角。
struct DanmakuMenu: View {
    @ObservedObject var danmaku: DanmakuSession

    var body: some View {
        Menu {
            Toggle("显示弹幕", isOn: $danmaku.isEnabled)
            Picker("不透明度", selection: $danmaku.opacity) {
                Text("50%").tag(0.5); Text("75%").tag(0.75); Text("90%").tag(0.9); Text("100%").tag(1.0)
            }
            Picker("字号", selection: $danmaku.fontScale) {
                Text("小").tag(0.8); Text("标准").tag(1.0); Text("大").tag(1.25)
            }
        } label: {
            Image(systemName: danmaku.isEnabled ? "text.bubble.fill" : "text.bubble")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.black.opacity(0.4), in: Circle())
        }
        .padding(10)
        .accessibilityLabel("弹幕设置")
    }
}
