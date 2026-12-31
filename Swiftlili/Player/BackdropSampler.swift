import AVFoundation
import SwiftUI

/// 控制条上每个控件身后的画面是亮还是暗：亮的那个把自己的深色玻璃再加深，各控件互不影响。
///
/// 只在控制条显示时工作：每秒取 5 次 160×90 的小图，在后台线程换算成亮度，再按各控件的位置求平均。
/// 控制条收起后必须把取样输出从视频上**拆掉**，只停计时器不够：挂着它时视频走不了系统的直出通道，
/// 实测空闲时显卡占用会从接近 0 升到约 27%（4K 60 帧，画面上没有叠其它东西时）。
///
/// HDR / 杜比视界**不能**取样：挂上 BGRA 输出后画面会过曝偏色，拆掉也不恢复。这类视频一律用加深的玻璃。
@MainActor
final class BackdropSampler {
    /// 一个控件的取样点。
    final class Probe: ObservableObject {
        @Published fileprivate(set) var isBright = false
        /// 在控制条里的位置。
        var frame = CGRect.zero
        fileprivate var hasValue = false
        /// 连续几次都偏向另一边才切换，避免画面一闪就跟着闪。
        fileprivate var pendingFlips = 0
    }

    /// 正在播的是 HDR / 杜比视界。要在换上新 item 之前设好。
    var isHDR = false {
        didSet {
            guard isHDR != oldValue else { return }
            detach()
            picture = nil
            probes.values.forEach { $0.hasValue = false; update($0) }
        }
    }

    /// 控制条的尺寸；它与画面同宽、贴着画面底边。
    var barSize = CGSize.zero

    private let player: AVPlayer
    private let layer: AVPlayerLayer
    private var clients = Set<UUID>()
    private var probes: [ObjectIdentifier: Probe] = [:]
    private var timer: Timer?
    private var attached: (item: AVPlayerItem, output: AVPlayerItemVideoOutput)?
    private var isBusy = false
    /// 最近一帧的亮度。暂停时没有新画面，布局变了或新出现的控件用它来算。
    private var picture: Picture?

    /// 变亮、变暗用两个门槛，画面在临界值附近时不来回切。
    private static let becomesBright = 0.60, becomesDark = 0.46

    init(player: AVPlayer, layer: AVPlayerLayer) {
        self.player = player
        self.layer = layer
    }

    func add(_ probe: Probe) { probes[ObjectIdentifier(probe)] = probe; update(probe) }
    func remove(_ probe: Probe) { probes[ObjectIdentifier(probe)] = nil }

    /// 控制条出现。用标识登记：切全屏时新旧两条控制条会短暂同时存在。
    func begin(_ id: UUID) {
        guard GlassAdaptation.isSupported else { return }
        clients.insert(id)
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
    }

    func end(_ id: UUID) {
        clients.remove(id)
        guard clients.isEmpty else { return }
        timer?.invalidate(); timer = nil
        detach()
    }

    private func detach() {
        guard let attached else { return }
        attached.item.remove(attached.output)
        self.attached = nil
        PlayerLog.write("[backdrop] detach")
    }

