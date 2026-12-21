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

    /// 页面结构：切换条固定在顶部、永远是同一个视图；下面按标签换内容。
    /// 之前切换条是网格页头的一部分，切标签时整个页头被重建 + 回顶，会蹦；现在切换条根本不参与切换。
    /// 索引 / 排行各自一个网格实例（`.id`），互不共享滚动位置和布局状态。
    var body: some View {
        VStack(spacing: 0) {
            tabPicker
            Group {
                switch model.tab {
                case .index: gridPage(isIndex: true).id(BangumiViewModel.Tab.index)
                case .rank: gridPage(isIndex: false).id(BangumiViewModel.Tab.rank)
                case .discover, .timeline:
                    ScrollView {
                        Group {
                            if model.tab == .discover { BangumiDiscoverTab(model: model) } else { BangumiTimelineTab(model: model) }
                        }
                        .padding(.bottom, VideoGridMetrics.bottomInset)
                        .backToTopButton()
                    }
                }
            }
        }
        .background(AppTheme.background)
        .task(id: model.tab) { await model.loadInitialIfNeeded() }
        .onChange(of: appState.refreshTick) { _ in Task { await model.refresh() } }
    }

    private var tabPicker: some View {
        FullWidthSegmented(
            options: BangumiViewModel.Tab.allCases.map { ($0.title, $0) },
            selection: $model.tab)
            .frame(width: 320, height: 28)
            .padding(.horizontal, BangumiLayout.inset)
            .padding(.top, 6).padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func gridPage(isIndex: Bool) -> some View {
        let cards = isIndex ? model.indexCards : model.rank
        let skeletons = isIndex
            ? (model.isLoadingIndex || (model.hasMoreIndex && !model.indexCards.isEmpty) ? 6 : 0)
            : (model.isLoadingRank && model.rank.isEmpty ? 12 : 0)
        BangumiPosterGrid(
            cards: cards,
            showsRank: !isIndex,
            skeletonCount: skeletons,
            header: AnyView(VStack(alignment: .leading, spacing: 0) {
                if isIndex { BangumiIndexTab(model: model) } else { BangumiRankTab(model: model) }
                Spacer().frame(height: 14)
            }.frame(maxWidth: .infinity, alignment: .leading)),
            onNearEnd: isIndex ? { Task { await model.loadMoreIndex() } } : nil,
            onOpen: { appState.openBangumi($0.seasonID) })
            .overlay(alignment: .center) {
                if cards.isEmpty {
                    if isIndex, !model.isLoadingIndex {
                        if let error = model.indexError {
                            BangumiErrorView(message: error) { Task { await model.loadMoreIndex() } }
                        } else {
                            BangumiEmptyView(symbol: "line.3.horizontal.decrease.circle", text: "没有符合条件的番剧")
                        }
                    } else if !isIndex, let error = model.rankError {
                        BangumiErrorView(message: error) { Task { await model.loadRank() } }
                    }
                }
            }
    }
}

// MARK: - 发现

private struct BangumiDiscoverTab: View {
    @ObservedObject var model: BangumiViewModel
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            if model.rank.isEmpty && model.isLoadingDiscover {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.secondary.opacity(0.1))
                    .frame(height: BangumiHero.height).padding(.horizontal, BangumiLayout.inset)
            } else if !model.rank.isEmpty {
                BangumiHero(cards: Array(model.rank.prefix(5))) { appState.openBangumi($0.seasonID) }
            }
            shelf("热门追番", cards: model.hotShelf, action: ("全部", { model.tab = .index }))
            shelf("本周排行", cards: Array(model.rank.dropFirst(5).prefix(12)), showsRank: true,
                  action: ("完整榜单", { model.tab = .rank }))
            shelf("高分佳作", cards: model.scoreShelf)
            shelf("最近更新", cards: model.recentShelf)
            if let error = model.discoverError, model.hotShelf.isEmpty {
                BangumiErrorView(message: error) { Task { await model.loadDiscover() } }
            }
        }
    }

    @ViewBuilder private func shelf(_ title: String, cards: [BangumiCard], showsRank: Bool = false,
                                    action: (String, () -> Void)? = nil) -> some View {
        if !cards.isEmpty {
            BangumiShelf(title: title, trailing: action.map { (title: $0.0, action: $0.1) }) {
                ForEach(cards) { card in
                    BangumiPosterCard(card: card, showsRank: showsRank) { appState.openBangumi(card.seasonID) }
                        .frame(width: BangumiLayout.posterWidth)
                }
            }
        } else if model.isLoadingDiscover {
            BangumiShelf(title: title) {
                ForEach(0..<8, id: \.self) { _ in BangumiPosterSkeleton().frame(width: BangumiLayout.posterWidth) }
            }
        }
    }
}

