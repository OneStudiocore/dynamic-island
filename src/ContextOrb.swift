import SwiftUI

/// 发送键左边的小圆，照 iOS 控制中心那种造型：
/// 开口朝下的外弧 = 上下文占用，正中数字 = 占用百分比，底部四点 = 推理强度档
struct ContextOrb: View {
    var usedTokens: Double
    var limitTokens: Double
    /// 0=Off 1=Low 2=Medium 3=High 4=Max，对应底部四点
    var level: Int
    var busy: Bool
    var scale: CGFloat = 1

    private var progress: Double {
        guard limitTokens > 0 else { return 0 }
        return max(0, min(1, usedTokens / limitTokens))
    }

    private var percentText: String {
        "\(Int((progress * 100).rounded()))%"
    }

    private var ringColor: Color {
        if progress >= 0.85 { return Color(red: 1.0, green: 0.37, blue: 0.34) }
        if progress >= 0.6 { return Color(red: 1.0, green: 0.72, blue: 0.30) }
        return Color(red: 0.42, green: 0.78, blue: 1.0)
    }

    private var levelName: String {
        IslandModel.reasoningNames[max(0, min(IslandModel.reasoningNames.count - 1, level))]
    }

    var body: some View {
        ZStack {
            // 底弧：一直留着，让人知道这里有个刻度，缺口朝下
            Circle()
                .trim(from: 0.125, to: 0.875)
                .stroke(Color.white.opacity(0.17), lineWidth: 1.5 * scale)
                .rotationEffect(.degrees(90))

            // 已占用的那一段，从缺口右边起步，绕着长到左边
            Circle()
                .trim(from: 0.125, to: 0.125 + 0.75 * progress)
                .stroke(ringColor, style: StrokeStyle(lineWidth: 1.8 * scale, lineCap: .round))
                .rotationEffect(.degrees(90))

            // 正中：上下文百分比
            Text(percentText)
                .font(.system(size: 8.2 * scale, weight: .semibold, design: .rounded))
                .foregroundColor(.white.opacity(0.92))
                .monospacedDigit()
                .minimumScaleFactor(0.7)
                .lineLimit(1)
                .frame(width: 17 * scale)
                .offset(y: -0.6 * scale)

            // 缺口里四点：推理强度，Off 全灭，Max 全亮。
            // 两个坑都踩过：一、只改透明度时暗点的抗锯齿边缘会掉进看不见，看着比亮点小；
            // 二、点排得太宽会伸进外弧的圆头收笔里，最左边那个被弧「糊」住显得又大又蓝。
            // 所以：四点同色不同亮度，整排宽度收进缺口的净空区，用 Canvas 保证逐个等大。
            Canvas { ctx, size in
                let d = 2.3 * scale
                let gap = 0.9 * scale
                let total = d * 4 + gap * 3
                let y = (size.height - d) / 2
                var x = (size.width - total) / 2
                for i in 0..<4 {
                    let rect = CGRect(x: x, y: y, width: d, height: d)
                    ctx.fill(Path(ellipseIn: rect),
                             with: .color(.white.opacity(i < level ? 0.95 : 0.50)))
                    x += d + gap
                }
            }
            .frame(width: 26 * scale, height: 4.6 * scale)
            .offset(y: 10.4 * scale)
        }
        .frame(width: 26 * scale, height: 26 * scale)
        .contentShape(Circle())
        .help("上下文 \(percentText) · 推理强度 \(levelName)")
    }
}

// MARK: - 推理强度滑块（仿 OpenClaw：档位越高，轨道里跑光）

struct ReasoningSlider: View {
    @ObservedObject var model: IslandModel
    var scale: CGFloat = 1

    private var level: Int { max(0, min(4, model.reasoningIndex)) }

    private typealias RGB = (Double, Double, Double)
    private let blue: RGB = (0.24, 0.55, 0.98)
    private let lightBlue: RGB = (0.48, 0.80, 1.00)
    private let red: RGB = (0.95, 0.33, 0.38)
    private let purple: RGB = (0.60, 0.34, 0.96)

    /// 每秒沿轨道前进的比例，档越高越快；低两档完全静止
    private var speed: Double { [0, 0, 0.16, 0.30, 0.46][level] }
    private var meteorCount: Int { level <= 1 ? 0 : (level == 2 ? 4 : 5) }

    private func blend(_ a: RGB, _ b: RGB, _ k: Double) -> RGB {
        let k = max(0, min(1, k))
        return (a.0 + (b.0 - a.0) * k, a.1 + (b.1 - a.1) * k, a.2 + (b.2 - a.2) * k)
    }

    private func tint(_ c: RGB) -> Color { Color(red: c.0, green: c.1, blue: c.2) }

