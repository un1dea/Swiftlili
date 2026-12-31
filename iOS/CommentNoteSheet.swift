import SwiftUI
import SwiftliliKit

/// 要打开的那条视频笔记。
struct CommentNoteRequest: Identifiable {
    let cvid: String
    /// 笔记没有摘要时显示评论原文。
    let fallback: String
    var id: String { cvid }
}

/// 视频笔记弹层：摘要在上，正文里插的图依次排在下面，点一张看大图。
struct CommentNoteSheet: View {
    let request: CommentNoteRequest
    let load: (String) async throws -> CommentNotePayload

    @Environment(\.dismiss) private var dismiss
    @State private var note: CommentNotePayload?
    @State private var errorMessage: String?
    /// 图到了才知道比例，之前按 16:9 占位。
    @State private var aspects: [URL: CGFloat] = [:]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let note { content(note) }
                    else if let errorMessage {
                        VStack(spacing: 10) {
                            Text(errorMessage).font(.callout).foregroundStyle(.secondary)
                            Button("重试") { Task { await fetch() } }.buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity).padding(.top, 40)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            SkeletonLine(.body)
                            SkeletonLine(.body, width: 220)
                            SkeletonBar(height: 190, radius: 8).padding(.top, 8)
                        }
                        .skeleton()
                    }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity)
                .sheetContentMargins()
                .padding(.vertical, 12)
            }
            // 笔记标题多半就是视频名，导航栏固定写「视频笔记」，标题放进正文。
            .navigationTitle("视频笔记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .task { await fetch() }
    }

    @ViewBuilder private func content(_ note: CommentNotePayload) -> some View {
        let text = note.summary.flatMap { $0.isEmpty ? nil : $0 } ?? (request.fallback.isEmpty ? "暂无笔记摘要" : request.fallback)
        if let title = note.title, !title.isEmpty {
            Text(title).font(.title3.weight(.bold))
        }
        Text(text).font(.body).lineSpacing(4).textSelection(.enabled)
        let urls = note.imageURLs.compactMap(Self.url)
        ForEach(Array(urls.enumerated()), id: \.element) { index, url in
            Color.clear
                .aspectRatio(aspects[url] ?? 16 / 9, contentMode: .fit)
                .overlay {
                    CachedImage(url: ImageLightbox.thumbnail(url, width: 1080), showsStatus: true) { image in
                        if image.size.height > 0 { aspects[url] = image.size.width / image.size.height }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .lightboxSource("note-\(request.cvid)", index: index)
                .contentShape(Rectangle())
                .onTapGesture { ImageLightbox.present(urls: urls, index: index, sourceID: "note-\(request.cvid)") }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("查看大图")
        }
    }

    private static func url(_ value: String) -> URL? {
        URL(string: value.hasPrefix("//") ? "https:\(value)" : value.replacingOccurrences(of: "http://", with: "https://"))
    }

    private func fetch() async {
        errorMessage = nil
        do { note = try await load(request.cvid) }
        catch { errorMessage = error.localizedDescription }
    }
}
