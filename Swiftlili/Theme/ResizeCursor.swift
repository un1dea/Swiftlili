import AppKit

/// 自己画的双向调整指针：黑色箭头、白色描边、淡投影。各系统版本、各个方向都用这一套，要改样子只改 `arrow`。
@MainActor
enum ResizeCursor {
    /// 左右。
    static let horizontal = make(angle: 0)
    /// 上下。
    static let vertical = make(angle: 90)
    /// 左上到右下。
    static let diagonal = make(angle: -45)

    private static let side: CGFloat = 24

    /// 横放的双向箭头，中心在原点。
    private static var arrow: NSBezierPath {
        let tip: CGFloat = 8.5, head: CGFloat = 4.6, wing: CGFloat = 4.1, shaft: CGFloat = 1.1
        let path = NSBezierPath()
        path.move(to: NSPoint(x: -tip, y: 0))
        for (x, y) in [(-tip + head, wing), (-tip + head, shaft), (tip - head, shaft), (tip - head, wing), (tip, 0),
                       (tip - head, -wing), (tip - head, -shaft), (-tip + head, -shaft), (-tip + head, -wing)] {
            path.line(to: NSPoint(x: x, y: y))
        }
        path.close()
        path.lineJoinStyle = .round
        return path
    }

    private static func make(angle: CGFloat) -> NSCursor {
        let image = NSImage(size: NSSize(width: side, height: side))
        // 普通屏、Retina、系统里调大指针各用一档，都是从路径直接画的。
        for scale in [1, 2, 4, 8] as [CGFloat] {
            let pixels = Int(side * scale)
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { continue }
            rep.size = image.size
            guard let context = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            let path = arrow
            path.transform(using: AffineTransform(rotationByDegrees: angle))
            path.transform(using: AffineTransform(translationByX: side / 2, byY: side / 2))
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.35)
            shadow.shadowOffset = NSSize(width: 0, height: -0.8)
            shadow.shadowBlurRadius = 1.5
            shadow.set()
            NSColor.white.setStroke()
            path.lineWidth = 2.6
            path.stroke()
            NSGraphicsContext.restoreGraphicsState()
            NSColor.black.setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
            image.addRepresentation(rep)
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: side / 2, y: side / 2))
    }
}
