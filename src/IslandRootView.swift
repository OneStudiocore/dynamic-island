import SwiftUI

struct IslandRootView: View {
    @ObservedObject var model: IslandModel

    private var s: CGFloat { model.screenScale }

    var body: some View {
        let geo = model.geometry
        let shape = IslandShape(topRadius: geo.topRadius, bottomRadius: geo.bottomRadius)
        // 切页只改高度：使用统一的无回弹几何动画，并跟随动画速度/减弱动态设置。
        let rootAnim: Animation = IslandModel.geometrySpring

        let base = ZStack(alignment: .top) {
            Color.clear
            island(geo: geo, shape: shape)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // 界面语言是全局静态值（L10n.lang），切语言时不会自己触发重绘。
        // 这里把语言代码挂成身份，切完语言整棵树按新语言重建一次，
        // 否则「设置里切成英文」只有部分文案会变，另一半还是中文。
        .id(L10n.lang)

        // 离屏逐帧录制：几何由外部逐帧给定，关闭隐式动画，避免逐帧之间再被弹簧插值
        if model.snapshotMode { return AnyView(base) }
        // 收起 ↔ 展开：整块尺寸 / 圆角 / 顶部距离都走同一条弹性动画，有过程不跳变。
        return AnyView(
            base
                // 拖拽底部白条时高度必须逐帧跟手，弹簧动画会让手柄滞后于鼠标，
                // 看起来就是“上下上下地抖”；拖动期间直接关掉隐式动画。
                .animation(model.chatResizing ? nil : rootAnim, value: geo)
                .animation(model.chatResizing ? nil : rootAnim, value: model.panel)
        )
    }

    // MARK: - 液态玻璃岛体

    private func island(geo: IslandGeometry, shape: IslandShape) -> some View {
        ZStack {
            // 紧凑语音云是透明窗口上的独立云朵和长条，不铺整岛玻璃，避免云朵周围出现灰矩形。
            if !model.voicePilotActive {
                // 保持 12 月 20 日已验收的层级：玻璃在黑色渐变下方。
                // 把 clear glass 盖在展开渐变上，会对底部过渡带二次采样并叠加灰 tint，形成雾面。
                glassLayer(shape: shape, geo: geo)
            }
            bodyFill(geo: geo, shape: shape)
            contentLayer(geo: geo)
        }
        .frame(width: geo.size.width, height: geo.size.height)
        .clipShape(shape)
        .overlay {
            if !model.voicePilotActive {
                rim(shape: shape, geo: geo)
            }
        }
        .overlay(sheen(shape: shape))
        // 收起态阴影更轻更贴，避免小胶囊挂着一团黑影；展开态保留纵深；强度可手动调节
        .shadow(color: .black.opacity((model.codingMode ? 0.22 : (model.morphing ? 0.18 : (model.expanded ? 0.42 : 0.26))) * model.shadowStrength),
                radius: (model.codingMode ? 8 : (model.morphing ? 8 : (model.expanded ? 18 : 12))) * s,
                x: 0,
                y: (model.codingMode ? 3 : (model.morphing ? 3 : (model.expanded ? 9 : 5))) * s)
        .opacity(model.panelOpacity)
        .contentShape(shape)
        // 收起态悬停给一个极轻微的放大反馈，让用户知道“这里有反应、可以点”
        .scaleEffect(!model.expanded && model.hovered ? 1.03 : 1.0)
        .animation(.spring(response: 0.34, dampingFraction: 0.72), value: model.hovered)
        // 只在收起态铺一层点击层。展开后这层必须消失，否则会抢走输入框/按钮的第一下点击。
        .overlay {
            if !model.expanded {
                Color.clear
                    .contentShape(shape)
                    .onTapGesture { model.toggleExpanded() }
            }
        }
        .accessibilityElement(children: model.expanded ? .contain : .ignore)
        .accessibilityLabel(L("灵动岛"))
        .accessibilityHint("点一下展开，再点收起")
        .accessibilityAddTraits(model.expanded ? AccessibilityTraits() : .isButton)
        .overlay(alignment: .bottomTrailing) {
            // 锁头浮在面板右下角外侧（在 clipShape 之外，不会被圆角裁切）
            if model.expanded && !model.voicePilotActive && !model.snapshotHideLock {
                lockButton
                    .offset(x: model.lockSize * 0.35, y: model.lockSize * 0.15)
            }
        }
        .offset(x: geo.xOffset, y: geo.topInset)
    }

    // MARK: - 右下角锁头（图标 + 毛玻璃圆形底框）

    private var lockButton: some View {
        Button { model.toggleLock() } label: {
            Image(systemName: model.locked ? "lock.fill" : "lock.open")
                .font(.system(size: 10 * s, weight: .semibold))
                .foregroundColor(model.locked
                                 ? Color(red: 0.45, green: 0.75, blue: 1.0)
                                 : .white.opacity(0.9))
                .frame(width: model.lockSize, height: model.lockSize)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(
                    Circle().strokeBorder(
                        model.locked
                        ? Color(red: 0.45, green: 0.75, blue: 1.0)
                        : Color.white.opacity(0.55),
                        lineWidth: 1)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(model.locked ? L("已锁定：点一下解锁") : L("点一下锁定，灵动岛不会消失"))
        .accessibilityLabel(model.locked ? L("解锁") : L("锁定"))
    }

    /// 上半死黑、下半化开成液态玻璃；AI 面板更高，黑色区域也相应下移

    /// 展开态的「玻璃边圈」宽度：黑体从这个宽度往里收，外圈留一整条透的玻璃。
    /// 以前只有底下那截透，左右两边黑到边，所以有些页看着像「黑块贴在玻璃上」。
    private var panelRing: CGFloat { min(max(model.glassBand, 8), 14) * s }

    /// ② 本体：展开时上半死黑、下半渐变到真透明；收起时纯黑
    @ViewBuilder
    private func bodyFill(geo: IslandGeometry, shape: IslandShape) -> some View {
        // 形变途中岛体还没长开时用纯黑：否则半截胶囊仍挂着展开态的底部渐变，收起时留一圈灰边
        let narrow = geo.size.width < 330 * s
        if model.voicePilotActive {
            // 紧凑语音云的实体由内容层里的云朵/状态条分别绘制，外壳不能再铺一整块黑圆角矩形。
            shape.fill(Color.clear)
        } else if model.codingMode {
            // 控制台双层：底下这层上半死黑、下半完全透明，中间渐变过渡（和主页同一套方案）；
            // 上面的模块黑卡片各自压在这层上，不动。
            shape.fill(LinearGradient(stops: codingStops, startPoint: .top, endPoint: .bottom))
        } else if model.panel == .files && model.partsWorkbenchOpen {
            // 零件工作台：整岛铺纯黑，不走「上黑下透」渐变，避免底部渐变/玻璃边圈和卡片
            // 之间出现一条硬割裂边。
            shape.fill(Color.black)
        } else if model.expanded && !narrow {
            // 所有页签统一：黑体左右下三面各让出 panelRing，外面那圈就始终是透的玻璃边圈。
            // 顶部不留缝，免得最上面露出一条桌面。
            shape.fill(LinearGradient(stops: blackStops(h: geo.size.height),
                                      startPoint: .top, endPoint: .bottom))
        } else {
            shape.fill(Color.black)
        }
    }

    /// ③ 内容层
    /// 内容透明度跟随「当前实际宽度 / 展开稳定宽度」：岛体窄时内容淡出，长开后淡入。
    /// 这样形变途中不会出现"胶囊还很小、里面却塞着 404 宽的整行图标被裁成碎片"的破相。
    private func contentLayer(geo: IslandGeometry) -> some View {
        // 内容按「目标几何」一次性布局好，形变期间不再参与任何布局计算。
        // 动画交给外层的 frame + clipShape：那是 GPU 合成侧的活，
        // 内容树只是被裁剪出来的一块，不用每帧重排、也不用按宽度算透明度。
        let gap = model.collapsedNotchGap
        let lead = model.notchLeadingSlot
        let inset = (gap > 0 && model.collapsedHasContent) ? gap : 0
        // 内容始终按“最终尺寸”布局一次；形变时只用 GPU 缩放整块内容，
        // 不再让三栏文字/卡片跟着中间宽度每帧重新换行排版。
        return GeometryReader { proxy in
            let targetW = max(geo.size.width, 1)
            let targetH = max(geo.size.height, 1)
            // 用户在设置里调小面板时，几何外框会乘 panelScale；内容也必须先按未缩放的
            // 设计尺寸排版，再整体 scale 回来。否则窗口变小了、SwiftUI 内容仍按 1.0
            // 布局，底部和右侧会被 clipShape 裁掉。
            let userScale = max(0.7, CGFloat(model.panelScale))
            // 展开动画一开始就要按用户缩放排版；不能等 morphing 结束再切系数，
            // 否则动画前半段仍是 1.0 大布局被外壳裁切，结束瞬间又缩回去。
            // 代码控制台保留原有“窗口展开、内容 1:1”策略，不套普通面板缩放。
            let usesPanelScale = model.expanded && !model.codingMode
            let layoutScale = usesPanelScale ? userScale : 1
            let layoutW = targetW / layoutScale
            let layoutH = targetH / layoutScale
            let layoutLead = lead / layoutScale
            let layoutInset = inset / layoutScale
            // 形变过程中仍按窗口当前帧 / 目标帧做一次 fit，避免展开动画里内容溢出。
            let fit = min(1, max(0.001, min(proxy.size.width / targetW,
                                             proxy.size.height / targetH)))
            let scale: CGFloat = model.codingMode
                ? 1
                : (!model.expanded
                   ? fit
                   : (model.morphing ? userScale * fit : userScale))
            HStack(spacing: 0) {
                if layoutLead > 0 { NotchLeadingBadge(model: model).frame(width: layoutLead) }
                if layoutInset > 0 { Color.clear.frame(width: layoutInset) }
                content(geo: geo)
                    .frame(width: layoutW - layoutLead - layoutInset,
                           height: layoutH,
                           alignment: .top)
            }
            .frame(width: layoutW, height: layoutH, alignment: .leading)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
            .transaction { $0.animation = nil }
            .allowsHitTesting(model.expanded)
    }

    private func contentOpacity(currentWidth: CGFloat) -> Double {
        guard model.expanded else { return 0.72 }
        let low = 210 * s
        let high = 330 * s
        let ramp = min(1.0, max(0.0, Double((currentWidth - low) / (high - low))))
        return pow(ramp, 1.4)
    }

    /// 液态玻璃独立成层，并且**不参与逐帧形变**。
    ///
    /// 掉帧的根因不是玻璃本身，而是它之前挂在 `.background` 上：
    /// 岛体 frame / 圆角每一帧都在插值，玻璃就得跟着每一帧按新轮廓重采样背景，
    /// 面积越大越贵。这里把玻璃固定为目标几何的尺寸、禁用动画，
    /// 外面的 `clipShape` 照常弹性形变 —— 可见区域仍是被裁剪出来的那块玻璃，
    /// 材质、反光、边缘折射全都在，但动画期间不用反复重算采样区。
    private func glassLayer(shape: IslandShape, geo: IslandGeometry) -> some View {
        IslandGlassLayer(width: geo.size.width,
                         height: geo.size.height,
                         topRadius: shape.topRadius,
                         bottomRadius: shape.bottomRadius,
                         strength: model.glassStrength,
                         expanded: model.expanded,
                         // 流式输出/形变期间不复算交互高光：这时面板每帧都有内容变化，
                         // 再让玻璃跟着指针做动态高光，等于让最贵的一层每帧重算。
                         interactive: !model.morphing && !model.streamingHot,
                         // 展开态沿用旧版近黑 tint 且不叠加顶部描边高光，避免大面积灰雾；
                         // 新增的亮度/高光调节只作用于小面积收起胶囊。
                         tintLuma: model.expanded ? 0 : model.glassTintLuma,
                         highlight: model.expanded ? 0 : model.glassHighlight)
            .equatable()
            .frame(width: geo.size.width, height: geo.size.height)
            .transaction { $0.animation = nil }
            .allowsHitTesting(false)
    }

    /// 控制台背景层：上 40% 死黑，40%→94% 过渡，最后完全透明
    private var codingStops: [Gradient.Stop] {
        [
            .init(color: .black, location: 0.00),
            .init(color: .black, location: 0.40),
            .init(color: .black.opacity(0.92), location: 0.52),
            .init(color: .black.opacity(0.72), location: 0.62),
            .init(color: .black.opacity(0.44), location: 0.72),
            .init(color: .black.opacity(0.18), location: 0.82),
            .init(color: .black.opacity(0.00), location: 0.94)
        ]
    }

    /// 全页面统一的一套「上黑下透」渐变：过渡带用**绝对高度**算，不再用百分比。
    /// 百分比的问题是每页高度不同 ——— 主页 283、控制台 745，同一个 0.46 落下去
    /// 一个是 130pt、一个是 340pt，看着就像有的页过渡到了底、有的页只透了一点点。
    /// 现在每页的过渡带都是底下固定的那一截，逐页换页时观感是连着的。
    private func blackStops(h: CGFloat) -> [Gradient.Stop] {
        // 最后 ring 那一截留全透：底部那圈玻璃边就永远是玻璃，不会被半透的黑糊成灰。
        let ring = panelRing
        let avail = max(1, h - ring)
        let fade = min(avail * 0.6, 150 * s)      // 过渡带高度（点）
        let solid = max(0, avail - fade)
        return [
            .init(color: .black, location: 0.00),
            .init(color: .black, location: solid / h),
            .init(color: .black.opacity(0.90), location: (solid + fade * 0.22) / h),
            .init(color: .black.opacity(0.58), location: (solid + fade * 0.46) / h),
            .init(color: .black.opacity(0.24), location: (solid + fade * 0.72) / h),
            .init(color: .black.opacity(0.00), location: avail / h)
        ]
    }

    /// 玻璃边缘的镜面反光（液态玻璃最典型的特征）
    private func rim(shape: IslandShape, geo: IslandGeometry) -> some View {
        shape.stroke(
            LinearGradient(
                stops: [
                    .init(color: .white.opacity(0.30 * model.rimBrightness), location: 0.0),
                    .init(color: .white.opacity(0.05 * model.rimBrightness), location: 0.38),
                    .init(color: .white.opacity(0.04 * model.rimBrightness), location: 0.62),
                    .init(color: .white.opacity(0.22 * model.rimBrightness), location: 1.0)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            lineWidth: 1
        )
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
    }

    /// 展开态是死黑，不出任何白色高光；收起态只留一丝极淡的顶部反光
    @ViewBuilder
    private func sheen(shape: IslandShape) -> some View {
        if !model.expanded && !model.codingMode {
            shape.fill(
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity((model.hovered ? 0.10 : 0.05) * model.sheenStrength), location: 0.0),
                        .init(color: .clear, location: 0.45)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .blendMode(.plusLighter)
            .allowsHitTesting(false)
        }
    }

    // MARK: - 内容

    @ViewBuilder
    private func content(geo: IslandGeometry) -> some View {
        if model.cameraMirrorOpen {
            CameraMirrorView(model: model)
        } else if let transient = model.transient {
            switch transient {
            case .volume:
                VolumeHUD(model: model)
            case .clipboard:
                ClipboardToast(model: model)
            case .timerDone:
                TimerDoneView(model: model)
            case .live(let event):
                LiveActivityPill(model: model, event: event)
            case .notice(let text):
                NoticeView(model: model, text: text)
            }
        } else if model.expanded {
            if model.voicePilotActive {
                VoicePilotCompactView(model: model)
            } else {
                ExpandedView(model: model, geo: geo)
            }
        } else if model.timer.running {
            TimerPill(model: model)
        } else if let np = model.nowPlaying {
            MusicPill(model: model, np: np)
        } else {
            IdleNotch(model: model)
        }
    }
}
