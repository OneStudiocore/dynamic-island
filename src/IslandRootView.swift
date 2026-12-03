import SwiftUI

struct IslandRootView: View {
    @ObservedObject var model: IslandModel

    private var s: CGFloat { model.screenScale }

    var body: some View {
        let geo = model.geometry
        let shape = IslandShape(topRadius: geo.topRadius, bottomRadius: geo.bottomRadius)
        // 切页只改高度：用不反弹的弹簧，避免高度在目标值上下“窜”一下
        let rootAnim: Animation = model.reduceMotion
            ? .easeOut(duration: 0.18)
            : .spring(response: 0.38 * model.animationSpeed, dampingFraction: 1.0, blendDuration: 0.18)

        let base = ZStack(alignment: .top) {
            Color.clear
            island(geo: geo, shape: shape)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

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
            // 代码控制台是整块不透明深色面板，底下的液态玻璃/折射完全被盖住。
            // 这时候还铺 1248×828 的 glassEffect 只会白烧 GPU，直接省掉。
            if !model.codingMode {
                glassLayer(shape: shape, geo: geo)
            }
            bodyFill(geo: geo, shape: shape)
            contentLayer(geo: geo)
        }
        .frame(width: geo.size.width, height: geo.size.height)
        .clipShape(shape)
        .overlay(rim(shape: shape, geo: geo))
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
            if model.expanded && !model.snapshotHideLock {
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

    /// ② 本体：展开时上半死黑、下半渐变到真透明；收起时纯黑
    @ViewBuilder
    private func bodyFill(geo: IslandGeometry, shape: IslandShape) -> some View {
        // 形变途中岛体还没长开时用纯黑：否则半截胶囊仍挂着展开态的底部渐变，收起时留一圈灰边
        let narrow = geo.size.width < 330 * s
        if model.codingMode {
            shape.fill(Color.black)
        } else if model.expanded && !narrow {
            shape.fill(LinearGradient(stops: blackStops, startPoint: .top, endPoint: .bottom))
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
            // 控制台用“窗口展开”而不是整块缩小：内容始终保持 1:1，
            // 形变过程只靠外层裁切逐步露出中栏和右栏，文字不会先变成蚂蚁大小。
            let scale = model.codingMode ? 1 : min(1, max(0.001, min(proxy.size.width / targetW,
                                                                     proxy.size.height / targetH)))
            HStack(spacing: 0) {
                if lead > 0 { NotchLeadingBadge(model: model).frame(width: lead) }
                if inset > 0 { Color.clear.frame(width: inset) }
                content(geo: geo)
                    .frame(width: geo.size.width - lead - inset, height: geo.size.height, alignment: .top)
            }
            .frame(width: targetW, height: targetH, alignment: .leading)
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

    /// ① 官方 Liquid Glass，只保留在「边缘带」：中间整块挖空 → 内部永远像素级透明
    /// 官方 Liquid Glass 整块套上：展开 clear 变体、收起 regular，任何状态都同一套材质
    private func glassBackdrop(shape: IslandShape) -> some View {
        shape.fill(Color.clear)
            .glassEffect(glass, in: shape)
    }

    /// 液态玻璃独立成层，并且**不参与逐帧形变**。
    ///
    /// 掉帧的根因不是玻璃本身，而是它之前挂在 `.background` 上：
    /// 岛体 frame / 圆角每一帧都在插值，玻璃就得跟着每一帧按新轮廓重采样背景，
    /// 面积越大越贵。这里把玻璃固定为目标几何的尺寸、禁用动画，
    /// 外面的 `clipShape` 照常弹性形变 —— 可见区域仍是被裁剪出来的那块玻璃，
    /// 材质、反光、边缘折射全都在，但动画期间不用反复重算采样区。
    private func glassLayer(shape: IslandShape, geo: IslandGeometry) -> some View {
        glassBackdrop(shape: shape)
            .frame(width: geo.size.width, height: geo.size.height)
            .transaction { $0.animation = nil }
            .allowsHitTesting(false)
    }

    private var blackStops: [Gradient.Stop] {
        // 主页 / 启动台内容更满，黑色区域再往下压一点，底部文字才不发灰
        if model.panel == .home || model.panel == .launcher {
            return [
                .init(color: .black, location: 0.00),
                .init(color: .black, location: 0.50),
                .init(color: .black.opacity(0.94), location: 0.60),
                .init(color: .black.opacity(0.58), location: 0.72),
                .init(color: .black.opacity(0.28), location: 0.86),
                .init(color: .black.opacity(0.12), location: 1.00)
            ]
        }
        if model.panel.tall {
            return [
                .init(color: .black, location: 0.00),
                .init(color: .black, location: 0.50),
                .init(color: .black.opacity(0.94), location: 0.60),
                .init(color: .black.opacity(0.56), location: 0.72),
                .init(color: .black.opacity(0.26), location: 0.86),
                .init(color: .black.opacity(0.10), location: 1.00)
            ]
        }
        return [
            .init(color: .black, location: 0.00),
            .init(color: .black, location: 0.46),
            .init(color: .black.opacity(0.94), location: 0.56),
            .init(color: .black.opacity(0.54), location: 0.70),
            .init(color: .black.opacity(0.24), location: 0.86),
            .init(color: .black.opacity(0.10), location: 1.00)
        ]
    }

    private var glass: Glass {
        // 展开态用 clear 变体：底部是真透明，不糊成毛玻璃
        let base: Glass = model.expanded ? .clear : .regular
        let tint = model.glassStrength * (model.expanded ? 0.25 : 1.0)
        return base
            .tint(Color(red: 0.03, green: 0.04, blue: 0.06).opacity(tint))
            // 高光跟随鼠标保留，只在形变那零点几秒暂时关闭：
            // 这时轮廓在快速变化，交互高光只会逼它多做无用功。
            .interactive(!model.morphing)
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
            ExpandedView(model: model, geo: geo)
        } else if model.timer.running {
            TimerPill(model: model)
        } else if let np = model.nowPlaying {
            MusicPill(model: model, np: np)
        } else {
            IdleNotch(model: model)
        }
    }
}
