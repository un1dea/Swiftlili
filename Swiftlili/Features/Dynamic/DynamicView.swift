import SwiftUI

struct DynamicView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = DynamicViewModel()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                pageHeader

                ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                    dynamicCard(item)
                        .task { await model.loadMoreIfNeeded(current: item) }
                    if index < model.items.count - 1 {
                        Divider().padding(.leading, 60)
                    }
                }

                if model.isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                }
                if let error = model.errorMessage {
                    Button {
                        Task {
                            if model.items.isEmpty { await model.load() }
                            else { await model.loadMore() }
                        }
                    } label: {
                        Label("\(error)，点击重试", systemImage: "exclamationmark.circle.fill")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.red)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(Metrics.pagePadding)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .background(AppTheme.background)
        .task { await model.load() }
    }

    private var pageHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("动态")
                    .font(.system(size: 26, weight: .semibold))
                Text("来自你关注的 UP 主")
                    .font(.system(size: 13))
                    .foregroundStyle(AppTheme.secondaryText)
            }
            Spacer()
            Button { Task { await model.load() } } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AppTheme.secondaryText)
                    .frame(width: 34, height: 34)
                    .background(AppTheme.hover, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(model.isLoading)
            .help("刷新动态")
        }
        .padding(.bottom, 12)
    }

    private func dynamicCard(_ item: DynamicItem) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Button { appState.openUser(item.modules.moduleAuthor.mid) } label: {
                CachedAsyncImage(url: secureURL(item.modules.moduleAuthor.face), placeholderSymbol: "person.fill")
                    .frame(width: 46, height: 46)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 12) {
                Button { appState.openUser(item.modules.moduleAuthor.mid) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.modules.moduleAuthor.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(AppTheme.primaryText)
                        Text(item.modules.moduleAuthor.pubTime)
                            .font(.system(size: 12))
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                }
                .buttonStyle(.plain)

                if let text = item.modules.moduleDynamic.desc?.text, !text.isEmpty {
                    Text(text)
                        .font(.system(size: 15))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineSpacing(5)
                        .textSelection(.enabled)
                }

                majorContent(item.modules.moduleDynamic.major)

                if let original = item.orig {
                    forwardedContent(original)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func majorContent(_ major: DynamicItem.Modules.Body.Major?) -> some View {
        if let archive = major?.archive {
            archiveView(archive)
        } else {
            let pictures = pictureURLs(major)
            if !pictures.isEmpty {
                pictureGrid(pictures)
            }
            if let title = major?.opus?.title, !title.isEmpty {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppTheme.primaryText)
            }
            if let summary = major?.opus?.summary?.text, !summary.isEmpty {
                Text(summary)
                    .font(.system(size: 14))
                    .foregroundStyle(AppTheme.secondaryText)
                    .lineSpacing(4)
                    .lineLimit(5)
            }
        }
    }

    private func archiveView(_ archive: DynamicItem.Modules.Body.Major.Archive) -> some View {
        Button { appState.openVideo(archive.bvid) } label: {
            HStack(spacing: 14) {
                ZStack(alignment: .bottomTrailing) {
                    VideoThumbnail(url: secureURL(archive.cover), cornerRadius: 9)
                        .frame(width: 240)
                    Text(archive.durationText)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 4))
                        .padding(7)
                }

                VStack(alignment: .leading, spacing: 7) {
                    Text(archive.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineLimit(2)
                        .lineSpacing(2)
                    if !archive.desc.isEmpty {
                        Text(archive.desc)
                            .font(.system(size: 12.5))
                            .foregroundStyle(AppTheme.secondaryText)
                            .lineLimit(2)
                            .lineSpacing(2)
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 7) {
                        Label(archive.stat.play, systemImage: "play.fill")
                        metadataDot
                        Label(archive.stat.danmaku, systemImage: "text.bubble.fill")
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(AppTheme.secondaryText)
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(AppTheme.separator.opacity(0.7), lineWidth: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pictureGrid(_ pictures: [URL]) -> some View {
        let visiblePictures = Array(pictures.prefix(9))
        let columnCount = min(3, visiblePictures.count)
        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columnCount),
            spacing: 8
        ) {
            ForEach(Array(visiblePictures.enumerated()), id: \.offset) { _, url in
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        CachedAsyncImage(url: url)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .frame(maxWidth: columnCount == 1 ? 260 : 680, alignment: .leading)
    }

    private func forwardedContent(_ original: DynamicItem.Original) -> some View {
        HStack(alignment: .top, spacing: 14) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(AppTheme.separator)
                .frame(width: 3)

            VStack(alignment: .leading, spacing: 10) {
                Button { appState.openUser(original.modules.moduleAuthor.mid) } label: {
                    Text("@\(original.modules.moduleAuthor.name)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AppTheme.secondaryText)
                }
                .buttonStyle(.plain)

                if let text = original.modules.moduleDynamic.desc?.text, !text.isEmpty {
                    Text(text)
                        .font(.system(size: 14))
                        .foregroundStyle(AppTheme.primaryText)
                        .lineSpacing(4)
                }
                majorContent(original.modules.moduleDynamic.major)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var metadataDot: some View {
        Circle()
            .fill(AppTheme.secondaryText.opacity(0.5))
            .frame(width: 3, height: 3)
    }

    private func pictureURLs(_ major: DynamicItem.Modules.Body.Major?) -> [URL] {
        let values = (major?.draw?.items.map(\.src) ?? []) + (major?.opus?.pics?.map(\.url) ?? [])
        return values.compactMap(secureURL)
    }

    private func secureURL(_ value: String) -> URL? {
        let normalized = value.hasPrefix("//")
            ? "https:\(value)"
            : value.replacingOccurrences(of: "http://", with: "https://")
        return URL(string: normalized)
    }
}
