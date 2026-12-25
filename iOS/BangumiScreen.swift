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
        video.aspect = aspect
        return video
    }
}

// MARK: - 番剧首页

/// 「查看更多」推入的列表页。
enum BangumiListRoute: Hashable {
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
    @Environment(\.padSidebarButtonInset) private var sidebarInset

    @State private var heroIndex = 0
    @Environment(\.openVideo) private var openVideo
    /// 逐帧的滚动距离只给氛围色用；用 @State 持有（不订阅），滚动时不重算整个页面。
    @State private var offset = BangumiScrollOffset()
    /// 顶部用和首页一样的系统滚动边缘效果，需要拿到滚动视图。
    @State private var reloading = false
    @StateObject private var edgeLink = ScrollEdgeLink()
    /// 已经滚过通栏主视觉：此时才打开顶部效果。
    @State private var pastHero = false

    var body: some View {
        GeometryReader { screen in
        let height = screen.size.height + screen.safeAreaInsets.top + screen.safeAreaInsets.bottom
        // 窄屏（iPhone）：主视觉通栏顶到屏幕上沿；宽屏沿用居中海报。
        let immersive = screen.size.width < 600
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
                                     // Duo 合上：状态栏在右侧竖排，画面要铺到它下面，否则右边是一条白、白色状态栏文字也看不见。
                                     bleed: SafeInsets.hasSideStatusBar ? screen.safeAreaInsets.trailing : 0)
                    } else {
                        VStack(alignment: .leading, spacing: 18) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("番剧").font(.largeTitle.weight(.bold))
                                    .padding(.leading, max(16, sidebarInset > 0 ? 12 + sidebarInset : 0))
                                    .accessibilityAddTraits(.isHeader)
                                entries
                            }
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
                .padding(.bottom, UIDevice.current.userInterfaceIdiom == .phone ? 90 : 30)
                .background(BangumiScrollFinder(link: edgeLink))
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
            .modifier(BangumiScrollReader(offset: offset, start: immersive ? max(heroHeight - SafeInsets.top - 80, 0) : 0, past: $pastHero))
            // 开关交给 SwiftUI：直接改 UIScrollView 会在首次加载时被它覆盖回去。
            .modifier(BangumiTopEdge(hidden: !pastHero))
            .ignoresSafeArea(edges: .top)

            // 通栏时等主视觉快滚出屏幕才浮现毛玻璃；状态栏文字跟着换色。
            BangumiTopBar(offset: offset, link: edgeLink, start: immersive ? max(heroHeight - SafeInsets.top - 80, 0) : 0, lightStatus: immersive)

