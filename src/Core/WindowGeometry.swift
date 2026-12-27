import Foundation

/// 窗口几何的纯计算：缩放、窗口该多大、摆在哪。
/// 不碰 NSScreen / NSWindow，输入输出都是数，方便在测试里核对边界。
enum WindowGeometry {

    /// 以 1728pt（16" MacBook Pro 逻辑宽度）为基准，整体再收一档
    static func scale(screenWidth: Double) -> Double {
        min(max(screenWidth / 1728.0, 0.85), 1.7)
    }

    /// 岛体外框距屏幕上沿的距离。
    /// 仿刘海贴顶形态固定为 0；悬浮形态的收起态和展开态必须使用同一个锚点，
    /// 否则展开瞬间外框会额外向下跳一截，形变动画也无法从收起胶囊连续长开。
    static func outerTopInset(
        attachedToTop: Bool,
        userTopInset: Double,
        compactScale: Double
    ) -> Double {
        guard !attachedToTop else { return 0 }
        return max(0, userTopInset * compactScale)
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

    /// 【对标 DynamicNotchKit + NotchIsland】刘海宽度由系统辅助区驱动，未知机型再降级。
    /// 输入保持纯数值，便于覆盖无刘海、多屏、异常 Auxiliary Area 和缩放分辨率测试。
    static func notchWidth(
        screenWidth: Double,
        safeAreaTop: Double,
        auxiliaryGap: Double?,
        profileWidth: Double?
    ) -> Double {
        guard screenWidth.isFinite, screenWidth > 0,
              safeAreaTop.isFinite, safeAreaTop > 0.5 else { return 0 }
        if let auxiliaryGap, auxiliaryGap.isFinite, auxiliaryGap >= 40 {
            return min(auxiliaryGap, screenWidth)
        }
        if let profileWidth, profileWidth.isFinite, profileWidth >= 40 {
            return min(profileWidth, screenWidth)
        }
        return max(0, screenWidth * 0.122)
    }

    /// 【自研优化】visibleFrame 能直接确认全屏时，不再复制系统窗口列表。
    static func visibleFrameIndicatesFullScreen(
        screenMaxY: Double,
        visibleMaxY: Double,
        visibleHeight: Double
    ) -> Bool {
        guard screenMaxY.isFinite, visibleMaxY.isFinite,
              visibleHeight.isFinite, visibleHeight > 0 else { return false }
        return abs(visibleMaxY - screenMaxY) < 2
    }

    /// 同时兼容 CGWindowList 返回点坐标或像素坐标的历史系统行为。
    static func windowMatchesScreen(
        width: Double,
        height: Double,
        screenWidth: Double,
        screenHeight: Double,
        backingScale: Double
    ) -> Bool {
        let values = [width, height, screenWidth, screenHeight, backingScale]
        guard values.allSatisfy({ $0.isFinite }),
              width > 0, height > 0, screenWidth > 0, screenHeight > 0, backingScale > 0 else { return false }
        let pointMatch = abs(width - screenWidth) < 2 && abs(height - screenHeight) < 2
        let pixelMatch = abs(width - screenWidth * backingScale) < 2
            && abs(height - screenHeight * backingScale) < 2
        return pointMatch || pixelMatch
    }
}
