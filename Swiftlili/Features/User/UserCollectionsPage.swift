import SwiftUI
import SwiftliliKit

/// UP 主主页「合集」：合集和系列的卡片。
struct UserCollectionsPage: View {
    @ObservedObject var model: UserCollectionsModel
    let headerHeight: CGFloat
    let toolbarHeight: CGFloat
    let onScrolled: (Bool) -> Void
    let onOpen: (UserCollection) -> Void

    var body: some View {
        ZStack {
            VideoGrid(
                videos: model.items.map(\.card),
                onOpen: { video in if let collection = model.collection(id: video.id) { onOpen(collection) } },
                menu: { _ in [] },
                onNearEnd: { Task { await model.loadMore() } },
                restoreKey: "user-\(model.mid)-collections",
                isLoadingMore: !model.items.isEmpty && model.isLoading,
                pinnedHeader: headerHeight,
                onScrolled: onScrolled
            )
            GridStatus(
                isEmpty: model.items.isEmpty,
                isLoading: model.isLoading || !model.hasLoaded,
                errorMessage: model.errorMessage,
                emptySymbol: "rectangle.stack",
                emptyText: "TA 还没有合集",
                retry: { Task { await model.loadMore() } }
            )
            .padding(.top, toolbarHeight + headerHeight)
        }
        .task { await model.loadIfNeeded() }
    }
}

/// 一个合集里的视频。
struct UserCollectionVideosPage: View {
    @ObservedObject var model: UserCollectionVideosModel
    let headerHeight: CGFloat
    let toolbarHeight: CGFloat
    let onScrolled: (Bool) -> Void

    var body: some View {
        ZStack {
            VideoGrid(
                videos: model.videos,
                onNearEnd: { Task { await model.loadMore() } },
                restoreKey: "user-\(model.collection.mid)-\(model.collection.id)-\(model.reversed)",
                isLoadingMore: !model.videos.isEmpty && model.isLoading,
                pinnedHeader: headerHeight,
                onScrolled: onScrolled
            )
            GridStatus(
                isEmpty: model.videos.isEmpty,
                isLoading: model.isLoading || !model.hasLoaded,
                errorMessage: model.errorMessage,
                emptySymbol: "play.rectangle",
                emptyText: "这个\(model.collection.kindTitle)里没有视频",
                retry: { Task { await model.loadMore() } }
            )
            .padding(.top, toolbarHeight + headerHeight)
        }
        .task { await model.loadIfNeeded() }
    }
}

/// 打开合集后标签条右侧：名字、返回列表、顺序。
struct UserCollectionBar: View {
    @ObservedObject var model: UserCollectionVideosModel
    let onBack: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(model.collection.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Text("\(model.collection.total) 个视频").font(.system(size: 12)).foregroundStyle(.secondary).fixedSize()
            Button(action: onBack) { Label("全部合集", systemImage: "chevron.left") }
                .buttonStyle(PillButtonStyle(fixedHeight: 30, isSelector: true))
                .fixedSize()
            FilterMenu(name: "顺序",
                       options: [false, true].map { (model.collection.orderTitle(reversed: $0), $0) },
                       selection: Binding(get: { model.reversed }, set: { value in Task { await model.setReversed(value) } }),
                       symbol: "arrow.up.arrow.down")
        }
    }
}
