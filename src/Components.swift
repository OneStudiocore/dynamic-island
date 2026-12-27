import AppKit
import SwiftUI

// MARK: - 专辑封面

struct ArtworkView: View {
    var image: NSImage?
    var size: CGFloat
    var radius: CGFloat
    var accent: Color
    var showShadow: Bool = false

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(colors: [accent.opacity(0.85), accent.opacity(0.35), Color.white.opacity(0.06)],
                               startPoint: .topLeading,
                               endPoint: .bottomTrailing)
                Image(systemName: "music.quarternote.3")
                    .font(.system(size: size * 0.34, weight: .bold))
                    .foregroundColor(.white.opacity(0.85))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
        )
        .shadow(color: showShadow ? accent.opacity(0.5) : .clear, radius: showShadow ? 16 : 0, y: 5)
    }
}

// MARK: - 假摄像头镜片（让「假刘海」看起来像真刘海）

struct CameraLens: View {
    var size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(Color(white: 0.035))
            Circle().strokeBorder(Color.white.opacity(0.06), lineWidth: 0.6)
            Circle()
                .fill(RadialGradient(colors: [Color(red: 0.18, green: 0.24, blue: 0.36).opacity(0.9),
                                              Color(white: 0.02)],
                                     center: .init(x: 0.34, y: 0.3),
                                     startRadius: 0,
                                     endRadius: size * 0.55))
                .frame(width: size * 0.74, height: size * 0.74)
            Circle()
                .fill(Color.white.opacity(0.22))
                .frame(width: size * 0.16, height: size * 0.16)
                .offset(x: -size * 0.12, y: -size * 0.12)
                .blur(radius: 0.4)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 律动条

/// 【对标 Veylit / src/Design.swift（MIT）】循环波形交给 Core Animation 渲染进程。
/// 原实现用 50Hz TimelineView 重建整棵 SwiftUI 小节；现在只在播放状态或颜色改变时更新。
/// 外观仍保留本项目的圆角、纵向渐变与尺寸，不照搬竞品视觉。
struct Equalizer: View {
    var playing: Bool
    var color: Color
    var scale: CGFloat
    var bars: Int = 4
    var reduceMotion: Bool = false

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    private var designWidth: CGFloat {
        let count = max(0, bars)
        guard count > 0 else { return 0 }
        // 普通条 2pt，第二条 2.4pt，条间距 1.8pt；与旧版总宽度一致。
        return (CGFloat(count) * 2.0 + (count > 1 ? 0.4 : 0)
                + CGFloat(max(0, count - 1)) * 1.8) * scale
    }

    var body: some View {
        EqualizerLayerRepresentable(
            playing: playing && !systemReduceMotion && !reduceMotion,
            color: color,
            bars: bars
        )
        .frame(width: designWidth, height: 16 * scale)
        .accessibilityLabel(playing ? L("播放中") : L("已暂停"))
    }
}

private struct EqualizerLayerRepresentable: NSViewRepresentable {
    var playing: Bool
    var color: Color
    var bars: Int

    func makeNSView(context: Context) -> EqualizerLayerView {
        EqualizerLayerView(bars: bars)
    }

    func updateNSView(_ view: EqualizerLayerView, context: Context) {
        view.update(playing: playing, color: NSColor(color), bars: bars)
    }
}

private final class EqualizerLayerView: NSView {
    private var barLayers: [CAGradientLayer] = []
    private var animating = false
    private var renderedPlaying: Bool?
    private var color = NSColor.clear

    init(bars: Int) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        rebuildLayers(count: bars)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    private func rebuildLayers(count: Int) {
        let target = min(max(count, 0), 16) // 防御异常配置，避免无限创建 CALayer。
        guard target != barLayers.count else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        barLayers.forEach { $0.removeFromSuperlayer() }
        barLayers = (0..<target).map { _ in
            let bar = CAGradientLayer()
            bar.startPoint = CGPoint(x: 0.5, y: 0)
            bar.endPoint = CGPoint(x: 0.5, y: 1)
            bar.transform = CATransform3DMakeScale(1, 0.3, 1)
            layer?.addSublayer(bar)
            return bar
        }
        CATransaction.commit()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let count = barLayers.count
        guard count > 0, bounds.width > 0, bounds.height > 0 else { return }
        let totalUnits = CGFloat(count) * 2.0 + (count > 1 ? 0.4 : 0)
            + CGFloat(max(0, count - 1)) * 1.8
        let unit = bounds.width / max(totalUnits, 0.001)
        var x: CGFloat = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in barLayers.enumerated() {
            let width = (index == 1 ? 2.4 : 2.0) * unit
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
            bar.position = CGPoint(x: x + width / 2, y: bounds.midY)
            bar.cornerRadius = width / 2
            x += width + (index + 1 < count ? 1.8 * unit : 0)
        }
        CATransaction.commit()
    }

