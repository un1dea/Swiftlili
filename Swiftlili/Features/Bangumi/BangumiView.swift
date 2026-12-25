import AppKit
import SwiftUI
import SwiftliliKit

/// 番剧首页：发现 / 索引 / 排行 / 时间表。
///
/// 向 Apple TV 的信息架构靠拢——发现页是一张大海报轮播 + 若干横向货架，
/// 内容为主，控件退到边缘；但整体仍用本 App 的版式（圆角卡片、系统强调色、同一条边距）。
struct BangumiView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = BangumiViewModel.shared

    /// 页面结构：切换条在窗口工具栏里、永远是同一个视图；这里按标签换内容。
    /// 索引 / 排行各自一个网格实例（`.id`），互不共享滚动位置和布局状态。
    var body: some View {
        Group {
            switch model.tab {
            case .discover: BangumiDiscoverTab(model: model)
            case .index: indexPage
            case .rank: BangumiRankTab(model: model)
            case .timeline: BangumiTimelineTab(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(AppTheme.background)
        .task(id: model.tab) { await model.loadInitialIfNeeded() }
        .onChange(of: appState.refreshTick) { _ in Task { await model.refresh() } }
    }

    private var indexPage: some View {
        let cards = model.indexCards
        return BangumiPinnedPage {
            BangumiIndexTab(model: model)
        } content: { headerHeight, onScrolled in
            BangumiPosterGrid(
                cards: cards,
                skeletonCount: model.isLoadingIndex || (model.hasMoreIndex && !cards.isEmpty) ? 6 : 0,
                header: AnyView(Color.clear.frame(height: headerHeight + 14)),
                onNearEnd: { Task { await model.loadMoreIndex() } },
                onOpen: { appState.openBangumi($0.seasonID) },
                onScrolled: onScrolled)
                .overlay(alignment: .center) {
                    if cards.isEmpty, !model.isLoadingIndex {
                        if let error = model.indexError {
                            BangumiErrorView(message: error) { Task { await model.loadMoreIndex() } }
                        } else {
                            BangumiEmptyView(symbol: "line.3.horizontal.decrease.circle", text: "没有符合条件的番剧")
                        }
                    }
                }
        }
    }
}

/// 固定页头 + 从它下面滚过的内容：页头连同工具栏一起铺毛玻璃。
/// 内容顶到窗口上沿（工具栏高度由滚动视图自己内缩），只需再让出页头的高度。
private struct BangumiPinnedPage<Header: View, Content: View>: View {
    @ViewBuilder var header: () -> Header
    @ViewBuilder var content: (CGFloat, @escaping (Bool) -> Void) -> Content
    @State private var headerHeight: CGFloat = 0
    /// 没滚动时页头就是页面本身，内容滚到下面了才铺毛玻璃。
    @State private var scrolled = false

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .top) {
                content(headerHeight) { value in
                    if value != scrolled { scrolled = value }
                }
                header()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6).padding(.bottom, 10)
                .background(GeometryReader { geo in
                    Color.clear.preference(key: BangumiHeaderHeightKey.self, value: geo.size.height)
                })
                .padding(.top, proxy.safeAreaInsets.top)
                .glassSurface(.bar, in: .rectangle, visible: scrolled)
                .animation(.easeOut(duration: 0.15), value: scrolled)
            }
            .onPreferenceChange(BangumiHeaderHeightKey.self) { headerHeight = $0 }
            .ignoresSafeArea(.container, edges: .top)
        }
    }
}

private struct BangumiHeaderHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// 首页页头是否已固定。单独成对象：只让页头那一条跟着刷新，
/// 写在页面或全局状态上会在越过临界点的那一帧重算所有海报架，滚动会顿一下。
private final class BangumiPinState: ObservableObject {
    @Published var pinned = false
}

/// 主视觉滚出去之后，给工具栏那一条铺上毛玻璃。
private struct BangumiDiscoverBar: View {
    @ObservedObject var state: BangumiPinState
    let height: CGFloat