            if immersive && reloading {
                ProgressView().tint(.white).controlSize(.large)
                    .padding(.top, 8)
                    .allowsHitTesting(false)
                    .accessibilityLabel("正在刷新")
            }
        }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            model.tab = .discover
            await model.loadInitialIfNeeded()
            if model.days.isEmpty { await model.loadTimeline() }
            await model.loadCondition()
        }
        .navigationDestination(for: BangumiListRoute.self) { route in
            BangumiListScreen(route: route).environment(\.openBangumi, openBangumi)
        }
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

    @MainActor private func reload() async {
        guard !reloading else { return }
        reloading = true
        await model.loadDiscover()
        await model.loadTimeline()
        reloading = false
    }

    /// 通栏主视觉，页面标题和栏目入口压在画面上沿。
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
            HStack {
                Text("番剧").font(.largeTitle.weight(.bold)).foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.4), radius: 8, y: 1)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Menu {
                    NavigationLink(value: BangumiListRoute.index(order: "3", style: nil)) { Label("索引", systemImage: "square.grid.2x2") }
                    NavigationLink(value: BangumiListRoute.rank) { Label("排行榜", systemImage: "chart.bar") }
                    NavigationLink(value: BangumiListRoute.timeline) { Label("时间表", systemImage: "calendar") }
                } label: {
                    Image(systemName: "square.grid.2x2").font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .modifier(FloatingGlassCircle())
                        .environment(\.colorScheme, .dark)
                }
                .accessibilityLabel("索引、排行榜和时间表")
            }
            .padding(.horizontal, 16)
            .padding(.top, SafeInsets.barTop(height: 44))
        }
        .frame(width: width)
    }

    /// 标题下的一排小胶囊（Netflix「剧集 / 电影 / 类别」那一行）。
    private var entries: some View {
        HStack(spacing: 8) {
            entry("索引", .index(order: "3", style: nil))
            entry("排行榜", .rank)
            entry("时间表", .timeline)
        }
        .padding(.horizontal, 16)
    }

    private func entry(_ title: String, _ route: BangumiListRoute) -> some View {
        NavigationLink(value: route) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                .padding(.horizontal, 18).frame(minHeight: 36)
                .modifier(FloatingGlassCapsule(interactive: true))
        }
        .buttonStyle(.plain)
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
            SkeletonBar(width: 180, height: 28, radius: 7)
            SkeletonBar(width: 130, height: 12)
                .padding(.vertical, 2)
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
                        VStack(spacing: 10) {
                            SkeletonBar(width: width * 0.6, height: 26, radius: 7)
                            SkeletonBar(width: width * 0.7, height: 12)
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
            // 灰块都盖在定高的空白上：超出屏幕的卡片不会把页面撑宽。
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
        NavigationLink(value: more) {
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
                }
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
                }
            }
        } else if isWaiting {
            rowSkeleton("排行榜") {
                Color.clear.frame(height: 250).overlay(alignment: .topLeading) {
                    HStack(spacing: 12) {
                        ForEach(0..<4, id: \.self) { _ in SkeletonBar(width: 140, height: 210, radius: 10) }
                    }
                    .padding(.leading, 16)
                    .fixedSize()
                }
                .clipped()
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
                            NavigationLink(value: BangumiListRoute.index(order: "3", style: value.keyword)) {
                                BangumiStyleTile(name: value.name, keyword: value.keyword)
                            }
                            .buttonStyle(BangumiPressStyle())
                        }
                    }
                    .frame(height: 202)
                    .padding(.horizontal, 16)
                }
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
                }
            }
        } else if isWaiting, title == "热门追番" {
            rowSkeleton(title) {
                Color.clear.frame(height: 228).overlay(alignment: .topLeading) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(0..<8, id: \.self) { _ in
                            VStack(alignment: .leading, spacing: 8) {
                                SkeletonBar(width: 122, height: 183, radius: 12)
                                SkeletonBar(width: 100, height: 12)
                                SkeletonBar(width: 56, height: 10)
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
}

/// 推入的索引 / 排行 / 时间表。
private struct BangumiListScreen: View {
    let route: BangumiListRoute
    @ObservedObject private var model = BangumiViewModel.shared
    @State private var prepared = false

    @Environment(\.dismiss) private var dismiss
    @State private var sideBar = SafeInsets.hasSideStatusBar
    @StateObject private var edgeLink = ScrollEdgeLink()

    var body: some View {
        GeometryReader { geo in
            // 侧边状态栏（Duo 合上）时返回交给系统竖栏；否则页头画在页面里。
            let top = geo.safeAreaInsets.top + (sideBar ? 8 : 60)
            ZStack(alignment: .top) {
                Group {
                    switch route {
                    case .index: BangumiIndexPage(model: model, topInset: top, edgeLink: edgeLink)
                    case .rank: BangumiRankPage(model: model, topInset: top, edgeLink: edgeLink)
                    case .timeline: BangumiTimelinePage(model: model, topInset: top, edgeLink: edgeLink)
                    }
                }
                .ignoresSafeArea(edges: .vertical)
                if !sideBar { header(safeTop: geo.safeAreaInsets.top) }
            }
        }
        .background(Color(.systemBackground))
        .navigationTitle(route.title)
        // 系统导航栏在返回到无导航栏的首页时，返回按钮会在松手瞬间贴到页面边缘，所以自绘页头。
        .duoSystemBack($sideBar) { dismiss() }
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
            Group {
                if #available(iOS 26.0, *) {
                    ScrollEdgeElement(link: edgeLink)
                        .frame(height: safeTop + 60)
                        .frame(maxHeight: .infinity, alignment: .top)
                } else {
                    TopScrim(height: safeTop + 68)
                }
            }
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)

            Text(route.title).font(.headline)
                .frame(height: 44).frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
                .overlay(alignment: .leading) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.backward").font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .modifier(FloatingGlassCircle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("返回")
                    .padding(.leading, 16)
                }
        }
    }
}

