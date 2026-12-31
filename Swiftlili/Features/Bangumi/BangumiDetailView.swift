import SwiftUI
import SwiftliliKit

/// 番剧详情：封面背景 + 海报 + 信息 + 立即播放，下面是选集货架和其它季。
/// 点分集进入普通的视频页（播放器 / 弹幕 / 评论完全复用），右侧栏的「选集」列出全部正片。
struct BangumiDetailView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var model: BangumiDetailViewModel
    @State private var showsInfo = false
    @State private var showsAllEpisodes = false
    @State private var message: String?

    init(seasonID: Int64) { _model = StateObject(wrappedValue: BangumiDetailViewModel(seasonID: seasonID)) }

    var body: some View {
        GeometryReader { proxy in
            content(topInset: proxy.safeAreaInsets.top)
        }
        .background(AppTheme.background)
        .task { await model.load() }
        .onChange(of: model.season?.title) { appState.titleOverride = $0 }
        .onDisappear { appState.titleOverride = nil }
        .sheet(isPresented: $showsInfo) {
            if let season = model.season { BangumiInfoSheet(season: season) }
        }
        .sheet(isPresented: $showsAllEpisodes) {
            if let season = model.season {
                BangumiEpisodeSheet(episodes: season.episodes) { ep in
                    showsAllEpisodes = false
                    play(ep, in: season)
                }
            }
        }
    }

    /// 头图一直铺到窗口顶（工具栏下面）。头部固定深色，下面跟随系统外观。
    /// 列表部分和发现页共用原生容器，卡片都复用。
    @ViewBuilder private func content(topInset: CGFloat) -> some View {
        if let season = model.season {
            BangumiDiscoverList(
                hero: AnyView(header(season, topInset: topInset)),
                heroHeight: topInset + 372,
                shelves: shelves(season),
                pinOffset: .greatestFiniteMagnitude,
                onPinned: { _ in },
                onOpen: { if $0.seasonID != season.seasonID { appState.openBangumi($0.seasonID) } })
                .ignoresSafeArea(.container, edges: .top)
        } else if let error = model.errorMessage {
            BangumiErrorView(message: error) { Task { await model.load() } }.frame(maxHeight: .infinity, alignment: .top).padding(.top, 80)
        } else {
            BangumiDetailSkeleton(topInset: topInset).ignoresSafeArea(.container, edges: .top)
        }
    }

    // MARK: 头部

    private func header(_ season: BangumiSeason, topInset: CGFloat) -> some View {
        HStack(alignment: .bottom, spacing: 32) {
            VStack(alignment: .leading, spacing: 12) {
                Text(season.isFinish ? "全 \(season.episodes.count) 话现已上线" : (season.newEpDesc.isEmpty ? "连载中" : season.newEpDesc))
                    .font(.system(size: 11.5, weight: .semibold))
                    .padding(.horizontal, 10).frame(height: 22)
                    .glassSurface(.panel, in: .capsule)
                Text(season.title)
                    .font(.system(size: 36, weight: .heavy))
                    .lineLimit(2).minimumScaleFactor(0.7)
                    .textSelection(.enabled)
                Text(["番剧", season.styles.prefix(4).joined(separator: " · ")].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 13, weight: .medium)).opacity(0.75)
                actions(season).padding(.vertical, 4)
                if !season.evaluate.isEmpty {
                    Text(season.evaluate.replacingOccurrences(of: "\n", with: " "))
                        .font(.system(size: 13)).lineSpacing(3).lineLimit(3).opacity(0.9)
                }
                specs(season)
            }
            .frame(maxWidth: 560, alignment: .leading)
            Spacer(minLength: 0)
            CachedAsyncImage(url: season.cover, maximumPixelSize: 900)
                .frame(width: 240, height: 320)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
                .accessibilityHidden(true)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, BangumiLayout.inset + 8)
        .padding(.top, topInset + 20)
        .padding(.bottom, 32)
        // 顶部回弹时托管视图变高：内容贴底不动，背景向上铺满。
        .frame(maxHeight: .infinity, alignment: .bottom)
        .background(backdrop(season))
        // 背景始终压得很暗，不用按图片加深。
        .glassOverPicture()
    }

    /// 氛围背景：极小尺寸的海报放大后本身就是柔和色块，再压一层深色保证文字对比。
    private func backdrop(_ season: BangumiSeason) -> some View {
        Color(white: 0.11)
            .overlay {
                CachedAsyncImage(url: season.cover, maximumPixelSize: 80)
                    .blur(radius: 60, opaque: true)
            }
            .clipped()
            .overlay(Color.black.opacity(0.45))
            .accessibilityHidden(true)
    }

    private func actions(_ season: BangumiSeason) -> some View {
        HStack(spacing: 10) {
            if let first = season.episodes.first {
                Button { play(first, in: season) } label: {
                    Label("播放第 1 话", systemImage: "play.fill")
                        .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.black)
                        .padding(.horizontal, 24).frame(height: 36)
                        .background(.white, in: Capsule()).contentShape(Capsule())
                }
                .keyboardShortcut(.defaultAction)
            }
            BangumiFollowButton(seasonID: season.seasonID, seasonType: season.type, style: .hero) { show($0) }
            circleButton("info", "详细信息") { showsInfo = true }
            circleButton("link", "拷贝链接") { BangumiLink.copy(season.seasonID) }
            circleButton("safari", "在浏览器中打开") { NSWorkspace.shared.open(BangumiLink.url(season.seasonID)) }
            if let message {
                Text(message).font(.system(size: 12, weight: .medium)).lineLimit(1).opacity(0.85)
            }
        }
        .buttonStyle(.plain)
    }

    /// 追番结果的提示：在按钮后面出现两秒。
    private func show(_ text: String) {
        message = text
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if message == text { message = nil }
        }
    }

    private func circleButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13.5, weight: .semibold))
                .frame(width: 36, height: 36)
                .glassSurface(.control, in: .circle, interactive: true).contentShape(Circle())
        }
        .accessibilityLabel(label)
        .help(label)
    }

    private func specs(_ season: BangumiSeason) -> some View {
        HStack(spacing: 10) {
            Text([season.pubTimeShow, season.areas.first ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
            if let score = season.score {
                Text("★ " + String(format: "%.1f", score)).fontWeight(.semibold)
            }
            if !season.evaluate.isEmpty {
                Button("更多") { showsInfo = true }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .bold))
            }
        }
        .font(.system(size: 12)).opacity(0.75)
    }

    // MARK: 选集

    private func shelves(_ season: BangumiSeason) -> [BangumiShelfData] {
        var result = [BangumiShelfData(title: "正片 · 共 \(season.episodes.count) 集", cards: [],
                                       trailing: ("全部分集", { showsAllEpisodes = true }),
                                       episodes: season.episodes, onEpisode: { play($0, in: season) })]
        if season.seasons.count > 1 {
            result.append(BangumiShelfData(title: "系列作品", cards: season.seasons.map { ref in
                BangumiCard(seasonID: ref.seasonID, title: ref.title, cover: ref.cover, horizontalCover: nil,
                            subtitle: ref.seasonID == season.seasonID ? "当前" : "", badge: ref.badge,
                            score: "", follow: "", rank: nil)
            }))
        }
        return result
    }

    private func play(_ ep: BangumiEpisode, in season: BangumiSeason) {
        appState.openVideo(ep.bvid, cid: ep.cid, seasonID: season.seasonID, aspect: ep.aspect)
    }
}

