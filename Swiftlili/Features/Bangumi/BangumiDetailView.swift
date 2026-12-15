import SwiftUI
import SwiftliliKit

/// 番剧详情：封面背景 + 海报 + 信息 + 立即播放，下面是选集货架和其它季。
/// 点分集进入普通的视频页（播放器 / 弹幕 / 评论完全复用），右侧栏的「选集」列出全部正片。
struct BangumiDetailView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var model: BangumiDetailViewModel
    @State private var expandedSummary = false
    @State private var showsAllEpisodes = false

    init(seasonID: Int64) { _model = StateObject(wrappedValue: BangumiDetailViewModel(seasonID: seasonID)) }

    var body: some View {
        GeometryReader { proxy in
            content(topInset: proxy.safeAreaInsets.top)
        }
        .background(AppTheme.background)
        .task { await model.load() }
        .onChange(of: model.season?.title) { appState.titleOverride = $0 }
        .onDisappear { appState.titleOverride = nil }
        .sheet(isPresented: $showsAllEpisodes) {
            if let season = model.season {
                BangumiEpisodeSheet(episodes: season.episodes) { ep in
                    showsAllEpisodes = false
                    play(ep, in: season)
                }
            }
        }
    }

    /// 背景一直铺到窗口顶（工具栏下面），所以滚动区忽略顶部安全区，内容自己让出 `topInset`。
    private func content(topInset: CGFloat) -> some View {
        ScrollView {
            if let season = model.season {
                VStack(alignment: .leading, spacing: 28) {
                    header(season, topInset: topInset)
                    if !season.episodes.isEmpty { episodes(season) }
                    if season.seasons.count > 1 { otherSeasons(season) }
                    if !season.staff.isEmpty || !season.actors.isEmpty { credits(season) }
                }
                .padding(.bottom, VideoGridMetrics.bottomInset)
                .backToTopButton()
            } else if let error = model.errorMessage {
                BangumiErrorView(message: error) { Task { await model.load() } }.padding(.top, 80 + topInset)
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 120 + topInset)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    // MARK: 头部

    private func header(_ season: BangumiSeason, topInset: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            // 背景：封面放大模糊，底部渐隐进窗口底色。
            CachedAsyncImage(url: season.cover, maximumPixelSize: 400)
                .blur(radius: 50).scaleEffect(1.4).opacity(0.55)
                .frame(height: 330 + topInset).clipped()
                .overlay(LinearGradient(colors: [.clear, AppTheme.background], startPoint: .center, endPoint: .bottom))
                .accessibilityHidden(true)
            HStack(alignment: .top, spacing: 26) {
                CachedAsyncImage(url: season.cover, maximumPixelSize: 700)
                    .frame(width: 190, height: 285)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.3), radius: 16, y: 8)
                VStack(alignment: .leading, spacing: 12) {
                    Text(season.title).font(.system(size: 28, weight: .bold)).lineLimit(2)
                    Text(metaLine(season)).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(2)
                    stats(season)
                    HStack(spacing: 10) {
                        if let first = season.episodes.first {
                            Button { play(first, in: season) } label: {
                                Label("立即播放", systemImage: "play.fill")
                                    .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.white)
                                    .padding(.horizontal, 20).frame(height: 34)
                                    .background(Color.accentColor, in: Capsule())
                            }
                            .buttonStyle(.plain).pointerCursor()
                        }
                        Button {
                            NSWorkspace.shared.open(URL(string: "https://www.bilibili.com/bangumi/play/ss\(season.seasonID)")!)
                        } label: {
                            Label("在网页打开", systemImage: "safari")
                                .font(.system(size: 13, weight: .medium))
                                .padding(.horizontal, 14).frame(height: 34)
                                .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                        .buttonStyle(.plain).pointerCursor()
                    }
                    .padding(.top, 2)
                    if !season.evaluate.isEmpty { summary(season.evaluate) }
                }
                .frame(maxWidth: 640, alignment: .leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, BangumiLayout.inset).padding(.top, 14 + topInset)
        }
    }

    private func metaLine(_ s: BangumiSeason) -> String {
        var parts: [String] = []
        if !s.pubTimeShow.isEmpty { parts.append(s.pubTimeShow) }
        parts.append(s.isFinish ? "已完结" : (s.newEpDesc.isEmpty ? "连载中" : s.newEpDesc))
        parts.append(contentsOf: s.areas.prefix(1))
        parts.append(contentsOf: s.styles.prefix(4))
        return parts.joined(separator: " · ")
    }

    private func stats(_ s: BangumiSeason) -> some View {
        HStack(spacing: 18) {
            if let score = s.score {
                VStack(alignment: .leading, spacing: 0) {
                    Text(String(format: "%.1f", score)).font(.system(size: 24, weight: .bold, design: .rounded)).foregroundStyle(Color.biliPink)
                    Text("\(Formatters.count(s.ratingCount))人评分").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            stat(Formatters.count(Int(s.views)), "播放")
            stat(Formatters.count(Int(s.danmakus)), "弹幕")
            if !s.followText.isEmpty { stat(s.followText.replacingOccurrences(of: "系列追番", with: "").replacingOccurrences(of: "追番", with: ""), "追番") }
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.system(size: 17, weight: .semibold, design: .rounded))
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func summary(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text).font(.system(size: 13)).foregroundStyle(.primary.opacity(0.85))
                .lineLimit(expandedSummary ? nil : 4).lineSpacing(2)
            if text.count > 110 {
                Button(expandedSummary ? "收起" : "展开") { withAnimation(.easeInOut(duration: 0.2)) { expandedSummary.toggle() } }
                    .buttonStyle(.plain).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.accentColor).pointerCursor()
            }
        }
        .padding(.top, 4)
    }

    // MARK: 选集

    private func episodes(_ season: BangumiSeason) -> some View {
        BangumiShelf(title: "正片 · 共 \(season.episodes.count) 集", trailing: (title: "全部分集", action: { showsAllEpisodes = true })) {
            ForEach(season.episodes) { ep in
                BangumiEpisodeCard(episode: ep) { play(ep, in: season) }
            }
        }
    }

    private func otherSeasons(_ season: BangumiSeason) -> some View {
        BangumiShelf(title: "系列作品") {
            ForEach(season.seasons) { ref in
                BangumiPosterCard(card: BangumiCard(seasonID: ref.seasonID, title: ref.title, cover: ref.cover, horizontalCover: nil,
                                                     subtitle: ref.seasonID == season.seasonID ? "当前" : "", badge: ref.badge,
                                                     score: "", follow: "", rank: nil)) {
                    if ref.seasonID != season.seasonID { appState.openBangumi(ref.seasonID) }
                }
                .frame(width: BangumiLayout.posterWidth)
            }
        }
    }

    private func credits(_ s: BangumiSeason) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if !s.actors.isEmpty { creditBlock("声优", s.actors) }
            if !s.staff.isEmpty { creditBlock("制作", s.staff) }
        }
        .padding(.horizontal, BangumiLayout.inset)
        .frame(maxWidth: 820, alignment: .leading)
    }

    private func creditBlock(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 17, weight: .bold))
            Text(text).font(.system(size: 12.5)).foregroundStyle(.secondary).lineSpacing(3)
        }
    }

    private func play(_ ep: BangumiEpisode, in season: BangumiSeason) {
        appState.openVideo(ep.bvid, cid: ep.cid, seasonID: season.seasonID)
    }
}

