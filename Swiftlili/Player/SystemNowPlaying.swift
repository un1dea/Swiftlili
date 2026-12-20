import AppKit
import MediaPlayer

/// macOS 控制中心、媒体键和显示器休眠共用的播放会话。
@MainActor
final class SystemNowPlaying {
    private weak var controller: PlaybackController?
    private var info: [String: Any] = [:]
    private var targets: [(MPRemoteCommand, Any)] = []
    private var artworkTask: Task<Void, Never>?
    private var generation = 0
    private var displayActivity: NSObjectProtocol?
    private var lastProgress = -1

    init(controller: PlaybackController) { self.controller = controller }

    func configure(title: String, artist: String, artworkURL: URL?, isLive: Bool) {
        generation += 1
        let current = generation
        artworkTask?.cancel()
        info = [MPMediaItemPropertyTitle: title,
                MPMediaItemPropertyArtist: artist,
                MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
                MPNowPlayingInfoPropertyIsLiveStream: isLive]
        registerCommands(isLive: isLive)
        update()
        guard let artworkURL else { return }
        artworkTask = Task { [weak self] in
            guard let image = try? await ImageRepository.shared.image(for: artworkURL, maximumPixelSize: 600),
                  !Task.isCancelled, let self, self.generation == current else { return }
            self.info[MPMediaItemPropertyArtwork] = Self.makeArtwork(image)
            self.update()
        }
    }

    nonisolated private static func makeArtwork(_ image: NSImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
    }

    func update(progressOnly: Bool = false) {
        guard !info.isEmpty, let controller else { return }
        let second = Int(max(0, controller.timeSeconds))
        if progressOnly, second == lastProgress { return }
        lastProgress = second
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = controller.timeSeconds
        if !controller.isLive, controller.durationSeconds > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = controller.durationSeconds
        } else { info.removeValue(forKey: MPMediaItemPropertyPlaybackDuration) }
        info[MPNowPlayingInfoPropertyPlaybackRate] = controller.isPlaying ? Double(controller.speed) : 0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = Double(controller.speed)
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = controller.isPlaying ? .playing : .paused
        if controller.isPlaying {
            if displayActivity == nil {
                displayActivity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled], reason: "正在播放视频")
            }
        } else { endDisplayActivity() }
    }

    func clear() {
        generation += 1
        artworkTask?.cancel()
        artworkTask = nil
        info.removeAll()
        for (command, target) in targets { command.removeTarget(target) }
        targets.removeAll()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        endDisplayActivity()
    }

    private func endDisplayActivity() {
        if let displayActivity { ProcessInfo.processInfo.endActivity(displayActivity); self.displayActivity = nil }
    }

    private func registerCommands(isLive: Bool) {
        for (command, target) in targets { command.removeTarget(target) }
        targets.removeAll()
        let center = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, _ handler: @escaping @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) {
            command.isEnabled = true
            targets.append((command, command.addTarget(handler: handler)))
        }
        add(center.playCommand) { [weak controller] _ in
            Task { @MainActor in if let controller, !controller.isPlaying { controller.togglePlayback() } }
            return .success
        }
        add(center.pauseCommand) { [weak controller] _ in
            Task { @MainActor in if let controller, controller.isPlaying { controller.togglePlayback() } }
            return .success
        }
        add(center.togglePlayPauseCommand) { [weak controller] _ in
            Task { @MainActor in controller?.togglePlayback() }
            return .success
        }
        center.changePlaybackPositionCommand.isEnabled = !isLive
        center.skipForwardCommand.isEnabled = !isLive
        center.skipBackwardCommand.isEnabled = !isLive
        guard !isLive else { return }
        center.skipForwardCommand.preferredIntervals = [10]
        center.skipBackwardCommand.preferredIntervals = [10]
        add(center.skipForwardCommand) { [weak controller] _ in
            Task { @MainActor in controller?.seek(by: 10) }; return .success
        }
        add(center.skipBackwardCommand) { [weak controller] _ in
            Task { @MainActor in controller?.seek(by: -10) }; return .success
        }
        add(center.changePlaybackPositionCommand) { [weak controller] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in controller?.seek(to: position) }; return .success
        }
    }
}