    func update(playing: Bool, color newColor: NSColor, bars: Int) {
        rebuildLayers(count: bars)
        if newColor != color || renderedPlaying != playing {
            color = newColor
            renderedPlaying = playing
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for bar in barLayers {
                bar.colors = [
                    newColor.withAlphaComponent(playing ? 0.95 : 0.45).cgColor,
                    newColor.withAlphaComponent(playing ? 0.55 : 0.28).cgColor
                ]
            }
            CATransaction.commit()
        }

        guard playing != animating else { return }
        animating = playing
        let patterns: [[CGFloat]] = [
            [0.35, 1.0, 0.5, 0.85, 0.35],
            [0.6, 0.3, 0.95, 0.45, 0.6],
            [0.3, 0.75, 0.4, 1.0, 0.3],
            [0.8, 0.45, 0.7, 0.3, 0.8]
        ]
        for (index, bar) in barLayers.enumerated() {
            if playing {
                bar.removeAnimation(forKey: "settle")
                let animation = CAKeyframeAnimation(keyPath: "transform.scale.y")
                animation.values = patterns[index % patterns.count]
                animation.keyTimes = [0, 0.25, 0.5, 0.75, 1]
                animation.calculationMode = .cubic
                animation.duration = 0.95 + Double(index) * 0.18
                animation.repeatCount = .infinity
                animation.beginTime = CACurrentMediaTime() - Double(index) * 0.21
                bar.add(animation, forKey: "wave")
            } else {
                // 从当前画面值平滑落回静止高度，避免暂停时跳变。
                let current = bar.presentation()?.transform.m22 ?? 0.3
                bar.removeAnimation(forKey: "wave")
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                bar.transform = CATransform3DMakeScale(1, 0.3, 1)
                CATransaction.commit()
                let settle = CABasicAnimation(keyPath: "transform.scale.y")
                settle.fromValue = current
                settle.toValue = 0.3
                settle.duration = 0.2
                settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
                bar.add(settle, forKey: "settle")
            }
        }
    }
}

// MARK: - 蓝牙符文（SF Symbols 没有蓝牙标志，这里自己画）

struct BluetoothMark: View {
    var color: Color
    var size: CGFloat

    var body: some View {
        Path { p in
            let w = size
            let h = size
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }
            p.move(to: pt(0.5, 0.04))
            p.addLine(to: pt(0.5, 0.96))
            p.move(to: pt(0.5, 0.04))
            p.addLine(to: pt(0.92, 0.30))
            p.addLine(to: pt(0.08, 0.70))
            p.move(to: pt(0.5, 0.96))
            p.addLine(to: pt(0.92, 0.70))
            p.addLine(to: pt(0.08, 0.30))
        }
        .stroke(color, style: StrokeStyle(lineWidth: max(1, size * 0.13), lineCap: .round, lineJoin: .round))
        .frame(width: size, height: size)
    }
}

// MARK: - iPhone 风格电池（描边 + 电量填充 + 数字内嵌 + 充电闪电）

enum BatteryGlyphStyle {
    case normal
    case charging
    case low
    case lowPower
}

struct BatteryGlyph: View {
    var percent: Int
    var style: BatteryGlyphStyle = .normal
    var height: CGFloat
    var showsPercent: Bool = true
    /// 低电量时的红色雷达脉冲（照 iOS 26 灵动岛 20% 警告）
    var pulsing: Bool = false
    var tintOverride: Color? = nil

    private var tint: Color {
        if let tintOverride { return tintOverride }
        switch style {
        case .normal:   return .white
        case .charging: return Color(red: 0.28, green: 0.86, blue: 0.46)
        case .low:      return Color(red: 1.0, green: 0.33, blue: 0.30)
        case .lowPower: return Color(red: 1.0, green: 0.78, blue: 0.22)
        }
    }

    private var strokeColor: Color {
        style == .lowPower ? .black : tint
    }

    private var fillColor: Color {
        style == .lowPower ? .black : tint
    }