/// 时间表页的竖向滚动容器：顶部让出导航栏，底部让出标签栏。
private struct BangumiPageScroll<Content: View>: View {
    let topInset: CGFloat
    var onRefresh: (() async -> Void)?
    var edgeLink: ScrollEdgeLink?
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: topInset)
                content()
                Color.clear.frame(height: UIDevice.current.userInterfaceIdiom == .phone ? 90 : 30)
            }
            .background { if let edgeLink { BangumiScrollFinder(link: edgeLink) } }
        }
        .refreshable { await onRefresh?() }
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

private final class BangumiScrollOffset: ObservableObject {
    @Published var value: CGFloat = 0
}

private struct BangumiTopBar: View {
    @ObservedObject var offset: BangumiScrollOffset
    @ObservedObject var link: ScrollEdgeLink
    /// 滚过这么多之后才出现顶部效果（通栏主视觉上不加）。
    let start: CGFloat
    let lightStatus: Bool

    var body: some View {
        let past = offset.value > start + 1
        let onHero = lightStatus && !past
        Group {
            if #available(iOS 26.0, *) {
                ScrollEdgeElement(link: link)
                    .frame(height: SafeInsets.top + 60)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .ignoresSafeArea(edges: .top)
            } else {
                TopScrim(height: SafeInsets.top + 68).opacity(past ? 1 : 0)
            }
        }
        .background(BangumiStatusBar(light: onHero))
        .allowsHitTesting(false)
    }
}

/// 页面顶部是深色画面时用浅色状态栏。用 UIKit 的出现 / 消失时机（与视频页一致），推入、返回时先后顺序才可靠。
private struct BangumiStatusBar: UIViewControllerRepresentable {
    let light: Bool

    final class Controller: UIViewController {
        var light = false
        var visible = false
        func apply() { StatusBarStyleCenter.shared.set(light ? .lightContent : .default) }
        override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); visible = true; apply() }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            visible = false
            StatusBarStyleCenter.shared.set(.default)
        }
    }

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.view.isUserInteractionEnabled = false
        return controller
    }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.light = light
        if controller.visible { controller.apply() }
    }
}

