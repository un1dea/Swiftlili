import SwiftUI

/// 小窗播放器：离开视频页后在右下角继续播。悬停出现播放 / 暂停，点画面或标题回到视频页；
/// 拖左边、上边或左上角调整大小（`MiniPlayerResizer`），大小会记住。
struct MiniPlayerView: View {
    static let margin: CGFloat = 16
    private static let minimumWidth: CGFloat = 240
    private static let maximumWidth: CGFloat = 640
    private static let titleHeight: CGFloat = 34

    /// 小窗所在内容区的大小。
    let container: CGSize
    @AppStorage("miniPlayerWidth") private var savedWidth = 320.0
    /// 拖动途中的宽度，松手才存。
    @State private var draggedWidth: CGFloat?
    @ObservedObject private var session = PlaybackController.shared
    @EnvironmentObject private var appState: AppState

    /// 内容区小的时候跟着收小，不改记住的大小；内容区变大后恢复。
    private func fitted(_ width: CGFloat) -> CGFloat {
        let byHeight = (container.height * 0.6 - Self.titleHeight) * 16 / 9
        let limit = max(Self.minimumWidth, min(Self.maximumWidth, container.width * 0.6, byHeight))
        return min(max(width, Self.minimumWidth), limit).rounded()
    }

    private var width: CGFloat { fitted(draggedWidth ?? savedWidth) }

    var body: some View {
        let width = width
        VStack(spacing: 0) {
            PlayerStage(controller: session, isMini: true)
                .frame(width: width, height: (width * 9 / 16).rounded())
            Button {
                guard let bvid = session.bvid else { return }
                if bvid.hasPrefix("live:"), let room = Int64(bvid.dropFirst(5)) { appState.openLiveRoom(room) }
                else { appState.openVideo(bvid, cover: session.loadingCover) }
            } label: {
                Text(session.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).frame(height: Self.titleHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(session.isLive ? "回到直播间" : "回到视频页")
        }
        .frame(width: width)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .glassSurface(.panel, in: .rounded(12), behind: true)
        .shadow(color: .black.opacity(0.22), radius: 14, y: 5)
        .background(PointerCover().padding(-MiniPlayerResizer.outset))
        .overlay {
            MiniPlayerResizer(width: width, onResize: { draggedWidth = fitted($0) }, onEnd: {
                if let draggedWidth { savedWidth = draggedWidth }
                draggedWidth = nil
            })
            .padding(-MiniPlayerResizer.outset)
        }
        .modifier(RevealsAfterFlight(role: .mini, onArrival: true))
    }
}
