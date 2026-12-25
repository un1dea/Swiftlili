import SwiftUI
import SwiftliliKit

/// 头像弹层：上面是只读的账号信息（不是按钮），下面是可点的操作行（带 hover 高亮）。
struct AccountPopoverView: View {
    let user: AuthenticatedUser
    let editProfile: () -> Void
    let logOut: () -> Void
    let open: (AppDestination) -> Void

    // 等级、硬币、计数每次打开弹层时现取；取到之前用占位，布局高度不变，弹层不会跳。
    @State private var nav: CurrentUserPayload?
    @State private var stat: NavStatPayload?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 8) {
                CachedAsyncImage.avatar(url: user.avatarURL, pointSize: 64)
                    .frame(width: 64, height: 64)
                    .clipShape(Circle())
                    .overlay(alignment: .bottomTrailing) {
                        if user.isVIP {
                            Text("大")
                                .font(.system(size: 10, weight: .heavy))
                                .foregroundStyle(Color.glassOnHighlight)
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(Color.glassHighlight))
                                .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.5))
                                .offset(x: 2, y: 2)
                                .accessibilityHidden(true)
                        }
                    }
                VStack(spacing: 2) {
                    Text(user.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(user.isVIP ? Color.glassHighlightText : Color.glassPrimary)
                        .lineLimit(1)
                    Text("UID \(String(user.id))")
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(Color.glassSecondary)
                        .textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    if user.isVIP {
                        Text(user.vipTitle)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.glassOnHighlight)
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(Capsule().fill(Color.glassHighlight))
                    }
                    if let level = nav?.levelInfo?.currentLevel {
                        Text("LV\(level)")
                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                            .foregroundStyle(Color.glassOnHighlight)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color(red: 0.95, green: 0.25, blue: 0.2)))
                            .accessibilityLabel("等级 \(level)")
                    }
                }
                .frame(height: 17)
                HStack(spacing: 14) {
                    wallet("硬币", nav?.money)
                    wallet("B 币", nav?.wallet?.bcoinBalance)
                }
                HStack(spacing: 0) {
                    CountButton(value: stat?.following, title: "关注") { open(.following) }
                    CountButton(value: stat?.follower, title: "粉丝") { open(.fans) }
                    CountButton(value: stat?.dynamicCount, title: "动态") { open(.dynamic) }
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 14).padding(.top, 16).padding(.bottom, 12)

            Divider()

            VStack(spacing: 0) {
                ActionRow(title: "编辑资料…", icon: "AccountEdit", action: editProfile)
                ActionRow(title: "退出登录", icon: "AccountLogout", action: logOut)
            }
            .padding(6)
        }
        .frame(width: 260)
        .glassPopover()
        .task {
            async let navResponse = try? APIClient.shared.send(CurrentUserEndpoint())
            async let statResponse = try? APIClient.shared.send(NavStatEndpoint())
            nav = await navResponse?.data
            stat = await statResponse?.data
        }
    }

    private func wallet(_ title: String, _ value: Double?) -> some View {
        HStack(spacing: 4) {
            Text(title).foregroundStyle(Color.glassSecondary)
            Text(value.map { $0.formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) } ?? "—")
                .monospacedDigit()
        }
        .font(.system(size: 11))
    }
}

private struct CountButton: View {
    let value: Int?
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(value.map { $0 >= 10_000 ? String(format: "%.1f万", Double($0) / 10_000) : String($0) } ?? "—")
                    .font(.system(size: 16, weight: .semibold).monospacedDigit())
                Text(title).font(.system(size: 11)).foregroundStyle(Color.glassSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(hovering ? Color.glassHover : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
    }
}

private struct ActionRow: View {
    let title: String
    let icon: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                // 自绘图标：同一网格、同样的外框和线宽，上下两行严格对齐（系统符号各自大小不一）。
                Image(icon).renderingMode(.template).resizable().scaledToFit().frame(width: 18, height: 18)
                Text(title)
                Spacer(minLength: 0)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8).frame(height: 28)
            .foregroundStyle(hovering ? Color.glassOnHighlight : Color.glassPrimary)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hovering ? Color.glassHighlight : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
