import XCTest
@testable import SwiftliliKit

final class CommentNoteTests: XCTestCase {
    /// 笔记的图片只在 `content` 里，接口没有单独的图片列表。
    func testImagesComeFromContent() throws {
        let content = #"[{"insert":"开头\n"},{"insert":{"imageUpload":{"url":"//i0.hdslb.com/bfs/note/a.png","width":345}}},{"insert":{"tag":{"cid":1}}},{"attributes":{"bold":true},"insert":"结尾"},{"insert":{"imageUpload":{"url":"//i0.hdslb.com/bfs/note/b.png"}}}]"#
        let data = try JSONSerialization.data(withJSONObject: ["title": "笔记", "summary": "摘要", "content": content])
        let note = try JSONDecoder().decode(CommentNotePayload.self, from: data)
        XCTAssertEqual(note.imageURLs, ["//i0.hdslb.com/bfs/note/a.png", "//i0.hdslb.com/bfs/note/b.png"])
    }
}
