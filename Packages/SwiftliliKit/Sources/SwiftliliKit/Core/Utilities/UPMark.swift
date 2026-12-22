import CoreGraphics

/// 视频卡片里 UP 主昵称前的「UP」小标：圆角框 + 手绘的 U、P 两笔（不用字体，小尺寸下笔画均匀）。
/// 坐标 y 向下；整条路径用描边绘制（圆头圆角），线宽 `lineWidth`。
public enum UPMark {
    public static let size = CGSize(width: 15, height: 13)
    public static let lineWidth: CGFloat = 1.1

    public static var path: CGPath {
        let p = CGMutablePath()
        p.addRoundedRect(in: CGRect(x: 0.55, y: 0.55, width: 13.9, height: 11.9), cornerWidth: 3.4, cornerHeight: 3.4)
        // U
        p.move(to: CGPoint(x: 3.5, y: 4))
        p.addLine(to: CGPoint(x: 3.5, y: 7.4))
        p.addCurve(to: CGPoint(x: 6.7, y: 7.4), control1: CGPoint(x: 3.5, y: 9.55), control2: CGPoint(x: 6.7, y: 9.55))
        p.addLine(to: CGPoint(x: 6.7, y: 4))
        // P
        p.move(to: CGPoint(x: 8.9, y: 9))
        p.addLine(to: CGPoint(x: 8.9, y: 4))
        p.addLine(to: CGPoint(x: 10.1, y: 4))
        p.addCurve(to: CGPoint(x: 10.1, y: 6.9), control1: CGPoint(x: 12.1, y: 4), control2: CGPoint(x: 12.1, y: 6.9))
        p.addLine(to: CGPoint(x: 8.9, y: 6.9))
        return p
    }
}
