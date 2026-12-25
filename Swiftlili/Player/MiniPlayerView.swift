import SwiftUI

/// 小窗播放器：离开视频页后在右下角继续播。画面是真正的播放舞台（可暂停），点击标题回到视频页。
struct MiniPlayerView: View {
    @ObservedObject private var session = PlaybackController.shared
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            PlayerStage(controller: session, isMini: true)
                .frame(width: 320, height: 180)
            Button {
                guard let bvid = session.bvid else { return }
                if bvid.hasPrefix("live:"), let room = Int64(bvid.dropFirst(5)) { appState.openLiveRoom(room) }
                else { appState.openVideo(bvid, cover: session.loadingCover) }
            } label: {
                Text(session.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 9)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(session.isLive ? "回到直播间" : "回到视频页")
        }
        .frame(width: 320)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .glassSurface(.panel, in: .rounded(12), behind: true)
        .shadow(color: .black.opacity(0.22), radius: 14, y: 5)
    }
}