    private var numberColor: Color {
        switch style {
        case .normal, .charging: return .black
        case .low:               return .white
        case .lowPower:          return tint
        }
    }

    var body: some View {
        let bodyW = height * 1.92
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !pulsing)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: max(0.8, height * 0.07)) {
                ZStack {
                    if pulsing {
                        let phase = (t / 1.5).truncatingRemainder(dividingBy: 1)
                        Circle()
                            .fill(tint.opacity(0.16))
                            .frame(width: height * 2.3, height: height * 2.3)
                        ForEach(0..<2, id: \.self) { i in
                            let p = (phase + Double(i) * 0.5).truncatingRemainder(dividingBy: 1)
                            Circle()
                                .stroke(tint.opacity(0.68 * (1 - p)), lineWidth: max(1, height * 0.08))
                                .frame(width: height * (1.45 + 0.95 * CGFloat(p)),
                                       height: height * (1.45 + 0.95 * CGFloat(p)))
                        }
                    }

                    GeometryReader { geo in
                        let w = geo.size.width
                        let h = geo.size.height
                        let inset = max(1, h * 0.10)
                        let frac = max(0, min(CGFloat(percent) / 100, 1))
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: h * 0.30, style: .continuous)
                                .fill(strokeColor.opacity(style == .lowPower ? 0.14 : 0.16))
                            RoundedRectangle(cornerRadius: max(0.5, h * 0.17), style: .continuous)
                                .fill(fillColor)
                                .frame(width: max(0, (w - inset * 2) * frac))
                                .padding(inset)
                        }
                        .overlay(
                            RoundedRectangle(cornerRadius: h * 0.30, style: .continuous)
                                .stroke(strokeColor, lineWidth: max(1, h * 0.085))
                        )
                    }
                    .frame(width: bodyW, height: height)

                    if showsPercent {
                        Text("\(percent)")
                            .font(.system(size: max(6, height * 0.53), weight: .bold))
                            .monospacedDigit()
                            .foregroundColor(numberColor)
                            .minimumScaleFactor(0.55)
                            .lineLimit(1)
                            .padding(.horizontal, height * 0.10)
                    } else if style == .charging {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: height * 0.62, weight: .bold))
                            .foregroundColor(.black)
                    }
                }
                .frame(width: bodyW, height: max(height, pulsing ? height * 2 : height))

                Capsule()
                    .fill(strokeColor)
                    .frame(width: max(1, height * 0.11), height: height * 0.38)
            }
        }
    }
}

// MARK: - 细进度条

struct ThinProgress: View {
    var fraction: Double
    var height: CGFloat
    var tint: Color
    var trackOpacity: Double = 0.14

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(trackOpacity))
                Capsule()
                    .fill(LinearGradient(colors: [tint.opacity(0.75), tint],
                                         startPoint: .leading,
                                         endPoint: .trailing))
                    .frame(width: max(0, min(CGFloat(fraction), 1) * geo.size.width))
            }
        }
        .frame(height: height)
    }
}

// MARK: - 音量分段条

struct VolumeSegments: View {
    var value: Double
    var count: Int = 12
    var scale: CGFloat
    var tint: Color

    var body: some View {
        HStack(spacing: 1.5 * scale) {
            ForEach(0..<count, id: \.self) { i in
                RoundedRectangle(cornerRadius: 0.8, style: .continuous)
                    .fill(Double(i) / Double(count) < value
                          ? (Double(i) / Double(count) < 0.65 ? Color.white.opacity(0.85) : tint.opacity(0.95))
                          : Color.white.opacity(0.12))
                    .frame(width: 3.2 * scale, height: 7 * scale)
            }
        }
    }
}

// MARK: - 统计环

struct StatRing: View {
    var value: Double
    var label: String
    var tint: Color
    var size: CGFloat
    var scale: CGFloat

    var body: some View {
        VStack(spacing: 5 * scale) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.09), lineWidth: 5 * scale)
                Circle()
                    .trim(from: 0, to: max(0.001, min(value, 1)))
                    .stroke(AngularGradient(colors: [tint.opacity(0.55), tint],
                                            center: .center,
                                            startAngle: .degrees(0),
                                            endAngle: .degrees(360)),
                            style: StrokeStyle(lineWidth: 5 * scale, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 0) {
                    Text("\(Int((value * 100).rounded()))")
                        .font(.system(size: 15 * scale, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                    Text("%")
                        .font(.system(size: 7.5 * scale, weight: .medium))
                        .foregroundColor(.white.opacity(0.4))
                }
            }
            .frame(width: size, height: size)
            Text(label)
                .font(.system(size: 9 * scale, weight: .medium))
                .foregroundColor(.white.opacity(0.42))
        }
    }
}

