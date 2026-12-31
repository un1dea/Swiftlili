import SwiftUI
import SwiftliliKit

// MARK: - 路由 / 环境

/// 番剧详情页（推到各栏目自己的导航栈里）。
struct BangumiRoute: Hashable { let seasonID: Int64 }

private struct OpenBangumiKey: EnvironmentKey {
    static let defaultValue: @Sendable (Int64) -> Void = { _ in }
}

private struct OpenBangumiListKey: EnvironmentKey {
    static let defaultValue: @Sendable (BangumiListRoute) -> Void = { _ in }
}

extension EnvironmentValues {
    var openBangumi: @Sendable (Int64) -> Void {
        get { self[OpenBangumiKey.self] }
        set { self[OpenBangumiKey.self] = newValue }
    }
    /// 番剧索引 / 排行榜 / 时间表。
    var openBangumiList: @Sendable (BangumiListRoute) -> Void {
        get { self[OpenBangumiListKey.self] }
        set { self[OpenBangumiListKey.self] = newValue }
    }
}

extension BangumiEpisode {
    /// 点分集进视频页：用一张只带 bvid / 标题 / season 的卡片。
    func asVideo(seasonID: Int64) -> Video {
        var video = Video(id: bvid, title: showTitle.isEmpty ? longTitle : showTitle, creator: "", views: "", published: "",
                          duration: Formatters.duration(durationSeconds), thumbnailURL: cover, ownerID: nil)
        video.seasonID = seasonID
        video.aspect = aspect
        return video
    }
}

// MARK: - 番剧首页

/// 「查看更多」推入的列表页。
enum BangumiListRoute: Hashable, Sendable {
    /// 索引：带着排序和（可选的）风格筛选进去。
    case index(order: String, style: String?)
    case rank
    case timeline

    var title: String {
        switch self { case .index: "番剧索引"; case .rank: "排行榜"; case .timeline: "时间表" }
    }
}

/// 单页综合首页：快捷入口 → 大海报 → 今日更新 → 热门 → 排行 → 分类 → 高分 → 最近更新。
/// 索引 / 排行 / 时间表不再是并列标签，从各栏目的「查看全部」推进去。
struct BangumiScreen: View {
    @ObservedObject private var model = BangumiViewModel.shared
    @Environment(\.openBangumi) private var openBangumi
    @Environment(\.openBangumiList) private var openList

    @State private var heroIndex = 0
    @Environment(\.openVideo) private var openVideo
    /// 逐帧的滚动距离只给氛围色用；用 @State 持有（不订阅），滚动时不重算整个页面。
    @State private var offset = ScrollOffset()
    /// 顶部用和首页一样的系统滚动边缘效果，需要拿到滚动视图。
    @State private var reloading = false
    /// 已经滚过通栏主视觉：此时才打开顶部效果。

    var body: some View {
        GeometryReader { screen in
        let height = screen.size.height + screen.safeAreaInsets.top + screen.safeAreaInsets.bottom
        // 窄屏（iPhone）：主视觉通栏顶到屏幕上沿；宽屏沿用居中海报。
        let immersive = screen.size.width < 600
        let bleed = Self.shelfBleed(screen.safeAreaInsets.trailing)
        let heroHeight = min(height * 0.68, screen.size.width * 1.5)
        ZStack(alignment: .top) {
            // 氛围色垫在滚动视图后面、钉在屏幕顶端：下拉刷新时它不动，顶部不可能露白。
            if !immersive {
                BangumiAmbience(offset: offset, card: featured.indices.contains(heroIndex) ? featured[heroIndex] : nil)
                    .ignoresSafeArea(edges: [.top, .horizontal])
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    if immersive {
                        immersiveTop(width: screen.size.width, height: heroHeight,
                                     // 右侧是竖栏（Duo 合上、iPad 分屏）：画面要铺到它下面，否则右边是一条白。
                                     bleed: screen.safeAreaInsets.trailing)
                    } else {
                        VStack(alignment: .leading, spacing: 18) {
                            BangumiHeader(onHero: false, open: openList)
                            hero(width: screen.size.width, maxHeight: height * 0.56)
                        }
                        .padding(.top, SafeInsets.barTop(height: 44))
                    }
                    ranking
                    shelf("热门追番", withoutFeatured(model.hotShelf), more: .index(order: "3", style: nil))
                    styles
                    shelf("高分佳作", withoutFeatured(model.scoreShelf), more: .index(order: "4", style: nil))
                    shelf("最近更新", withoutFeatured(model.recentShelf), more: .index(order: "0", style: nil))
                    today
                    if let error = model.discoverError, model.hotShelf.isEmpty {
                        BangumiMessage(text: error, retry: { Task { await model.loadDiscover() } })
                    }
                }
                .padding(.bottom, SafeInsets.tabBarClearance(phone: 90, pad: 30))
                .padding(.trailing, bleed)
                .environment(\.bangumiShelfBleed, bleed)
                .background(ScrollProbe())
                .background { if immersive { BangumiPullLimiter(refresh: reload) } }
                .background(GeometryReader { geo in
                    Color.clear.preference(key: BangumiScrollKey.self, value: -geo.frame(in: .named("bangumi")).minY)
                })
            }
            .coordinateSpace(name: "bangumi")
            .onPreferenceChange(BangumiScrollKey.self) { value in
                if #unavailable(iOS 18.0) { offset.value = max(value, 0) }
            }
            .modifier(BangumiSystemRefresh(enabled: !immersive, action: reload))
            .modifier(BangumiScrollReader(offset: offset))
            .hidesSystemTopEdge()
            .ignoresSafeArea(edges: bleed > 0 ? [.top, .trailing] : .top)

            // 滚过主视觉后，同一行页头带着毛玻璃出现在顶上；状态栏文字跟着换色。提前一点开始，动画做完时大图刚好离开。
            BangumiHomeBar(offset: offset,
                           start: immersive ? max(heroHeight - SafeInsets.barTop(height: 44) - 52 - 24, 0) : 52,
                           lightStatus: immersive, open: openList)

            if immersive && reloading {
                ProgressView().tint(.white).controlSize(.large)
                    .padding(.top, 8)
                    .allowsHitTesting(false)
                    .accessibilityLabel("正在刷新")
            }
        }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task { await load() }
        .onSectionChange { if $0 { Task { await load() } } }
    }

    private func load() async {
        if model.tab != .discover { model.tab = .discover }   // 赋相同的值也会让整页重算
        await model.loadInitialIfNeeded()
        if model.days.isEmpty { await model.loadTimeline() }
        await model.loadCondition()
    }

    /// 轮播精选：高分与热门交替取 5 部，避开 Top 10 里的作品，同一系列只取一部——
    /// 首屏回答「值得看什么」，榜单回答「大家在看什么」。
    private var featured: [BangumiCard] {
        var ids = Set(model.rank.prefix(10).map(\.seasonID))
        var series = Set(model.rank.prefix(10).map(Self.series))
        var picks: [BangumiCard] = []
        let score = model.scoreShelf, hot = model.hotShelf
        for i in 0..<max(score.count, hot.count) {
            for card in [score, hot].compactMap({ i < $0.count ? $0[i] : nil })
            where picks.count < 5 && card.cover != nil && !ids.contains(card.seasonID) && !series.contains(Self.series(card)) {
                ids.insert(card.seasonID)
                series.insert(Self.series(card))
                picks.append(card)
            }
        }
        return picks
    }

    /// 「鬼灭之刃 柱训练篇」「鬼灭之刃 游郭篇」算同一系列。
    private static func series(_ card: BangumiCard) -> String {
        String(card.title.prefix { $0 != " " && $0 != "（" && $0 != "(" })
    }

    /// 轮播里出现过的，下面的货架不再重复。
    private func withoutFeatured(_ cards: [BangumiCard]) -> [BangumiCard] {
        let used = Set(featured.map(\.seasonID))
        return cards.filter { !used.contains($0.seasonID) }
    }

    /// 横排海报从 iPad 右侧标签栏下面滑过去。iPadOS 26 起系统自动处理，更早的系统会在标签栏左边一刀切断，要自己铺出去。
    private static func shelfBleed(_ trailing: CGFloat) -> CGFloat {
        guard UIDevice.current.userInterfaceIdiom == .pad, #unavailable(iOS 26.0) else { return 0 }
        return trailing
    }

