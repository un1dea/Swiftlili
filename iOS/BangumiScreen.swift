import SwiftUI
import SwiftliliKit

// MARK: - 路由 / 环境

/// 番剧详情页（推到各栏目自己的导航栈里）。
struct BangumiRoute: Hashable { let seasonID: Int64 }

private struct OpenBangumiKey: EnvironmentKey {
    static let defaultValue: @Sendable (Int64) -> Void = { _ in }
}

extension EnvironmentValues {
    var openBangumi: @Sendable (Int64) -> Void {
        get { self[OpenBangumiKey.self] }
        set { self[OpenBangumiKey.self] = newValue }
    }
}

extension BangumiEpisode {
    /// 点分集进视频页：用一张只带 bvid / 标题 / season 的卡片。
    func asVideo(seasonID: Int64) -> Video {
        var video = Video(id: bvid, title: showTitle.isEmpty ? longTitle : showTitle, creator: "", views: "", published: "",
                          duration: Formatters.duration(durationSeconds), thumbnailURL: cover, ownerID: nil)
        video.seasonID = seasonID
        return video
    }
}

// MARK: - 番剧栏目：发现 / 索引 / 排行 / 时间表

/// 与「热门 / 直播」同一套外壳：顶部液态玻璃切换器 + 可跟手左右拖动的分页。
struct BangumiScreen: View {
    @ObservedObject private var model = BangumiViewModel.shared
    @Environment(\.padSidebarButtonInset) private var sidebarInset
    @State private var index = 0
    @StateObject private var progress = PagerProgress()

    private let tabs = BangumiViewModel.Tab.allCases

    var body: some View {
        let inset = SafeInsets.top + 54
        ZStack(alignment: .top) {
            PagerRepresentable(
                pages: [
                    AnyView(BangumiDiscoverPage(model: model, topInset: inset)),
                    AnyView(BangumiIndexPage(model: model, topInset: inset)),
                    AnyView(BangumiRankPage(model: model, topInset: inset)),
                    AnyView(BangumiTimelinePage(model: model, topInset: inset)),
                ],
                selection: $index, progress: progress
            )
            .ignoresSafeArea(edges: .vertical)

            TopScrim(height: SafeInsets.top + 64)

            TabSwitcher(titles: tabs.map(\.title), progress: progress) { index = $0 }
                .padding(.leading, max(14, 12 + sidebarInset))
                .padding(.trailing, 14)
                .padding(.top, SafeInsets.barTop(height: TabSwitcherView.height))
        }
        .ignoresSafeArea(edges: .top)
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: index) { model.tab = tabs[$0] }
        .task(id: index) {
            model.tab = tabs[index]
            await model.loadInitialIfNeeded()
        }
        #if DEBUG
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-debugBangumiTab"), args.indices.contains(i + 1), let n = Int(args[i + 1]) { index = n }
        }
        #endif
    }
}

/// 每一页共用的竖向滚动容器：顶部让出玻璃切换器，底部让出标签栏。
private struct BangumiPageScroll<Content: View>: View {
    let topInset: CGFloat
    var onRefresh: (() async -> Void)?
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: topInset)
                content()
                Color.clear.frame(height: UIDevice.current.userInterfaceIdiom == .phone ? 90 : 30)
            }
        }
        .refreshable { await onRefresh?() }
        .ignoresSafeArea(edges: .top)
    }
}

// MARK: 发现

private struct BangumiDiscoverPage: View {
    @ObservedObject var model: BangumiViewModel
    let topInset: CGFloat
    @Environment(\.openBangumi) private var openBangumi