// MARK: - 按钮

struct IslandIconButton: View {
    var symbol: String
    var size: CGFloat
    var scale: CGFloat
    var tint: Color = .white
    var filled: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundColor(filled ? .white : tint.opacity(0.85))
                .frame(width: size, height: size)
                .background(
                    Circle()
                        .fill(filled ? AnyShapeStyle(LinearGradient(colors: [tint, tint.opacity(0.65)],
                                                                    startPoint: .top, endPoint: .bottom))
                                     : AnyShapeStyle(Color.white.opacity(0.08)))
                )
                .overlay(Circle().strokeBorder(Color.white.opacity(0.1), lineWidth: 0.6))
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressStyle())
    }
}

// MARK: - 小胶囊标签

struct PillTag: View {
    var text: String
    var scale: CGFloat
    var active: Bool
    var tint: Color
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 10 * scale, weight: .medium))
                .foregroundColor(active ? .white : Color.white.opacity(0.5))
                .padding(.horizontal, 8 * scale)
                .padding(.vertical, 4 * scale)
                .background(
                    Capsule().fill(active ? tint.opacity(0.28) : Color.white.opacity(0.06))
                )
                .overlay(Capsule().strokeBorder(Color.white.opacity(active ? 0.22 : 0.06), lineWidth: 0.6))
                .contentShape(Capsule())
        }
        .buttonStyle(IslandPressStyle(scale: 0.96))
    }
}

/// 无状态宏依赖的按压反馈样式（当前环境未安装 SwiftUI 宏插件，不能用 @State）
struct IslandPressStyle: ButtonStyle {
    var scale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.86 : 1)
            .animation(Tokens.Motion.press, value: configuration.isPressed)
    }
}

// MARK: - 应用快捷图标

struct AppShortcut: View {
    var path: String
    var name: String
    var size: CGFloat
    var scale: CGFloat
    var action: (String) -> Void

    var body: some View {
        Button {
            action(path)
        } label: {
            Group {
                if let icon = NSWorkspace.shared.icon(forFile: path).copy() as? NSImage {
                    Image(nsImage: icon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.white.opacity(0.1))
                }
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(IslandPressStyle(scale: 0.92))
        .help(name)
    }
}

// MARK: - 岛内浮层卡片

/// 岛内浮层的标准外壳：圆角 + 描边 + 投影。
///
/// 规矩只有一条：**浮层必须画在岛自己的 ZStack 里，不许用 `.popover`。**
/// `.popover` 是独立的 NSPopover 窗口，鼠标一进它就等于离开了岛，
/// 会直接触发「移出收起」——推理强度滑到 Max、模型下拉点到最后一项，
/// 都是这么被收回去的。画在岛内，hitRect 天然兜住整块卡片。
struct IslandCardChrome: ViewModifier {
    var scale: CGFloat
    var radius: CGFloat? = nil
    var fill: Color? = nil

    func body(content: Content) -> some View {
        let r = (radius ?? Tokens.R.card) * scale
        let shape = RoundedRectangle(cornerRadius: r, style: .continuous)
        return content
            .background(shape.fill(fill ?? Tokens.S.floating))
            .clipShape(shape)
            .overlay(
                shape.stroke(
                    LinearGradient(colors: [Color.white.opacity(0.10),
                                             Color.white.opacity(0.045)],
                                    startPoint: .top,
                                    endPoint: .bottom),
                    lineWidth: 0.7
                )
            )
            .shadow(color: .black.opacity(0.30), radius: 16 * scale, y: 6 * scale)
    }
}

extension View {
    /// 把内容装进岛内浮层卡片的统一外壳
    func islandCard(scale: CGFloat, radius: CGFloat? = nil, fill: Color? = nil) -> some View {
        modifier(IslandCardChrome(scale: scale, radius: radius, fill: fill))
    }
}

/// 浮层背后的半透明遮罩：点一下关掉当前浮层
struct IslandScrim: View {
    var opacity: Double = 0.18
    var close: () -> Void

    var body: some View {
        Color.black.opacity(opacity)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(IslandModel.menuSpring) { close() } }
    }
}