    @MainActor private func reload() async {
        guard !reloading else { return }
        reloading = true
        await model.loadDiscover()
        await model.loadTimeline()
        reloading = false
    }

    /// 通栏主视觉，页头压在画面上沿、跟着一起滚。
    private func immersiveTop(width: CGFloat, height: CGFloat, bleed: CGFloat) -> some View {
        ZStack(alignment: .top) {
            if !featured.isEmpty {
                GeometryReader { proxy in
                    let pull = max(proxy.frame(in: .global).minY, 0)
                    BangumiHero(cards: featured, index: $heroIndex, maxHeight: height + pull, immersive: true, bleed: bleed,
                                open: openBangumi, play: play)
                        .frame(width: width + bleed, height: height + pull)
                        .offset(y: -pull)
                }
                .frame(width: width + bleed, height: height)
                .frame(width: width, alignment: .leading)
            } else {
                immersiveSkeleton(width: width, height: height, bleed: bleed)
                    .frame(width: width, alignment: .leading)
            }
            BangumiHeader(onHero: true, open: openList)
                .padding(.top, SafeInsets.barTop(height: 44))
        }
        .frame(width: width)
    }

    @ViewBuilder private func hero(width: CGFloat, maxHeight: CGFloat) -> some View {
        if !featured.isEmpty {
            BangumiHero(cards: featured, index: $heroIndex, maxHeight: maxHeight, open: openBangumi, play: play)
        } else if isWaiting {
            heroSkeleton(container: width, maxHeight: maxHeight)
        }
    }

    // MARK: 骨架屏（版式与真实内容一一对应，数据到了原地换上，页面不跳）

    private var isWaiting: Bool { model.discoverError == nil }

    /// 通栏主视觉的占位：深色底上按标题、信息行、按钮、页码点的实际位置摆放。
    private func immersiveSkeleton(width: CGFloat, height: CGFloat, bleed: CGFloat) -> some View {
        VStack(spacing: 8) {
            SkeletonLine(.title, width: 180)
            SkeletonLine(.footnote, width: 130)
            HStack(spacing: 12) {
                Color.clear.frame(width: 48, height: 48)
                SkeletonBar(width: 180, height: 48, radius: 24)
                SkeletonCircle(size: 48)
            }
            .padding(.top, 8)
        }
        .padding(.bottom, 40)
        .overlay(alignment: .bottom) {
            HStack(spacing: 8) { ForEach(0..<5, id: \.self) { _ in SkeletonCircle(size: 7) } }
                .padding(.bottom, 16)
        }
        .frame(width: width, height: height, alignment: .bottom)
        .padding(.trailing, bleed)
        .skeleton()
        // 标题和状态栏是白字，占位底色固定用深色。
        .background(Color(white: 0.14))
        .environment(\.colorScheme, .dark)
    }

    private func heroSkeleton(container: CGFloat, maxHeight: CGFloat) -> some View {
        // 与 BangumiHero 同一套宽度规则。
        let width = min(max(container - 64, 240), 400, max(maxHeight / 1.38, 240))
        return VStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .overlay(alignment: .bottom) {
                        VStack(spacing: 8) {
                            SkeletonLine(.title, width: width * 0.6)
                            SkeletonLine(.footnote, width: width * 0.7)
                            HStack(spacing: 10) {
                                SkeletonBar(height: 44, radius: 10)
                                SkeletonBar(height: 44, radius: 10)
                            }
                            .padding(.top, 6)
                        }
                        .padding(16)
                    }
                    .frame(width: width, height: width * 1.38)
                    .frame(maxWidth: .infinity)
            HStack(spacing: 6) {
                SkeletonBar(width: 16, height: 6, radius: 3)
                ForEach(0..<4, id: \.self) { _ in SkeletonCircle(size: 6) }
            }
        }
        .skeleton()
    }

    /// 一栏的骨架：栏目标题照常显示，卡片位置是灰块。
    private func rowSkeleton<Cards: View>(_ title: String, @ViewBuilder cards: () -> Cards) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.weight(.bold)).frame(minHeight: 30).padding(.horizontal, 16)
            cards().skeleton()
        }
    }

    /// 直接开播第一集；取不到分集时退到详情页。
    private func play(_ card: BangumiCard) {
        Task { @MainActor in
            let season = (try? await APIClient.shared.send(BangumiSeasonEndpoint(seasonID: card.seasonID)))?.result
            if let season, let first = season.episodes.first { openVideo(first.asVideo(seasonID: season.seasonID)) }
            else { openBangumi(card.seasonID) }
        }
    }

    private func header(_ title: String, detail: String = "", more: BangumiListRoute) -> some View {
        Button { openList(more) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(title).font(.title2.weight(.bold)).foregroundStyle(.primary)
                Image(systemName: "chevron.right").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
            }
            .frame(minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .accessibilityLabel("\(title)，查看全部")
    }

    private static let weekdays = ["", "周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    @ViewBuilder private var today: some View {
        if let day = model.days.first(where: \.isToday), !day.episodes.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                header("今日更新", detail: "\(Self.weekdays[min(max(day.dayOfWeek, 0), 7)]) · \(day.episodes.count) 部", more: .timeline)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(day.episodes) { ep in
                            Button { openBangumi(ep.seasonID) } label: { todayCard(ep) }.buttonStyle(BangumiPressStyle())
                        }
                    }
                    .padding(.horizontal, 16)
                    .modifier(BangumiShelfBleed(content: true))
                }
                .modifier(BangumiShelfBleed(content: false))
            }
        }
    }

    private func todayCard(_ ep: BangumiTimelineDay.Episode) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.secondary.opacity(0.12).aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay { CachedImage(url: ep.epCover ?? ep.cover) }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            VStack(alignment: .leading, spacing: 2) {
                Text(ep.title).font(.subheadline.weight(.semibold)).lineLimit(1).foregroundStyle(.primary)
                // 更新时间放在文字行里，不再往画面上贴角标。
                (Text(ep.published ? ep.pubTime : "\(ep.pubTime) 待更新").foregroundColor(Color("AccentColor")).fontWeight(.semibold)
                    + Text("  \(ep.pubIndex)").foregroundColor(.secondary))
                    .font(.caption.monospacedDigit()).lineLimit(1)
            }
        }
        .frame(width: 200, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// 排行榜：名次与片名排在海报下面，画面保持完整。
    @ViewBuilder private var ranking: some View {
        let top = Array(model.rank.prefix(10))
        if !top.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                header("排行榜", more: .rank)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(Array(top.enumerated()), id: \.element.id) { i, card in
                            Button { openBangumi(card.seasonID) } label: { rankPoster(card, rank: i + 1) }
                                .buttonStyle(BangumiPressStyle())
                                .accessibilityLabel("第\(i + 1)名，\(card.title)")
                        }
                    }
                    .padding(.horizontal, 16)
                    .modifier(BangumiShelfBleed(content: true))
                }
                .modifier(BangumiShelfBleed(content: false))
            }
        } else if isWaiting {
            rowSkeleton("排行榜") {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(0..<8, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 8) {
                            SkeletonBar(width: 140, height: 210, radius: 10)
                            HStack(alignment: .top, spacing: 8) {
                                SkeletonLine(.title3, width: 14)
                                VStack(alignment: .leading, spacing: 2) {
                                    SkeletonLine(.footnote, width: 100)
                                    SkeletonLine(.caption, width: 60)
                                }
                            }
                        }
                    }
                }
                .modifier(BangumiSkeletonShelf())
            }
        }
    }

    private func rankPoster(_ card: BangumiCard, rank: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.secondary.opacity(0.12).frame(width: 140, height: 210)
                .overlay { CachedImage(url: card.cover) }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(rank)").font(.title3.weight(.bold).monospacedDigit()).foregroundStyle(.primary)
                    .frame(minWidth: 14, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.title).font(.footnote.weight(.semibold)).lineLimit(1).foregroundStyle(.primary)
                    Text(card.subtitle.isEmpty ? card.follow : card.subtitle)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .frame(width: 140, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var styles: some View {
        if let filter = model.condition?.filters.first(where: { $0.field == "style_id" }) {
            let values = filter.values.filter { $0.keyword != "-1" }
            VStack(alignment: .leading, spacing: 12) {
                header("按风格找番", more: .index(order: "3", style: nil))
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHGrid(rows: Array(repeating: GridItem(.fixed(96), spacing: 10), count: 2), spacing: 10) {
                        ForEach(values, id: \.keyword) { value in
                            Button { openList(BangumiListRoute.index(order: "3", style: value.keyword)) } label: {
                                BangumiStyleTile(name: value.name, keyword: value.keyword)
                            }
                            .buttonStyle(BangumiPressStyle())
                        }
                    }
                    .frame(height: 202)
                    .padding(.horizontal, 16)
                    .modifier(BangumiShelfBleed(content: true))
                }
                .modifier(BangumiShelfBleed(content: false))
            }
        } else if isWaiting, model.condition == nil {
            rowSkeleton("按风格找番") {
                Color.clear.frame(height: 202).overlay(alignment: .leading) {
                    HStack(spacing: 10) {
                        ForEach(0..<6, id: \.self) { _ in
                            VStack(spacing: 10) {
                                SkeletonBar(width: 156, height: 96, radius: 12)
                                SkeletonBar(width: 156, height: 96, radius: 12)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .fixedSize()
                }
                .clipped()
            }
        }
    }

    @ViewBuilder private func shelf(_ title: String, _ cards: [BangumiCard], more: BangumiListRoute) -> some View {
        if !cards.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                header(title, more: more)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(cards) { card in
                            BangumiPoster(card: card) { openBangumi(card.seasonID) }.frame(width: 122)
                        }
                    }
                    .padding(.horizontal, 16)
                    .modifier(BangumiShelfBleed(content: true))
                }
                .modifier(BangumiShelfBleed(content: false))
            }
        } else if isWaiting, title == "热门追番" {
            rowSkeleton(title) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(0..<8, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 6) {
                            SkeletonBar(width: 122, height: 183, radius: 12)
                            SkeletonLine(.footnote, width: 100)
                            SkeletonLine(.caption, width: 56)
                        }
                    }
                }
                .modifier(BangumiSkeletonShelf())
            }
        }
    }
}

