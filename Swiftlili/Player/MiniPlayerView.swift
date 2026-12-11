import SwiftUI

struct MiniPlayerView: View {
    @ObservedObject private var session = MPVPlaybackController.shared
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            Color.black
                .frame(width: 320, height: 180)
                .reportsPlayerBounds()
            Button { if let bvid = session.bvid { appState.openVideo(bvid) } } label: {
                Text(session.title).font(.caption.weight(.medium)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }.buttonStyle(.plain)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard let bvid = session.bvid else { return }
            appState.openVideo(bvid)
        }
        .frame(width: 320).background(AppTheme.cardBackground)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.separator)).clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
