import SwiftUI
import SwiftliliKit

struct CollectionRoute: Hashable {
    let collection: UserCollection
    let ownerName: String
}

private struct OpenCollectionKey: EnvironmentKey {
    static let defaultValue: @Sendable (CollectionRoute) -> Void = { _ in }
}

extension EnvironmentValues {
    /// 打开 UP 主的某个合集 / 系列。
    var openCollection: @Sendable (CollectionRoute) -> Void {
        get { self[OpenCollectionKey.self] }
        set { self[OpenCollectionKey.self] = newValue }
    }
}

/// 一个合集里的视频：页头是名字、数量和顺序，下面是和别处一样的视频网格。
struct UserCollectionScreen: View {
    @StateObject private var model: UserCollectionVideosModel
    @Environment(\.openVideo) private var openVideo
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var padLayout = PadLayout.shared
    @State private var sideBar = SafeInsets.hasSideStatusBar

    init(route: CollectionRoute) {
        _model = StateObject(wrappedValue: UserCollectionVideosModel(collection: route.collection, ownerName: route.ownerName))
    }

    private var barHeight: CGFloat {
        if SafeInsets.hasSideStatusBar { return 80 }
        return SafeInsets.top + (UIDevice.current.userInterfaceIdiom == .pad ? 50 : 44)
    }

    private var headerHeight: CGFloat {
        8 + UIFont.preferredFont(forTextStyle: .title3).lineHeight.rounded(.up) + 4 + 36 + 4
    }

    var body: some View {
        VideoCollection(
            videos: model.videos,
            topInset: barHeight,
            header: AnyView(header),
            headerHeight: headerHeight,
            footer: footer,
            onNearEnd: { _ in Task { await model.loadMore() } },
            onSelect: { openVideo($0) },
            onRetry: { Task { await model.loadMore() } },
            onRefresh: { await model.reload() },
            fadesOnlyStatusBar: true
        )
        .ignoresSafeArea()
        .background(Color(.systemBackground))
        .overlay(alignment: .topLeading) { if !SafeInsets.hasSideBack { backButton } }
        .sideControls($sideBar) { dismiss() }
        .task { await model.loadIfNeeded() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.collection.title).font(.title3.weight(.bold)).lineLimit(1)
            HStack {
                Text("\(model.collection.kindTitle) · \(model.collection.total) 个视频")
                    .font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button { Task { await model.setReversed(!model.reversed) } } label: {
                    Label(model.collection.orderTitle(reversed: model.reversed), systemImage: "arrow.up.arrow.down")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("切换顺序")
            }
            .frame(height: 36)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: headerHeight, alignment: .top)
    }

    private var footer: VideoCollectionFooter {
        if let error = model.errorMessage { return .message(error, retryable: true) }
        if !model.hasLoaded || (model.isLoading && model.videos.isEmpty) { return .loading }
        if model.videos.isEmpty { return .message("这里没有视频", retryable: false) }
        if model.isLoading { return .loading }
        return model.hasMore ? .none : .end("没有更多了")
    }

    private var backButton: some View {
        Button { dismiss() } label: {
            Image(systemName: "chevron.backward")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .modifier(FloatingGlassCircle())
        }
        .buttonStyle(.plain)
        .padding(.leading, 16)
        .padding(.top, SafeInsets.top)
        .ignoresSafeArea(edges: .top)
        .accessibilityLabel("返回")
    }
}
