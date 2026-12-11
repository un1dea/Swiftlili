import SwiftUI

struct FollowingsView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var model: FollowingsViewModel
    private let columns = [GridItem(.adaptive(minimum: 260, maximum: 380), spacing: 16)]

    init(mid: Int64) { _model = StateObject(wrappedValue: FollowingsViewModel(mid: mid)) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .firstTextBaseline) {
                    Text("我的关注").font(.system(size: 24, weight: .semibold))
                    if model.total > 0 { Text("\(model.total)").foregroundStyle(.secondary) }
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                    ForEach(model.users) { user in
                        Button { appState.openUser(user.mid) } label: {
                            HStack(spacing: 14) {
                                CachedAsyncImage(url: secureURL(user.face))
                                    .frame(width: 58, height: 58).clipShape(Circle())
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(user.uname).font(.headline).foregroundStyle(AppTheme.primaryText)
                                    Text(user.sign.isEmpty ? "这个人很神秘，什么都没有写" : user.sign)
                                        .font(.caption).foregroundStyle(AppTheme.secondaryText)
                                        .lineLimit(2).multilineTextAlignment(.leading)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                            }
                            .padding(14).frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
                            .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(AppTheme.separator))
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            guard user.id == model.users.last?.id else { return }
                            Task { await model.loadMoreIfNeeded(current: user) }
                        }
                    }
                }
                if model.isLoading { ProgressView().frame(maxWidth: .infinity).padding() }
                if let error = model.errorMessage {
                    Button("加载失败：\(error)；点击重试") { Task { await model.loadMoreIfNeeded() } }
                        .buttonStyle(.plain).foregroundStyle(.red)
                }
            }
            .padding(Metrics.pagePadding)
        }
        .task { await model.loadMoreIfNeeded() }
    }

    private func secureURL(_ value: String) -> URL? {
        URL(string: value.replacingOccurrences(of: "http://", with: "https://"))
    }
}
