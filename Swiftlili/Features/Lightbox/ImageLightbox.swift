import AppKit
import SwiftUI
import SwiftliliKit

/// 图片浏览状态：一组图片 + 当前第几张。
extension Notification.Name {
    /// 请求预览层「带动画地」关闭（Esc 键走这里）。
    /// 触控板双指横滑（由承载容器转发）：dx / dy 是这一帧的增量，ended 表示手指抬起。
    static let lightboxScroll = Notification.Name("SwiftliliLightboxScroll")
    static let lightboxRequestStep = Notification.Name("SwiftliliLightboxRequestStep")
    static let lightboxRequestClose = Notification.Name("SwiftliliLightboxRequestClose")
}

struct LightboxState: Equatable {
    var urls: [URL]
    var index: Int
    /// 被点的缩略图在**窗口内**的位置（左上角原点）。有它就做「从缩略图放大 / 缩回缩略图」的转场；没有就淡入淡出。
    var sourceRect: CGRect? = nil
    /// 被点的那张缩略图（列表里已经解码好的）：预览一打开就直接用它起动画，不用等任何加载。
    var thumbnail: NSImage? = nil
}

/// 取一个 SwiftUI 视图当前在窗口里的位置（点击那一刻再取，滚动之后也是对的）。
final class FrameProbeBox {
    fileprivate weak var view: NSView?
    func rect() -> CGRect? {
        guard let view, let window = view.window else { return nil }
        let r = view.convert(view.bounds, to: nil)
        return CGRect(x: r.minX, y: window.frame.height - r.maxY, width: r.width, height: r.height)
    }
}

struct FrameProbe: NSViewRepresentable {
    let box: FrameProbeBox
    func makeNSView(context: Context) -> NSView { let v = NSView(); box.view = v; return v }
    func updateNSView(_ nsView: NSView, context: Context) { box.view = nsView }
}

/// 窗口内的图片浏览层（照片 / Quick Look 的做法）：
/// - 暗色遮罩盖在整个窗口上；多张图横向排成一排，像相簿一样整体平移切换；
/// - 左右按钮、←/→ 键、鼠标拖动、触控板双指横滑都能切换；底部 `2 / 4`；
/// - Esc、点击空白处、关闭按钮退出，从缩略图放大 / 缩回缩略图；
/// - 双指缩放（1×–4×），放大后可拖动；双击在"适应窗口"和"2×"之间切换。
struct ImageLightbox: View {
    @EnvironmentObject private var appState: AppState
    let state: LightboxState

    init(state: LightboxState) {
        self.state = state
        _originRect = State(initialValue: state.sourceRect)
        _originThumb = State(initialValue: state.thumbnail)
        _originIndex = State(initialValue: state.index)
        _displayIndex = State(initialValue: state.index)
    }

    @State private var shown = false
    @State private var originRect: CGRect?
    @State private var originThumb: NSImage?
    @State private var originIndex: Int
    /// 页面布局用的当前页（本地维护：换页时要和 pageDrag 同时改，位置才连续）。
    @State private var displayIndex: Int
    /// 整排图片的横向偏移（拖动 / 双指横滑时跟手，松手后弹回 0）。
    @State private var pageDrag: CGFloat = 0
    @State private var zoom: CGFloat = 1
    @State private var committedZoom: CGFloat = 1
    /// 放大后的平移（限位、惯性、回弹）。
    @StateObject private var pan = LightboxPan()
    @State private var dragTranslation: CGSize = .zero
    @State private var stageSize = CGSize(width: 1000, height: 700)
    /// 各页图片的原始尺寸，用来算放大后能拖多远。
    @State private var imageSizes: [Int: CGSize] = [:]
    @State private var scrollTranslation: CGFloat = 0

