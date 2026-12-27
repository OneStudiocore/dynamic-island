import SwiftUI
import AppKit

/// 设置 · 光感调试：把「纯黑上液态玻璃看不见」这件事变成能拖的参数。
///
/// 为什么单列一页：液态玻璃是折射材质，靠采样背后像素工作。
/// 纯黑背景没有可折射的信息，折射、模糊、饱和度增强三条同时失效，
/// 剩下只有圆角处那一点点镜面高光 —— 所以「看不见」不是 bug，是前提不成立。
/// 这里给两个补光参数，拖到满意后点「复制代码」，值已经写进 IslandModel。
struct GlassTunerCard: View {
    @ObservedObject var model: IslandModel
    @State private var backdrop: Backdrop = .black
    @State private var copied = false

    enum Backdrop: Int, CaseIterable {
        case black, dark, light, wallpaper

        var title: String {
            switch self {
            case .black: return "纯黑"
            case .dark: return "深灰"
            case .light: return "浅灰"
            case .wallpaper: return "壁纸"
            }
        }
    }

    var body: some View {
        SettingsCard(title: L("光感调试 · 液态玻璃"), anchor: "a.glass") {
            preview
            backdropPicker

            SliderRow(label: L("注入亮度"),
                      hint: L("往玻璃里垫的基准亮度。0 = 原来的近黑 tint（纯黑上必然看不见），0.08~0.20 才开始能读出材质"),
                      value: model.glassTintLuma, range: 0...1, format: "%.2f") { v in
                model.glassTintLuma = v
                model.saveSettings()
                copied = false
            }

            SliderRow(label: L("顶部高光"),
                      hint: L("只描上边缘的 1px 镜面反射。纯黑场景下这是唯一能读出边界的笔画，0.10~0.25 比较克制"),
                      value: model.glassHighlight, range: 0...0.5, format: "%.2f") { v in
                model.glassHighlight = v
                model.saveSettings()
                copied = false
            }

            SliderRow(label: L("玻璃浓度"),
                      hint: L("官方 glassEffect 的 tint 透明度，越大越压暗"),
                      value: model.glassStrength, range: 0.0...0.6, format: "%.2f") { v in
                model.glassStrength = v
                model.saveSettings()
                copied = false
            }

            HStack(spacing: 8) {
                ExtensionButton(title: L("复制当前值")) {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(code, forType: .string)
                    copied = true
                }
                ExtensionButton(title: L("归零重来")) {
                    model.glassTintLuma = 0
                    model.glassHighlight = 0
                    model.saveSettings()
                    copied = false
                }
                Spacer()
                Text(copied ? L("已复制") : L("拖到满意再复制"))
                    .font(.system(size: 10.5))
                    .foregroundColor(.white.opacity(copied ? 0.72 : Tokens.A.faint))
            }

            if model.glassTintLuma < 0.02 && model.glassHighlight < 0.02 {
                Text(L("两个值都是 0：纯黑档下应该完全看不见玻璃。这就是你现在的问题，不是调错了。"))
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(Tokens.A.tertiary))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: 预览

    private var preview: some View {
        ZStack {
            backdropView
            IslandGlassLayer(width: 330,
                             height: 112,
                             topRadius: 22,
                             bottomRadius: 26,
                             strength: model.glassStrength,
                             expanded: model.expanded,
                             interactive: false,
                             tintLuma: model.glassTintLuma,
                             highlight: model.glassHighlight)
                .equatable()
        }
        .frame(width: 356, height: 132)
        .clipShape(RoundedRectangle(cornerRadius: Tokens.R.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.R.card, style: .continuous)
                .strokeBorder(Tokens.S.stroke, lineWidth: 0.7)
        )
    }

    @ViewBuilder
    private var backdropView: some View {
        switch backdrop {
        case .black:
            Color.black
        case .dark:
            Color(white: 0.20)
        case .light:
            Color(white: 0.58)
        case .wallpaper:
            if let img = Self.desktopWallpaper {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Color(white: 0.32)
            }
        }
    }

    /// 当前桌面壁纸；取不到就退回中灰
    private static var desktopWallpaper: NSImage? {
        guard let url = NSWorkspace.shared.desktopImageURL(for: NSScreen.main ?? NSScreen.screens.first ?? NSScreen()) else {
            return nil
        }
        return NSImage(contentsOf: url)
    }

    // MARK: 背景切换

    private var backdropPicker: some View {
        HStack(spacing: 6) {
            Text(L("预览背景"))
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(Tokens.A.tertiary))
            ForEach(Backdrop.allCases, id: \.rawValue) { item in
                Button {
                    backdrop = item
                } label: {
                    Text(L(item.title))
                        .font(.system(size: 10.5, weight: backdrop == item ? .semibold : .regular))
                        .foregroundColor(.white.opacity(backdrop == item ? Tokens.A.primary : Tokens.A.tertiary))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: Tokens.R.chip, style: .continuous)
                                .fill(Color.white.opacity(backdrop == item ? 0.12 : 0.05))
                        )
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }

    // MARK: 代码

    private var code: String {
        """
        // 玻璃光感（设置 → 外观与尺寸 → 光感调试）
        model.glassStrength   = \(String(format: "%.2f", model.glassStrength))
        model.glassTintLuma   = \(String(format: "%.2f", model.glassTintLuma))
        model.glassHighlight  = \(String(format: "%.2f", model.glassHighlight))
        """
    }
}
