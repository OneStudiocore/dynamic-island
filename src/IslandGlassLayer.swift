import SwiftUI

/// 液态玻璃背景独立成层，并且做成 `Equatable`。
///
/// 为什么：整块面板套 glassEffect 之后，控制台里每来一个 token 都会让整个岛体重新求值，
/// 玻璃层跟着重建 —— 面积这么大，重建一次就是一次全屏重采样，
/// 于是「思考文字一跳一跳、代码块跟着抖」。玻璃本身的输入其实只有尺寸、圆角、
/// 材质强度这几样，流式输出根本不改它们，所以把这层拆出来单独比一遍值，
/// 值没变就整层跳过重建，只让上面的文字层自己重绘。
struct IslandGlassLayer: View, Equatable {
    let width: CGFloat
    let height: CGFloat
    let topRadius: CGFloat
    let bottomRadius: CGFloat
    let strength: Double
    let expanded: Bool
    let interactive: Bool

    private var shape: IslandShape {
        IslandShape(topRadius: topRadius, bottomRadius: bottomRadius)
    }

    private var glass: Glass {
        // 展开态用 clear 变体：底部是真透明，不糊成毛玻璃
        let base: Glass = expanded ? .clear : .regular
        let tint = strength * (expanded ? 0.25 : 1.0)
        return base
            .tint(Color(red: 0.03, green: 0.04, blue: 0.06).opacity(tint))
            .interactive(interactive)
    }

    var body: some View {
        shape.fill(Color.clear)
            .glassEffect(glass, in: shape)
            .frame(width: width, height: height)
    }

    static func == (a: IslandGlassLayer, b: IslandGlassLayer) -> Bool {
        a.width == b.width && a.height == b.height
            && a.topRadius == b.topRadius && a.bottomRadius == b.bottomRadius
            && a.strength == b.strength && a.expanded == b.expanded
            && a.interactive == b.interactive
    }
}
