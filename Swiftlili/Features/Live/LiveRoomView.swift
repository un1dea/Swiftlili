import SwiftUI
import SwiftliliKit

/// 直播间页面。**独立于视频详情页**：自己的视图、自己的 view model。
///
/// 与视频页同一套结构：播放器是页面里的普通视图（16:9，高度不超过视口的 74%），
/// 消息在窗口右侧栏（`InspectorRoot`），这里只有信息区。
struct LiveRoomView: View {
    @StateObject private var model: LiveRoomViewModel
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var controller = PlaybackController.shared

    private let pagePadding: CGFloat = 24
    /// 左右边距：与右侧栏内容的边距一致。
    private let sideInset: CGFloat = 16
    private let maxColumnWidth: CGFloat = 1280

    init(roomID: Int64) {
        _model = StateObject(wrappedValue: LiveRoomViewModel(roomID: roomID))
    }

    var body: some View {
        GeometryReader { proxy in
            let columnWidth = max(min(proxy.size.width - sideInset * 2, maxColumnWidth), 320)
            let height = min(columnWidth * 9 / 16, max(proxy.size.height * 0.74, 200))
            let width = columnWidth
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    playerArea(width: width, height: height)
                    if let info = model.info {
                        infoSection(info).frame(width: width, alignment: .leading)
                    } else if model.isLoading {
                        LiveInfoSkeleton(width: width).frame(width: width, alignment: .leading)
                    }
                    if let error = model.errorMessage { errorBanner(error).frame(width: width) }
                }
                .padding(.vertical, pagePadding)
                .frame(maxWidth: .infinity)
            }
        }
        .background(AppTheme.background)
        .task {
            model.viewerUID = appState.user?.id ?? 0
            await model.load()
        }
        .onReceive(model.$info) { appState.titleOverride = $0?.title }
        .onDisappear {
            appState.titleOverride = nil
            model.stop()
        }
    }

    // MARK: - 播放区

    private func playerArea(width: CGFloat, height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: PlaybackController.playerCornerRadius, style: .continuous)
        return Group {
            if controller.isVideoFullscreen {
                Color.black
            } else {
                PlayerStage(controller: controller, isMini: false).equatable()
            }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .overlay { playerStatusOverlay.clipShape(shape) }
    }

    @ViewBuilder
    private var playerStatusOverlay: some View {
        if model.isOffline, let info = model.info {
            ZStack {
                // 封面按填充放大会超出播放区，挂在底色上才不会把整层撑大、盖住下面的标题。
                Color.black.overlay {
                    if let cover = info.coverURL {
                        CachedAsyncImage(url: cover, contentMode: .fill)
                            .blur(radius: 18)
                            .overlay(Color.black.opacity(0.55))
                    }
                }
                VStack(spacing: 10) {
                    Image(systemName: "moon.zzz").font(.system(size: 30, weight: .light))
                    Text(info.liveStatus == 2 ? "主播正在轮播" : "主播未开播")
                        .font(.system(size: 16, weight: .semibold))
                    Text("可以稍后再来看看").font(.system(size: 12)).opacity(0.7)
                }
                .foregroundStyle(.white)
            }
            .clipped()
        } else if model.isLoading, model.info == nil {
            PlayerLoadingOverlay(message: "正在进入直播间…")
        }
    }

    // MARK: - 信息区

    private func infoSection(_ info: LiveRoomInfo) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(info.title.isEmpty ? "（无标题）" : info.title)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(2)
                .lineSpacing(3)
                .padding(.top, 20)

            HStack(spacing: 8) {
                if info.isLive {
                    HStack(spacing: 4) {
                        Circle().fill(.white).frame(width: 5, height: 5)
                        Text("直播中").font(.system(size: 11, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .frame(height: 20)
                    .background(Color.biliPink, in: Capsule())
                }
                if !info.areaName.isEmpty {
                    Text(info.parentAreaName.isEmpty ? info.areaName : "\(info.parentAreaName) · \(info.areaName)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(AppTheme.secondaryText)
                        .padding(.horizontal, 9)
                        .frame(height: 20)
                        .background(AppTheme.hover, in: Capsule())
                }
                if info.isLive {
                    Text("人气 \(Formatters.count(info.online))")
                        .font(.system(size: 13))
                        .foregroundStyle(AppTheme.secondaryText)
                }
                if let started = startedText(info) {
                    Text(started)
                        .font(.system(size: 13))
                        .foregroundStyle(AppTheme.secondaryText)
                }
            }
            .padding(.top, 12)

            anchorRow(info)
                .padding(.top, 18)

            if !info.description.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    Text("直播间简介")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AppTheme.primaryText)
                    Text(plainText(info.description))
                        .font(.system(size: 14))
                        .foregroundStyle(AppTheme.secondaryText)
                        .lineSpacing(5)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppTheme.hover, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.top, 18)
            }
        }
    }

    private func anchorRow(_ info: LiveRoomInfo) -> some View {
        Button {
            if info.uid > 0 { appState.openUser(info.uid) }
        } label: {
            HStack(spacing: 13) {
                CachedAsyncImage.avatar(url: model.anchor?.info.faceURL, pointSize: 44)
                    .frame(width: 44, height: 44)
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.anchor?.info.name ?? "主播")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AppTheme.primaryText)
                    if let followers = model.anchor?.followerCount {
                        Text("\(Formatters.count(followers)) 粉丝")
                            .font(.system(size: 12))
                            .foregroundStyle(AppTheme.secondaryText)
                    } else {
                        Text("主播")
                            .font(.system(size: 12))
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 16))
                .foregroundStyle(.red)
            Text(message).font(.system(size: 13)).foregroundStyle(.red)
            Spacer()
            Button("重试") { Task { await model.reconnect() } }
                .buttonStyle(.pill)
        }
        .padding(12)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
        .padding(.top, 18)
    }

    /// `live_time` 在没开播时是 "0000-00-00 00:00:00"，不显示。
    private func startedText(_ info: LiveRoomInfo) -> String? {
        guard info.isLive, !info.liveTime.isEmpty, !info.liveTime.hasPrefix("0000") else { return nil }
        return "开播于 \(info.liveTime)"
    }

    /// 简介里偶尔带 HTML 换行等残留，做一次最小清理。
    private func plainText(_ value: String) -> String {
        value
            .replacingOccurrences(of: "<br>", with: "\n")
            .replacingOccurrences(of: "<br/>", with: "\n")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }
}
