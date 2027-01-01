import Testing
@testable import SwiftliliKit

struct SpecialDanmakuTests {
    private func message(_ id: UInt64, at time: Double, x: Int, y: Int = 10, life: Double = 4, text: String = "字") -> DanmakuMessage {
        DanmakuMessage(id: id, time: time, text: "[\(x),\(y),\"1-0.5\",\(life),\"\(text)\",0,0,\(x),\(y),500,0,1,\"黑体\",1]",
                       color: 0xFFFFFF, mode: 7, pool: 0, weight: 0, attr: 0)
    }

    @Test func coordinatesOutsideTheStageDoNotShrinkThePicture() {
        let hidden = SpecialDanmakuTimeline([message(1, at: 0, x: 300), message(2, at: 1, x: 9999, y: 9999)])
        #expect(hidden.stage == SpecialDanmakuTimeline.defaultStage)
        // 条数少时，每一条都算数。
        #expect(SpecialDanmakuTimeline([message(1, at: 0, x: 300), message(2, at: 1, x: 1200)]).stage.width == 1200)
        // 条数多时，个别几条不算。
        let crowd = (0..<200).map { message(UInt64($0), at: 0, x: 600) } + [message(999, at: 0, x: 1800)]
        #expect(SpecialDanmakuTimeline(crowd).stage.width == SpecialDanmakuTimeline.defaultStage.width)
    }

    @Test func entriesAreSortedAndInvalidOnesDropped() {
        let blank = message(3, at: 2, x: 1, text: "  ")
        let broken = DanmakuMessage(id: 4, time: 0, text: "不是 JSON", color: 0, mode: 7, pool: 0, weight: 0, attr: 0)
        let timeline = SpecialDanmakuTimeline([message(1, at: 5, x: 1, life: 10), message(2, at: 1, x: 1), blank, broken])
        #expect(timeline.entries.map(\.id) == [2, 1])
        #expect(timeline.longest == 10)
        #expect(timeline.firstIndex(after: 1) == 1)
        #expect(timeline.entries[0].spec.alphaTo == 0.5)
    }
}
