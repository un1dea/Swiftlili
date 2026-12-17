import UIKit

/// 播放条里的「弹幕」菜单，视频和直播共用。
@MainActor
enum DanmakuSettings {
    static func apply(to canvas: DanmakuCanvasView) {
        let defaults = UserDefaults.standard
        canvas.isEnabled = defaults.object(forKey: "danmaku") as? Bool ?? true
        // 画布默认字号是给手机的，电视上坐得远。
        canvas.fontScale = defaults.object(forKey: "danmakuScale") as? Double ?? 1.6
        canvas.displayOpacity = defaults.object(forKey: "danmakuOpacity") as? Double ?? 0.9
        canvas.areaFraction = defaults.object(forKey: "danmakuArea") as? Double ?? 0.75
    }

    /// 和手机、Mac 同一个弹幕图标；系统的对话气泡符号和字幕图标太像。关闭时变淡加斜杠。
    private static func icon(enabled: Bool) -> UIImage? {
        guard let glyph = UIImage(named: "IconDanmaku") else { return nil }
        let size = CGSize(width: 36, height: 36)
        return UIGraphicsImageRenderer(size: size).image { context in
            glyph.draw(in: CGRect(origin: .zero, size: size), blendMode: .normal, alpha: enabled ? 1 : 0.55)
            guard !enabled else { return }
            let line = context.cgContext
            line.setStrokeColor(UIColor.white.cgColor)
            line.setLineWidth(3)
            line.setLineCap(.round)
            line.move(to: CGPoint(x: 4, y: 3))
            line.addLine(to: CGPoint(x: 32, y: 33))
            line.strokePath()
        }.withRenderingMode(.alwaysTemplate)
    }

    static func menu(for canvas: DanmakuCanvasView, changed: @escaping () -> Void) -> UIMenu {
        func choices(_ title: String, key: String, current: Double, _ options: [(String, Double)]) -> UIMenu {
            UIMenu(title: title, children: options.map { name, value in
                UIAction(title: name, state: value == current ? .on : .off) { _ in
                    UserDefaults.standard.set(value, forKey: key)
                    apply(to: canvas)
                    changed()
                }
            })
        }
        let toggle = UIAction(title: "显示弹幕", state: canvas.isEnabled ? .on : .off) { _ in
            UserDefaults.standard.set(!canvas.isEnabled, forKey: "danmaku")
            apply(to: canvas)
            changed()
        }
        return UIMenu(title: "弹幕", image: icon(enabled: canvas.isEnabled), children: [
            toggle,
            choices("字号", key: "danmakuScale", current: canvas.fontScale, [("小", 1.3), ("标准", 1.6), ("大", 2.0)]),
            choices("不透明度", key: "danmakuOpacity", current: canvas.displayOpacity, [("50%", 0.5), ("75%", 0.75), ("90%", 0.9), ("100%", 1)]),
            choices("显示区域", key: "danmakuArea", current: canvas.areaFraction, [("1/4 屏", 0.25), ("半屏", 0.5), ("3/4 屏", 0.75), ("全屏", 1)]),
        ])
    }
}