/// 大海报轮播：居中的大卡片 + 两侧露出相邻卡片（App Store / Apple TV 的做法），可以
/// - 双指在触控板上左右扫（跟手，松手按距离 / 速度翻页），
/// - 鼠标按住左右拖，
/// - 悬停时两侧出现翻页箭头，
/// - 点下方的指示点跳转。
/// 每 7 秒自动翻页；悬停或正在拖动时暂停。
private struct BangumiHero: View {
    static let height: CGFloat = 288
    let cards: [BangumiCard]
    var onOpen: (BangumiCard) -> Void

    @State private var index = 0
    @State private var drag: CGFloat = 0
    @State private var hovering = false
    @State private var dragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let timer = Timer.publish(every: 7, on: .main, in: .common).autoconnect()
    private static let gap: CGFloat = 12
    private static let peek: CGFloat = 56
    private static let radius: CGFloat = 12

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { geo in
                // 当前卡片的左边和页面其他内容（切换条、货架标题）对齐，右侧露出下一张的一角。
                let cardW = max(geo.size.width - BangumiLayout.inset * 2 - Self.peek, 300)
                let stride = cardW + Self.gap
                ZStack(alignment: .topLeading) {
                    ForEach(cards.indices, id: \.self) { i in
                        page(cards[i])
                            .frame(width: cardW, height: Self.height)
                            .offset(x: BangumiLayout.inset + CGFloat(i - index) * stride + drag)
                            .onTapGesture { i == index ? onOpen(cards[i]) : go(i) }
                    }
                    SwipeCatcher { dx, ended in swipe(dx: dx, ended: ended, stride: stride) }
                        .allowsHitTesting(false)
                }
                .frame(width: geo.size.width, height: Self.height, alignment: .topLeading)
                .clipped()
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 6)
                    .onChanged { v in dragging = true; drag = rubber(v.translation.width, stride: stride) }
                    .onEnded { v in finish(predicted: v.predictedEndTranslation.width, stride: stride) })
                .overlay(alignment: .leading) {
                    arrow("chevron.left", show: hovering && index > 0) { go(index - 1) }.padding(.leading, BangumiLayout.inset + 10)
                }
                .overlay(alignment: .trailing) {
                    arrow("chevron.right", show: hovering && index < cards.count - 1) { go(index + 1) }.padding(.trailing, Self.peek + BangumiLayout.inset + 10)
                }
            }
            .frame(height: Self.height)
            dots
        }
        .onHover { hovering = $0 }
        .onReceive(timer) { _ in
            guard !hovering, !dragging, cards.count > 1 else { return }
            go((index + 1) % cards.count)
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: 单页

    /// 只在底部铺一层短渐变托住文字，画面其余部分原样露出（不再整面压暗）。
    private func page(_ card: BangumiCard) -> some View {
        ZStack(alignment: .bottomLeading) {
            Color(nsColor: .quaternaryLabelColor).overlay { CachedAsyncImage(url: card.horizontalCover ?? card.cover, maximumPixelSize: 1800) }
            LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 4) {
                if !card.badge.isEmpty { BangumiBadge(text: card.badge).padding(.bottom, 4) }
                Text(card.title)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white).lineLimit(1)
                Text([card.subtitle, card.score, card.follow].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.78)).lineLimit(1)
            }
            .shadow(color: .black.opacity(0.3), radius: 4, y: 1)
            .padding(.horizontal, 20).padding(.bottom, 18)
        }
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Self.radius, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .pointerCursor()
    }

    private func arrow(_ symbol: String, show: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                .frame(width: 32, height: 32).background(.black.opacity(0.35), in: Circle())
        }
        .buttonStyle(.plain).pointerCursor()
        .opacity(show ? 1 : 0).allowsHitTesting(show)
        .animation(.easeOut(duration: 0.15), value: show)
    }

    private var dots: some View {
        HStack(spacing: 7) {
            ForEach(cards.indices, id: \.self) { i in
                Button { go(i) } label: {
                    Circle().fill(i == index ? Color.primary.opacity(0.7) : Color.primary.opacity(0.2))
                        .frame(width: 6, height: 6)
                        .frame(height: 16).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("第 \(i + 1) 张")
            }
        }
        .animation(.easeInOut(duration: 0.25), value: index)
    }

    // MARK: 翻页

    /// 到头了再拽就加阻尼。
    private func rubber(_ x: CGFloat, stride: CGFloat) -> CGFloat {
        let blocked = (x > 0 && index == 0) || (x < 0 && index == cards.count - 1)
        return blocked ? x * 0.3 : x
    }

    private func go(_ i: Int) {
        let target = min(max(i, 0), cards.count - 1)
        if reduceMotion { index = target; drag = 0 }
        else { withAnimation(.spring(response: 0.5, dampingFraction: 0.86)) { index = target; drag = 0 } }
    }

    private func finish(predicted: CGFloat, stride: CGFloat) {
        dragging = false
        let moved = drag
        if moved < -stride * 0.18 || predicted < -stride * 0.5 { go(index + 1) }
        else if moved > stride * 0.18 || predicted > stride * 0.5 { go(index - 1) }
        else { go(index) }
    }

    private func swipe(dx: CGFloat, ended: Bool, stride: CGFloat) {
        if ended { if dragging { finish(predicted: drag * 2, stride: stride) }; return }
        dragging = true
        drag = rubber(drag + dx, stride: stride)
    }
}