/// 横排骨架：高度由卡片自己定，超出屏幕的部分裁掉，不把页面撑宽。
private struct BangumiSkeletonShelf: ViewModifier {
    func body(content: Content) -> some View {
        content
            .fixedSize()
            .padding(.leading, 16)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
            .clipped()
    }
}

private struct BangumiShelfBleedKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }

private extension EnvironmentValues {
    var bangumiShelfBleed: CGFloat {
        get { self[BangumiShelfBleedKey.self] }
        set { self[BangumiShelfBleedKey.self] = newValue }
    }
}

/// 横排多铺出 `bangumiShelfBleed`；`content` 用在里面的内容上，末尾补回同样的留白，最后一张仍能完整滑出来。
private struct BangumiShelfBleed: ViewModifier {
    let content: Bool
    @Environment(\.bangumiShelfBleed) private var bleed

    func body(content view: Content) -> some View { view.padding(.trailing, content ? bleed : -bleed) }
}

/// 推入的索引 / 排行 / 时间表。
struct BangumiListScreen: View {
    let route: BangumiListRoute
    @ObservedObject private var model = BangumiViewModel.shared
    @State private var prepared = false

    @Environment(\.dismiss) private var dismiss
    @State private var sideBar = SafeInsets.hasSideStatusBar

    var body: some View {
        GeometryReader { geo in
            // 侧边状态栏（Duo 合上）时返回交给系统竖栏；否则页头画在页面里。
            let top = geo.safeAreaInsets.top + (sideBar ? 8 : 60)
            ZStack(alignment: .top) {
                Group {
                    switch route {
                    case .index: BangumiIndexPage(model: model, topInset: top)
                    case .rank: BangumiRankPage(model: model, topInset: top)
                    case .timeline: BangumiTimelinePage(model: model, topInset: top)
                    }
                }
                .ignoresSafeArea(edges: .vertical)
                if !sideBar { header(safeTop: geo.safeAreaInsets.top) }
            }
        }
        .background(Color(.systemBackground))
        .navigationTitle(route.title)
        // 系统导航栏在返回到无导航栏的首页时，返回按钮会在松手瞬间贴到页面边缘，所以自绘页头。
        .sideControls($sideBar) { dismiss() }
        .task {
            // 只在第一次进来时套用入口带的条件：从详情页返回不能把用户改过的筛选冲掉。
            if !prepared {
                prepared = true
                switch route {
                case .index(let order, let style):
                    model.tab = .index
                    model.clearFilters()
                    model.order = order
                    if let style { model.setFilter("style_id", keyword: style) }
                case .rank: model.tab = .rank
                case .timeline: model.tab = .timeline
                }
            }
            await model.loadInitialIfNeeded()
        }
    }

    private func header(safeTop: CGFloat) -> some View {
        ZStack(alignment: .top) {
            Text(route.title).font(.headline)
                .frame(height: 44).frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
                .overlay(alignment: .leading) {
                    if !SafeInsets.hasSideBack { Button { dismiss() } label: {
                        Image(systemName: "chevron.backward").font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .modifier(FloatingGlassCircle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("返回")
                    .padding(.leading, 16) }
                }
        }
    }
}

/// 索引 / 时间表：筛选或日期固定在标题下面，和标题共用列表自带的整块毛玻璃，内容滚到后面才出现。
private struct BangumiPinnedBar<Bar: View, Content: View>: View {
    let top: CGFloat
    let height: CGFloat
    @ViewBuilder var bar: () -> Bar
    /// 参数是控件底边和毛玻璃下沿。
    @ViewBuilder var content: (_ barBottom: CGFloat, _ frostedBottom: CGFloat) -> Content

    var body: some View {
        ZStack(alignment: .top) {
            content(top + height, top + height + 10)
            bar().frame(height: height).padding(.top, top)
        }
        .ignoresSafeArea(edges: .top)
    }
}

/// 卡片按下轻微缩小（与海报列表格子一致）。
private struct BangumiPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// 风格卡片的剧照：取该风格下最热门的一部做封面，卡片滑到屏幕上才请求，且各卡片不重复用图。
@MainActor
private final class BangumiStyleCovers: ObservableObject {
    static let shared = BangumiStyleCovers()
    @Published private(set) var covers: [String: URL] = [:]
    private var requested: Set<String> = []

    func load(_ keyword: String) async {
        guard requested.insert(keyword).inserted else { return }
        do {
            let response = try await APIClient.shared.send(
                BangumiIndexEndpoint(page: 1, order: "3", filters: ["style_id": keyword]))
            let used = Set(covers.values)
            let urls = response.data?.cards.compactMap(\.cover) ?? []
            if let url = urls.first(where: { !used.contains($0) }) ?? urls.first { covers[keyword] = url }
            else { requested.remove(keyword) }
        } catch {
            requested.remove(keyword)
        }
    }
}

private struct BangumiStyleTile: View {
    let name: String
    let keyword: String
    @ObservedObject private var store = BangumiStyleCovers.shared

    var body: some View {
        Color(white: 0.22)
            .frame(width: 156, height: 96)
            .overlay { if let url = store.covers[keyword] { CachedImage(url: url) } }
            .overlay(LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.75)], startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .bottomLeading) {
                Text(name).font(.headline.weight(.heavy)).foregroundStyle(.white).lineLimit(1)
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                    .padding(10)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
            .task { await store.load(keyword) }
    }
}

private struct BangumiScrollKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// 番剧首页的页头：大标题和三个入口胶囊排成一行，和榜单页同一套样子。
private struct BangumiHeader: View {
    /// 压在通栏主视觉上：白字、深色玻璃胶囊。
    let onHero: Bool
    let open: (BangumiListRoute) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("番剧").font(.largeTitle.weight(.bold))
                .foregroundStyle(onHero ? Color.white : Color.primary)
                .shadow(color: .black.opacity(onHero ? 0.4 : 0), radius: 8, y: 1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            chip("索引", .index(order: "3", style: nil))
            chip("排行榜", .rank)
            chip("时间表", .timeline)
        }
        .lineLimit(1)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, 16)
        .frame(height: 44)
    }

    private func chip(_ title: String, _ route: BangumiListRoute) -> some View {
        Button { open(route) } label: {
            let label = Text(title).font(.footnote.weight(.medium)).padding(.horizontal, 14).frame(height: 32).fixedSize()
            Group {
                if onHero {
                    label.foregroundStyle(.white).modifier(FloatingGlassCapsule(interactive: true))
                        .environment(\.colorScheme, .dark)
                } else {
                    // 毛玻璃上不再叠玻璃，和榜单的栏目胶囊一样用灰底。
                    label.foregroundStyle(.primary).background(Color(.secondarySystemFill), in: Capsule())
                }
            }
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 滚过主视觉后出现的毛玻璃页头。滚动距离只决定出不出现；过渡交给 Core Animation 在渲染进程里跑，
/// 滚动时主线程再忙也不掉帧。不要改回 SwiftUI 动画。
private struct BangumiHomeBar: View {
    let offset: ScrollOffset
    /// 滚过这么多就出现。
    let start: CGFloat
    let lightStatus: Bool
    let open: (BangumiListRoute) -> Void
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let top = SafeInsets.barTop(height: 44)
        BangumiBarTransition(shown: shown, top: top, slides: !reduceMotion, open: open)
            .frame(height: top + 44 + 8)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(shown)
            .accessibilityHidden(!shown)
            .background(LightStatusBar(light: lightStatus && !shown))
            // 不订阅整个对象：滚动的每一帧不重算页头，只在越过分界时变一次。
            .onReceive(offset.$value) { value in if shown != (value > start) { shown = value > start } }
    }
}

private struct BangumiBarTransition: UIViewRepresentable {
    let shown: Bool
    let top: CGFloat
    let slides: Bool
    let open: (BangumiListRoute) -> Void

    func makeUIView(context: Context) -> BarView { BarView(configuration: configuration) }

    func updateUIView(_ view: BarView, context: Context) {
        view.content.configuration = configuration
        view.top = top
        view.set(shown: shown, slides: slides)
    }

    private var configuration: any UIContentConfiguration {
        UIHostingConfiguration { BangumiHeader(onHero: false, open: open) }.margins(.all, 0)
    }

    final class BarView: UIView {
        private let frost = UIVisualEffectView(effect: nil)
        let content: UIView & UIContentView
        var top: CGFloat = 0 { didSet { if top != oldValue { setNeedsLayout() } } }
        private var shown = false

        init(configuration: any UIContentConfiguration) {
            content = configuration.makeContentView()
            super.init(frame: .zero)
            content.alpha = 0
            addSubview(frost)
            addSubview(content)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            frost.frame = bounds
            // 带着平移时不能设 frame。
            content.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: 44)
            content.center = CGPoint(x: bounds.midX, y: top + 22)
        }

        func set(shown: Bool, slides: Bool) {
            guard shown != self.shown else { return }
            self.shown = shown
            let hidden = slides ? CGAffineTransform(translationX: 0, y: -10) : .identity
            if shown, content.alpha == 0 { content.transform = hidden }
            UIView.animate(withDuration: 0.28, delay: 0,
                           options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) { [self] in
                // 毛玻璃对 `effect` 做动画（调透明度模糊会失效）。
                frost.effect = shown ? UIBlurEffect(style: .systemChromeMaterial) : nil
                content.alpha = shown ? 1 : 0
                content.transform = shown ? .identity : hidden
            }
        }
    }
}

