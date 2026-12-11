import SwiftUI

/// 直播列表页。点一个房间进入**独立的直播间页面**（`LiveRoomView`）。
struct LiveView: View {
    @StateObject private var model = LiveViewModel()
    private let columns = [GridItem(.adaptive(minimum: 240, maximum: 360), spacing: Metrics.cardSpacing)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .firstTextBaseline) {
                    Text("直播").font(.system(size: 24, weight: .semibold))
                    Spacer()
                    Button {
                        Task { await model.refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(AppTheme.secondaryText)
                            .frame(width: 32, height: 32)
                            .background(AppTheme.hover, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .disabled(model.isLoading)
                    .help("刷新直播列表")
                }

                areaPicker

                LazyVGrid(columns: columns, alignment: .leading, spacing: 28) {
                    ForEach(model.rooms) { room in
                        LiveRoomCard(room: room)
                            .onAppear {
                                guard room.id == model.rooms.last?.id else { return }
                                Task { await model.loadMoreIfNeeded(current: room) }
                            }
                    }
                }

                if model.isLoading {
                    ProgressView().frame(maxWidth: .infinity).padding()
                }
                if let error = model.errorMessage {
                    Button("加载失败：\(error)；点击重试") {
                        Task { await model.loadMore() }
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .foregroundStyle(.red)
                }
            }
            .padding(.horizontal, Metrics.pagePadding)
            .padding(.bottom, Metrics.pagePadding)
        }
        .background(AppTheme.background)
        .task { await model.loadInitialIfNeeded() }
    }

    /// 一级分区切换：与评论排序、UP 主页排序同一个样式（胶囊分段，选中为品牌粉）。
    private var areaPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(LiveParentArea.all) { area in
                    let isSelected = model.area == area
                    Button {
                        Task { await model.select(area) }
                    } label: {
                        Text(area.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(isSelected ? Color.white : AppTheme.secondaryText)
                            .padding(.horizontal, 14)
                            .frame(height: 30)
                            .background(isSelected ? Color.biliPink : Color.clear, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                }
            }
            .padding(3)
            .background(AppTheme.hover, in: Capsule())
        }
    }
}

/// 直播间卡片：封面（左上"直播中"、右下人气）+ 标题 + 主播。
struct LiveRoomCard: View {
    let room: LiveRoomSummary
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settings: SettingsStore
    @State private var hovered = false

    var body: some View {
        Button { appState.openLiveRoom(room.roomID) } label: {
            VStack(alignment: .leading, spacing: 10) {
                ZStack {
                    VideoThumbnail(url: room.coverURL, zoom: hovered ? 1.06 : 1)
                        .overlay {
                            ThumbnailHoverOverlay(isVisible: hovered)
                                .clipShape(RoundedRectangle(cornerRadius: Metrics.thumbnailRadius, style: .continuous))
                        }
                    VStack {
                        HStack {
                            liveBadge
                            Spacer()
                        }
                        Spacer()
                        HStack {
                            Spacer()
                            onlineBadge
                        }
                    }
                    .padding(8)
                }

                VStack(alignment: .leading, spacing: 7) {
                    Text(room.title.isEmpty ? "（无标题）" : room.title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(hovered ? Color.biliPink : AppTheme.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    HStack(spacing: 7) {
                        CachedAsyncImage.avatar(url: room.faceURL, pointSize: 20)
                            .frame(width: 20, height: 20)
                            .clipShape(Circle())
                        Text(room.anchorName).lineLimit(1)
                        if !room.areaName.isEmpty {
                            Text("·")
                            Text(room.areaName).lineLimit(1)
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.secondaryText)
                }
                .padding(.horizontal, 7)
                .padding(.bottom, 7)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AppTheme.hover.opacity(hovered ? 1 : 0))
                    .shadow(
                        color: .black.opacity(hovered ? 0.13 : 0),
                        radius: hovered ? 14 : 0,
                        y: hovered ? 6 : 0
                    )
            }
            .scaleEffect(hovered ? 1.015 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .zIndex(hovered ? 1 : 0)
        .scrollAwarePointerCursor { inside in
            let value = inside
                && !settings.disableCardHover && !settings.reduceAnimations && !settings.lowPowerMode
            guard value != hovered else { return }
            withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { hovered = value }
        }
        .onAppear { ScrollActivity.shared.startMonitoringIfNeeded() }
    }

    private var liveBadge: some View {
        HStack(spacing: 4) {
            Circle().fill(.white).frame(width: 5, height: 5)
            Text("直播中").font(.system(size: 10.5, weight: .bold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(Color.biliPink, in: Capsule())
    }

    private var onlineBadge: some View {
        HStack(spacing: 4) {
            Image(systemName: "person.fill").font(.system(size: 9))
            Text(Formatters.count(room.online)).font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 4))
    }
}