/// 分集卡：16:9 剧照 + 「第 N 话」+ 单集标题。大会员 / 预告角标在左上角。
private struct BangumiEpisodeCard: View {
    let episode: BangumiEpisode
    var onOpen: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 7) {
                Color.clear.aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay { CachedAsyncImage(url: episode.cover, maximumPixelSize: 480) }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                    .overlay(alignment: .topLeading) {
                        if !episode.badge.isEmpty { BangumiBadge(text: episode.badge).padding(6) }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if episode.durationSeconds > 0 {
                            Text(Formatters.duration(episode.durationSeconds))
                                .font(.system(size: 10.5, weight: .medium).monospacedDigit()).foregroundStyle(.white)
                                .padding(.horizontal, 6).frame(height: 18)
                                .background(.black.opacity(0.55), in: Capsule()).padding(6)
                        }
                    }
                    .scaleEffect(hovering ? 1.03 : 1)
                    .shadow(color: .black.opacity(hovering ? 0.25 : 0), radius: 10, y: 5)
                    .animation(.spring(response: 0.3, dampingFraction: 0.8), value: hovering)
                VStack(alignment: .leading, spacing: 1) {
                    Text(episode.showTitle.isEmpty ? episode.number : episode.showTitle)
                        .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if !episode.longTitle.isEmpty, !episode.showTitle.contains(episode.longTitle) {
                        Text(episode.longTitle).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .frame(width: 236, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointerCursor()
    }
}


/// 全部分集面板：集数多（几百上千）时按 50 集一段分组，顶部用下拉选区间；点哪集播哪集。
private struct BangumiEpisodeSheet: View {
    let episodes: [BangumiEpisode]
    var onSelect: (BangumiEpisode) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var group = 0
    @State private var descending = false

    private let groupSize = 50
    private var groupCount: Int { max(1, (episodes.count + groupSize - 1) / groupSize) }
    private var visible: [BangumiEpisode] {
        let start = group * groupSize
        let slice = Array(episodes[start..<min(start + groupSize, episodes.count)])
        return descending ? slice.reversed() : slice
    }
    private func label(_ g: Int) -> String {
        "\(g * groupSize + 1)–\(min((g + 1) * groupSize, episodes.count))"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("全部分集").font(.system(size: 15, weight: .semibold))
                Text("\(episodes.count)").font(.system(size: 13)).foregroundStyle(.secondary)
                Spacer()
                if groupCount > 1 {
                    Menu {
                        ForEach(0..<groupCount, id: \.self) { g in
                            Button { group = g } label: {
                                if g == group { Label(label(g), systemImage: "checkmark") } else { Text(label(g)) }
                            }
                        }
                    } label: { BangumiFilterChip(title: label(group), symbol: "number", active: true) }
                    .bangumiChipMenu()
                }
                Button { descending.toggle() } label: {
                    BangumiFilterChip(title: descending ? "倒序" : "正序",
                                      symbol: descending ? "arrow.down" : "arrow.up", active: false)
                }
                .buttonStyle(.plain).pointerCursor()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 10)], spacing: 10) {
                    ForEach(visible) { ep in
                        Button { onSelect(ep) } label: {
                            VStack(spacing: 2) {
                                Text(ep.number.isEmpty ? ep.showTitle : ep.number)
                                    .font(.system(size: 14, weight: .semibold).monospacedDigit()).lineLimit(1)
                                if !ep.badge.isEmpty { Text(ep.badge).font(.system(size: 9.5, weight: .medium)).opacity(0.7) }
                            }
                            .frame(maxWidth: .infinity).frame(height: 44)
                            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).pointerCursor()
                        .help(ep.showTitle)
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 560, height: 520)
    }
}