    var body: some View {
        BangumiPageScroll(topInset: topInset, onRefresh: { await model.loadDiscover() }) {
            VStack(alignment: .leading, spacing: 24) {
                if !model.rank.isEmpty {
                    BangumiHero(cards: Array(model.rank.prefix(5)), open: openBangumi)
                } else if model.isLoadingDiscover {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.secondary.opacity(0.12))
                        .frame(height: 200).padding(.horizontal, 16)
                }
                shelf("热门追番", model.hotShelf)
                shelf("本周排行", Array(model.rank.dropFirst(5).prefix(12)), rank: true)
                shelf("高分佳作", model.scoreShelf)
                shelf("最近更新", model.recentShelf)
                if let error = model.discoverError, model.hotShelf.isEmpty {
                    BangumiMessage(text: error, retry: { Task { await model.loadDiscover() } })
                }
            }
        }
    }

    @ViewBuilder private func shelf(_ title: String, _ cards: [BangumiCard], rank: Bool = false) -> some View {
        if !cards.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.title3.weight(.bold)).padding(.horizontal, 16)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(cards) { card in
                            BangumiPoster(card: card, showsRank: rank) { openBangumi(card.seasonID) }.frame(width: 122)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }
}

/// 大海报轮播：当前卡片左边与页面内容（货架标题）对齐，右侧露出下一张的一角；跟手拖动，松手按距离 / 速度翻页。
/// 底部只铺一层短渐变托住文字，画面其余部分原样露出。每 7 秒自动翻页，手指按着时暂停。
private struct BangumiHero: View {
    let cards: [BangumiCard]
    let open: @Sendable (Int64) -> Void
    @State private var index = 0
    @State private var drag: CGFloat = 0
    @State private var dragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let timer = Timer.publish(every: 7, on: .main, in: .common).autoconnect()
    private static let inset: CGFloat = 16
    private static let gap: CGFloat = 10
    private static let peek: CGFloat = 28
    /// 卡片宽度封顶、高度按比例：iPad 宽屏上不再拉成一条又宽又扁的横幅（封面是 16:9，扁了会被裁掉大半）。
    private static let maxCardWidth: CGFloat = 600
    private static let aspect: CGFloat = 0.54
    @State private var containerWidth: CGFloat = 0

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                let cardW = cardWidth(for: geo.size.width)
                let height = cardW * Self.aspect
                let stride = cardW + Self.gap
                ZStack(alignment: .topLeading) {
                    ForEach(Array(cards.enumerated()), id: \.element.id) { i, card in
                        page(card)
                            .frame(width: cardW, height: height)
                            .offset(x: Self.inset + CGFloat(i - index) * stride + drag)
                            .onTapGesture { i == index ? open(card.seasonID) : go(i) }
                    }
                }
                .frame(width: geo.size.width, height: height, alignment: .topLeading)
                .clipped()
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture(minimumDistance: 12)
                    .onChanged { v in
                        // 竖向为主时交给外层列表滚动。
                        guard dragging || abs(v.translation.width) > abs(v.translation.height) else { return }
                        dragging = true
                        let x = v.translation.width
                        let blocked = (x > 0 && index == 0) || (x < 0 && index == cards.count - 1)
                        drag = blocked ? x * 0.3 : x
                    }
                    .onEnded { v in
                        guard dragging else { return }
                        dragging = false
                        let predicted = v.predictedEndTranslation.width
                        if drag < -stride * 0.18 || predicted < -stride * 0.5 { go(index + 1) }
                        else if drag > stride * 0.18 || predicted > stride * 0.5 { go(index - 1) }
                        else { go(index) }
                    })
            }
            .frame(height: cardWidth(for: containerWidth) * Self.aspect)
            HStack(spacing: 6) {
                ForEach(cards.indices, id: \.self) { i in
                    Circle().fill(i == index ? Color.primary.opacity(0.7) : Color.primary.opacity(0.2)).frame(width: 6, height: 6)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: index)
        }
        .background(GeometryReader { proxy in
            Color.clear.onAppear { containerWidth = proxy.size.width }
                .onChange(of: proxy.size.width) { containerWidth = $0 }
        })
        .onReceive(timer) { _ in
            guard !dragging, cards.count > 1 else { return }
            go((index + 1) % cards.count)
        }
    }

    private func cardWidth(for container: CGFloat) -> CGFloat {
        let width = container > 0 ? container : 360
        return min(max(width - Self.inset * 2 - Self.peek, 200), Self.maxCardWidth)
    }

    private func page(_ card: BangumiCard) -> some View {
        ZStack(alignment: .bottomLeading) {
            Color.secondary.opacity(0.12)
                .overlay { CachedImage(url: card.horizontalCover ?? card.cover) }
            LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 3) {
                if !card.badge.isEmpty { BangumiBadge(text: card.badge).padding(.bottom, 3) }
                Text(card.title).font(.title3.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                Text([card.subtitle, card.score, card.follow].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
            }
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
            .padding(.horizontal, 14).padding(.bottom, 12)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }

    private func go(_ i: Int) {
        let target = min(max(i, 0), cards.count - 1)
        if reduceMotion { index = target; drag = 0 }
        else { withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { index = target; drag = 0 } }
    }
}

// MARK: 索引

private struct BangumiIndexPage: View {
    @ObservedObject var model: BangumiViewModel
    let topInset: CGFloat
    @Environment(\.openBangumi) private var openBangumi

    var body: some View {
        // 长列表用 UICollectionView（格子复用）；筛选条作为列表头一起滚动。
        BangumiCollection(
            cards: model.indexCards,
            topInset: topInset,
            header: AnyView(filterBar),
            footer: model.indexCards.isEmpty && !model.isLoadingIndex
                ? AnyView(BangumiMessage(text: model.indexError ?? "没有符合条件的番剧",
                                         retry: model.indexError == nil ? nil : { Task { await model.loadMoreIndex() } }))
                : nil,
            skeletonCount: model.isLoadingIndex || (model.hasMoreIndex && !model.indexCards.isEmpty) ? 6 : 0,
            onNearEnd: { Task { await model.loadMoreIndex() } },
            onSelect: { openBangumi($0.seasonID) },
            onRefresh: { await model.refresh() })
            .ignoresSafeArea(edges: .top)
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let condition = model.condition {
                    Menu {
                        ForEach(condition.orders) { o in
                            Button { model.order = o.field } label: {
                                if o.field == model.order { Label(o.name, systemImage: "checkmark") } else { Text(o.name) }
                            }
                        }
                    } label: {
                        chip(condition.orders.first { $0.field == model.order }?.name ?? "排序", active: true, symbol: "arrow.up.arrow.down")
                    }
                    ForEach(condition.filters.filter { $0.field != "spoken_language_type" && $0.field != "season_version" }) { filter in
                        let selected = model.selectedFilters[filter.field]
                        Menu {
                            ForEach(filter.values, id: \.keyword) { value in
                                Button { model.setFilter(filter.field, keyword: value.keyword) } label: {
                                    if (selected ?? "-1") == value.keyword { Label(value.name, systemImage: "checkmark") } else { Text(value.name) }
                                }
                            }
                        } label: {
                            chip(filter.values.first { $0.keyword == selected }?.name ?? filter.name, active: selected != nil, symbol: "chevron.down")
                        }
                    }
                    if !model.selectedFilters.isEmpty {
                        Button("清除") { model.clearFilters() }.font(.footnote.weight(.medium))
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func chip(_ title: String, active: Bool, symbol: String) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.footnote.weight(.medium))
            Image(systemName: symbol).font(.system(size: 9, weight: .bold)).opacity(0.7)
        }
        .foregroundStyle(active ? Color.white : Color.primary)
        .padding(.horizontal, 12).frame(height: 32)
        .background(active ? Color("AccentColor") : Color.secondary.opacity(0.15), in: Capsule())
    }
}

// MARK: 排行

private struct BangumiRankPage: View {
    @ObservedObject var model: BangumiViewModel
    let topInset: CGFloat
    @Environment(\.openBangumi) private var openBangumi

    var body: some View {
        BangumiCollection(
            cards: model.rank,
            showsRank: true,
            topInset: topInset,
            header: AnyView(BiliSegmentedPicker(items: [3, 7], title: { $0 == 3 ? "三日榜" : "周榜" }, selection: $model.rankDays)
                .padding(.horizontal, 16)),
            footer: model.rankError.flatMap { error in
                model.rank.isEmpty ? AnyView(BangumiMessage(text: error, retry: { Task { await model.loadRank() } })) : nil
            },
            skeletonCount: model.isLoadingRank && model.rank.isEmpty ? 9 : 0,
            onSelect: { openBangumi($0.seasonID) },
            onRefresh: { await model.loadRank() })
            .ignoresSafeArea(edges: .top)
    }
}

// MARK: 时间表

private struct BangumiTimelinePage: View {
    @ObservedObject var model: BangumiViewModel
    let topInset: CGFloat
    @Environment(\.openBangumi) private var openBangumi

    private static let weekdays = ["", "周一", "周二", "周三", "周四", "周五", "周六", "周日"]
    private var day: BangumiTimelineDay? { model.days.first { $0.id == model.selectedDayID } }

    var body: some View {
        BangumiPageScroll(topInset: topInset, onRefresh: { await model.loadTimeline() }) {
            VStack(alignment: .leading, spacing: 12) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(model.days) { d in
                                let selected = d.id == model.selectedDayID
                                Button { model.selectedDayID = d.id } label: {
                                    VStack(spacing: 1) {
                                        Text(d.isToday ? "今天" : Self.weekdays[min(max(d.dayOfWeek, 0), 7)]).font(.footnote.weight(.semibold))
                                        Text(d.date).font(.caption2).opacity(0.75)
                                    }
                                    .foregroundStyle(selected ? Color.white : Color.primary)
                                    .frame(width: 58, height: 46)
                                    .background(selected ? Color("AccentColor") : Color.secondary.opacity(0.15),
                                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain).id(d.id)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .onAppear { if let id = model.selectedDayID { proxy.scrollTo(id, anchor: .center) } }
                }
                if let day, !day.episodes.isEmpty {
                    LazyVStack(spacing: 0) {
                        ForEach(day.episodes) { ep in
                            Button { openBangumi(ep.seasonID) } label: { row(ep) }.buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                } else if model.isLoadingTimeline {
                    ProgressView().frame(maxWidth: .infinity).padding(40)
                } else {
                    BangumiMessage(text: model.timelineError ?? "这一天没有更新",
                                   retry: model.timelineError == nil ? nil : { Task { await model.loadTimeline() } })
                }
            }
        }
    }

    private func row(_ ep: BangumiTimelineDay.Episode) -> some View {
        HStack(spacing: 12) {
            Text(ep.pubTime).font(.footnote.weight(.semibold).monospacedDigit())
                .foregroundStyle(ep.published ? Color.secondary : Color("AccentColor"))
                .frame(width: 42, alignment: .leading)
            Color.secondary.opacity(0.12).frame(width: 104, height: 58)
                .overlay { CachedImage(url: ep.epCover ?? ep.cover) }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(ep.title).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                Text(ep.pubIndex).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

// MARK: - 通用组件

struct BangumiBadge: View {
    let text: String
    var body: some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundStyle(.white)
            .padding(.horizontal, 6).frame(height: 18)
            .background(text.contains("会员") ? Color("AccentColor") : Color.black.opacity(0.55), in: Capsule())
    }
}

/// 竖版海报（2:3）+ 标题 + 副标题；评分在右下，名次在左下。
struct BangumiPoster: View {
    let card: BangumiCard
    var showsRank = false
    var onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 6) {
                Color.secondary.opacity(0.12).aspectRatio(2.0 / 3.0, contentMode: .fit)
                    .overlay { CachedImage(url: card.cover) }
                    .overlay(alignment: .bottom) {
                        if showsRank || !card.score.isEmpty {
                            LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom).frame(height: 44)
                        }
                    }
                    .overlay(alignment: .topLeading) { if !card.badge.isEmpty { BangumiBadge(text: card.badge).padding(5) } }
                    .overlay(alignment: .bottomLeading) {
                        if showsRank, let rank = card.rank {
                            Text("\(rank)").font(.system(size: 24, weight: .heavy, design: .rounded)).foregroundStyle(.white)
                                .shadow(radius: 2).padding(.leading, 7).padding(.bottom, 1)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if !card.score.isEmpty {
                            Text(card.score.replacingOccurrences(of: "分", with: ""))
                                .font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(.white)
                                .shadow(radius: 2).padding(6)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                Text(card.title).font(.footnote.weight(.semibold)).lineLimit(1).foregroundStyle(.primary)
                Text(showsRank && !card.follow.isEmpty ? card.follow : (card.subtitle.isEmpty ? card.follow : card.subtitle))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 海报网格：列数按宽度自适应（iPhone 3 列，iPad 更多）。
struct BangumiMessage: View {
    let text: String
    var retry: (() -> Void)?
    var body: some View {
        VStack(spacing: 10) {
            Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let retry { Button("重试", action: retry).buttonStyle(.bordered) }
        }
        .frame(maxWidth: .infinity).padding(40)
    }
}

// MARK: - 详情

@MainActor
final class BangumiDetailModel: ObservableObject {
    let seasonID: Int64
    @Published var season: BangumiSeason?
    @Published var errorMessage: String?
    init(seasonID: Int64) { self.seasonID = seasonID }

    func load() async {
        guard season == nil else { return }
        do {
            let response = try await APIClient.shared.send(BangumiSeasonEndpoint(seasonID: seasonID))
            guard response.code == 0, let result = response.result else {
                throw APIError.server(code: response.code, message: response.message)
            }
            season = result
        } catch is CancellationError {
        } catch { errorMessage = error.localizedDescription }
    }
}

/// 番剧详情：封面模糊做背景、海报 + 信息 + 立即播放，下面是正片分集货架与系列作品。
struct BangumiDetailScreen: View {
    @StateObject private var model: BangumiDetailModel
    @Environment(\.openVideo) private var openVideo
    @Environment(\.openBangumi) private var openBangumi
    @State private var expanded = false
    @State private var showsAllEpisodes = false

    init(seasonID: Int64) { _model = StateObject(wrappedValue: BangumiDetailModel(seasonID: seasonID)) }

    @State private var sideBar = SafeInsets.hasSideStatusBar

    var body: some View {
        GeometryReader { geo in
            // iPhone Duo 侧边状态栏：滚动区铺到右边缘（只让背景图延伸过去），内容按安全区内缩。
            let trailing = sideBar ? geo.safeAreaInsets.trailing : 0
            // Duo 内屏够宽：海报与信息并排，按钮和简介收进右栏，不再整行拉伸。
            let wide = UIDevice.current.userInterfaceIdiom == .phone && geo.size.width >= 600
            ScrollView {
                if let season = model.season {
                    VStack(alignment: .leading, spacing: 24) {
                        header(season, wide: wide, trailing: trailing)
                        if !season.episodes.isEmpty { episodes(season, trailing: trailing) }
                        if season.seasons.count > 1 { series(season, trailing: trailing) }
                        if !season.actors.isEmpty || !season.staff.isEmpty { credits(season).padding(.trailing, trailing) }
                    }
                    .padding(.bottom, 40)
                } else if let error = model.errorMessage {
                    BangumiMessage(text: error, retry: { Task { await model.load() } }).padding(.top, 120)
                } else {
                    GlassLoadingView().frame(maxWidth: .infinity).padding(.top, 160)
                }
            }
            .ignoresSafeArea(edges: sideBar ? [.top, .trailing] : .top)
        }
        .background(SafeAreaObserver { sideBar = SafeInsets.hasSideStatusBar })
        .onAppear { sideBar = SafeInsets.hasSideStatusBar }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task { await model.load() }
        .sheet(isPresented: $showsAllEpisodes) {
            if let s = model.season {
                BangumiEpisodeSheet(episodes: s.episodes, currentBVID: nil) { ep in
                    showsAllEpisodes = false
                    openVideo(ep.asVideo(seasonID: s.seasonID))
                }
            }
        }
    }

    private func header(_ s: BangumiSeason, wide: Bool, trailing: CGFloat) -> some View {
        // 返回按钮在侧边竖栏里时，顶部不用再给导航栏让位。
        let top = SafeInsets.top + (sideBar ? 8 : 56)
        return ZStack(alignment: .topLeading) {
            Color.secondary.opacity(0.1)
                .overlay { CachedImage(url: s.cover).blur(radius: 40).scaleEffect(1.4).opacity(0.6) }
                .frame(height: (wide ? (sideBar ? 272 : 320) : (sideBar ? 352 : 400)) + SafeInsets.top).clipped()
                .overlay(LinearGradient(colors: [.clear, Color(.systemBackground)], startPoint: .center, endPoint: .bottom))
            Group {
                if wide {
                    HStack(alignment: .top, spacing: 18) {
                        poster(s, width: 160)
                        VStack(alignment: .leading, spacing: 10) {
                            titleBlock(s)
                            ratingRow(s)
                            playButton(s).frame(maxWidth: 320)
                            evaluation(s, lines: 3)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(alignment: .top, spacing: 14) {
                            poster(s, width: 124)
                            VStack(alignment: .leading, spacing: 6) {
                                titleBlock(s)
                                Spacer(minLength: 0)
                                scoreLine(s)
                                statsRow(s)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: 186, alignment: .top)
                        }
                        playButton(s)
                        evaluation(s, lines: 4)
                    }
                }
            }
            .padding(.leading, 16).padding(.trailing, 16 + trailing).padding(.top, top)
        }
    }

    private func poster(_ s: BangumiSeason, width: CGFloat) -> some View {
        Color.secondary.opacity(0.12).frame(width: width, height: width * 1.5)
            .overlay { CachedImage(url: s.cover) }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 10, y: 5)
    }

    @ViewBuilder private func titleBlock(_ s: BangumiSeason) -> some View {
        Text(s.title).font(.title3.weight(.bold)).lineLimit(2)
        Text(meta(s)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        if !s.styles.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(s.styles.prefix(5), id: \.self) { style in
                        Text(style).font(.caption2.weight(.medium))
                            .padding(.horizontal, 8).frame(height: 22)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                    }
                }
            }
        }
    }

    private func scoreLine(_ s: BangumiSeason) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let score = s.score {
                Text(String(format: "%.1f", score)).font(.system(size: 42, weight: .heavy, design: .rounded)).monospacedDigit().foregroundStyle(Color("AccentColor"))
                Text("\(Formatters.count(s.ratingCount))人评分").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func statsRow(_ s: BangumiSeason) -> some View {
        HStack(spacing: 12) {
            stat(Formatters.count(Int(s.views)), "播放")
            stat(Formatters.count(Int(s.danmakus)), "弹幕")
            if !s.followText.isEmpty { stat(s.followText.replacingOccurrences(of: "系列追番", with: "").replacingOccurrences(of: "追番", with: ""), "追番") }
        }
    }

    private func ratingRow(_ s: BangumiSeason) -> some View {
        HStack(alignment: .center, spacing: 24) {
            scoreLine(s)
            statsRow(s)
        }
    }

    @ViewBuilder private func playButton(_ s: BangumiSeason) -> some View {
        if let first = s.episodes.first {
            Button { openVideo(first.asVideo(seasonID: s.seasonID)) } label: {
                Label("立即播放", systemImage: "play.fill").font(.headline).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 46)
                    .background(Color("AccentColor"), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private func evaluation(_ s: BangumiSeason, lines: Int) -> some View {
        if !s.evaluate.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(s.evaluate).font(.subheadline).lineSpacing(2).lineLimit(expanded ? nil : lines)
                if s.evaluate.count > 90 {
                    Button(expanded ? "收起" : "展开") { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } }
                        .font(.footnote.weight(.medium))
                }
            }
        }
    }

    private func meta(_ s: BangumiSeason) -> String {
        var parts: [String] = []
        parts.append(s.isFinish ? "已完结" : (s.newEpDesc.isEmpty ? "连载中" : s.newEpDesc))
        parts.append(contentsOf: s.areas.prefix(1))
        return parts.joined(separator: " · ")
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func episodes(_ s: BangumiSeason, trailing: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("正片 · 共 \(s.episodes.count) 集").font(.title3.weight(.bold))
                Spacer()
                Button { showsAllEpisodes = true } label: {
                    HStack(spacing: 2) { Text("全部"); Image(systemName: "chevron.right").font(.caption2.weight(.bold)) }
                        .font(.subheadline)
                }
            }
            .padding(.leading, 16).padding(.trailing, 16 + trailing)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(s.episodes) { ep in
                        Button { openVideo(ep.asVideo(seasonID: s.seasonID)) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Color.secondary.opacity(0.12).aspectRatio(16.0 / 9.0, contentMode: .fit)
                                    .overlay { CachedImage(url: ep.cover) }
                                    .overlay(alignment: .topLeading) { if !ep.badge.isEmpty { BangumiBadge(text: ep.badge).padding(5) } }
                                    .overlay(alignment: .bottomTrailing) {
                                        if ep.durationSeconds > 0 {
                                            Text(Formatters.duration(ep.durationSeconds)).font(.caption2.monospacedDigit().weight(.medium))
                                                .foregroundStyle(.white).padding(.horizontal, 6).frame(height: 18)
                                                .background(.black.opacity(0.55), in: Capsule()).padding(5)
                                        }
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                Text(ep.showTitle.isEmpty ? ep.number : ep.showTitle).font(.footnote.weight(.semibold)).lineLimit(1).foregroundStyle(.primary)
                            }
                            .frame(width: 200, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.leading, 16).padding(.trailing, 16 + trailing)
            }
        }
    }

    private func series(_ s: BangumiSeason, trailing: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("系列作品").font(.title3.weight(.bold)).padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(s.seasons) { ref in
                        BangumiPoster(card: BangumiCard(seasonID: ref.seasonID, title: ref.title, cover: ref.cover, horizontalCover: nil,
                                                         subtitle: ref.seasonID == s.seasonID ? "当前" : "", badge: ref.badge, score: "", follow: "", rank: nil)) {
                            if ref.seasonID != s.seasonID { openBangumi(ref.seasonID) }
                        }
                        .frame(width: 122)
                    }
                }
                .padding(.leading, 16).padding(.trailing, 16 + trailing)
            }
        }
    }

    private func credits(_ s: BangumiSeason) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if !s.actors.isEmpty { block("声优", s.actors) }
            if !s.staff.isEmpty { block("制作", s.staff) }
        }
        .padding(.horizontal, 16)
    }

    private func block(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.title3.weight(.bold))
            Text(text).font(.footnote).foregroundStyle(.secondary).lineSpacing(3)
        }
    }
}