/// 详细信息：简介、资讯、数据、演职员。
private struct BangumiInfoSheet: View {
    let season: BangumiSeason
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(season.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Spacer()
                Button("完成") { dismiss() }.buttonStyle(.pillProminent).keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if !season.evaluate.isEmpty { block("简介", season.evaluate) }
                    group("资讯", [("首播", season.pubTimeShow), ("地区", season.areas.joined(separator: "、")),
                                  ("风格", season.styles.joined(separator: "、")),
                                  ("状态", season.isFinish ? "已完结" : (season.newEpDesc.isEmpty ? "连载中" : season.newEpDesc))])
                    group("数据", [("评分", season.score.map { String(format: "%.1f（%@人评分）", $0, Formatters.count(season.ratingCount)) } ?? ""),
                                  ("播放", Formatters.count(Int(season.views))), ("弹幕", Formatters.count(Int(season.danmakus))),
                                  ("追番", season.followText)])
                    if !season.actors.isEmpty { block("声优", season.actors) }
                    if !season.staff.isEmpty { block("制作", season.staff) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
        }
        .frame(width: 540, height: 500)
    }

    private func block(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(text).font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(3).textSelection(.enabled)
        }
    }

    private func group(_ title: String, _ rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            ForEach(rows.filter { !$0.1.isEmpty }, id: \.0) { row in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(row.0).foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
                    Text(row.1).textSelection(.enabled)
                }
                .font(.system(size: 13))
            }
        }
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

    /// 用原生菜单：macOS 12 的无边框 `Menu` 画不出自定义的胶囊。
    private func showGroupMenu() {
        let menu = NSMenu()
        for g in 0..<groupCount {
            let entry = ClosureMenuItem(title: label(g)) { group = g }
            entry.state = g == group ? .on : .off
            menu.addItem(entry)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("全部分集").font(.system(size: 15, weight: .semibold))
                Text("\(episodes.count)").font(.system(size: 13)).foregroundStyle(.secondary)
                Spacer()
                if groupCount > 1 {
                    Button(action: showGroupMenu) {
                        BangumiFilterChip(title: label(group), symbol: "number", active: true)
                    }
                    .buttonStyle(.plain).pointerCursor()
                }
                Button { descending.toggle() } label: {
                    BangumiFilterChip(title: descending ? "倒序" : "正序",
                                      symbol: descending ? "arrow.down" : "arrow.up", active: false)
                }
                .buttonStyle(.plain).pointerCursor()
                Button("完成") { dismiss() }.buttonStyle(.pillProminent).keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            BangumiEpisodeGrid(episodes: visible, onSelect: onSelect)
        }
        .frame(width: 560, height: 520)
    }
}
