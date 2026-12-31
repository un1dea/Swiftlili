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
        // 筛选条件先于列表请求，这段时间也算加载中，不能先闪一下「没有符合条件的番剧」。
        let isLoading = model.isLoadingIndex || (cards.isEmpty && model.condition == nil && model.hasMoreIndex && model.indexError == nil)
        return PinnedHeaderPage {
            BangumiIndexTab(model: model)
        } content: { headerHeight, _, onScrolled in
            BangumiPosterGrid(
                cards: cards,
                skeletonCount: cards.isEmpty ? (isLoading ? 24 : 0) : (isLoading || model.hasMoreIndex ? 6 : 0),
                header: AnyView(Color.clear.frame(height: headerHeight + 14)),
                onNearEnd: { Task { await model.loadMoreIndex() } },
                onOpen: { appState.openBangumi($0.seasonID) },
                onScrolled: onScrolled)
                .overlay(alignment: .center) {
                    if cards.isEmpty, !isLoading {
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

/// 发现页是否已离开顶部。单独成对象：只让页头那一条跟着刷新，
/// 写在页面或全局状态上会在越过临界点的那一帧重算所有海报架，滚动会顿一下。
private final class BangumiPinState: ObservableObject {
    @Published var pinned = false
}

/// 页面一滚动就给工具栏那一条铺上毛玻璃，和其它页面一致。
/// macOS 26 以前一直铺着：工具栏按钮没有自己的玻璃，深色轮播图顶到工具栏下面时看不清。
private struct BangumiDiscoverBar: View {
    @ObservedObject var state: BangumiPinState
    let height: CGFloat

    private var visible: Bool {
        if #available(macOS 26.0, *) { return state.pinned }
        return true
    }

    var body: some View {
        Color.clear.frame(height: height)
            .glassSurface(.bar, in: .rectangle, visible: visible)
            .animation(.easeOut(duration: 0.15), value: state.pinned)
            .allowsHitTesting(false)
    }
}

/// 分区切换：和其它页面同一个自定义分段控件，放在窗口工具栏里（见 `MainWindowController`），四个分区共用一个实例。
struct BangumiTabBar: View {
    @ObservedObject private var model = BangumiViewModel.shared

    var body: some View {
        // macOS 26+ 的工具栏自己给控件铺玻璃，再铺一层会出现双圈；旧系统才用自己的表面。
        // 表面本身就是轨道：分段控件不再垫灰底，否则会把毛玻璃盖成纯灰。
        if #available(macOS 26.0, *) {
            tabs(height: 32)
        } else {
            tabs(height: 28).glassSurface(.control, in: .control(height: 32))
        }
    }

    private func tabs(height: CGFloat) -> some View {
        FullWidthSegmented(options: BangumiViewModel.Tab.allCases.map { ($0.title, $0) }, selection: $model.tab,
                           height: height, showsTrack: false)
            .frame(width: 288)
    }
}

// MARK: - 发现

private struct BangumiDiscoverTab: View {
    @ObservedObject var model: BangumiViewModel
    @EnvironmentObject private var appState: AppState
    /// 是否已离开顶部。用 @State 持有但不订阅。
    @State private var pin = BangumiPinState()
    @State private var swipes = HeroSwipe()

    var body: some View {
        GeometryReader { proxy in
            // 主视觉顶到窗口上沿（工具栏下面），高度随窗口宽度走，但总给下面的货架留出第一行。
            let height = min(max(proxy.size.width * 0.42, 360), max((proxy.size.height + proxy.safeAreaInsets.top) * 0.68, 360), 540)
            if model.hotShelf.isEmpty, model.discoverError == nil {
                BangumiDiscoverSkeleton(heroHeight: height).ignoresSafeArea(.container, edges: .top)
            } else {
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
                    pinOffset: 1,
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
}

/// 通栏主视觉：横版画面铺满，文字和按钮靠左下。
/// 翻页：触控板双指横扫、按住拖动、悬停时的两侧箭头、方向键、右下角指示点；每 8 秒自动翻，指针停在上面时暂停。
private struct BangumiHero: View {
    let cards: [BangumiCard]
    let swipes: HeroSwipe

    @EnvironmentObject private var appState: AppState
    /// 一直累加，对总数取余得到当前是哪一部：首尾相接就是普通的下一张，不用倒着滑回去。
    @State private var position = 0
    @State private var drag: CGFloat = 0
    @State private var hovering = false
    @State private var dragging = false
    @State private var loadingPlay: Int64?
    @State private var lumas: [Int64: ImageLuma] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let timer = Timer.publish(every: 8, on: .main, in: .common).autoconnect()

    private var index: Int { wrapped(position) }
    private func wrapped(_ slot: Int) -> Int { cards.isEmpty ? 0 : ((slot % cards.count) + cards.count) % cards.count }
    /// 画着的几个位置：当前和左右各两张。
    private var slots: [Int] { cards.count > 1 ? Array(position - 2 ... position + 2) : [position] }

    var body: some View {
        // 高度跟托管视图走：顶部回弹时会比 `height` 高，画面随之放大填满。
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let height = max(geo.size.height, 1)
            // 渐变每一页都一样，固定不动，只有画面和文字在滑：macOS 12 上跟着滑的渐变会和图片错开。
            ZStack(alignment: .topLeading) {
                sliding(width: width) { artwork($0, width: width, height: height) }
                scrim
                sliding(width: width) { caption($0, width: width, height: height) }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .onReceive(swipes.events) { swipe(dx: $0.dx, ended: $0.ended, stride: width) }
            .clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 6)
                .onChanged { v in dragging = true; drag = cards.count > 1 ? v.translation.width : 0 }
                .onEnded { v in finish(predicted: v.predictedEndTranslation.width, stride: width) })
            .overlay(alignment: .leading) { arrow("chevron.left", "上一部", show: hovering && cards.count > 1) { go(by: -1) } }
            .overlay(alignment: .trailing) { arrow("chevron.right", "下一部", show: hovering && cards.count > 1) { go(by: 1) } }
            .overlay(alignment: .bottomTrailing) { dots }
            // 箭头不动，跟着当前这一页的图片变。
            .glassImage(cards.indices.contains(index) ? lumas[cards[index].seasonID] : nil, size: CGSize(width: width, height: height))
        }
        .focusable()
        .onMoveCommand { direction in
            if direction == .left { go(by: -1) } else if direction == .right { go(by: 1) }
        }
        .onHover { hovering = $0 }
        .onReceive(timer) { _ in
            guard !hovering, !dragging, !reduceMotion, cards.count > 1 else { return }
            go(by: 1)
        }
    }

    private func sliding<Content: View>(width: CGFloat, @ViewBuilder content: @escaping (BangumiCard) -> Content) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(slots, id: \.self) { slot in
                content(cards[wrapped(slot)])
                    .offset(x: CGFloat(slot - position) * width + drag)
                    .accessibilityHidden(slot != position)
                    .transition(.identity)
            }
        }
    }

    private func artwork(_ card: BangumiCard, width: CGFloat, height: CGFloat) -> some View {
        Color(white: 0.14)
            .frame(width: width, height: height)
            .overlay { CachedAsyncImage(url: card.horizontalCover ?? card.cover, maximumPixelSize: 2200, onLuma: { lumas[card.seasonID] = $0 }) }
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture { appState.openBangumi(card.seasonID) }
            .accessibilityHidden(true)
    }

    private var scrim: some View {
        ZStack {
            LinearGradient(stops: [.init(color: .black.opacity(0.35), location: 0), .init(color: .clear, location: 0.3),
                                   .init(color: .black.opacity(0.75), location: 1)],
                           startPoint: .top, endPoint: .bottom)
            LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .leading, endPoint: .center)
        }
        .allowsHitTesting(false)
    }

    private func caption(_ card: BangumiCard, width: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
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
        .frame(width: width, height: height, alignment: .bottomLeading)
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
                Button { go(to: i) } label: {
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

    private func go(by delta: Int) {
        let target = position + (cards.count > 1 ? delta : 0)
        if reduceMotion { position = target; drag = 0 }
        else { withAnimation(.spring(response: 0.5, dampingFraction: 0.9)) { position = target; drag = 0 } }
    }

    /// 指示点：走近的那一边。
    private func go(to i: Int) {
        var delta = wrapped(i - index)
        if delta > cards.count / 2 { delta -= cards.count }
        go(by: delta)
    }

    private func finish(predicted: CGFloat, stride: CGFloat) {
        dragging = false
        let moved = drag
        if moved < -stride * 0.15 || (moved < 0 && predicted < -stride * 0.4) { go(by: 1) }
        else if moved > stride * 0.15 || (moved > 0 && predicted > stride * 0.4) { go(by: -1) }
        else { go(by: 0) }
    }

    private func swipe(dx: CGFloat, ended: Bool, stride: CGFloat) {
        if ended { if dragging { finish(predicted: drag * 2, stride: stride) }; return }
        dragging = true
        drag = cards.count > 1 ? drag + dx : 0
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
                    } else if model.indexCards.isEmpty, model.indexError == nil {
                        HStack(spacing: 8) {
                            ForEach(0..<7, id: \.self) { _ in SkeletonBar(width: 84, height: 30, radius: ControlCorner.radius(30)) }
                        }
                        .skeletonShimmer()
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
    private static let imageSize = CGSize(width: 60, height: 80)
    @ObservedObject var model: BangumiViewModel
    @EnvironmentObject private var appState: AppState

    var body: some View {
        // 没有要固定的控件，页头留空，只要它的工具栏毛玻璃。
        PinnedHeaderPage(topPadding: 0, bottomPadding: 0) {
            Color.clear.frame(height: 0)
        } content: { headerHeight, topInset, onScrolled in
            if !model.rank.isEmpty {
                BangumiRowGrid(rows: model.rank.enumerated().map { i, card in
                    let rank = card.rank ?? i + 1
                    return BangumiRow(id: "\(card.seasonID)", seasonID: card.seasonID, leading: "\(rank)",
                                      highlightsLeading: rank <= 3, image: card.cover, title: card.title,
                                      subtitle: [card.subtitle, card.follow].filter { !$0.isEmpty }.joined(separator: " · "),
                                      trailing: card.score.isEmpty ? "" : "★ " + card.score.replacingOccurrences(of: "分", with: ""))
                }, imageSize: Self.imageSize, topPadding: headerHeight, onScrolled: onScrolled, onOpen: { appState.openBangumi($0) })
            } else if let error = model.rankError {
                BangumiErrorView(message: error) { Task { await model.loadRank() } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                BangumiRowsSkeleton(imageSize: Self.imageSize, topPadding: topInset + headerHeight)
            }
        }
    }
}

// MARK: - 时间表

private struct BangumiTimelineTab: View {
    private static let imageSize = CGSize(width: 112, height: 63)
    @ObservedObject var model: BangumiViewModel
    @EnvironmentObject private var appState: AppState

    private static let weekdays = ["", "周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    private var day: BangumiTimelineDay? { model.days.first { $0.id == model.selectedDayID } }

    var body: some View {
        PinnedHeaderPage {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    if model.days.isEmpty, model.timelineError == nil {
                        HStack(spacing: 4) {
                            ForEach(0..<13, id: \.self) { _ in SkeletonBar(width: 50, height: 32, radius: 8).frame(width: 58, height: 40) }
                        }
                        .skeletonShimmer()
                    }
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
        } content: { headerHeight, topInset, onScrolled in
            if let day, !day.episodes.isEmpty {
                BangumiRowGrid(rows: day.episodes.enumerated().map { i, ep in
                    BangumiRow(id: "\(day.id)-\(ep.id)-\(i)", seasonID: ep.seasonID, leading: ep.pubTime,
                               highlightsLeading: false, image: ep.epCover ?? ep.cover, title: ep.title,
                               subtitle: ep.pubIndex, trailing: ep.published ? "已更新" : "待更新")
                }, imageSize: Self.imageSize, topPadding: headerHeight, onScrolled: onScrolled, onOpen: { appState.openBangumi($0) })
                .id(day.id)
            } else if let error = model.timelineError, model.days.isEmpty {
                BangumiErrorView(message: error) { Task { await model.loadTimeline() } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.days.isEmpty {
                BangumiRowsSkeleton(imageSize: Self.imageSize, topPadding: topInset + headerHeight)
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
