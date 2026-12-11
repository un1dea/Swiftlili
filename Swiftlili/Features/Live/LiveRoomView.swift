import SwiftUI

/// 直播间页面。**独立于视频详情页**：自己的视图、自己的 view model。
///
/// 画面是浮在页面上方的那块播放器（见 `RootView` 里的 `MPVPlayerStage`），这里只在页面里
/// 预留一块 16:9 的黑色区域并上报它的位置，播放器贴在上面 —— 与视频页同一套机制，
/// 所以全屏、音量、清晰度这些控件直接可用。
struct LiveRoomView: View {
    /// 播放区圆角。浮动的播放器（`MPVPlayerStage`）直播时用同一个值，两者必须一致。
    static let playerCornerRadius: CGFloat = MPVPlaybackController.playerCornerRadius
    @StateObject private var model: LiveRoomViewModel
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var chatCenter = LiveChatCenter.shared

    init(roomID: Int64) {
        _model = StateObject(wrappedValue: LiveRoomViewModel(roomID: roomID))
    }

    var body: some View {
        GeometryReader { proxy in
            // 间距规则：播放区左边离侧栏 = 播放区右边离消息卡片 = `pagePadding`。
            //
            // 固定时：视口右边预留 "卡片列 + 一份间距"，播放区贴着视口左缘（再留一份 pagePadding）
            // 一直铺到视口右缘 —— 这样播放区右缘到卡片左缘正好是一份间距，不受居中、封顶的影响。
            // 收起后：没有卡片，按原来的方式居中，最宽 1100。
            let pinned = chatCenter.isPinned
            let reservedWidth: CGFloat = pinned
                ? LiveChatDock.width + LiveChatDock.trailingMargin + Metrics.pagePadding
                : 0
            let viewportWidth = proxy.size.width - reservedWidth
            let playerWidth = pinned
                ? max(0, viewportWidth - Metrics.pagePadding)
                : max(0, min(1100, viewportWidth) - Metrics.pagePadding * 2)
            // 不显示滚动条（见视频页同样的处理）。
            ScrollView(showsIndicators: false) {
                HStack(alignment: .top, spacing: 0) {
                    if pinned {
                        Color.clear.frame(width: Metrics.pagePadding)
                    } else {
                        Spacer(minLength: 0)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        playerArea(width: playerWidth)
                        if let info = model.info {
                            infoSection(info)
                        }
                        if let error = model.errorMessage {
                            errorBanner(error)
                        }
                    }
                    .frame(width: playerWidth)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, Metrics.pagePadding)
            }
            .padding(.trailing, reservedWidth)
            .reportsPlayerViewportBounds()
        }
        .background(AppTheme.background)
        .task {
            model.viewerUID = appState.user?.id ?? 0
            await model.load()
        }
        .onDisappear { model.stop() }
    }

    // MARK: - 播放区

    /// 黑色占位 + 状态层。播放中时上面盖的是浮动的播放器，这一层只在"加载中 / 未开播 / 出错"时可见。
    private func playerArea(width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: LiveRoomView.playerCornerRadius, style: .continuous)
            .fill(Color.black)
            .frame(width: width, height: width * 9 / 16)
            .overlay {
                playerStatusOverlay
                    .clipShape(RoundedRectangle(cornerRadius: LiveRoomView.playerCornerRadius, style: .continuous))
            }
            .reportsPlayerBounds()
    }

    @ViewBuilder
    private var playerStatusOverlay: some View {
        if model.isOffline, let info = model.info {
            ZStack {
                if let cover = info.coverURL {
                    CachedAsyncImage(url: cover, contentMode: .fill)
                        .blur(radius: 18)
                        .overlay(Color.black.opacity(0.55))
                }
                VStack(spacing: 10) {
                    Image(systemName: "moon.zzz")
                        .font(.system(size: 30, weight: .light))
                    Text(info.liveStatus == 2 ? "主播正在轮播" : "主播未开播")
                        .font(.system(size: 16, weight: .semibold))
                    Text("可以稍后再来看看")
                        .font(.system(size: 12))
                        .opacity(0.7)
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
                .buttonStyle(.bordered)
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
