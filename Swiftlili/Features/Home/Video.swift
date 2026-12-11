import Foundation

struct Video: Identifiable, Hashable {
    let id: String
    let title: String
    let creator: String
    let views: String
    let published: String
    let duration: String
    let thumbnailURL: URL?
    let ownerID: Int64?
    var bvid: String { id }

    static let samples: [Video] = [
        .init(id: "mock-1", title: "在 macOS 上打造高效而安静的工作环境", creator: "极客湾边", views: "32.6万播放", published: "3小时前", duration: "12:32", thumbnailURL: nil, ownerID: nil)
    ]

    init(_ api: APIVideo) {
        id = api.bvid; title = api.title; creator = api.owner.name
        views = "\(Formatters.count(api.stat.view ?? 0))播放"
        published = Formatters.relativeDate(api.pubdate); duration = Formatters.duration(api.duration)
        thumbnailURL = URL(string: api.pic.replacingOccurrences(of: "http://", with: "https://"))
        ownerID = api.owner.mid
    }

    init(_ api: SearchVideo) {
        id = api.bvid; title = Formatters.plainTitle(api.title); creator = api.author
        views = "\(Formatters.count(api.play ?? 0))播放"; published = Formatters.relativeDate(api.pubdate)
        duration = Formatters.normalizedDuration(api.duration); thumbnailURL = URL(string: api.pic.hasPrefix("//") ? "https:\(api.pic)" : api.pic)
        ownerID = nil
    }

    init(id: String, title: String, creator: String, views: String, published: String, duration: String, thumbnailURL: URL?, ownerID: Int64?) {
        self.id = id; self.title = title; self.creator = creator; self.views = views
        self.published = published; self.duration = duration; self.thumbnailURL = thumbnailURL; self.ownerID = ownerID
    }
}