/// 当前海报放大虚化铺在顶部，向下融进页面底色：颜色跟着轮播走，上滑时跟内容一起移走。
private struct BangumiAmbience: View {
    @ObservedObject var offset: BangumiScrollOffset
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
    /// 最近一次横滑的时间：从按钮上起手滑动轮播，松手时按钮仍会收到点击，要忽略掉。
    @State private var lastSwipe = Date.distantPast
    @State private var containerWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
        // 通栏首尾继续往外拖时不平移（会露出底色），只把底图原地放大作为回弹反馈，文字和按钮不动。
        let overscroll = immersive && ((drag > 0 && index == 0) || (drag < 0 && index == cards.count - 1))
        VStack(spacing: 12) {
            ZStack {
                ForEach(Array(cards.enumerated()), id: \.element.id) { i, card in
                    Group { if immersive { immersivePage(card, width: width, height: height, zoom: overscroll && i == index && !reduceMotion ? 1 + abs(drag) / width * 0.4 : 1) } else { page(card) } }
                        .frame(width: width, height: height)
                        .contentShape(Rectangle())
                        .scaleEffect(i == index || reduceMotion || immersive ? 1 : 0.92)
                        .offset(x: CGFloat(i - index) * stride + (overscroll ? 0 : drag))
                        .onTapGesture { i == index ? open(card.seasonID) : go(i) }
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
        .overlay(alignment: .bottom) { if immersive { dots(.white).padding(.bottom, 16).padding(.trailing, bleed) } }
        .background(GeometryReader { proxy in
            Color.clear.onAppear { containerWidth = proxy.size.width }
                .onChange(of: proxy.size.width) { containerWidth = $0 }
        })
        .onReceive(timer) { _ in
            guard !dragging, cards.count > 1 else { return }
            go((index + 1) % cards.count)
        }
    }

    /// 通栏主视觉：画面铺满，底部压暗后居中放标题、一行信息和一个主按钮。
    private func immersivePage(_ card: BangumiCard, width: CGFloat, height: CGFloat, zoom: CGFloat) -> some View {
        let meta = [card.badge, card.subtitle, card.score.isEmpty ? card.follow : "★ " + card.score.replacingOccurrences(of: "分", with: "")]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        return Color(white: 0.14)
            .frame(width: width, height: height)
            .overlay(alignment: .top) { CachedImage(url: card.cover).scaleEffect(zoom) }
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
        let blocked = (x > 0 && index == 0) || (x < 0 && index == cards.count - 1)
        drag = blocked ? x * 0.3 : x
    }

    private func panEnded(predicted: CGFloat, stride: CGFloat) {
        guard dragging else { return }
        dragging = false
        lastSwipe = Date()
        if drag < -stride * 0.18 || predicted < -stride * 0.5 { go(index + 1) }
        else if drag > stride * 0.18 || predicted > stride * 0.5 { go(index - 1) }
        else { go(index) }
    }

    private func go(_ i: Int) {
        let target = min(max(i, 0), cards.count - 1)
        if reduceMotion { index = target; drag = 0 }
        else { withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { index = target; drag = 0 } }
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
    let offset: BangumiScrollOffset
    let start: CGFloat
    @Binding var past: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { max($0.contentOffset.y + $0.contentInsets.top, 0) }
                action: { _, value in
                    offset.value = value
                    if past != (value > start + 1) { past = value > start + 1 }
                }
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

/// 放在滚动内容里，往上找到承载它的 `UIScrollView`。
private struct BangumiScrollFinder: UIViewRepresentable {
    let link: ScrollEdgeLink

    func makeUIView(context: Context) -> Probe { Probe(link: link) }
    func updateUIView(_ view: Probe, context: Context) {}

    final class Probe: UIView {
        let link: ScrollEdgeLink
        init(link: ScrollEdgeLink) {
            self.link = link
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            var view = superview
            while let v = view, !(v is UIScrollView) { view = v.superview }
            if let scroll = view as? UIScrollView, link.scrollView !== scroll {
                link.scrollView = scroll
            }
        }
    }
}

/// iOS 26 的顶部滚动边缘效果：和首页一样柔和过渡，停在主视觉上时关掉。
private struct BangumiTopEdge: ViewModifier {
    let hidden: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .top).scrollEdgeEffectHidden(hidden, for: .top)
        } else {
            content
        }
    }
}

// MARK: 索引

private struct BangumiIndexPage: View {
    @ObservedObject var model: BangumiViewModel
    let topInset: CGFloat
    let edgeLink: ScrollEdgeLink
    @Environment(\.openBangumi) private var openBangumi