    private func tick() {
        // 关掉了「玻璃效果」或「玻璃适应画面」：不再需要取样。
        guard GlassAdaptation.followsBackdrop, !isHDR else { detach(); return }
        // 换集 / 换清晰度会换掉 item，跟着换。
        if attached?.item !== player.currentItem {
            detach()
            guard let item = player.currentItem else { return }
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 160, kCVPixelBufferHeightKey as String: 90])
            item.add(output)
            attached = (item, output)
            PlayerLog.write("[backdrop] attach")
        }
        guard !isBusy, let output = attached?.output else { return }
        isBusy = true
        let job = Job(output: output, time: player.currentTime())
        Task.detached(priority: .utility) { [weak self] in
            let picture = job.run()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isBusy = false
                guard self.attached?.output === job.output else { return }
                if let picture { self.picture = picture }
                self.probes.values.forEach(self.update)
            }
        }
    }

    private func update(_ probe: Probe) {
        if isHDR {
            if !probe.isBright { probe.isBright = true }
            return
        }
        guard let picture, barSize.height > 0, probe.frame.width > 0 else { return }
        let video = layer.videoRect
        guard video.width > 0, video.height > 0 else { return }
        // 换算到画面里的比例坐标（左上角为原点）。黑边左右、上下对称，所以 minY 就是下方黑边的高度。
        let area = CGRect(x: (probe.frame.minX - video.minX) / video.width,
                          y: 1 - (barSize.height - probe.frame.minY - video.minY) / video.height,
                          width: probe.frame.width / video.width, height: probe.frame.height / video.height)
        let luminance = picture.average(in: area)
        guard probe.hasValue else {
            // 控件刚出现：直接用正确的深浅，不要先浅后深闪一下。
            probe.hasValue = true
            let bright = luminance > Self.becomesBright
            if probe.isBright != bright { probe.isBright = bright }
            return
        }
        let wantsFlip = probe.isBright ? luminance < Self.becomesDark : luminance > Self.becomesBright
        guard wantsFlip else { probe.pendingFlips = 0; return }
        probe.pendingFlips += 1
        guard probe.pendingFlips >= 2 else { return }
        probe.pendingFlips = 0
        withAnimation(.easeInOut(duration: 0.3)) { probe.isBright.toggle() }
    }

    /// 一帧小图的亮度（0–255，逐行）。
    private struct Picture: Sendable {
        let width: Int, height: Int
        let luma: [UInt8]

        /// 某块区域的平均亮度（0–1）；伸到画面外的部分是黑边，按 0 算。
        func average(in area: CGRect) -> Double {
            let inside = area.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !inside.isNull, inside.width > 0, inside.height > 0 else { return 0 }
            func range(_ from: CGFloat, _ to: CGFloat, _ count: Int) -> Range<Int> {
                let start = min(count - 1, Int(from * CGFloat(count)))
                return start..<max(start + 1, min(count, Int((to * CGFloat(count)).rounded(.up))))
            }
            let xs = range(inside.minX, inside.maxX, width), ys = range(inside.minY, inside.maxY, height)
            var sum = 0
            for y in ys { for x in xs { sum += Int(luma[y * width + x]) } }
            let covered = (inside.width * inside.height) / (area.width * area.height)
            return Double(sum) / Double(xs.count * ys.count) / 255 * Double(covered)
        }
    }

    /// 后台取一帧并换算亮度；没有新画面（暂停着）时返回 nil。
    private struct Job: @unchecked Sendable {
        let output: AVPlayerItemVideoOutput
        let time: CMTime

        func run() -> Picture? {
            guard let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return nil }
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer), row = CVPixelBufferGetBytesPerRow(buffer)
            let luma = [UInt8](unsafeUninitializedCapacity: width * height) { out, count in
                for y in 0..<height {
                    for x in 0..<width {
                        let p = y * row + x * 4
                        out[y * width + x] = UInt8((Int(base[p]) * 7 + Int(base[p + 1]) * 72 + Int(base[p + 2]) * 21) / 100)
                    }
                }
                count = width * height
            }
            return Picture(width: width, height: height, luma: luma)
        }
    }
}

extension View {
    /// 控制条上的单个控件：按自己身后的画面决定玻璃深浅。套在弹出菜单的外面，菜单就和按钮同色。
    func sampledGlass() -> some View { modifier(SampledGlass()) }

    /// 控制条本身：给里面的控件提供坐标，并管理取样的开始和结束。
    func samplesBackdrop() -> some View { modifier(BackdropBar()) }
}

private let barSpace = "playerControlBar"

private struct SampledGlass: ViewModifier {
    @StateObject private var probe = BackdropSampler.Probe()
    @Environment(\.isClassicControls) private var classic
    private var sampler: BackdropSampler { PlaybackController.core.backdrop }

    @ViewBuilder func body(content: Content) -> some View {
        if classic { content } else { sampled(content) }
    }

    private func sampled(_ content: Content) -> some View {
        content
            .glassOverPicture(bright: probe.isBright)
            .background(GeometryReader { geo in
                let frame = geo.frame(in: .named(barSpace))
                Color.clear
                    .onAppear { probe.frame = frame; sampler.add(probe) }
                    .onChange(of: frame) { probe.frame = $0 }
            })
            .onDisappear { sampler.remove(probe) }
    }
}

private struct BackdropBar: ViewModifier {
    @State private var id = UUID()
    private var sampler: BackdropSampler { PlaybackController.core.backdrop }

    func body(content: Content) -> some View {
        content
            .coordinateSpace(name: barSpace)
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { sampler.barSize = geo.size }
                    .onChange(of: geo.size) { sampler.barSize = $0 }
            })
            .glassOverPicture()
            .onAppear { sampler.begin(id) }
            .onDisappear { sampler.end(id) }
    }
}