private struct BangumiTopBar: View {
    @ObservedObject var offset: ScrollOffset
    /// 滚过这么多之后才出现顶部效果（通栏主视觉上不加）。
    let start: CGFloat
    let lightStatus: Bool

    var body: some View {
        let past = offset.value > start + 1
        let onHero = lightStatus && !past
        // 随滚动逐渐显出来，不突然盖上去。
        TopFade(controlsBottom: SafeInsets.top, scrolled: offset.value - start)
            .background(LightStatusBar(light: onHero))
        .allowsHitTesting(false)
    }
}

/// 当前海报放大虚化铺在顶部，向下融进页面底色：颜色跟着轮播走，上滑时跟内容一起移走。
private struct BangumiAmbience: View {
    @ObservedObject var offset: ScrollOffset
    let card: BangumiCard?

    var body: some View {
        Color.clear
            .frame(height: 560)
            .overlay {
                if let card {
                    CachedImage(url: card.cover).blur(radius: 60, opaque: true).id(card.id).transition(.opacity)
                }
            }
            .clipped()
            .opacity(0.55)
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.45),
                                         .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            .animation(.easeInOut(duration: 0.5), value: card?.id)
            .offset(y: -min(offset.value, 600))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// 竖版大海报轮播：居中一张、两侧露边，标题和按钮压在海报底部。
/// 跟手拖动，松手按距离 / 速度翻页；每 7 秒自动翻，手指按着时暂停。
private struct BangumiHero: View {
    let cards: [BangumiCard]
    @Binding var index: Int
    /// 矮屏（iPhone Duo 合上）按高度收窄海报，首屏还能看到下一栏。
    let maxHeight: CGFloat
    /// 通栏：整屏宽、无圆角，高度就是 `maxHeight`。
    var immersive = false
    /// 通栏画面向右多铺出的宽度（侧边状态栏）；文字和按钮仍避开它。
    var bleed: CGFloat = 0
    let open: @Sendable (Int64) -> Void
    let play: (BangumiCard) -> Void
    @State private var drag: CGFloat = 0
    @State private var dragging = false
    /// 首尾相接：`position` 一直往一个方向走（可以是负数），画第几部由它对总数取余，没有“尽头”。
    @State private var position = 0
    /// 最近一次横滑的时间：从按钮上起手滑动轮播，松手时按钮仍会收到点击，要忽略掉。
    @State private var lastSwipe = Date.distantPast
    @State private var containerWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.sectionActivity) private var section
    private let timer = Timer.publish(every: 7, on: .main, in: .common).autoconnect()
    private static let side: CGFloat = 32
    private static let gap: CGFloat = 12
    private static let aspect: CGFloat = 1.38

    private var cardWidth: CGFloat {
        let width = containerWidth > 0 ? containerWidth : 390
        if immersive { return width }
        return min(max(width - Self.side * 2, 240), 400, max(maxHeight / Self.aspect, 240))
    }

