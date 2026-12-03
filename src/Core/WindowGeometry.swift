import Foundation

/// 窗口几何的纯计算：缩放、窗口该多大、摆在哪。
/// 不碰 NSScreen / NSWindow，输入输出都是数，方便在测试里核对边界。
enum WindowGeometry {

    /// 以 1728pt（16" MacBook Pro 逻辑宽度）为基准，整体再收一档
    static func scale(screenWidth: Double) -> Double {
        min(max(screenWidth / 1728.0, 0.85), 1.7)
    }

    /// 窗口必须装下最大的展开面板（三栏代码控制台），否则内容会左右溢出被裁。
    /// 留 28pt 横向呼吸、24pt 纵向（含 topInset 与底部余量）。
    static func desiredSize(
        screenWidth: Double,
        screenHeight: Double,
        scale: Double,
        panelWidth: Double,
        panelScale: Double,
        codingPanelHeight: Double,
        notchClearance: Double
    ) -> (width: Double, height: Double) {
        let compactW = 880 * scale
        let compactH = 640 * scale
        let codingW = (panelWidth + 680) * panelScale * scale
        let codingH = codingPanelHeight * panelScale * scale + notchClearance + 8 * scale
        let w = min(max(compactW, codingW + 28 * scale), screenWidth - 16)
        let h = min(max(compactH, codingH + 24 * scale), screenHeight - 8)
        return (max(w, 1), max(h, 1))
    }

    /// 顶部居中贴边。坐标系是 AppKit 的左下原点，所以 y = maxY - height。
    static func frameOrigin(
        windowWidth: Double,
        windowHeight: Double,
        screenX: Double,
        screenWidth: Double,
        screenMaxY: Double
    ) -> (x: Double, y: Double) {
        (screenX + (screenWidth - windowWidth) / 2, screenMaxY - windowHeight)
    }

    /// 浮点比较：拖动底条时每帧都会重算，抖动小于半个点不算变化
    static func needsReframe(
        current: (x: Double, y: Double, w: Double, h: Double),
        target: (x: Double, y: Double, w: Double, h: Double)
    ) -> Bool {
        abs(target.w - current.w) > 0.5
            || abs(target.h - current.h) > 0.5
            || abs(target.x - current.x) > 0.5
            || abs(target.y - current.y) > 0.5
    }
}
