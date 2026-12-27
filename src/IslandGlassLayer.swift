import SwiftUI

/// 液态玻璃背景独立成层，并且做成 `Equatable`。
///
/// 为什么：整块面板套 glassEffect 之后，控制台里每来一个 token 都会让整个岛体重新求值，
/// 玻璃层跟着重建 —— 面积这么大，重建一次就是一次全屏重采样，
/// 于是「思考文字一跳一跳、代码块跟着抖」。玻璃本身的输入其实只有尺寸、圆角、
/// 材质强度这几样，流式输出根本不改它们，所以把这层拆出来单独比一遍值，
/// 值没变就整层跳过重建，只让上面的文字层自己重绘。
///
/// 关于「纯黑背景看不见玻璃」：官方 glassEffect 是折射材质，靠采样背后像素工作。
/// 背后是 (0,0,0) 时折射、模糊、饱和度增强三条同时归零，只剩圆角处的镜面高光。
/// 所以这里补两个可调项，默认值都为 0 —— 不加参数时观感与原来完全一致：
///   - `tintLuma`：注入玻璃的基准亮度。0 = 原来的近黑 tint，1 = 纯白。
///   - `highlight`：顶部镜面高光。0 = 关闭；0.10~0.25 在纯黑上刚好能读出一条边。
struct IslandGlassLayer: View, Equatable {
    let width: CGFloat
    let height: CGFloat
    let topRadius: CGFloat
    let bottomRadius: CGFloat
    let strength: Double
    let expanded: Bool
    let interactive: Bool
    /// 玻璃 tint 的基准亮度：0 = 近黑（原行为），1 = 纯白
    var tintLuma: Double = 0
    /// 顶部镜面高光强度：0 = 关闭
    var highlight: Double = 0

    private var shape: IslandShape {
        IslandShape(topRadius: topRadius, bottomRadius: bottomRadius)
    }

    /// tintLuma 映射成颜色：0 复现原来的 (0.03, 0.04, 0.06)，1 是纯白，中间线性过渡。
    static func tintRGB(for luma: Double) -> (r: Double, g: Double, b: Double) {
        let l = min(max(luma, 0), 1)
        let dark = (0.03, 0.04, 0.06)
        return (dark.0 + (1 - dark.0) * l,
                dark.1 + (1 - dark.1) * l,
                dark.2 + (1 - dark.2) * l)
    }

    private var glass: Glass {
        // 展开态用 clear 变体：底部是真透明，不糊成毛玻璃
        let base: Glass = expanded ? .clear : .regular
        let tint = strength * (expanded ? 0.25 : 1.0)
        let rgb = IslandGlassLayer.tintRGB(for: tintLuma)
        return base
            .tint(Color(red: rgb.r, green: rgb.g, blue: rgb.b).opacity(tint))
            .interactive(interactive)
    }

    var body: some View {
        shape.fill(Color.clear)
            .glassEffect(glass, in: shape)
            .overlay {
                if highlight > 0 {
                    // 只描上边缘：底部若是死黑，全描一圈会变成拟物白线
                    shape.strokeBorder(
                        LinearGradient(
                            stops: [
                                .init(color: .white.opacity(highlight), location: 0.00),
                                .init(color: .white.opacity(highlight * 0.30), location: 0.42),
                                .init(color: .clear, location: 1.00)
                            ],
                            startPoint: .top, endPoint: .bottom
                        ),
                        lineWidth: 0.8
                    )
                    .allowsHitTesting(false)
                }
            }
            .frame(width: width, height: height)
    }

    static func == (a: IslandGlassLayer, b: IslandGlassLayer) -> Bool {
        a.width == b.width && a.height == b.height
            && a.topRadius == b.topRadius && a.bottomRadius == b.bottomRadius
            && a.strength == b.strength && a.expanded == b.expanded
            && a.interactive == b.interactive
            && a.tintLuma == b.tintLuma && a.highlight == b.highlight
    }
}