    var body: some View {
        let width = cardWidth, height = immersive ? maxHeight : width * Self.aspect
        let stride = width + (immersive ? 0 : Self.gap)
        // 只画当前和左右各两张，按走到的位置编号：翻页时两边的页早就在位，新的一张在屏幕外补上。
        let slots = cards.count > 1 ? Array((position - 2)...(position + 2)) : [0]
        VStack(spacing: 12) {
            ZStack {
                ForEach(cards.isEmpty ? [] : slots, id: \.self) { slot in
                    let card = cards[wrapped(slot)]
                    Group { if immersive { immersivePage(card, width: width, height: height) } else { page(card) } }
                        .frame(width: width, height: height)
                        .contentShape(Rectangle())
                        .scaleEffect(slot == position || reduceMotion || immersive ? 1 : 0.92)
                        .offset(x: CGFloat(slot - position) * stride + drag)
                        .transition(.identity)
                        .accessibilityHidden(slot != position)
                        .onTapGesture { slot == position ? open(card.seasonID) : go(slot) }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .modifier(BangumiClipIf(active: immersive))
            .contentShape(Rectangle())
            .modifier(BangumiHorizontalPan(changed: panChanged,
                                           ended: { panEnded(predicted: $0, stride: stride) }))
            if !immersive { dots(.primary) }
        }
        .onAppear { position = index }
        .overlay(alignment: .bottom) { if immersive { dots(.white).padding(.bottom, 16).padding(.trailing, bleed) } }
        .background(GeometryReader { proxy in
            Color.clear.onAppear { containerWidth = proxy.size.width }
                .onChange(of: proxy.size.width) { containerWidth = $0 }
        })
        .onReceive(timer) { _ in
            guard !dragging, cards.count > 1, section.isActive else { return }
            go(position + 1)
        }
    }

    /// 通栏主视觉：画面铺满，底部压暗后居中放标题、一行信息和一个主按钮。
    private func immersivePage(_ card: BangumiCard, width: CGFloat, height: CGFloat) -> some View {
        let meta = [card.badge, card.subtitle, card.score.isEmpty ? card.follow : "★ " + card.score.replacingOccurrences(of: "分", with: "")]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        return Color(white: 0.14)
            .frame(width: width, height: height)
            .overlay(alignment: .top) { CachedImage(url: card.cover) }
            .clipped()
            .overlay(LinearGradient(stops: [.init(color: .black.opacity(0.4), location: 0), .init(color: .clear, location: 0.22),
                                            .init(color: .clear, location: 0.48), .init(color: .black.opacity(0.78), location: 0.71),
                                            .init(color: .black.opacity(0.94), location: 0.82), .init(color: .black.opacity(0.96), location: 1)], startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .bottom) {
                VStack(spacing: 8) {
                    Text(card.title).font(.title.weight(.bold)).foregroundStyle(.white)
                        .multilineTextAlignment(.center).lineLimit(2)
                    Text(meta).font(.footnote).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                    HStack(spacing: 12) {
                        // 左侧占位，让主按钮正好居中。
                        Color.clear.frame(width: 48, height: 48)
                        Button { tap { play(card) } } label: {
                            Label("播放", systemImage: "play.fill").font(.headline).foregroundStyle(.black)
                                .frame(width: 180, height: 48)
                                .background(.white, in: Capsule())
                        }
                        Button { tap { open(card.seasonID) } } label: {
                            Image(systemName: "info").font(.headline).foregroundStyle(.white)
                                .frame(width: 48, height: 48)
                                .modifier(FloatingGlassCircle())
                                .environment(\.colorScheme, .dark)
                        }
                        .accessibilityLabel("详情")
                    }
                    .buttonStyle(BangumiPressStyle())
                    .padding(.top, 8)
                }
                .padding(.horizontal, 24)
                .padding(.trailing, bleed)
                // 给叠在画面里的页码点留位置。
                .padding(.bottom, 40)
            }
    }

    private func dots(_ color: Color) -> some View {
        HStack(spacing: 8) {
            ForEach(cards.indices, id: \.self) { i in
                Circle().fill(color.opacity(i == index ? 0.9 : 0.3)).frame(width: 7, height: 7)
            }
        }
        .accessibilityHidden(true)
    }

    private func page(_ card: BangumiCard) -> some View {
        ZStack(alignment: .bottom) {
            Color.secondary.opacity(0.12)
                .overlay { CachedImage(url: card.cover) }
            LinearGradient(stops: [.init(color: .clear, location: 0.45), .init(color: .black.opacity(0.65), location: 0.72),
                                   .init(color: .black.opacity(0.92), location: 1)], startPoint: .top, endPoint: .bottom)
            VStack(spacing: 8) {
                Text(card.title).font(.title.weight(.heavy)).foregroundStyle(.white)
                    .multilineTextAlignment(.center).lineLimit(2)
                Text([card.subtitle, card.score.isEmpty ? card.follow : "★ " + card.score.replacingOccurrences(of: "分", with: "")].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                    .font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.75)).lineLimit(1).minimumScaleFactor(0.8)
                HStack(spacing: 10) {
                    Button { tap { play(card) } } label: {
                        Label("播放", systemImage: "play.fill").font(.headline).foregroundStyle(.black)
                            .frame(maxWidth: .infinity).frame(height: 44)
                            .background(.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    Button { tap { open(card.seasonID) } } label: {
                        Label("详情", systemImage: "info.circle").font(.headline).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 44)
                            .background(.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                .buttonStyle(BangumiPressStyle())
                .padding(.top, 6)
            }
            .padding(16)
        }
        .overlay(alignment: .topLeading) { if !card.badge.isEmpty { BangumiBadge(text: card.badge, color: Color(uiColor: CoverStyle.tag(for: card.badge, ImageCache.shared.cachedImage(for: card.cover)))).padding(12) } }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 18, y: 10)
    }

    private func tap(_ action: () -> Void) {
        guard !dragging, Date().timeIntervalSince(lastSwipe) > 0.25 else { return }
        action()
    }

    private func panChanged(_ x: CGFloat) {
        dragging = true
        lastSwipe = Date()
        drag = cards.count > 1 ? x : 0
    }

    private func panEnded(predicted: CGFloat, stride: CGFloat) {
        guard dragging else { return }
        dragging = false
        lastSwipe = Date()
        if drag < -stride * 0.18 || predicted < -stride * 0.5 { go(position + 1) }
        else if drag > stride * 0.18 || predicted > stride * 0.5 { go(position - 1) }
        else { go(position) }
    }

    private func wrapped(_ slot: Int) -> Int {
        cards.isEmpty ? 0 : (slot % cards.count + cards.count) % cards.count
    }

    private func go(_ slot: Int) {
        let target = cards.count > 1 ? slot : 0
        if reduceMotion { position = target; index = wrapped(target); drag = 0 }
        else { withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { position = target; index = wrapped(target); drag = 0 } }
    }
}

private struct BangumiClipIf: ViewModifier {
    let active: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if active { content.clipped() } else { content }
    }
}

/// iOS 18 起直接读滚动位置：靠 PreferenceKey 传出来的值在新系统上滚动时不更新。
private struct BangumiScrollReader: ViewModifier {
    let offset: ScrollOffset
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { max($0.contentOffset.y + $0.contentInsets.top, 0) }
                action: { _, value in offset.value = value }
        } else {
            content
        }
    }
}

private struct BangumiSystemRefresh: ViewModifier {
    let enabled: Bool
    let action: () async -> Void
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.refreshable { await action() } } else { content }
    }
}

/// 通栏页面的下拉刷新：系统刷新控件会在触发时把内容整体顶下去，画面拉伸跟不上就露白，
/// 所以这里限制下拉距离，拉到位后松手刷新，内容位置不被额外改动。
private struct BangumiPullLimiter: UIViewRepresentable {
    let refresh: () async -> Void

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.refresh = refresh }

    final class Probe: UIView {
        private static let limit: CGFloat = 90
        private static let trigger: CGFloat = 70
        var refresh: (() async -> Void)?
        private weak var scroll: UIScrollView?
        private var observation: NSKeyValueObservation?
        private var armed = false
        private let haptic = UIImpactFeedbackGenerator(style: .medium)

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            var view = superview
            while let v = view, !(v is UIScrollView) { view = v.superview }
            guard window != nil, let found = view as? UIScrollView else { detach(); return }
            guard found !== scroll else { return }
            detach()
            scroll = found
            observation = found.observe(\.contentOffset) { [weak self] scroll, _ in
                MainActor.assumeIsolated { self?.moved(scroll) }
            }
            found.panGestureRecognizer.addTarget(self, action: #selector(panned(_:)))
        }

        private func detach() {
            observation = nil
            scroll?.panGestureRecognizer.removeTarget(self, action: #selector(panned(_:)))
            scroll = nil
        }

        private func moved(_ scroll: UIScrollView) {
            let top = -scroll.adjustedContentInset.top
            if scroll.contentOffset.y < top - Self.limit { scroll.contentOffset.y = top - Self.limit; return }
            guard scroll.isDragging else { return }
            let reached = top - scroll.contentOffset.y >= Self.trigger
            if reached && !armed { haptic.impactOccurred() }
            armed = reached
        }

        @objc private func panned(_ pan: UIPanGestureRecognizer) {
            guard pan.state == .ended, armed else {
                if pan.state == .cancelled { armed = false }
                return
            }
            armed = false
            Task { await refresh?() }
        }
    }
}

// MARK: 索引

private struct BangumiIndexPage: View {
    @ObservedObject var model: BangumiViewModel
    let topInset: CGFloat
    @Environment(\.openBangumi) private var openBangumi

    var body: some View {
        BangumiPinnedBar(top: topInset, height: 32) { filterBar } content: { barBottom, frostedBottom in
            BangumiCollection(
                cards: model.indexCards,
                topInset: barBottom,
                frostedBottom: frostedBottom,
                footer: model.indexCards.isEmpty && !isFirstLoad
                    ? AnyView(BangumiMessage(text: model.indexError ?? "没有符合条件的番剧",
                                             retry: model.indexError == nil ? nil : { Task { await model.loadMoreIndex() } }))
                    : nil,
                skeletonCount: isFirstLoad ? 24 : (model.hasMoreIndex && !model.indexCards.isEmpty ? 6 : 0),
                onNearEnd: { Task { await model.loadMoreIndex() } },
                onSelect: { openBangumi($0.seasonID) },
                onRefresh: { await model.refresh() })
                .ignoresSafeArea()
        }
    }