    var body: some View {
        // 长列表用 UICollectionView（格子复用）；筛选条作为列表头一起滚动。
        BangumiCollection(
            cards: model.indexCards,
            topInset: topInset,
            edgeLink: edgeLink,
            header: AnyView(filterBar),
            headerHeight: 32,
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
    let edgeLink: ScrollEdgeLink
    @Environment(\.openBangumi) private var openBangumi

    var body: some View {
        BangumiCollection(
            cards: model.rank,
            showsRank: true,
            topInset: topInset,
            edgeLink: edgeLink,
            header: AnyView(BiliSegmentedPicker(items: [3, 7], title: { $0 == 3 ? "三日榜" : "周榜" }, selection: $model.rankDays)
                .padding(.horizontal, 16)),
            headerHeight: TabSwitcherView.height,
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
    let edgeLink: ScrollEdgeLink
    @Environment(\.openBangumi) private var openBangumi

    private static let weekdays = ["", "周一", "周二", "周三", "周四", "周五", "周六", "周日"]
    private var day: BangumiTimelineDay? { model.days.first { $0.id == model.selectedDayID } }

    var body: some View {
        BangumiPageScroll(topInset: topInset, onRefresh: { await model.loadTimeline() }, edgeLink: edgeLink) {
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
        .modifier(BangumiTopEdge(hidden: false))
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
    @StateObject private var edgeLink = ScrollEdgeLink()
    @State private var offset = BangumiScrollOffset()
    @State private var scrolled = false

    var body: some View {
        GeometryReader { geo in
            // iPhone Duo 侧边状态栏：画面铺到右边缘，文字和按钮按安全区内缩。
            let trailing = sideBar ? geo.safeAreaInsets.trailing : 0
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
                    .background(BangumiScrollFinder(link: edgeLink))
                }
                .modifier(BangumiScrollReader(offset: offset, start: start, past: $scrolled))
                .modifier(BangumiTopEdge(hidden: !scrolled))
                .ignoresSafeArea(edges: sideBar ? [.top, .trailing] : .top)

                topBar(onHero: model.errorMessage == nil && !scrolled)
            }
            .background(Color(.systemBackground).ignoresSafeArea())
            // 状态栏压在主视觉上时用白字，滚过去之后跟随系统。
            .background(BangumiStatusBar(light: model.errorMessage == nil && !scrolled))
        }
        .background(SafeAreaObserver { sideBar = SafeInsets.hasSideStatusBar })
        // 自绘返回按钮：系统导航栏返回到无导航栏的页面时，按钮会在松手瞬间贴到页面边缘。
        .duoSystemBack($sideBar) { dismiss() }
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
                BangumiEpisodeSheet(episodes: s.episodes, currentBVID: nil) { ep in
                    showsAllEpisodes = false
                    openVideo(ep.asVideo(seasonID: s.seasonID))
                }
            }
        }
    }

    private var shareURL: URL? {
        model.season.flatMap { URL(string: "https://www.bilibili.com/bangumi/play/ss\($0.seasonID)") }
    }

    private func topBar(onHero: Bool) -> some View {
        ZStack(alignment: .top) {
            if #available(iOS 26.0, *) {
                ScrollEdgeElement(link: edgeLink)
                    .frame(height: SafeInsets.top + 60)
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
            } else if scrolled {
                TopScrim(height: SafeInsets.top + 68)
            }
            if !sideBar {
                HStack {
                    Button { dismiss() } label: { barIcon("chevron.backward") }
                        .accessibilityLabel("返回")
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
                playButton(s)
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
                            SkeletonBar(width: 110, height: 24, radius: 9)
                            SkeletonBar(width: 280, height: 32, radius: 8)
                            SkeletonBar(width: 160, height: 13)
                            SkeletonBar(width: 230, height: 52, radius: 26)
                            SkeletonBar(width: 480, height: 13)
                            SkeletonBar(width: 380, height: 13)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, sideBar ? SafeInsets.barTop(height: 44) + 12 : SafeInsets.top + 60)
                    .padding(.bottom, 28)
                } else {
                    VStack(spacing: 14) {
                        Color.clear.frame(height: max(art - 80, 0))
                        SkeletonBar(width: 130, height: 26, radius: 9)
                        SkeletonBar(width: 220, height: 36, radius: 9)
                        SkeletonBar(width: 150, height: 13)
                        SkeletonBar(width: 230, height: 52, radius: 26)
                        VStack(alignment: .leading, spacing: 9) {
                            SkeletonBar(height: 13)
                            SkeletonBar(width: 240, height: 13)
                            SkeletonBar(width: 170, height: 11).padding(.top, 8)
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
                SkeletonBar(width: 90, height: 22, radius: 6).padding(.leading, 16)
                Color.clear.frame(height: 260)
                    .overlay(alignment: .topLeading) {
                        HStack(spacing: 12) {
                            ForEach(0..<4, id: \.self) { _ in SkeletonBar(width: 264, height: 260, radius: 16) }
                        }
                        .fixedSize()
                        .padding(.leading, 16)
                    }
                    .clipped()
            }
            .skeleton()
        }
    }

    // MARK: 分集与系列

    private func episodes(_ s: BangumiSeason, width: CGFloat, trailing: CGFloat) -> some View {
        let card: CGFloat = width >= 600 ? 280 : min(width * 0.68, 290)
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
            content.frame(width: proxy.size.width, height: proxy.size.height + pull).offset(y: -pull)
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


// MARK: - 全部分集

/// 全部分集面板：集数多（几百上千）时按 50 集一段分组，顶部切换区间；网格里点哪集播哪集。
struct BangumiEpisodeSheet: View {
    let episodes: [BangumiEpisode]
    let currentBVID: String?
    var onSelect: (BangumiEpisode) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var group = 0
    @State private var descending = false
    @State private var detent: PresentationDetent = .medium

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
            // Duo 合上：半高时弹层在右侧系统栏下方，不用让位；全高时系统栏叠在弹层上，保留安全区。
            .ignoresSafeArea(.container, edges: SafeInsets.hasSideStatusBar && detent == .medium ? .horizontal : [])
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
        .presentationDetents([.medium, .large], selection: $detent)
        .onAppear {
            if let i = episodes.firstIndex(where: { $0.bvid == currentBVID }) { group = i / groupSize }
        }
    }
}
