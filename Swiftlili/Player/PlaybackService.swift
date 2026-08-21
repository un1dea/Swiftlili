import Foundation

@MainActor
final class PlaybackService {
    static let shared = PlaybackService()

    func dashStreams(bvid: String, cid: Int64, quality: Int) async throws -> (URL, URL, PlayURLPayload) {
        let envelope = try await APIClient.shared.send(PlayURLEndpoint(bvid: bvid, cid: cid, quality: quality))
        guard envelope.code == 0, let payload = envelope.data,
              let video = CodecSelector.video(from: payload.dash.video, quality: payload.quality),
              let audio = CodecSelector.audio(from: payload.dash.audio),
              let videoURL = preferredURL(for: video), let audioURL = preferredURL(for: audio) else {
            throw APIError.server(code: envelope.code, message: envelope.message)
        }
        return (videoURL, audioURL, payload)
    }

    private func preferredURL(for stream: DASHStream) -> URL? {
        let urls = ([stream.baseURL] + (stream.backupURL ?? [])).compactMap(URL.init(string:))
        return urls.first(where: { $0.scheme == "https" && $0.port == nil && !($0.host?.contains("mcdn") ?? false) })
            ?? urls.first
    }
}