    /// 还没有结果、也没有出错：包括等筛选条件的那一段，不能先显示「没有符合条件的番剧」。
    private var isFirstLoad: Bool { model.indexCards.isEmpty && model.indexError == nil && model.hasMoreIndex }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if model.condition == nil, isFirstLoad {
                    HStack(spacing: 8) {
                        ForEach(0..<6, id: \.self) { _ in SkeletonBar(width: 72, height: 32, radius: 16) }
                    }
                    .skeleton()
                }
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
            // 标题下面是整块毛玻璃，和索引、时间表一致。
            frostedBottom: topInset,
            footer: model.rankError.flatMap { error in
                model.rank.isEmpty ? AnyView(BangumiMessage(text: error, retry: { Task { await model.loadRank() } })) : nil
            },
            skeletonCount: model.rank.isEmpty && model.rankError == nil ? 24 : 0,
            onSelect: { openBangumi($0.seasonID) },
            onRefresh: { await model.loadRank() })
            .ignoresSafeArea()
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
        BangumiPinnedBar(top: topInset, height: 46) { dayStrip } content: { _, frostedBottom in
            RowCollection(items: rows, margin: 16, estimatedHeight: 74, topInset: frostedBottom, frostedBottom: frostedBottom,
                          bottomInset: SafeInsets.tabBarClearance(phone: 90, pad: 30), footer: footer,
                          onRefresh: { await model.loadTimeline() }) { item in
                Button { openBangumi(item.episode.seasonID) } label: { row(item.episode) }.buttonStyle(.plain)
            }
            // 换一天从顶部看起。
            .id(model.selectedDayID)
            .ignoresSafeArea(edges: UIDevice.current.userInterfaceIdiom == .pad ? [.vertical, .trailing] : .vertical)
        }
    }

    /// 同一天里分集号可能缺失（都是 0），和番剧号一起作标识。
    private struct Row: Identifiable {
        let episode: BangumiTimelineDay.Episode
        var id: String { "\(episode.seasonID)-\(episode.episodeID)" }
    }
    private var rows: [Row] { day?.episodes.map(Row.init) ?? [] }

    private var footer: AnyView? {
        guard rows.isEmpty else { return nil }
        if isFirstLoad { return AnyView(rowsSkeleton) }
        return AnyView(BangumiMessage(text: model.timelineError ?? "这一天没有更新",
                                      retry: model.timelineError == nil ? nil : { Task { await model.loadTimeline() } }))
    }

    private var isFirstLoad: Bool { model.days.isEmpty && model.timelineError == nil }

    /// 与 `row(_:)` 一致。
    private var rowsSkeleton: some View {
        VStack(spacing: 0) {
            ForEach(0..<12, id: \.self) { index in
                HStack(spacing: 12) {
                    SkeletonLine(.footnote, width: 36).frame(width: 42, alignment: .leading)
                    SkeletonBar(width: 104, height: 58, radius: 8)
                    VStack(alignment: .leading, spacing: 3) {
                        SkeletonLine(.subheadline, width: index % 2 == 0 ? 150 : 110)
                        SkeletonLine(.caption, width: 60)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8)
            }
        }
        .padding(.horizontal, 16)
        .skeleton()
    }

    private var dayStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if isFirstLoad {
                        HStack(spacing: 8) { ForEach(0..<13, id: \.self) { _ in SkeletonBar(width: 58, height: 46, radius: 12) } }.skeleton()
                    }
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
            // 日期晚到时，等按钮排好再居中到今天。
            .onChange(of: model.days.count) { _ in
                DispatchQueue.main.async { if let id = model.selectedDayID { proxy.scrollTo(id, anchor: .center) } }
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

/// 分集卡：剧照向下融进取自剧照的深色底，底上放集数、标题和时长。没有模糊和遮罩，横向滚动时不费事。
private struct BangumiEpisodeCard: View {
    let ep: BangumiEpisode
    let width: CGFloat
    @State private var loaded: UIImage?

    var body: some View {
        let imageHeight = width * 9 / 16
        let image = ImageCache.shared.cachedImage(for: ep.cover) ?? loaded
        let base = CoverStyle.tag(image)
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(width: width, height: imageHeight)
                .overlay { CachedImage(url: ep.cover, onImage: { loaded = $0 }) }
                .clipped()
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [0, 0.5, 1].map { Color(uiColor: base.withAlphaComponent($0)) }, startPoint: .top, endPoint: .bottom)
                        .frame(height: imageHeight * 0.5)
                }
                .overlay(alignment: .topLeading) {
                    if !ep.badge.isEmpty { BangumiBadge(text: ep.badge, color: Color(uiColor: CoverStyle.tag(for: ep.badge, image))).padding(8) }
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(ep.ordinal).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                Text(ep.longTitle.isEmpty ? ep.showTitle : ep.longTitle).font(.headline).foregroundStyle(.white)
                    .multilineTextAlignment(.leading).lineLimit(2, reservesSpace: true)
                if ep.durationSeconds > 0 {
                    Label("\(max(ep.durationSeconds / 60, 1)) 分钟", systemImage: "play.fill").labelStyle(BangumiTightLabel())
                        .font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.75))
                        .padding(.top, 6)
                }
            }
            .padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 14)
            .frame(width: width, alignment: .leading)
        }
        .background(Color(uiColor: base))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color(uiColor: CoverStyle.edge), lineWidth: 0.5))
    }
}

struct BangumiBadge: View {
    let text: String
    /// 压在封面上时传取自封面的深色。
    var color: Color?
    var body: some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundStyle(.white)
            .padding(.horizontal, 6).frame(height: 18)
            .background(color ?? Color(uiColor: CoverStyle.tag(for: text, nil)), in: RoundedRectangle(cornerRadius: CoverPalette.tagRadius, style: .continuous))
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
                CoverImage(url: card.cover, radius: 12, tag: card.badge, scrimHeight: showsRank || !card.score.isEmpty ? CoverPalette.scrimHeight : 0) {
                    HStack(alignment: .lastTextBaseline) {
                        if showsRank, let rank = card.rank { Text("\(rank)").font(.system(size: 24, weight: .heavy, design: .rounded)) }
                        Spacer(minLength: 0)
                        Text(card.score.replacingOccurrences(of: "分", with: "")).font(.system(size: 12, weight: .bold, design: .rounded))
                    }
                    .padding(.horizontal, 8).padding(.bottom, 5)
                }
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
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

/// 番剧详情：版式参照 Apple TV —— 标题、按钮、简介和规格都叠在主视觉及其氛围底色上（固定深色），
/// 下方内容和资料弹层跟随系统外观。
struct BangumiDetailScreen: View {
    @StateObject private var model: BangumiDetailModel
    @Environment(\.openVideo) private var openVideo
    @Environment(\.openBangumi) private var openBangumi
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var showsInfo = false
    @State private var showsAllEpisodes = false
    @ScaledMetric(relativeTo: .subheadline) private var lineHeight: CGFloat = 20

    init(seasonID: Int64) { _model = StateObject(wrappedValue: BangumiDetailModel(seasonID: seasonID)) }

    @State private var sideBar = SafeInsets.hasSideStatusBar
    @State private var offset = ScrollOffset()
    @State private var scrolled = false

    var body: some View {
        GeometryReader { geo in
            // 右侧有竖栏（iPhone Duo、iPad）：画面铺到右边缘，文字和按钮按安全区内缩。
            let bleeds = SafeInsets.hasSideBack
            let trailing = bleeds ? geo.safeAreaInsets.trailing : 0
            let width = geo.size.width + trailing
            let wide = geo.size.width >= 600
            let screen = geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom
            // 标题以上留给画面的高度。
            let art = min(width * 1.02, screen * 0.5)
            let start = wide ? 8 : max(art - SafeInsets.top - 60, 0)
            ZStack(alignment: .top) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        if let season = model.season {
                            if wide { wideHeader(season, width: width, trailing: trailing) }
                            else { header(season, width: width, art: art, trailing: trailing) }
                            if !season.episodes.isEmpty { episodes(season, width: geo.size.width, trailing: trailing) }
                            if season.seasons.count > 1 { series(season, trailing: trailing) }
                        } else if let error = model.errorMessage {
                            BangumiMessage(text: error, retry: { Task { await model.load() } }).padding(.top, 160)
                        } else {
                            skeleton(width: width, art: art, wide: wide, trailing: trailing)
                        }
                    }
                    .padding(.bottom, 40)
                    .background(ScrollProbe { value in
                        // iOS 18 以下没有 `onScrollGeometryChange`。
                        if #available(iOS 18.0, *) { return }
                        offset.value = value
                    })
                }
                .modifier(BangumiScrollReader(offset: offset))
                .hidesSystemTopEdge()
                .onReceive(offset.$value) { value in if scrolled != (value > start + 1) { scrolled = value > start + 1 } }
                .ignoresSafeArea(edges: bleeds ? [.top, .trailing] : .top)

