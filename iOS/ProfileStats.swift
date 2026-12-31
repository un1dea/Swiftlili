import SwiftUI
import SwiftliliKit

/// 「我的」页头部下面的一行账号数据：关注 / 粉丝 / 动态可点，硬币 / B 币只读（与 Mac 端头像弹层同一套信息）。
struct ProfileStatsRow: View {
    let stat: NavStatPayload?
    let nav: CurrentUserPayload?
    var isLoading = false
    let following: () -> Void
    let fans: () -> Void
    let dynamics: () -> Void
    static let height: CGFloat = 46

    var body: some View {
        HStack(spacing: 0) {
            cell(count(stat?.following), "关注", action: following)
            cell(count(stat?.follower), "粉丝", action: fans)
            cell(count(stat?.dynamicCount), "动态", action: dynamics)
            Divider().frame(height: 22)
            cell(amount(nav?.money), "硬币", action: nil)
            cell(amount(nav?.wallet?.bcoinBalance), "B 币", action: nil)
        }
        .frame(height: Self.height)
    }

    @ViewBuilder private func cell(_ value: String, _ title: String, action: (() -> Void)?) -> some View {
        let label = VStack(spacing: 2) {
            if isLoading, value == "—" { SkeletonLine(.headline, width: 30).skeleton() }
            else { Text(value).font(.headline.monospacedDigit()).foregroundStyle(Color.primary) }
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        if let action { Button(action: action) { label }.buttonStyle(.plain) } else { label }
    }

    private func count(_ value: Int?) -> String {
        value.map { $0 >= 10_000 ? String(format: "%.1f万", Double($0) / 10_000) : String($0) } ?? "—"
    }

    private func amount(_ value: Double?) -> String {
        value.map { $0.formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) } ?? "—"
    }
}

/// 自己的动态。
struct MyDynamicsScreen: View {
    let mid: Int64
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openVideo) private var openVideo
    @Environment(\.openUser) private var openUser
    @Environment(\.openArticle) private var openArticle

    var body: some View {
        // 弹层里没有导航栈，「完成」自己画。
        VStack(spacing: 0) {
            ZStack {
                Text("我的动态").font(.headline)
                Button("完成") { dismiss() }
                    .font(.body.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 16)
            }
            .frame(height: 56)
            DynamicScreen(hostMid: mid, embeddedTop: 8)
                .environment(\.openVideo) { video in
                    nonisolated(unsafe) let video = video
                    Task { @MainActor in await leave(); openVideo(video) }
                }
                .environment(\.openUser) { id in
                    Task { @MainActor in await leave(); openUser(id) }
                }
                .environment(\.openArticle) { ref in
                    Task { @MainActor in await leave(); openArticle(ref) }
                }
                .clipped()
        }
        .background(Color(.systemBackground))
    }

    /// 视频页 / 主页推在外层导航栈里：先收起弹层再跳转。
    private func leave() async {
        dismiss()
        try? await Task.sleep(nanoseconds: 350_000_000)
    }
}
