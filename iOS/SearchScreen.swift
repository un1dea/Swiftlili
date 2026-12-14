import SwiftUI
import SwiftliliKit

@MainActor
final class SearchModel: ObservableObject {
    @Published var videos: [Video] = []
    @Published var isLoading = false
    @Published var message: String?
    @Published var hasSearched = false

    func search(_ keyword: String) async {
        let keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        isLoading = true; message = nil; hasSearched = true
        defer { isLoading = false }
        do {
            let response = try await APIClient.shared.send(SearchEndpoint(keyword: keyword, page: 1))
            guard response.code == 0, let data = response.data else {
                throw APIError.server(code: response.code, message: response.message)
            }
            videos = data.videos.map(Video.init)
        } catch {
            videos = []; message = error.localizedDescription
        }
    }
}

struct SearchScreen: View {
    @StateObject private var model = SearchModel()
    @State private var text = ""

    var body: some View {
        ScrollView {
            if model.isLoading {
                ProgressView().padding(.top, 40)
            } else if let message = model.message {
                Text(message).foregroundStyle(.secondary).padding(.top, 40)
            } else if model.hasSearched, model.videos.isEmpty {
                Text("没有找到相关视频").foregroundStyle(.secondary).padding(.top, 40)
            } else if !model.hasSearched {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 34, weight: .light))
                    Text("搜索视频").font(.headline)
                }
                .foregroundStyle(.secondary).padding(.top, 80)
            } else {
                VideoGridView(videos: model.videos)
            }
        }
        .navigationTitle("搜索")
        .searchable(text: $text, prompt: "搜索视频")
        .onSubmit(of: .search) { Task { await model.search(text) } }
    }
}
