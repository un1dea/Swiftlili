import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var model: LibraryViewModel
    let title: String
    private let columns = [GridItem(.adaptive(minimum: 240, maximum: 360), spacing: Metrics.cardSpacing)]

    init(mode: LibraryViewModel.Mode, title: String) {
        _model = StateObject(wrappedValue: LibraryViewModel(mode: mode)); self.title = title
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(title).font(.system(size: 24, weight: .semibold))
                    Spacer()
                    if model.mode == .history {
                        historySearchField
                    }
                    if !model.folders.isEmpty {
                        Picker("收藏夹", selection: $model.selectedFolderID) {
                            ForEach(model.folders) { Text("\($0.title)（\($0.mediaCount)）").tag(Optional($0.id)) }
                        }.frame(width: 240).onChange(of: model.selectedFolderID) { _ in Task { await model.load(user: appState.user) } }
                    }
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 28) {
                    ForEach(model.filteredVideos) { video in
                        VideoCard(
                            video: video,
                            libraryContext: cardContext,
                            onRemoved: { model.remove(video) }
                        )
                            .onAppear {
                                // 搜索没命中时继续翻页 —— 想找的记录可能还在后面的页里。
                                let isLast = video.id == model.filteredVideos.last?.id
                                guard isLast || model.hasNoMatches else { return }
                                Task { await model.loadMoreIfNeeded(current: video, user: appState.user) }
                            }
                    }
                }
                if model.isLoading {
                    ProgressView().frame(maxWidth: .infinity).padding()
                }
                if let error = model.errorMessage, !model.videos.isEmpty {
                    Button("加载失败：\(error)；点击重试") {
                        Task { await model.loadMoreIfNeeded(user: appState.user) }
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity)
                }
                if model.filteredVideos.isEmpty && !model.isLoading {
                    VStack(spacing: 10) {
                        Image(systemName: model.hasNoMatches ? "magnifyingglass" : "tray").font(.largeTitle)
                        Text(model.hasNoMatches
                             ? "没有匹配「\(model.searchText)」的记录"
                             : (model.errorMessage ?? "这里暂时没有视频"))
                        if model.errorMessage != nil {
                            Button("重试") { Task { await model.load(user: appState.user) } }
                                .buttonStyle(.bordered)
                        }
                    }
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(60)
                }
            }.padding(Metrics.pagePadding)
        }.task { await model.load(user: appState.user) }
    }

    private var historySearchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.secondaryText)
            TextField("搜索浏览记录", text: $model.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .frame(width: 170)
            if !model.searchText.isEmpty {
                Button {
                    model.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(AppTheme.secondaryText)
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help("清空搜索")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(AppTheme.cardBackground, in: Capsule())
    }

    private var cardContext: VideoCardLibraryContext {
        switch model.mode {
        case .watchLater:
            return .watchLater
        case .favorites:
            guard let folderID = model.selectedFolderID else { return .standard }
            return .favorites(folderID: folderID)
        case .history:
            return .standard
        }
    }
}
