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
    @Published var errorMessage: String?
    @Published var isPreparing = false
    private var statusObserver: AnyCancellable?

    init(bvid: String) { self.bvid = bvid }

    func load() async {
        guard detail == nil else { return }
        do {
            let response = try await APIClient.shared.send(VideoDetailEndpoint(bvid: bvid))
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            detail = data
            await play(pageIndex: 0)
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
            next.play()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func stop() {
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
        // 画面顶到屏幕最上沿（状态栏下面就是视频），返回按钮叠在画面上。
        .toolbar(.hidden, for: .navigationBar)
        // 画面顶进状态栏：状态栏文字要变浅色，只能让这一页走深色外观。
        .preferredColorScheme(.dark)
        .statusBarHidden(false)
        .task { await model.load() }
        .onDisappear { model.stop() }
    }

    private var backButton: some View {
        Button { dismiss() } label: {
            Image(systemName: "chevron.left")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.black.opacity(0.4), in: Circle())
        }
        .padding(10)
        .accessibilityLabel("返回")
    }

    private var playerArea: some View {
        ZStack {
            Color.black
            if let player = model.player {
                SystemPlayerView(player: player)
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
        .frame(maxHeight: sizeClass == .regular ? 640 : nil)
        .background(Color.black)
        .animation(.easeOut(duration: 0.2), value: model.aspectRatio)
        .overlay(alignment: .topLeading) { backButton }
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

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        controller.entersFullScreenWhenPlaybackBegins = false
        controller.videoGravity = .resizeAspect
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }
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