/// 触控板双指左右扫：只在指针落在这个视图范围内、且这一次手势以横向为主时接管（竖向照常滚动页面）。
private struct SwipeCatcher: NSViewRepresentable {
    var onScroll: (CGFloat, Bool) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) { context.coordinator.onScroll = onScroll }
    func makeCoordinator() -> Coordinator { Coordinator(onScroll) }
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) { coordinator.detach() }

    final class Coordinator {
        var onScroll: (CGFloat, Bool) -> Void
        private var monitor: Any?
        private weak var view: NSView?
        private var horizontal = false
        private var consumingMomentum = false

        init(_ onScroll: @escaping (CGFloat, Bool) -> Void) { self.onScroll = onScroll }

        func attach(to view: NSView) {
            self.view = view
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.handle(event) ?? event
            }
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard event.hasPreciseScrollingDeltas, let view, let window = view.window, event.window === window else { return event }
            if !event.momentumPhase.isEmpty { return consumingMomentum ? nil : event }
            let inside = view.bounds.contains(view.convert(event.locationInWindow, from: nil))
            if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
                horizontal = inside && abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
                consumingMomentum = false
            }
            guard horizontal else { return event }
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                horizontal = false
                consumingMomentum = true
                onScroll(0, true)
            } else {
                onScroll(event.scrollingDeltaX, false)
            }
            return nil
        }
    }
}

// MARK: - 索引

private struct BangumiIndexTab: View {
    @ObservedObject var model: BangumiViewModel
    @EnvironmentObject private var appState: AppState

    /// 页头（筛选条 + 总数）：网格在外面，这里只出头部。
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            filterBar
            if model.indexTotal > 0 {
                Text("共 \(model.indexTotal) 部").font(.system(size: 12)).foregroundStyle(.secondary)
                    .padding(.horizontal, BangumiLayout.inset)
            }
        }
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
                        BangumiFilterChip(title: condition.orders.first { $0.field == model.order }?.name ?? "排序", symbol: "arrow.up.arrow.down", active: true)
                    }
                    .bangumiChipMenu()
                    ForEach(condition.filters.filter { $0.field != "spoken_language_type" && $0.field != "season_version" }) { filter in
                        let selected = model.selectedFilters[filter.field]
                        Menu {
                            ForEach(filter.values, id: \.keyword) { value in
                                Button { model.setFilter(filter.field, keyword: value.keyword) } label: {
                                    if (selected ?? "-1") == value.keyword { Label(value.name, systemImage: "checkmark") } else { Text(value.name) }
                                }
                            }
                        } label: {
                            BangumiFilterChip(title: filter.values.first { $0.keyword == selected }?.name ?? filter.name,
                                              symbol: Self.symbol(for: filter.field), active: selected != nil)
                        }
                        .bangumiChipMenu()
                    }
                    if !model.selectedFilters.isEmpty {
                        Button("清除筛选") { model.clearFilters() }
                            .buttonStyle(.plain).font(.system(size: 12.5)).foregroundStyle(Color.accentColor).pointerCursor()
                    }
                }
            }
            .padding(.horizontal, BangumiLayout.inset)
        }
        .frame(height: 30)
    }

    /// 各筛选项的图标（SF Symbols，随系统字体和外观缩放）。
    private static func symbol(for field: String) -> String {
        switch field {
        case "area": "globe.asia.australia"
        case "style_id": "theatermasks"
        case "season_status": "creditcard"
        case "copyright": "checkmark.seal"
        case "is_finish": "flag.checkered"
        case "year": "calendar"
        case "season_month": "leaf"
        default: "line.3.horizontal.decrease"
        }
    }
}