                BangumiTopBar(offset: offset, start: start, lightStatus: model.errorMessage == nil)
                topBar(onHero: model.errorMessage == nil && !scrolled)
            }
            .background(Color(.systemBackground).ignoresSafeArea())
        }
        .background(SafeAreaObserver { sideBar = SafeInsets.hasSideStatusBar })
        // 自绘返回按钮：系统导航栏返回到无导航栏的页面时，按钮会在松手瞬间贴到页面边缘。
        .sideControls($sideBar) { dismiss() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if sideBar, let url = shareURL { ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }.tint(.primary) }
            }
        }
        .task { await model.load() }
        .sheet(isPresented: $showsInfo) {
            if let s = model.season { BangumiInfoSheet(season: s) }
        }
        .sheet(isPresented: $showsAllEpisodes) {
            if let s = model.season {
                EpisodeSheet(items: s.episodes.map(EpisodeItem.init)) { item in
                    showsAllEpisodes = false
                    if let ep = s.episodes.first(where: { $0.id == item.id }) { openVideo(ep.asVideo(seasonID: s.seasonID)) }
                }
            }
        }
    }

    private var shareURL: URL? {
        model.season.flatMap { URL(string: "https://www.bilibili.com/bangumi/play/ss\($0.seasonID)") }
    }

    private func topBar(onHero: Bool) -> some View {
        ZStack(alignment: .top) {
            if !sideBar {
                HStack {
                    if !SafeInsets.hasSideBack {
                        Button { dismiss() } label: { barIcon("chevron.backward") }
                            .accessibilityLabel("返回")
                    }
                    Spacer()
                    if let url = shareURL {
                        ShareLink(item: url) { barIcon("square.and.arrow.up") }
                            .accessibilityLabel("分享")
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .environment(\.colorScheme, onHero ? .dark : colorScheme)
            }
        }
    }

    private func barIcon(_ name: String) -> some View {
        Image(systemName: name).font(.title3.weight(.semibold))
            .foregroundStyle(.primary)
            .frame(width: 44, height: 44)
            .modifier(FloatingGlassCircle())
    }

    // MARK: 头部

    /// 窄屏：海报在上，底部融进由它自身模糊出的底色；信息叠在交界处往下排。
    private func header(_ s: BangumiSeason, width: CGFloat, art: CGFloat, trailing: CGFloat) -> some View {
        let posterHeight = width * 4 / 3
        return VStack(spacing: 14) {
            Color.clear.frame(height: max(art - 80, 0))
            VStack(spacing: 10) {
                statusPill(s)
                Text(s.title).font(.largeTitle.weight(.heavy))
                    .multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                Text(categories(s)).font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
            }
            playButton(s).padding(.top, 2)
            followButton(s)
            VStack(alignment: .leading, spacing: 12) {
                synopsis(s)
                specs(s)
            }
        }
        .padding(.leading, 20).padding(.trailing, 20 + trailing)
        .padding(.bottom, 22)
        .frame(width: width)
        .environment(\.colorScheme, .dark)
        .background(alignment: .top) { BangumiStretch {
            ZStack(alignment: .top) {
                ambient(s.cover)
                Color.clear.frame(width: width, height: width * 4 / 3)
                    .overlay(alignment: .top) { CachedImage(url: s.cover) }
                    .clipped()
                    // 海报下部多半印着自己的片名，要在页面标题之前淡完（矮屏如 Duo 合上时标题更靠上）。
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                                 .init(color: .black, location: max(art - 165, 0) / posterHeight),
                                                 .init(color: .black.opacity(0.35), location: max(art - 65, 0) / posterHeight),
                                                 .init(color: .clear, location: art / posterHeight)],
                                         startPoint: .top, endPoint: .bottom))
                LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .top, endPoint: .bottom).frame(height: 130)
            }
            .clipped()
        } }
    }

    /// 宽屏（iPad / Duo 展开）：同一套氛围底色和文字层级，海报在左、信息靠左排。
    private func wideHeader(_ s: BangumiSeason, width: CGFloat, trailing: CGFloat) -> some View {
        HStack(alignment: .bottom, spacing: 28) {
            Color.white.opacity(0.08).frame(width: 220, height: 293)
                .overlay { CachedImage(url: s.cover) }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
            VStack(alignment: .leading, spacing: 12) {
                statusPill(s)
                Text(s.title).font(.largeTitle.weight(.heavy)).lineLimit(2).minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                Text(categories(s)).font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                HStack(spacing: 12) {
                    playButton(s)
                    followButton(s)
                }
                synopsis(s)
                specs(s)
            }
            .frame(maxWidth: 560, alignment: .leading)
            Spacer(minLength: 0)
        }
        .padding(.leading, 24).padding(.trailing, 24 + trailing)
        .padding(.top, sideBar ? SafeInsets.barTop(height: 44) + 12 : SafeInsets.top + 60)
        .padding(.bottom, 28)
        .frame(width: width)
        .environment(\.colorScheme, .dark)
        .background { BangumiStretch { ambient(s.cover) } }
    }

    private func ambient(_ cover: URL?) -> some View {
        Color(white: 0.12)
            .overlay { CachedImage(url: cover).blur(radius: 60, opaque: true) }
            .overlay(Color.black.opacity(0.5))
            .clipped()
    }

    private func statusPill(_ s: BangumiSeason) -> some View {
        let text = s.isFinish ? "全 \(s.episodes.count) 话现已上线" : (s.newEpDesc.isEmpty ? "连载中" : s.newEpDesc)
        return Text(text).font(.footnote.weight(.semibold)).lineLimit(1)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func categories(_ s: BangumiSeason) -> String {
        let kind = [2: "电影", 3: "纪录片", 4: "国创", 5: "电视剧"][s.type] ?? "番剧"
        return ([kind] + s.styles.prefix(2)).joined(separator: " · ")
    }

    private func followButton(_ s: BangumiSeason) -> some View {
        BangumiFollowButton(seasonID: s.seasonID, seasonType: s.type) { title, followed in
            Label(title, systemImage: followed ? "checkmark" : "plus")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                .padding(.horizontal, 22).frame(minHeight: 40)
                .background(.white.opacity(0.16), in: Capsule())
                .frame(minHeight: 44).contentShape(Rectangle())
        }
    }

    @ViewBuilder private func playButton(_ s: BangumiSeason) -> some View {
        if let first = s.episodes.first {
            Button { openVideo(first.asVideo(seasonID: s.seasonID)) } label: {
                Label(s.episodes.count > 1 ? "播放\(first.ordinal)" : "播放", systemImage: "play.fill")
                    .font(.headline).foregroundStyle(.black).lineLimit(1)
                    .padding(.horizontal, 28).frame(minWidth: 230, minHeight: 52)
                    .background(.white, in: Capsule())
            }
            .buttonStyle(BangumiPressStyle())
        }
    }

    /// 两行简介，末尾「更多」打开完整资料。
    private func synopsis(_ s: BangumiSeason) -> some View {
        Button { showsInfo = true } label: {
            Text(s.evaluate.replacingOccurrences(of: "\n", with: " "))
                .font(.subheadline).foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.leading).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .mask {
                    VStack(spacing: 0) {
                        Rectangle()
                        HStack(spacing: 0) {
                            Rectangle()
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 44)
                            Color.clear.frame(width: 56)
                        }
                        .frame(height: lineHeight)
                    }
                }
                .overlay(alignment: Alignment(horizontal: .trailing, vertical: .lastTextBaseline)) {
                    Text("更多").font(.footnote.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(.white.opacity(0.14), in: Capsule())
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("简介与详细资料")
    }

    private func specs(_ s: BangumiSeason) -> some View {
        HStack(spacing: 8) {
            Text(([s.year] + s.areas.prefix(1)).filter { !$0.isEmpty }.joined(separator: " · "))
            if let score = s.score { Label(String(format: "%.1f", score), systemImage: "star.fill").labelStyle(BangumiTightLabel()) }
            if s.episodes.contains(where: { $0.badge.contains("会员") }) { BangumiSpecTag(text: "大会员") }
            Spacer(minLength: 0)
        }
        .font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
    }

    // MARK: 骨架

    private func skeleton(width: CGFloat, art: CGFloat, wide: Bool, trailing: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            Group {
                if wide {
                    HStack(alignment: .bottom, spacing: 28) {
                        SkeletonBar(width: 220, height: 293, radius: 14)
                        VStack(alignment: .leading, spacing: 12) {
                            pillSkeleton
                            SkeletonLine(.largeTitle, width: 280)
                            SkeletonLine(.subheadline, width: 160)
                            SkeletonBar(width: 230, height: 52, radius: 26)
                            VStack(alignment: .leading, spacing: 0) {
                                SkeletonLine(.subheadline)
                                SkeletonLine(.subheadline, width: 240)
                            }
                            SkeletonLine(.footnote, width: 170)
                        }
                        .frame(maxWidth: 560, alignment: .leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 24).padding(.trailing, 24 + trailing)
                    .padding(.top, sideBar ? SafeInsets.barTop(height: 44) + 12 : SafeInsets.top + 60)
                    .padding(.bottom, 28)
                } else {
                    VStack(spacing: 14) {
                        Color.clear.frame(height: max(art - 80, 0))
                        VStack(spacing: 10) {
                            pillSkeleton
                            SkeletonLine(.largeTitle, width: 220)
                            SkeletonLine(.subheadline, width: 150)
                        }
                        SkeletonBar(width: 230, height: 52, radius: 26).padding(.top, 2)
                        VStack(alignment: .leading, spacing: 12) {
                            VStack(alignment: .leading, spacing: 0) {
                                SkeletonLine(.subheadline)
                                SkeletonLine(.subheadline, width: 240)
                            }
                            SkeletonLine(.footnote, width: 170)
                        }
                    }
                    .padding(.leading, 20).padding(.trailing, 20 + trailing)
                    .padding(.bottom, 22)
                }
            }
            .frame(width: width)
            // 扫光只能套在灰块上：底板是不透明的，一起套上会整片扫出亮带。
            .skeleton()
            .environment(\.colorScheme, .dark)
            .background(Color(white: 0.11))
            VStack(alignment: .leading, spacing: 12) {
                SkeletonLine(.title2, width: 70).padding(.leading, 16)
                HStack(spacing: 12) {
                    ForEach(0..<6, id: \.self) { _ in episodeSkeleton(width: episodeWidth(width)) }
                }
                .modifier(BangumiSkeletonShelf())
            }
            .skeleton()
        }
    }

    private var pillSkeleton: some View {
        Text("每周六更新").font(.footnote.weight(.semibold)).hidden()
            .padding(.vertical, 5).frame(width: 130)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    /// 与 `BangumiEpisodeCard` 等高：封面 + 集数、两行标题、时长。
    private func episodeSkeleton(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("集").font(.caption.weight(.semibold))
            Text("集").font(.headline).lineLimit(2, reservesSpace: true)
            Text("集").font(.footnote.weight(.medium)).padding(.top, 6)
        }
        .hidden()
        .padding(.top, width * 9 / 16 + 4).padding(.bottom, 14)
        .frame(width: width)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func episodeWidth(_ width: CGFloat) -> CGFloat { width >= 600 ? 280 : min(width * 0.68, 290) }

    // MARK: 分集与系列

    private func episodes(_ s: BangumiSeason, width: CGFloat, trailing: CGFloat) -> some View {
        let card = episodeWidth(width)
        return VStack(alignment: .leading, spacing: 12) {
            Button { showsAllEpisodes = true } label: {
                HStack(spacing: 4) {
                    Text("正片").font(.title2.weight(.bold)).foregroundStyle(.primary)
                    Image(systemName: "chevron.right").font(.headline).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("正片，查看全部")
            .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(s.episodes) { ep in
                        Button { openVideo(ep.asVideo(seasonID: s.seasonID)) } label: { episodeCard(ep, width: card) }
                            .buttonStyle(BangumiPressStyle())
                    }
                }
                .padding(.leading, 16).padding(.trailing, 16 + trailing)
            }
        }
    }

    private func episodeCard(_ ep: BangumiEpisode, width: CGFloat) -> some View { BangumiEpisodeCard(ep: ep, width: width) }

    private func series(_ s: BangumiSeason, trailing: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("系列作品").font(.title2.weight(.bold)).padding(.horizontal, 16)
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
}

/// 轮播的横向拖动。iOS 18 起 SwiftUI 的 `DragGesture` 会挡住外层滚动（竖着划轮播页面不动），
/// 改用只在横向为主时才开始的 UIKit 手势。
private struct BangumiHorizontalPan: ViewModifier {
    let changed: (CGFloat) -> Void
    /// 参数是按松手速度预估的最终位移。
    let ended: (CGFloat) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.gesture(BangumiPanRecognizer(changed: changed, ended: ended))
        } else {
            content.simultaneousGesture(DragGesture(minimumDistance: 12)
                .onChanged { v in
                    if abs(v.translation.width) > abs(v.translation.height) { changed(v.translation.width) }
                }
                .onEnded { ended($0.predictedEndTranslation.width) })
        }
    }
}

@available(iOS 18.0, *)
private struct BangumiPanRecognizer: UIGestureRecognizerRepresentable {
    let changed: (CGFloat) -> Void
    let ended: (CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let x = pan.translation(in: pan.view).x
        switch pan.state {
        case .changed: changed(x)
        case .ended: ended(x + pan.velocity(in: pan.view).x * 0.2)
        case .cancelled, .failed: ended(x)
        default: break
        }
    }
}

/// 顶部下拉回弹时把底图向上拉伸，不露出页面底色。
private struct BangumiStretch<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        GeometryReader { proxy in
            let pull = max(proxy.frame(in: .global).minY, 0)
            // 靠上对齐并裁掉多余：矮屏（Duo 合上）上海报比头部高，居中会上下溢出、盖住下面的标题。
            content.frame(width: proxy.size.width, height: proxy.size.height + pull, alignment: .top).clipped().offset(y: -pull)
        }
    }
}

