import SwiftUI
import SwiftliliKit

/// 头像弹层：上面是只读的账号信息（不是按钮），下面是可点的操作行（带 hover 高亮）。
struct AccountPopoverView: View {
    let user: AuthenticatedUser
    let editProfile: () -> Void
    let logOut: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                CachedAsyncImage.avatar(url: user.avatarURL, pointSize: 44)
                    .frame(width: 44, height: 44)
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(user.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 6) {
                        Text("UID \(String(user.id))")
                            .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                        if user.isVIP {
                            Text(user.vipTitle)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(AppTheme.accent))
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 12)
            .contentShape(Rectangle())
            .onTapGesture(perform: editProfile)

            Divider()

            VStack(spacing: 0) {
                ActionRow(title: "编辑资料…", symbol: "square.and.pencil", action: editProfile)
                ActionRow(title: "退出登录", symbol: "rectangle.portrait.and.arrow.right", action: logOut)
            }
            .padding(6)
        }
        .frame(width: 260)
    }
}

private struct ActionRow: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 16)
                Text(title)
                Spacer(minLength: 0)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8).frame(height: 28)
            .foregroundStyle(hovering ? Color.white : Color.primary)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hovering ? Color.accentColor : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
