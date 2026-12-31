import SwiftUI
import AppKit
import SwiftliliKit

/// 「榜单」页。栏目切换在窗口工具栏里（`PopularToolbarTabs`）；
/// 有期数或分区可选的栏目多一条固定页头，列表全部是复用单元格的原生视图。
struct PopularHubView: View {
    @ObservedObject private var model = PopularHubViewModel.shared
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Group {
            switch model.section {
            case .all, .precious, .game:
                content(headerHeight: 0, toolbarHeight: 0, onScrolled: nil)
            case .weekly, .rank, .music:
                PinnedHeaderPage(topPadding: 8, bottomPadding: 8) {
                    header.padding(.horizontal, VideoGridMetrics.horizontalInset)
                } content: { headerHeight, toolbarHeight, onScrolled in
                    content(headerHeight: headerHeight, toolbarHeight: toolbarHeight, onScrolled: onScrolled)
                }
                .id(model.section)
            }
        }
        .background(AppTheme.background)
        .task(id: model.key) { Task { await model.loadIfNeeded() } }
        .onChange(of: appState.refreshTick) { _ in Task { await model.refresh() } }
    }

    // MARK: 页头

    @ViewBuilder private var header: some View {
        switch model.section {
        case .weekly:
            // 一期「杂志」的刊头：本期主题当大标题，下面是期号和日期。
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.weekly?.subject ?? "每周必看").font(.system(size: 22, weight: .bold)).lineLimit(1)
                    Text("\(model.weekly?.name ?? " ") · 每周五 18:00 更新")
                        .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 12)
                Button { step(1) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.pillSelector).disabled(!canStep(1)).help("上一期").accessibilityLabel("上一期")
                Button { pickWeeklyPeriod() } label: { periodLabel("选期") }
                    .buttonStyle(.pillSelector).disabled(model.weeklyPeriods.isEmpty)
                Button { step(-1) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.pillSelector).disabled(!canStep(-1)).help("下一期").accessibilityLabel("下一期")
            }
        case .rank:
            GeometryReader { proxy in
                FullWidthSegmented(options: PopularHubViewModel.RankCategory.all, selection: $model.category,
                                   fitsContent: true, maxWidth: proxy.size.width)
            }
            .frame(height: 32)
        case .music:
            HStack(spacing: 12) {
                FullWidthSegmented(options: MusicChartKind.allCases.map { ($0.title, $0) }, selection: $model.musicKind)
                    .frame(width: 180)
                Button { pickMusicPeriod() } label: { periodLabel(model.music.map(Self.title) ?? "选择期数") }
                    .buttonStyle(.pillSelector).disabled(model.music == nil)
                Spacer(minLength: 0)
            }
        default:
            EmptyView()
        }
    }

    /// 期数列表新的在前：+1 是更早一期。
    private func canStep(_ offset: Int) -> Bool {
        guard let current = model.weekly, let i = model.weeklyPeriods.firstIndex(of: current) else { return false }
        return model.weeklyPeriods.indices.contains(i + offset)
    }

    private func step(_ offset: Int) {
        guard canStep(offset), let current = model.weekly, let i = model.weeklyPeriods.firstIndex(of: current) else { return }
        model.weeklyNumber = model.weeklyPeriods[i + offset].number
    }

    private func periodLabel(_ title: String) -> some View {
        HStack(spacing: 5) {
            Text(title).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).opacity(0.55)
        }
    }

    // MARK: 内容

    private var style: ChartStyle {
        switch model.section {
        case .weekly: .quote
        case .precious: .feature
        case .rank: .podium
        case .music: .music
        case .all, .game: .trend
        }
    }

    @ViewBuilder private func content(headerHeight: CGFloat, toolbarHeight: CGFloat,
                                      onScrolled: ((Bool) -> Void)?) -> some View {
        let feed = model.feed
        let waiting = feed.isLoading || feed.error == nil && feed.hasMore
        if model.section == .all {
            ZStack {
                VideoGrid(videos: feed.videos,
                          onNearEnd: { Task { await model.loadMore() } },
                          restoreKey: "popular-all",
                          isLoadingMore: !feed.videos.isEmpty && feed.hasMore && feed.error == nil)
                    .ignoresSafeArea(.container, edges: .top)
                GridStatus(isEmpty: feed.videos.isEmpty, isLoading: waiting, errorMessage: feed.error,
                           retry: { Task { await model.refresh() } })
            }
        } else if !feed.entries.isEmpty {
            let more = feed.hasMore && feed.error == nil
            ChartList(entries: feed.entries + (more ? (0..<3).map(ChartEntry.placeholder) : []),
                      style: style, poster: model.section == .rank && !model.category.isVideo,
                      pinnedHeader: headerHeight, onScrolled: onScrolled,
                      onNearEnd: { Task { await model.loadMore() } },
                      restoreKey: "popular-\(model.key)")
                .ignoresSafeArea(.container, edges: .top)
                .id(model.key)
        } else if let error = feed.error {
            BangumiErrorView(message: error) { Task { await model.refresh() } }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !waiting {
            BangumiEmptyView(symbol: "tray", text: "这里暂时没有内容")
        } else {
            ChartSkeleton(style: style, poster: model.section == .rank && !model.category.isVideo,
                          topPadding: toolbarHeight + headerHeight)
        }
    }

    // MARK: 期数菜单（几百期，用系统菜单按年份分组）

    private static func title(_ period: MusicPeriod) -> String {
        "\(date(period).formatted("M月d日")) 第\(period.number)期"
    }
    private static func date(_ period: MusicPeriod) -> Date { Date(timeIntervalSince1970: TimeInterval(period.publishTime)) }

    private func pickWeeklyPeriod() {
        // 期数名以年份开头："2026第405期 12.18 - 12.24"。
        PeriodMenu.show(model.weeklyPeriods.map { (String($0.name.prefix(4)), $0.name, $0.number) },
                        selected: model.weekly?.number) { model.weeklyNumber = $0 }
    }

    private func pickMusicPeriod() {
        let periods = model.musicPeriods[model.musicKind] ?? []
        let kind = model.musicKind
        PeriodMenu.show(periods.map { (Self.date($0).formatted("yyyy"), Self.title($0), $0.id) },
                        selected: model.music?.id) { model.musicPeriodID[kind] = $0 }
    }
}

private extension Date {
    func formatted(_ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = pattern
        return formatter.string(from: self)
    }
}

/// 弹在鼠标处的系统菜单，每个年份一个子菜单。
@MainActor
private final class PeriodMenu: NSObject {
    private var choose: (Int) -> Void = { _ in }

    static func show(_ items: [(year: String, title: String, id: Int)], selected: Int?, choose: @escaping (Int) -> Void) {
        let target = PeriodMenu()
        target.choose = choose
        let menu = NSMenu()
        var years: [String: NSMenu] = [:]
        for item in items {
            let submenu = years[item.year] ?? {
                let parent = NSMenuItem(title: "\(item.year) 年", action: nil, keyEquivalent: "")
                parent.submenu = NSMenu()
                menu.addItem(parent)
                years[item.year] = parent.submenu
                return parent.submenu!
            }()
            let entry = NSMenuItem(title: item.title, action: #selector(picked(_:)), keyEquivalent: "")
            entry.target = target
            entry.tag = item.id
            entry.state = item.id == selected ? .on : .off
            submenu.addItem(entry)
        }
        // `popUp` 到菜单收起才返回，`target` 在这期间一直活着。
        withExtendedLifetime(target) { _ = menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) }
    }

    @objc private func picked(_ sender: NSMenuItem) { choose(sender.tag) }
}
