import XCTest
@testable import SwiftliliKit

@MainActor
final class DanmakuLikeableTests: XCTestCase {
    func testServerIDsOfAnyLengthAreLikeable() {
        for id: UInt64 in [3_889_226_300, 245_966_501_314_562, 20_796_040_460_894_212, 1_745_826_282_627_300_352] {
            XCTAssertTrue(DanmakuMarks.isLikeable(id), "\(id)")
        }
    }

    func testLocalIDsAreNotLikeable() {
        XCTAssertFalse(DanmakuMarks.isLikeable(0))
        XCTAssertFalse(DanmakuMarks.isLikeable(DanmakuMarks.localID(1)))
        XCTAssertFalse(DanmakuMarks.isLikeable(DanmakuMarks.localID(1_790_000_000_000_000)))
    }
}