    var body: some View {
        Color.clear.frame(height: height)
            .glassSurface(.bar, in: .rectangle, visible: state.pinned)
            .animation(.easeOut(duration: 0.15), value: state.pinned)
            .allowsHitTesting(false)
    }
}

/// 分区切换：和其它页面同一个自定义分段控件，放在窗口工具栏里（见 `MainWindowController`），四个分区共用一个实例。
struct BangumiTabBar: View {
    @ObservedObject private var model = BangumiViewModel.shared

    var body: some View {
        // macOS 26+ 的工具栏自己给控件铺玻璃，再铺一层会出现双圈；旧系统才用自己的表面。
        if #available(macOS 26.0, *) {
            tabs(height: 32, showsTrack: false)
        } else {
            tabs(height: 28, showsTrack: true).glassSurface(.control, in: .capsule)
        }
    }

    private func tabs(height: CGFloat, showsTrack: Bool) -> some View {
        FullWidthSegmented(options: BangumiViewModel.Tab.allCases.map { ($0.title, $0) }, selection: $model.tab,
                           height: height, showsTrack: showsTrack)
            .frame(width: 288)
    }
}

// MARK: - 发现

private struct BangumiDiscoverTab: View {
    @ObservedObject var model: BangumiViewModel
    @EnvironmentObject private var appState: AppState
    /// 主视觉是否已滚出去。用 @State 持有但不订阅。
    @State private var pin = BangumiPinState()
    @State private var swipes = HeroSwipe()

    var body: some View {
        GeometryReader { proxy in
            // 主视觉顶到窗口上沿（工具栏下面），高度随窗口宽度走，但总给下面的货架留出第一行。
            let height = min(max(proxy.size.width * 0.42, 360), max((proxy.size.height + proxy.safeAreaInsets.top) * 0.68, 360), 540)
            let top = proxy.safeAreaInsets.top
            BangumiDiscoverList(
                hero: model.rank.isEmpty
                    ? AnyView(Rectangle().fill(Color.secondary.opacity(0.1)))
                    : AnyView(BangumiHero(cards: Array(model.rank.prefix(5)), swipes: swipes)),
                heroHeight: height,
                swipes: swipes,
                shelves: [
                    BangumiShelfData(title: "热门追番", cards: model.hotShelf, trailing: ("全部", { model.tab = .index })),
                    BangumiShelfData(title: "本周排行", cards: Array(model.rank.dropFirst(5).prefix(12)), showsRank: true,
                                     trailing: ("完整榜单", { model.tab = .rank })),
                    BangumiShelfData(title: "高分佳作", cards: model.scoreShelf),
                    BangumiShelfData(title: "最近更新", cards: model.recentShelf),
                ],
                pinOffset: height - top,
                onPinned: { pin.pinned = $0 },
                onOpen: { appState.openBangumi($0.seasonID) })
                .overlay(alignment: .bottom) {
                    if let error = model.discoverError, model.hotShelf.isEmpty {
                        BangumiErrorView(message: error) { Task { await model.loadDiscover() } }
                    }
                }
            .overlay(alignment: .top) {
                BangumiDiscoverBar(state: pin, height: proxy.safeAreaInsets.top)
            }
            .ignoresSafeArea(.container, edges: .top)
        }
    }
}

/// 通栏主视觉：横版画面铺满，文字和按钮靠左下。
/// 翻页：触控板双指横扫、按住拖动、悬停时的两侧箭头、方向键、右下角指示点；每 8 秒自动翻，指针停在上面时暂停。
private struct BangumiHero: View {
    let cards: [BangumiCard]
    let swipes: HeroSwipe

    @EnvironmentObject private var appState: AppState
    @State private var index = 0
    @State private var drag: CGFloat = 0
    @State private var hovering = false
    @State private var dragging = false
    @State private var loadingPlay: Int64?
    @State private var lumas: [Int64: ImageLuma] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let timer = Timer.publish(every: 8, on: .main, in: .common).autoconnect()