// MARK: - 排行

private struct BangumiRankTab: View {
    @ObservedObject var model: BangumiViewModel
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Menu {
                ForEach([(3, "三日榜"), (7, "周榜")], id: \.0) { days, title in
                    Button { model.rankDays = days } label: {
                        if model.rankDays == days { Label(title, systemImage: "checkmark") } else { Text(title) }
                    }
                }
            } label: {
                BangumiFilterChip(title: model.rankDays == 3 ? "三日榜" : "周榜", symbol: "trophy", active: true)
            }
            .bangumiChipMenu()
            .padding(.horizontal, BangumiLayout.inset)
        }
    }
}

// MARK: - 时间表

private struct BangumiTimelineTab: View {
    @ObservedObject var model: BangumiViewModel
    @EnvironmentObject private var appState: AppState

    private static let weekdays = ["", "周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    @Namespace private var dayNS
    private var day: BangumiTimelineDay? { model.days.first { $0.id == model.selectedDayID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(model.days) { d in
                        let selected = d.id == model.selectedDayID
                        Button { model.selectedDayID = d.id } label: {
                            VStack(spacing: 1) {
                                Text(d.isToday ? "今天" : Self.weekdays[min(max(d.dayOfWeek, 0), 7)])
                                    .font(.system(size: 12, weight: .semibold))
                                Text(d.date).font(.system(size: 11)).opacity(0.75)
                            }
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .frame(width: 62, height: 44)
                            .background {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.07))
                                    if selected {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor)
                                            .matchedGeometryEffect(id: "day-pill", in: dayNS)
                                    }
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).pointerCursor()
                    }
                }
                .padding(.horizontal, BangumiLayout.inset)
                .animation(.interpolatingSpring(stiffness: 420, damping: 30), value: model.selectedDayID)
            }
            if let day, !day.episodes.isEmpty {
                LazyVStack(spacing: 0) {
                    ForEach(day.episodes) { ep in
                        row(ep)
                        if ep.id != day.episodes.last?.id { Divider().padding(.leading, 130) }
                    }
                }
                .padding(.horizontal, BangumiLayout.inset)
                .frame(maxWidth: 760, alignment: .leading)
            } else if model.isLoadingTimeline {
                ProgressView().frame(maxWidth: .infinity).padding(40)
            } else if let error = model.timelineError {
                BangumiErrorView(message: error) { Task { await model.loadTimeline() } }
            } else {
                BangumiEmptyView(symbol: "calendar", text: "这一天没有更新")
            }
        }
    }

    private func row(_ ep: BangumiTimelineDay.Episode) -> some View {
        Button { appState.openBangumi(ep.seasonID) } label: {
            HStack(spacing: 14) {
                Text(ep.pubTime)
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(ep.published ? Color.secondary : Color.accentColor)
                    .frame(width: 44, alignment: .leading)
                Color.clear.frame(width: 112, height: 63)
                    .overlay { CachedAsyncImage(url: ep.epCover ?? ep.cover, maximumPixelSize: 320) }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(ep.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(ep.pubIndex).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if ep.published {
                    Text("已更新").font(.system(size: 11.5)).foregroundStyle(.tertiary)
                }
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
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
            Button("重试", action: retry).buttonStyle(.bordered)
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
