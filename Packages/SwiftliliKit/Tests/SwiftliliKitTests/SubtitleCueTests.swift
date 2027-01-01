import XCTest
@testable import SwiftliliKit

final class SubtitleCueTests: XCTestCase {
    private let json = Data(#"{"body":[{"from":5,"to":7,"content":" 后一句 "},{"from":1,"to":3,"content":"a < b & c"},{"from":2,"to":4,"content":"两行\n文字"},{"from":8,"to":8,"content":"没有时长"},{"from":9,"to":10,"content":"  "}]}"#.utf8)

    /// 交给系统的 WebVTT：转义、顺序、去掉空句。
    func testWebVTT() throws {
        let r = try XCTUnwrap(WebVTT.convert(json: json))
        XCTAssertEqual(r.text, "WEBVTT\n\n00:00:05.000 --> 00:00:07.000\n后一句\n\n00:00:01.000 --> 00:00:03.000\na &lt; b &amp; c\n\n00:00:02.000 --> 00:00:04.000\n两行\n文字\n\n")
        XCTAssertEqual(r.lastEnd, 7)
    }

    /// 自己画的那份：没有转义，按时间取，重叠时分行，结束的那一刻就消失。
    func testCues() throws {
        let cues = try XCTUnwrap(WebVTT.convert(json: json)).cues
        XCTAssertEqual(cues.map(\.start), [1, 2, 5])
        XCTAssertEqual(cues.text(at: 0.5), "")
        XCTAssertEqual(cues.text(at: 1), "a < b & c")
        XCTAssertEqual(cues.text(at: 2.5), "a < b & c\n两行\n文字")
        XCTAssertEqual(cues.text(at: 3), "两行\n文字")
        XCTAssertEqual(cues.text(at: 4.5), "")
        XCTAssertEqual(cues.text(at: 7), "")
    }
}
