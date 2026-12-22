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
    /// 向上滚过的距离：顶部毛玻璃只在滚起来后浮现，停在顶部时让海报的氛围色铺满状态栏。
    @State private var scrolled: CGFloat = 0
    @Environment(\.openVideo) private var openVideo
    /// 逐帧的滚动距离只给氛围色用；用 @State 持有（不订阅），滚动时不重算整个页面。
    @State private var offset = BangumiScrollOffset()

    var body: some View {
        GeometryReader { screen in
        let height = screen.size.height + screen.safeAreaInsets.top + screen.safeAreaInsets.bottom
        ZStack(alignment: .top) {
            // 氛围色垫在滚动视图后面、钉在屏幕顶端：下拉刷新时它不动，顶部不可能露白。
            BangumiAmbience(offset: offset, card: featured.indices.contains(heroIndex) ? featured[heroIndex] : nil)
                .ignoresSafeArea(edges: [.top, .horizontal])

            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    VStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("番剧").font(.largeTitle.weight(.heavy))
                                .padding(.leading, max(16, sidebarInset > 0 ? 12 + sidebarInset : 0))
                                .accessibilityAddTraits(.isHeader)
                            entries
                        }
                        hero(width: screen.size.width, maxHeight: height * 0.56)
                    }
                    .padding(.top, SafeInsets.barTop(height: 44))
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
                .background(GeometryReader { geo in
                    Color.clear.preference(key: BangumiScrollKey.self, value: -geo.frame(in: .named("bangumi")).minY)
                })
            }
            .coordinateSpace(name: "bangumi")
            .onPreferenceChange(BangumiScrollKey.self) { value in
                offset.value = max(value, 0)
                let clamped = min(max(value, 0), 80)
                if clamped != scrolled { scrolled = clamped }
            }
            .refreshable {
                await model.loadDiscover()
                await model.loadTimeline()
            }
            .ignoresSafeArea(edges: .top)

            TopBlurBar(height: SafeInsets.top + 8, solid: 0.7)
                .opacity(scrolled / 80)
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

    /// 排行榜：超大描边名次压在海报左侧（Netflix Top 10 的写法），名次本身就是视觉主体。
    @ViewBuilder private var ranking: some View {
        let top = Array(model.rank.prefix(10))
        if !top.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                header("排行榜 Top 10", more: .rank)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .bottom, spacing: 6) {
                        ForEach(Array(top.enumerated()), id: \.element.id) { i, card in
                            Button { openBangumi(card.seasonID) } label: { rankPoster(card, rank: i + 1) }
                                .buttonStyle(BangumiPressStyle())
                                .accessibilityLabel("第\(i + 1)名，\(card.title)")
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .frame(height: 189)
            }
        } else if isWaiting {
            rowSkeleton("排行榜 Top 10") {
                Color.clear.frame(height: 189).overlay(alignment: .leading) {
                    HStack(spacing: 30) {
                        ForEach(0..<3, id: \.self) { _ in
                            SkeletonBar(width: 126, height: 189, radius: 8).padding(.leading, 50)
                        }
                    }
                    .padding(.leading, 16)
                    .fixedSize()
                }
                .clipped()
            }
        }
    }

    private func rankPoster(_ card: BangumiCard, rank: Int) -> some View {
        HStack(alignment: .bottom, spacing: -8) {
            BangumiRankNumber(rank: rank)
                .fixedSize()
                .padding(.bottom, -22)
            Color.secondary.opacity(0.12).frame(width: 126, height: 189)
                .overlay { CachedImage(url: card.cover) }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.22), radius: 6, x: -3)
        }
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

    var body: some View {
        GeometryReader { geo in
            let top = geo.safeAreaInsets.top + 8
            Group {
                switch route {
                case .index: BangumiIndexPage(model: model, topInset: top)
                case .rank: BangumiRankPage(model: model, topInset: top)
                case .timeline: BangumiTimelinePage(model: model, topInset: top)
                }
            }
            .ignoresSafeArea(edges: .vertical)
        }
        .navigationTitle(route.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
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
}

/// 时间表页的竖向滚动容器：顶部让出导航栏，底部让出标签栏。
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

/// 超大名次数字（UILabel：可用负字距把两位数收紧）。
private struct BangumiRankNumber: UIViewRepresentable {
    let rank: Int

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.isAccessibilityElement = false
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        let base = UIFont.systemFont(ofSize: 124, weight: .black)
        let font = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 124) } ?? base
        label.attributedText = NSAttributedString(string: "\(rank)", attributes: [
            .font: font,
            .kern: -12,
            // 实心：前三名主题粉，其余浅灰；浅色底上只描边会发虚。
            .foregroundColor: rank <= 3 ? (UIColor(named: "AccentColor") ?? .systemPink) : UIColor.systemGray3,
        ])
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
    let open: @Sendable (Int64) -> Void
    let play: (BangumiCard) -> Void
    @State private var drag: CGFloat = 0
    @State private var dragging = false
    @State private var containerWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let timer = Timer.publish(every: 7, on: .main, in: .common).autoconnect()
    private static let side: CGFloat = 32
    private static let gap: CGFloat = 12
    private static let aspect: CGFloat = 1.38

    private var cardWidth: CGFloat {
        let width = containerWidth > 0 ? containerWidth : 390
        return min(max(width - Self.side * 2, 240), 400, max(maxHeight / Self.aspect, 240))
    }

    var body: some View {
        let width = cardWidth, height = width * Self.aspect, stride = width + Self.gap
        VStack(spacing: 12) {
            ZStack {
                ForEach(Array(cards.enumerated()), id: \.element.id) { i, card in
                    page(card)
                        .frame(width: width, height: height)
                        .scaleEffect(i == index || reduceMotion ? 1 : 0.92)
                        .offset(x: CGFloat(i - index) * stride + drag)
                        .onTapGesture { i == index ? open(card.seasonID) : go(i) }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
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
            HStack(spacing: 6) {
                ForEach(cards.indices, id: \.self) { i in
                    Capsule().fill(Color.primary.opacity(i == index ? 0.75 : 0.18))
                        .frame(width: i == index ? 16 : 6, height: 6)
                }
            }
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

    private func page(_ card: BangumiCard) -> some View {
        ZStack(alignment: .bottom) {
            Color.secondary.opacity(0.12)
                .overlay { CachedImage(url: card.cover) }
            LinearGradient(stops: [.init(color: .clear, location: 0.45), .init(color: .black.opacity(0.65), location: 0.72),
                                   .init(color: .black.opacity(0.92), location: 1)], startPoint: .top, endPoint: .bottom)
            VStack(spacing: 8) {
                Text(card.title).font(.title.weight(.heavy)).foregroundStyle(.white)
                    .multilineTextAlignment(.center).lineLimit(2)
                Text([card.score, card.subtitle, card.follow].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                    .font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.75)).lineLimit(1).minimumScaleFactor(0.8)
                HStack(spacing: 10) {
                    Button { play(card) } label: {
                        Label("播放", systemImage: "play.fill").font(.headline).foregroundStyle(.black)
                            .frame(maxWidth: .infinity).frame(height: 44)
                            .background(.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    Button { open(card.seasonID) } label: {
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
        .overlay(alignment: .topLeading) { if !card.badge.isEmpty { BangumiBadge(text: card.badge).padding(12) } }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 18, y: 10)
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
    @Environment(\.openBangumi) private var openBangumi

    var body: some View {
        BangumiCollection(
            cards: model.rank,
            showsRank: true,
            topInset: topInset,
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
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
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
