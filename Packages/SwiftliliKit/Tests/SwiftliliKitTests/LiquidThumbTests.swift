import CoreGraphics
import Testing
@testable import SwiftliliKit

@Suite struct LiquidThumbTests {
    private func rect(_ x: CGFloat) -> CGRect { CGRect(x: x, y: 2, width: 80, height: 28) }

    @Test func lagsThenOvershootsWhenThePointerStops() {
        var thumb = LiquidThumb(at: rect(0))
        for i in 1...30 { thumb.advance(to: rect(CGFloat(i) * 5), held: true, by: 1 / 120) }
        #expect(thumb.midX < 185)
        var furthest: CGFloat = 0
        for _ in 0..<120 {
            thumb.advance(to: rect(150), held: true, by: 1 / 120)
            furthest = max(furthest, thumb.midX)
        }
        #expect(furthest > 191 && furthest < 215)
        #expect(abs(thumb.midX - 190) < 0.5)
    }

    @Test func flightSettlesSmoothly() {
        let path = LiquidThumb(at: rect(0)).flight(to: rect(240))
        #expect(path.count < 130)
        #expect(path.last?.midX == 280)
        for (a, b) in zip(path, path.dropFirst()) { #expect(abs(a.midX - b.midX) < 25) }
        let shapes = path.map { $0.shape(rest: rect(240), track: 0...320, rise: 4) }
        #expect(shapes.allSatisfy { $0.minX > -14 && $0.maxX < 334 && $0.height > 18 })
        #expect(shapes.last == rect(240))
        let inside = path.map { $0.shape(rest: rect(240), track: 0...320, rise: 2, give: 0) }
        #expect(inside.allSatisfy { $0.minX >= -2.01 && $0.maxX <= 322.01 })
    }
}