// MARK: - 全部分集

/// 全部分集面板：集数多（几百上千）时按 50 集一段分组，顶部切换区间；网格里点哪集播哪集。
struct BangumiEpisodeSheet: View {
    let episodes: [BangumiEpisode]
    let currentBVID: String?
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
        let a = g * groupSize + 1, b = min((g + 1) * groupSize, episodes.count)
        return "\(a)-\(b)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if groupCount > 1 {
                        ScrollViewReader { proxy in
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(0..<groupCount, id: \.self) { g in
                                        Button { group = g } label: {
                                            Text(label(g)).font(.footnote.weight(.medium).monospacedDigit())
                                                .padding(.horizontal, 12).frame(height: 32)
                                                .background(g == group ? Color("AccentColor") : Color.secondary.opacity(0.15), in: Capsule())
                                                .foregroundStyle(g == group ? Color.white : Color.primary)
                                        }
                                        .buttonStyle(.plain).id(g)
                                    }
                                }
                            }
                            .onAppear { proxy.scrollTo(group, anchor: .center) }
                        }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 10)], spacing: 10) {
                        ForEach(visible) { ep in
                            let current = ep.bvid == currentBVID
                            Button { onSelect(ep) } label: {
                                VStack(spacing: 2) {
                                    Text(ep.number.isEmpty ? ep.showTitle : ep.number)
                                        .font(.subheadline.weight(.semibold).monospacedDigit()).lineLimit(1)
                                    if !ep.badge.isEmpty { Text(ep.badge).font(.system(size: 9, weight: .medium)).opacity(0.75) }
                                }
                                .frame(maxWidth: .infinity).frame(height: 46)
                                .background(current ? Color("AccentColor") : Color.secondary.opacity(0.13), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .foregroundStyle(current ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(16)
            }
            .navigationTitle("全部分集 · \(episodes.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { descending.toggle() } label: {
                        Image(systemName: descending ? "arrow.down" : "arrow.up")
                    }
                    .accessibilityLabel(descending ? "倒序" : "正序")
                }
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            if let i = episodes.firstIndex(where: { $0.bvid == currentBVID }) { group = i / groupSize }
        }
    }
}
