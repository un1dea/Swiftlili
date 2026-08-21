import Foundation

@MainActor
final class UserViewModel: ObservableObject {
    @Published private(set) var profile: UserProfile?
    @Published private(set) var videos: [Video] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    let mid: Int64
    init(mid: Int64) { self.mid = mid }

    func load() async {
        isLoading = true; defer { isLoading = false }
        do {
            let profileItems = try await WBISigner.shared.sign(["mid": String(mid)])
            let profileResponse = try await APIClient.shared.send(UserInfoEndpoint(signedItems: profileItems))
            guard profileResponse.code == 0, let profile = profileResponse.data else { throw APIError.server(code: profileResponse.code, message: profileResponse.message) }
            self.profile = profile
            let signed = try await WBISigner.shared.sign(["mid": String(mid), "pn": "1", "ps": "30", "order": "pubdate"])
            let response = try await APIClient.shared.send(UserVideosEndpoint(signedItems: signed))
            guard response.code == 0, let data = response.data else { throw APIError.server(code: response.code, message: response.message) }
            videos = data.list.vlist.map { Video(id: $0.bvid, title: $0.title, creator: profile.name, views: "\(Formatters.count($0.play))播放", published: Formatters.relativeDate($0.created), duration: $0.length, thumbnailURL: URL(string: $0.pic.replacingOccurrences(of: "http://", with: "https://")), ownerID: mid) }
        } catch { errorMessage = error.localizedDescription }
    }
}