    /// 颜色只由「位置 u + 时间 t」的连续函数算出，不存在第二段，也不存在循环接缝
    private func colorAt(u: Double, t: Double) -> Color {
        let wave = 0.5 + 0.5 * sin(2 * Double.pi * (u - t * speed))
        switch level {
        case 2:
            return tint(blend(blue, lightBlue, 0.10 + 0.70 * wave))
        case 3:
            let base = blend(blue, lightBlue, 0.30 * wave)
            return tint(blend(base, red, (u - 0.48) / 0.42 + 0.16 * (wave - 0.5)))
        default:
            let w2 = 0.5 + 0.5 * sin(2 * Double.pi * (u * 0.8 - t * speed * 0.7 + 0.35))
            let base = blend(blend(blue, lightBlue, 0.30 * wave), red, (u - 0.20) / 0.32 + 0.10 * (wave - 0.5))
            return tint(blend(base, purple, (u - 0.58) / 0.30 + 0.10 * (w2 - 0.5)))
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: level < 2)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            GeometryReader { geo in
            Canvas { g, size in
                let w = size.width
                let h = size.height
                let r = h / 2
                let knob = h - 1 * scale
                let usable = max(1, w - knob)
                let cx = knob / 2 + usable * CGFloat(level) / 4
                // 色带一直铺到滑钮的最右缘，滑钮就压在色带上，不会"线球分家"
                let fillW = min(w, cx + knob / 2)

                let trackPath = Path(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerRadius: r)
                g.fill(trackPath, with: .color(.white.opacity(0.10)))

                // 填充：逐列上色，一条连续的色带，没有拼接
                if level >= 1, fillW > 0 {
                    var fc = g
                    fc.clip(to: trackPath)
                    fc.clip(to: Path(roundedRect: CGRect(x: 0, y: 0, width: fillW, height: h), cornerRadius: r))
                    if level == 1 {
                        fc.fill(Path(CGRect(x: 0, y: 0, width: fillW, height: h)), with: .color(.white.opacity(0.92)))
                    } else {
                        let step: CGFloat = 1.5
                        var x: CGFloat = 0
                        while x < fillW {
                            let cw = min(step, fillW - x)
                            let u = Double((x + cw / 2) / max(1, fillW))
                            fc.fill(Path(CGRect(x: x, y: 0, width: cw, height: h)),
                                    with: .color(colorAt(u: u, t: t)))
                            x += step
                        }
                    }
                }

                // 流星：严格裁在轨道里，从最左一路跑到最右才消失
                if meteorCount > 0, fillW > 0 {
                    var mc = g
                    mc.clip(to: trackPath)
                    mc.clip(to: Path(roundedRect: CGRect(x: 0, y: 0, width: fillW, height: h), cornerRadius: r))
                    let len = (level == 4 ? 34 : 26) * scale
                    for i in 0..<meteorCount {
                        let u = (t * speed + Double(i) / Double(meteorCount)).truncatingRemainder(dividingBy: 1)
                        let px = CGFloat(u) * (w + len) - len
                        // 手动再裁一次：只画轨道范围内的那一段，流星不可能跑到轨道外
                        let left = max(0, px)
                        let right = min(fillW, px + len)
                        if right - left < 0.4 { continue }
                        // 左端淡入；右端一路冲进滑钮内部才淡出，不会提前消失在滑钮前
                        let fadeIn = min(1.0, u / 0.08)
                        let fadeKnob = max(0.0, min(1.0, Double(fillW - (px + len / 2)) / Double(knob * 0.9)))
                        let py = h * (0.28 + 0.22 * Double(i % 3))
                        let alpha = 0.8 * fadeIn * fadeKnob
                        let rect = CGRect(x: left, y: py, width: right - left, height: 1.6 * scale)
                        mc.fill(Path(roundedRect: rect, cornerRadius: 0.8 * scale),
                                with: .linearGradient(
                                    Gradient(colors: [.clear, Color.white.opacity(alpha)]),
                                    startPoint: CGPoint(x: px, y: 0),
                                    endPoint: CGPoint(x: px + len, y: 0)))
                    }
                }

                // 滑钮：圆心就是填充终点，正正好好包在轨道里
                g.fill(Path(ellipseIn: CGRect(x: cx - knob / 2, y: (h - knob) / 2 + 0.4,
                                              width: knob, height: knob)),
                       with: .color(.black.opacity(0.25)))
                g.fill(Path(ellipseIn: CGRect(x: cx - knob / 2, y: (h - knob) / 2,
                                              width: knob, height: knob)),
                       with: .color(.white))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let knob = 17 * scale
                        let usable = max(1, geo.size.width - knob)
                        let p = (v.location.x - knob / 2) / usable
                        model.setReasoningIndex(Int((p * 4).rounded()))
                    }
            )
            }
        }
        .frame(height: 18 * scale)
    }
}

/// 点小圆弹出来的强度滑块：Off / Low / Medium / High / Max
struct ReasoningPanel: View {
    @ObservedObject var model: IslandModel
    var scale: CGFloat = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 9 * scale) {
            HStack(spacing: 6 * scale) {
                Text(L("推理强度"))
                    .font(.system(size: 10.5 * scale, weight: .semibold))
                    .foregroundColor(.white.opacity(0.9))
                Spacer(minLength: 0)
                Text(IslandModel.reasoningNames[model.reasoningIndex])
                    .font(.system(size: 9.5 * scale, weight: .medium, design: .rounded))
                    .foregroundColor(model.effectiveAccent)
            }

            ReasoningSlider(model: model, scale: scale)
                .padding(.top, 2 * scale)

            GeometryReader { geo in
                let knob = 17 * scale
                let usable = max(1, geo.size.width - knob)
                ZStack(alignment: .leading) {
                    ForEach(0..<5, id: \.self) { i in
                        Text(IslandModel.reasoningNames[i])
                            .font(.system(size: 7.8 * scale, weight: i == model.reasoningIndex ? .semibold : .regular))
                            .foregroundColor(i == model.reasoningIndex
                                             ? .white.opacity(0.92)
                                             : .white.opacity(0.34))
                            .fixedSize()
                            .position(x: knob / 2 + usable * CGFloat(i) / 4, y: 5 * scale)
                    }
                }
            }
            .frame(height: 11 * scale)

            Text("温度 \(String(format: "%.2f", model.aiTemperature)) · 越高越发散")
                .font(.system(size: 8 * scale))
                .foregroundColor(.white.opacity(0.3))
        }
        .padding(.horizontal, 13 * scale)
        .padding(.vertical, 12 * scale)
        .frame(width: 216 * scale)
        .background(Color(red: 0.11, green: 0.11, blue: 0.12))
        .preferredColorScheme(.dark)
    }
}
