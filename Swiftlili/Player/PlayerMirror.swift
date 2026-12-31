import AVFoundation
import QuartzCore

/// 给过渡动画用的第二份画面：从播放项取解码好的帧，按播放器的时间轴喂给自己的图层。
///
/// 不能再挂一个 `AVPlayerLayer`：同一个播放器只给其中一个供帧，交接时画面会定格、跳帧，有时还切不回来。
/// 主画面图层这样从头到尾不用动。取帧在自己的队列上，主线程忙着排版时画面照样走。
final class PlayerMirror: @unchecked Sendable {
    let layer = AVSampleBufferDisplayLayer()
    /// 同一个图层：它的 `enqueue` 可以在任意线程调用。
    private lazy var sink: AVQueuedSampleBufferRendering = layer

    private let output: AVPlayerItemVideoOutput
    private let queue = DispatchQueue(label: "swiftlili.player.mirror", qos: .userInteractive)
    private let timer: DispatchSourceTimer
    private let lock = NSLock()
    private var delivered = false

    /// 是否已经有画面。
    var hasFrame: Bool { lock.lock(); defer { lock.unlock() }; return delivered }

    /// 不指定像素格式：原样拿解码结果，色彩和 HDR 信息跟着帧走。
    static func makeOutput() -> AVPlayerItemVideoOutput {
        AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()])
    }

    init(output: AVPlayerItemVideoOutput) {
        self.output = output
        timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(8), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.pull() }
        timer.resume()
    }

    func stop() {
        timer.cancel()
    }

    private func pull() {
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        // 暂停着时没有「新帧」，第一帧直接要。
        guard !hasFrame || output.hasNewPixelBuffer(forItemTime: time),
              let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return }
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) else { return }
        let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                             Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        sink.enqueue(sample)
        lock.lock(); delivered = true; lock.unlock()
    }
}