/// 详细资料弹层：完整简介、资讯、数据、声优与制作。
private struct BangumiInfoSheet: View {
    let season: BangumiSeason
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 2) {
                Text(season.title).font(.headline).multilineTextAlignment(.center).lineLimit(2)
                if !season.styles.isEmpty {
                    Text(season.styles.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(.horizontal, 64)
            .frame(maxWidth: .infinity, minHeight: 72)
            .overlay(alignment: .trailing) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .modifier(FloatingGlassCircle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
                .padding(.trailing, 16)
            }
            .padding(.top, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    if !season.evaluate.isEmpty { Text(season.evaluate).font(.body).lineSpacing(4) }
                    group("资讯", [("首播", season.pubTimeShow), ("地区", season.areas.joined(separator: "、")),
                                   ("状态", season.isFinish ? "已完结，全 \(season.episodes.count) 话" : season.newEpDesc)])
                    group("数据", [("评分", season.score.map { String(format: "%.1f（%@ 人评分）", $0, Formatters.count(season.ratingCount)) } ?? ""),
                                   ("播放", Formatters.count(Int(season.views))), ("弹幕", Formatters.count(Int(season.danmakus))),
                                   ("追番", season.followText.replacingOccurrences(of: "系列追番", with: "").replacingOccurrences(of: "追番", with: ""))])
                    group("演职员", [("声优", season.actors), ("制作", season.staff)])
                }
                .padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 40)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private func group(_ title: String, _ rows: [(String, String)]) -> some View {
        let rows = rows.filter { !$0.1.isEmpty }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 18) {
                Text(title).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                ForEach(rows, id: \.0) { row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.0).font(.subheadline.weight(.medium))
                        Text(row.1).font(.subheadline).foregroundStyle(.secondary).lineSpacing(3)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

private struct BangumiSpecTag: View {
    let text: String
    var body: some View {
        Text(text).font(.caption2.weight(.bold))
            .padding(.horizontal, 5).padding(.vertical, 1.5)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.5), lineWidth: 1))
    }
}

private struct BangumiTightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon.imageScale(.small); configuration.title }
    }
}

private extension BangumiSeason {
    /// 首播年份（`pubTimeShow` 以年份开头）。
    var year: String {
        let digits = pubTimeShow.prefix { $0.isNumber }
        return digits.count == 4 ? String(digits) : ""
    }
}

private extension BangumiEpisode {
    /// 「第 3 话」；番外、OVA 这类非数字编号原样显示。
    var ordinal: String { Int(number) != nil ? "第 \(number) 话" : (number.isEmpty ? showTitle : number) }
}