    private let pageGap: CGFloat = 40
    private var count: Int { state.urls.count }
    private var stageWidth: CGFloat { stageSize.width }
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    var body: some View {
        ZStack {
            Color.black.opacity(shown ? 0.86 : 0)
                .contentShape(Rectangle())
                .onTapGesture { close() }
                .accessibilityHidden(true)

            GeometryReader { proxy in
                ZStack {
                    ForEach(visibleIndices, id: \.self) { i in
                        LightboxPage(
                            url: state.urls[i],
                            container: proxy.size,
                            isCurrent: i == displayIndex,
                            shown: shown,
                            transitionRect: i == originIndex ? originRect : nil,
                            initialThumb: i == originIndex ? originThumb : nil,
                            zoom: i == displayIndex ? zoom : 1,
                            offset: i == displayIndex ? pan.offset : .zero,
                            onImageSize: { imageSizes[i] = $0; updateBounds() },
                            onDoubleTap: toggleZoom
                        )
                        .offset(x: CGFloat(i - displayIndex) * (proxy.size.width + pageGap) + pageDrag)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .onAppear { stageSize = proxy.size }
                .onChange(of: proxy.size) { stageSize = $0; updateBounds() }
                .gesture(
                    MagnificationGesture()
                        .onChanged {
                            let next = min(max(committedZoom * $0, 1), 4)
                            let factor = next / zoom
                            zoom = next
                            updateBounds()
                            pan.scale(by: factor)
                        }
                        .onEnded { _ in
                            committedZoom = zoom
                            if zoom <= 1.01 { resetZoom() }
                        }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 3)
                        .onChanged { value in
                            if zoom > 1 {
                                pan.drag(by: CGSize(width: value.translation.width - dragTranslation.width,
                                                    height: value.translation.height - dragTranslation.height))
                                dragTranslation = value.translation
                            } else {
                                pageDrag = rubberBanded(value.translation.width)
                            }
                        }
                        .onEnded { value in
                            dragTranslation = .zero
                            if zoom > 1 { pan.release(animated: !reduceMotion) } else { finishPaging(translation: value.translation.width, predicted: value.predictedEndTranslation.width) }
                        }
                )
            }

            // 关闭（右上）
            VStack {
                HStack {
                    Spacer()
                    glassButton("xmark", label: "关闭", action: close).keyboardShortcut(.cancelAction)
                }
                Spacer()
            }
            .padding(18)

            // 上一张 / 下一张
            if count > 1 {
                HStack {
                    if displayIndex > 0 { glassButton("chevron.left", label: "上一张", size: 40) { step(-1) } }
                    Spacer()
                    if displayIndex < count - 1 { glassButton("chevron.right", label: "下一张", size: 40) { step(1) } }
                }
                .padding(.horizontal, 24)

                VStack {
                    Spacer()
                    Text("\(displayIndex + 1) / \(count)")
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .glassSurface(.badge, in: .capsule)
                        .padding(.bottom, 24)
                        .accessibilityLabel("第 \(displayIndex + 1) 张，共 \(count) 张")
                }
            }
        }
        .environment(\.colorScheme, .dark)      // 整层是近黑的背景，与 App 外观无关
        .onAppear { startTransitionIfNeeded() }
        .onReceive(NotificationCenter.default.publisher(for: .lightboxRequestClose)) { _ in close() }
        .onReceive(NotificationCenter.default.publisher(for: .lightboxRequestStep)) { note in
            if let delta = note.userInfo?["delta"] as? Int { step(delta) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .lightboxScroll)) { note in
            handleScroll(dx: note.userInfo?["dx"] as? CGFloat ?? 0, dy: note.userInfo?["dy"] as? CGFloat ?? 0,
                         ended: note.userInfo?["ended"] as? Bool ?? false, wheel: note.userInfo?["wheel"] as? Bool ?? false)
        }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("SwiftliliDebugLightboxZoom"))) { _ in toggleZoom() }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityLabel("图片浏览")
    }

    /// 只渲染当前页和左右各一页（够平移用，也预加载了相邻两张）。
    private var visibleIndices: [Int] {
        guard !state.urls.isEmpty else { return [] }
        return Array(max(0, displayIndex - 1)...min(count - 1, displayIndex + 1))
    }

    // MARK: 操作

    private func startTransitionIfNeeded() {
        guard !shown else { return }
        Task { @MainActor in
            // 首次打开时预览层的窗口 / 托管视图刚建好，下一帧未必已经画出"起点"；多等几帧，否则直接落在终点、没有动画。
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard !shown else { return }
            withAnimation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.86)) { shown = true }
        }
    }

    private func close() {
        guard shown else { appState.lightbox = nil; return }
        if reduceMotion { appState.lightbox = nil; return }
        resetZoom()
        withAnimation(.easeInOut(duration: 0.26)) { shown = false; pageDrag = 0 }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 270_000_000)
            appState.lightbox = nil
        }
    }

    /// 切到上 / 下一张：先把"换页造成的位置跳变"用 pageDrag 抵消，再让 pageDrag 动画回 0 —— 整排图片平移过去。
    private func step(_ delta: Int) {
        let next = displayIndex + delta
        guard state.urls.indices.contains(next) else { return }
        resetZoom()
        displayIndex = next
        pageDrag += CGFloat(delta) * (stageWidth + pageGap)
        withAnimation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.9)) { pageDrag = 0 }
        appState.lightbox = LightboxState(urls: state.urls, index: next, sourceRect: nil, thumbnail: nil)
    }

    /// 拖到头时有阻尼（橡皮筋）。
    private func rubberBanded(_ translation: CGFloat) -> CGFloat {
        let goingNext = translation < 0
        if (goingNext && displayIndex >= count - 1) || (!goingNext && displayIndex <= 0) { return translation * 0.3 }
        return translation
    }

    private func finishPaging(translation: CGFloat, predicted: CGFloat) {
        let threshold = stageWidth * 0.18
        if (translation < -threshold || predicted < -stageWidth * 0.5), displayIndex < count - 1 {
            step(1)
        } else if (translation > threshold || predicted > stageWidth * 0.5), displayIndex > 0 {
            step(-1)
        } else {
            withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.88)) { pageDrag = 0 }
        }
    }

    /// 触控板双指滑动：没放大时横滑翻页（跟手），放大后平移图片。
    private func handleScroll(dx: CGFloat, dy: CGFloat, ended: Bool, wheel: Bool) {
        if zoom > 1 {
            let delta = CGSize(width: dx, height: dy)
            if wheel { pan.nudge(by: delta) }
            else if ended { pan.release(animated: !reduceMotion) }
            else { pan.drag(by: delta) }
            return
        }
        // 滚轮没有「松手」，翻到一半会停在那里。
        if wheel { return }
        if !ended {
            // 竖向为主的滑动不翻页。
            if scrollTranslation == 0, abs(dy) > abs(dx) * 1.5 { return }
            scrollTranslation += dx
            pageDrag = rubberBanded(scrollTranslation)
        } else {
            let t = scrollTranslation
            scrollTranslation = 0
            guard t != 0 else { return }
            finishPaging(translation: t, predicted: t * 2)
        }
    }

    private func toggleZoom() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            if zoom > 1 { resetZoom() } else { zoom = 2; committedZoom = 2; updateBounds() }
        }
    }

    private func resetZoom() {
        zoom = 1; committedZoom = 1; pan.reset()
    }

    private func updateBounds() {
        let fit = Self.fitSize(for: imageSizes[displayIndex] ?? CGSize(width: 4, height: 3), in: stageSize)
        pan.setBounds(image: CGSize(width: fit.width * zoom, height: fit.height * zoom), stage: stageSize)
    }

    /// 没放大时图片的显示大小：四周留出按钮的位置。
    fileprivate static func fitSize(for size: CGSize, in container: CGSize) -> CGSize {
        let maxW = max(100, container.width - 160), maxH = max(100, container.height - 150)
        let w = max(size.width, 1), h = max(size.height, 1)
        let k = min(maxW / w, maxH / h)
        return CGSize(width: w * k, height: h * k)
    }

    // MARK: 控件

    private func glassButton(_ symbol: String, label: String, size: CGFloat = 34, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.4, weight: .semibold))
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .glassSurface(.control, in: .circle, interactive: true)
    }
}

