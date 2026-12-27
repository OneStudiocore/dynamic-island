import Foundation

/// 把模型给出的鼠标坐标统一成 0...1 的归一化坐标。
///
/// 背景：自训小模型在不同批次里可能输出三种刻度——
/// 1. 标准归一化 `0...1`；
/// 2. 训练早期使用的 `0...999/0...1000` 整数刻度；
/// 3. 四舍五入造成的轻微越界（如 1.01）。
/// 直接判错会浪费一整轮 Agent 循环；这里做确定性换算与边缘钳制，
/// 明显不合理的值（非有限数、像素级大数、大幅越界）仍然拒绝，避免点到屏幕外。
///
/// 纯逻辑、不依赖 AppKit，方便离线单测。
enum CoordinateNormalizer {
    struct Outcome: Equatable {
        let x: Double
        let y: Double
        /// 发生过非平凡换算/钳制时，给调用方回灌一句说明；正常坐标为 nil。
        let note: String?
    }

    enum Failure: Error, Equatable {
        case nonFinite
        case outOfRange(x: Double, y: Double)
    }

    /// 超过该幅度的边缘越界不再钳制，直接判错（防止把明显错误的坐标吸到边角）。
    static let edgeTolerance = 0.03
    /// 千级刻度上限（0–999 / 0–1000）。
    static let thousandScaleMax = 1000.0

    static func normalize(x rawX: Double, y rawY: Double) throws -> Outcome {
        guard rawX.isFinite, rawY.isFinite else { throw Failure.nonFinite }

        var x = rawX
        var y = rawY
        var notes: [String] = []

        // 任一轴明显大于归一化上限、且两轴都在千级范围内时，按 0–1000 刻度换算。
        let looksLikeThousandScale =
            (x > 1.0 + edgeTolerance || y > 1.0 + edgeTolerance)
            && abs(x) <= thousandScaleMax
            && abs(y) <= thousandScaleMax

        if looksLikeThousandScale {
            x /= thousandScaleMax
            y /= thousandScaleMax
            notes.append("坐标按 0–1000 刻度换算为 0–1")
        }

        if x < -edgeTolerance || x > 1.0 + edgeTolerance
            || y < -edgeTolerance || y > 1.0 + edgeTolerance {
            throw Failure.outOfRange(x: rawX, y: rawY)
        }

        let clampedX = min(1.0, max(0.0, x))
        let clampedY = min(1.0, max(0.0, y))
        if clampedX != x || clampedY != y {
            notes.append("贴边坐标已钳制到屏幕范围内")
        }

        return Outcome(x: clampedX, y: clampedY,
                       note: notes.isEmpty ? nil : notes.joined(separator: "；"))
    }
}
