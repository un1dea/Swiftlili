import SwiftUI

/// B 站的账号等级徽章（macOS、iOS 共用）：色块右上角高出一截，白色方块字 `LV0`…`LV6`；硬核会员的 LV6 多一个闪电。
/// 全部矢量画，任意尺寸都清晰。颜色和官方一致，不随主题色和深浅色变。
public struct LevelBadge: View {
    private let level: Int
    private let senior: Bool
    private let height: CGFloat

    public init(level: Int, isSeniorMember: Bool = false, height: CGFloat = 14) {
        self.level = min(max(level, 0), 6)
        self.senior = isSeniorMember && level >= 6
        self.height = height
    }

    /// 画在 36×17.5 的格子里（带闪电时宽 46）。
    private var unit: CGFloat { height / 17.5 }
    private var width: CGFloat { senior ? 46 : 36 }

    public var body: some View {
        ZStack {
            LevelBadgeShape().fill(color)
            LevelGlyphs(level: level)
                .stroke(Color.white, style: StrokeStyle(lineWidth: 2.8 * unit, lineCap: .round, lineJoin: .round))
            if senior { LevelBolt().fill(Color.white) }
        }
        .frame(width: width * unit, height: height)
        .accessibilityElement()
        .accessibilityLabel(senior ? "等级 \(level)，硬核会员" : "等级 \(level)")
    }

    private var color: Color {
        let rgb: UInt32
        switch level {
        case 2: rgb = 0x92DCB2
        case 3: rgb = 0x92CCE8
        case 4: rgb = 0xFCB07E
        case 5: rgb = 0xFC6A0C
        case 6: rgb = 0xFC1800
        default: rgb = 0xC0C0C0
        }
        return Color(red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }
}

/// 底色：主体加右上角高出的一截（从第 22 格起）。
private struct LevelBadgeShape: Shape {
    func path(in rect: CGRect) -> Path {
        let u = rect.height / 17.5
        let corner = CGSize(width: 1.5 * u, height: 1.5 * u)
        var path = Path(roundedRect: CGRect(x: 0, y: 2 * u, width: rect.width, height: rect.height - 2 * u), cornerSize: corner)
        path.addRoundedRect(in: CGRect(x: 22 * u, y: 0, width: rect.width - 22 * u, height: 6 * u), cornerSize: corner)
        return path
    }
}

private struct LevelGlyphs: Shape {
    let level: Int

    func path(in rect: CGRect) -> Path {
        let u = rect.height / 17.5
        var path = Path()
        func line(_ points: [(CGFloat, CGFloat)]) {
            path.addLines(points.map { CGPoint(x: $0.0 * u, y: $0.1 * u) })
        }
        line([(3.6, 5.6), (3.6, 14.1), (8.4, 14.1)])                                    // L
        line([(12, 5.6), (12, 11), (15.6, 14.1), (19.2, 11), (19.2, 5.6)])              // V
        let l: CGFloat = 25.6, r: CGFloat = 32.4, top: CGFloat = 4, mid: CGFloat = 9, bottom: CGFloat = 14.1
        switch level {
        case 1:
            line([(26.6, top), (29.4, top), (29.4, bottom)])
            line([(26.6, bottom), (r, bottom)])
        case 2: line([(l, top), (r, top), (r, mid), (l, mid), (l, bottom), (r, bottom)])
        case 3:
            line([(l, top), (r, top), (r, bottom), (l, bottom)])
            line([(26.8, mid), (r, mid)])
        case 4:
            line([(l, top), (l, 10), (r, 10)])
            line([(r, top), (r, bottom)])
        case 5: line([(r, top), (l, top), (l, mid), (r, mid), (r, bottom), (l, bottom)])
        case 6: line([(r, top), (l, top), (l, bottom), (r, bottom), (r, mid), (l, mid)])
        default: line([(l, top), (r, top), (r, bottom), (l, bottom), (l, top)])
        }
        return path
    }
}

private struct LevelBolt: Shape {
    func path(in rect: CGRect) -> Path {
        let u = rect.height / 17.5
        var path = Path()
        path.addLines([(41.4, 2.8), (36, 10.2), (39.4, 10.2), (37.8, 15.8), (44.4, 7.8), (40.8, 7.8), (43, 2.8)]
            .map { CGPoint(x: $0.0 * u, y: $0.1 * u) })
        path.closeSubpath()
        return path
    }
}