/// 横排里的一页：自己加载图片。当前页负责缩放 / 平移，第一张图还负责"缩略图 ⇄ 全屏"的转场。
private struct LightboxPage: View {
    let url: URL
    let container: CGSize
    let isCurrent: Bool
    let shown: Bool
    /// 非 nil：这一页要从缩略图位置放大 / 缩回去。
    let transitionRect: CGRect?
    let initialThumb: NSImage?
    let zoom: CGFloat
    let offset: CGSize
    let onImageSize: (CGSize) -> Void
    let onDoubleTap: () -> Void

    @State private var image: NSImage?
    @State private var placeholder: NSImage?
    @State private var failed = false
    @State private var reloadToken = 0

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private var cachedThumbnail: NSImage? {
        [720, 480].lazy.compactMap { ImageRepository.shared.cachedImage(for: url, maximumPixelSize: $0) }.first
    }

    var body: some View {
        let shownImage = image ?? placeholder ?? initialThumb ?? cachedThumbnail
        ZStack {
            if failed && shownImage == nil {
                VStack(spacing: 10) {
                    Image(systemName: "photo").font(.system(size: 34, weight: .light))
                    Text("图片加载失败").font(.system(size: 14))
                    Button("重试") { failed = false; reloadToken += 1 }.buttonStyle(.pill).environment(\.colorScheme, .dark)
                }
                .foregroundStyle(.white.opacity(0.85))
            } else if shownImage != nil || transitionRect != nil {
                let fit = ImageLightbox.fitSize(for: shownImage?.size ?? transitionRect?.size ?? CGSize(width: 4, height: 3), in: container)
                let from = transitionFrom(fit: fit)
                // 画框本身在「缩略图大小 ⇄ 适应窗口大小」之间变，图片按 aspectFill 填满画框并裁掉多余部分：
                // 起止都和缩略图的裁切一致，过程中也不会露出原图比例。
                let box = shown ? fit : from.size
                Group {
                    if let shownImage {
                        Image(nsImage: shownImage).resizable().scaledToFill()
                    } else {
                        Color.white.opacity(0.12)
                    }
                }
                .frame(width: box.width, height: box.height)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(shown ? 0.35 : 0), radius: 24, y: 8)
                .scaleEffect(zoom)
                .offset(x: offset.width + (shown ? 0 : from.dx), y: offset.height + (shown ? 0 : from.dy))
                .opacity(shown || transitionRect != nil ? 1 : 0)
                .onTapGesture(count: 2) { if isCurrent { onDoubleTap() } }
            } else {
                ProgressView().controlSize(.regular).colorScheme(.dark)
            }
        }
        .frame(width: container.width, height: container.height)
        .onAppear { if let size = shownImage?.size { onImageSize(size) } }
        .onChange(of: shownImage?.size) { if let size = $0 { onImageSize(size) } }
        .task(id: reloadToken) { await load() }
    }

    /// 转场起点：缩略图的大小和位置（没有就是略小的、居中的一张）。
    private func transitionFrom(fit: CGSize) -> (size: CGSize, dx: CGFloat, dy: CGFloat) {
        guard let rect = transitionRect else {
            return (CGSize(width: fit.width * 0.92, height: fit.height * 0.92), 0, 0)
        }
        return (rect.size, rect.midX - container.width / 2, rect.midY - container.height / 2)
    }

    private func load() async {
        failed = false
        if placeholder == nil, initialThumb == nil, cachedThumbnail == nil {
            placeholder = try? await ImageRepository.shared.image(for: url, maximumPixelSize: 720)
        }
        do {
            let loaded = try await ImageRepository.shared.image(for: url, maximumPixelSize: 2400)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { image = loaded }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

/// 承载浏览层的 AppKit 容器：负责接管键盘（←/→ 切换、Esc 关闭），并把整个窗口盖住。
final class LightboxContainerView: NSView {
    var onKey: ((NSEvent) -> Bool)?
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }

    /// 触控板双指滑动：转给预览层（惯性阶段的事件忽略，翻页由手指抬起时决定）。
    override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }
        let ended = event.phase.contains(.ended) || event.phase.contains(.cancelled)
        NotificationCenter.default.post(name: .lightboxScroll, object: nil, userInfo: [
            "dx": event.scrollingDeltaX, "dy": event.scrollingDeltaY, "ended": ended,
            "wheel": event.phase.isEmpty])
    }
}
