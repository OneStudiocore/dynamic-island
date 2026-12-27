import Foundation

/// 把模型给出的滚动量整理成安全、可投递的滚轮事件分块。
///
/// 【借鉴 Claude Computer Use / UI-TARS】真实滚轮是“小步多次”的硬件事件：
/// 一次性投递很大的行数，部分 App（浏览器列表、Blender 视口等）会丢事件或
/// 被当成大幅缩放；这里统一限幅并拆成小块，由调用方按短间隔依次发送。
/// 纯逻辑、不依赖 AppKit，便于离线单测（同时避免 NaN 传入 Int32 直接 trap）。
enum ScrollPlanner {
    /// 模型省略滚动量时的默认行数（负=向下，与工具描述一致）。
    static let defaultLines = -5
    /// 单次工具调用允许的最大滚动行数，防止模型失控一滚到底。
    static let maxAbsoluteLines = 12
    /// 每个滚轮事件携带的行数；超过则拆分并在事件间留短间隔。
    static let chunkLines = 3

    /// - Returns: 规整后的带符号行数；入参为非有限数（NaN/Inf）时返回 nil，由调用方报错。
    static func lines(raw: Double?) -> Int? {
        guard let raw else { return defaultLines }
        guard raw.isFinite else { return nil }
        let clamped = max(-Double(maxAbsoluteLines),
                          min(Double(maxAbsoluteLines), raw))
        return Int(clamped.rounded())
    }

    /// 把总行数拆成同号小块，例如 -5 -> [-3, -2]；0 返回空数组。
    static func chunks(total: Int) -> [Int32] {
        guard total != 0 else { return [] }
        let sign: Int32 = total > 0 ? 1 : -1
        var remaining = abs(total)
        var result: [Int32] = []
        while remaining > 0 {
            let step = min(chunkLines, remaining)
            result.append(sign * Int32(step))
            remaining -= step
        }
        return result
    }
}