    var body: some View {
        // 高度跟托管视图走：顶部回弹时会比 `height` 高，画面随之放大填满。
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let height = max(geo.size.height, 1)
            ZStack(alignment: .topLeading) {
                ForEach(cards.indices, id: \.self) { i in
                    page(cards[i], width: width, height: height)
                        .offset(x: CGFloat(i - index) * width + drag)
                        .accessibilityHidden(i != index)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .onReceive(swipes.events) { swipe(dx: $0.dx, ended: $0.ended, stride: width) }
            .clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 6)
                .onChanged { v in dragging = true; drag = rubber(v.translation.width) }
                .onEnded { v in finish(predicted: v.predictedEndTranslation.width, stride: width) })
            .overlay(alignment: .leading) { arrow("chevron.left", "上一部", show: hovering && index > 0) { go(index - 1) } }
            .overlay(alignment: .trailing) { arrow("chevron.right", "下一部", show: hovering && index < cards.count - 1) { go(index + 1) } }
            .overlay(alignment: .bottomTrailing) { dots }
            // 箭头不动，跟着当前这一页的图片变。
            .glassImage(cards.indices.contains(index) ? lumas[cards[index].seasonID] : nil, size: CGSize(width: width, height: height))
        }
        .focusable()
        .onMoveCommand { direction in
            if direction == .left { go(index - 1) } else if direction == .right { go(index + 1) }
        }
        .onHover { hovering = $0 }
        .onReceive(timer) { _ in
            guard !hovering, !dragging, !reduceMotion, cards.count > 1 else { return }
            go((index + 1) % cards.count)
        }
    }

    private func page(_ card: BangumiCard, width: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            Color(white: 0.14)
                .frame(width: width, height: height)
                .overlay { CachedAsyncImage(url: card.horizontalCover ?? card.cover, maximumPixelSize: 2200, onLuma: { lumas[card.seasonID] = $0 }) }
                .clipped()
                .overlay(LinearGradient(stops: [.init(color: .black.opacity(0.35), location: 0), .init(color: .clear, location: 0.3),
                                                .init(color: .black.opacity(0.75), location: 1)],
                                        startPoint: .top, endPoint: .bottom))
                .overlay(LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .leading, endPoint: .center))
                .contentShape(Rectangle())
                .onTapGesture { appState.openBangumi(card.seasonID) }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                Text(card.title)
                    .font(.system(size: 34, weight: .heavy))
                    .lineLimit(2)
                    .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                Text([card.badge, card.subtitle, card.score.isEmpty ? "" : "★ " + card.score.replacingOccurrences(of: "分", with: ""), card.follow]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 13, weight: .medium))
                    .opacity(0.8).lineLimit(1)
                    .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                HStack(spacing: 10) {
                    Button { play(card) } label: {
                        HStack(spacing: 7) {
                            if loadingPlay == card.seasonID { ProgressView().controlSize(.small) } else { Image(systemName: "play.fill") }
                            Text("播放")
                        }
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.black)
                        .frame(width: 116, height: 34)
                        .background(.white, in: Capsule())
                        .contentShape(Capsule())
                    }
                    Button { appState.openBangumi(card.seasonID) } label: {
                        Text("详情")
                            .font(.system(size: 13.5, weight: .semibold))
                            .frame(width: 76, height: 34)
                            .glassSurface(.control, in: .capsule, interactive: true)
                            .imageGlass()
                            .contentShape(Capsule())
                    }
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: min(560, width - 48), alignment: .leading)
            .padding(.leading, BangumiLayout.inset)
            .padding(.bottom, 28)
        }
        .glassImage(lumas[card.seasonID], size: CGSize(width: width, height: height))
    }

    private func arrow(_ symbol: String, _ label: String, show: Bool, action: @escaping () -> Void) -> some View {
        BangumiArrowButton(symbol: symbol, label: label, action: action)
            .imageGlass()
            .padding(.horizontal, 12)
            .opacity(show ? 1 : 0).allowsHitTesting(show)
            .animation(.easeOut(duration: 0.15), value: show)
    }

    private var dots: some View {
        HStack(spacing: 8) {
            ForEach(cards.indices, id: \.self) { i in
                Button { go(i) } label: {
                    Circle().fill(Color.white.opacity(i == index ? 0.95 : 0.35))
                        .frame(width: 7, height: 7)
                        .frame(width: 10, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("第 \(i + 1) 部，共 \(cards.count) 部")
            }
        }
        .padding(.trailing, BangumiLayout.inset).padding(.bottom, 22)
    }

    private func play(_ card: BangumiCard) {
        guard loadingPlay == nil else { return }
        loadingPlay = card.seasonID
        Task { @MainActor in
            defer { loadingPlay = nil }
            let response = try? await APIClient.shared.send(BangumiSeasonEndpoint(seasonID: card.seasonID))
            guard let season = response?.result, let ep = season.episodes.first else {
                appState.openBangumi(card.seasonID)
                return
            }
            appState.rememberBangumiEpisodes(season.episodes.map(\.bvid), seasonID: season.seasonID)
            appState.openVideo(ep.bvid, cid: ep.cid, seasonID: season.seasonID, aspect: ep.aspect)
        }
    }

    // MARK: 翻页

    /// 到头了再拽就加阻尼。
    private func rubber(_ x: CGFloat) -> CGFloat {
        let blocked = (x > 0 && index == 0) || (x < 0 && index == cards.count - 1)
        // 通栏画面到头时不让开缝。
        return blocked ? 0 : x
    }

    private func go(_ i: Int) {
        let target = min(max(i, 0), cards.count - 1)
        if reduceMotion { index = target; drag = 0 }
        else { withAnimation(.spring(response: 0.5, dampingFraction: 0.9)) { index = target; drag = 0 } }
    }

    private func finish(predicted: CGFloat, stride: CGFloat) {
        dragging = false
        let moved = drag
        if moved < -stride * 0.15 || (moved < 0 && predicted < -stride * 0.4) { go(index + 1) }
        else if moved > stride * 0.15 || (moved > 0 && predicted > stride * 0.4) { go(index - 1) }
        else { go(index) }
    }

    private func swipe(dx: CGFloat, ended: Bool, stride: CGFloat) {
        if ended { if dragging { finish(predicted: drag * 2, stride: stride) }; return }
        dragging = true
        drag = rubber(drag + dx)
    }
}

// MARK: - 索引

private struct BangumiIndexTab: View {
    @ObservedObject var model: BangumiViewModel
    @EnvironmentObject private var appState: AppState

    /// 页头：一排筛选胶囊，右侧是总数。
    var body: some View {
        HStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if let condition = model.condition {
                        FilterMenu(name: "排序", options: condition.orders.map { ($0.name, $0.field) },
                                   selection: $model.order, symbol: "arrow.up.arrow.down")
                        ForEach(condition.filters.filter { $0.field != "spoken_language_type" && $0.field != "season_version" }) { filter in
                            FilterMenu(name: filter.name, options: filter.values.map { ($0.name, $0.keyword) },
                                       selection: Binding(
                                        get: { model.selectedFilters[filter.field] ?? "-1" },
                                        set: { model.setFilter(filter.field, keyword: $0) }),
                                       defaultValue: "-1")
                        }
                        if !model.selectedFilters.isEmpty {
                            Button { model.clearFilters() } label: {
                                Text("清除").font(.system(size: 13, weight: .medium)).foregroundStyle(Color.glassSecondary)
                                    .padding(.horizontal, 8).frame(height: 30).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).pointerCursor()
                            .accessibilityLabel("清除筛选")
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            if model.indexTotal > 0 {
                Text("共 \(model.indexTotal) 部").font(.system(size: 12)).foregroundStyle(.secondary).fixedSize()
            }
        }
        .padding(.horizontal, BangumiLayout.inset)
    }
}

// MARK: - 排行

private struct BangumiRankTab: View {
    @ObservedObject var model: BangumiViewModel
    @EnvironmentObject private var appState: AppState

    var body: some View {
        BangumiPinnedPage {
            FullWidthSegmented(options: [("三日榜", 3), ("周榜", 7)], selection: $model.rankDays)
                .frame(width: 140)
                .padding(.horizontal, BangumiLayout.inset)
        } content: { headerHeight, onScrolled in
            if !model.rank.isEmpty {
                BangumiRowGrid(rows: model.rank.enumerated().map { i, card in
                    let rank = card.rank ?? i + 1
                    return BangumiRow(id: "\(card.seasonID)", seasonID: card.seasonID, leading: "\(rank)",
                                      highlightsLeading: rank <= 3, image: card.cover, title: card.title,
                                      subtitle: [card.subtitle, card.follow].filter { !$0.isEmpty }.joined(separator: " · "),
                                      trailing: card.score.isEmpty ? "" : "★ " + card.score.replacingOccurrences(of: "分", with: ""))
                }, imageSize: CGSize(width: 60, height: 80), topPadding: headerHeight, onScrolled: onScrolled, onOpen: { appState.openBangumi($0) })
            } else if let error = model.rankError {
                BangumiErrorView(message: error) { Task { await model.loadRank() } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

// MARK: - 时间表

private struct BangumiTimelineTab: View {
    @ObservedObject var model: BangumiViewModel
    @EnvironmentObject private var appState: AppState

    private static let weekdays = ["", "周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    private var day: BangumiTimelineDay? { model.days.first { $0.id == model.selectedDayID } }

    var body: some View {
        BangumiPinnedPage {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(model.days) { d in
                        let selected = d.id == model.selectedDayID
                        Button { model.selectedDayID = d.id } label: {
                            VStack(spacing: 2) {
                                Text(d.isToday ? "今天" : Self.weekdays[min(max(d.dayOfWeek, 0), 7)])
                                    .font(.system(size: 12, weight: .semibold))
                                Text(d.date).font(.system(size: 11).monospacedDigit()).opacity(0.7)
                            }
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .frame(width: 58, height: 40)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selected ? Color.accentColor : Color.clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, BangumiLayout.inset)
            }
        } content: { headerHeight, onScrolled in
            if let day, !day.episodes.isEmpty {
                BangumiRowGrid(rows: day.episodes.enumerated().map { i, ep in
                    BangumiRow(id: "\(day.id)-\(ep.id)-\(i)", seasonID: ep.seasonID, leading: ep.pubTime,
                               highlightsLeading: false, image: ep.epCover ?? ep.cover, title: ep.title,
                               subtitle: ep.pubIndex, trailing: ep.published ? "已更新" : "待更新")
                }, imageSize: CGSize(width: 112, height: 63), topPadding: headerHeight, onScrolled: onScrolled, onOpen: { appState.openBangumi($0) })
                .id(day.id)
            } else if model.isLoadingTimeline {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.timelineError {
                BangumiErrorView(message: error) { Task { await model.loadTimeline() } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                BangumiEmptyView(symbol: "calendar", text: "这一天没有更新")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

// MARK: - 状态

struct BangumiErrorView: View {
    let message: String
    var retry: () -> Void
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 26, weight: .light)).foregroundStyle(.secondary)
            Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("重试", action: retry).buttonStyle(.pill)
        }
        .frame(maxWidth: .infinity).padding(40)
    }
}

struct BangumiEmptyView: View {
    let symbol: String
    let text: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 30, weight: .light)).foregroundStyle(.tertiary)
            Text(text).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).padding(50)
    }
}
