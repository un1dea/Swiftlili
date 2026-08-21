import SwiftUI

struct UserView: View {
    @StateObject private var model: UserViewModel
    private let columns = [GridItem(.adaptive(minimum: 240, maximum: 360), spacing: Metrics.cardSpacing)]
    init(mid: Int64) { _model = StateObject(wrappedValue: UserViewModel(mid: mid)) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let profile = model.profile {
                    HStack(spacing: 18) {
                        CachedAsyncImage(url: secureURL(profile.face))
                            .frame(width: 80, height: 80)
                            .clipShape(Circle())
                        VStack(alignment: .leading, spacing: 6) {
                            Text(profile.name).font(.title2.weight(.semibold))
                            Text(profile.sign.isEmpty ? "这个人很神秘，什么都没有写" : profile.sign).foregroundStyle(.secondary)
                        }
                    }
                    Divider(); Text("投稿视频").font(.headline)
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 28) { ForEach(model.videos) { VideoCard(video: $0) } }
                if model.isLoading { ProgressView().frame(maxWidth: .infinity).padding() }
                if let error = model.errorMessage { Text(error).foregroundStyle(.red) }
            }.padding(Metrics.pagePadding)
        }.task { await model.load() }
    }

    private func secureURL(_ value: String) -> URL? {
        let normalized = value.hasPrefix("//")
            ? "https:\(value)"
            : value.replacingOccurrences(of: "http://", with: "https://")
        return URL(string: normalized)
    }
}
