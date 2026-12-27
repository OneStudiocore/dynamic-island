import AppKit
import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

enum IslandPanel: String, CaseIterable, Identifiable {
    case home, launcher, files, music, timer, clipboard, chat, todo, notes

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .home: return "house.fill"
        case .launcher: return "square.grid.2x2.fill"
        case .files: return "tray.and.arrow.down.fill"
        case .music: return "music.note"
        case .timer: return "timer"
        case .clipboard: return "doc.on.clipboard"
        case .chat: return "sparkles"
        case .todo: return "checklist"
        case .notes: return "note.text"
        }
    }

    var title: String {
        switch self {
        case .home: return L("主页")
        case .launcher: return L("应用启动台")
        case .files: return L("文件暂存")
        case .music: return L("正在播放")
        case .timer: return L("计时器")
        case .clipboard: return L("剪贴板")
        case .chat: return L("本地 AI")
        case .todo: return L("待办事项")
        case .notes: return L("速记")
        }
    }

    /// 需要加高面板的页签
    var tall: Bool {
        switch self {
        case .home, .launcher, .files, .chat, .todo, .notes: return true
        case .music, .timer, .clipboard: return false
        }
    }
}

/// 顶部工具栏浮层菜单
enum HeaderMenuKind {
    case none
    case tabs      // 其余页签
    case actions   // 摄像头 / 设置 / 关于 / 退出
}

enum Transient: Equatable {
    case volume
    case clipboard
    case timerDone
    case live(LiveEvent)
    case notice(String)
}

struct TimerState: Equatable {
    var running = false
    var total: TimeInterval = 300
    var remaining: TimeInterval = 300

    var progress: Double {
        guard total > 0 else { return 0 }
        return min(max(1 - remaining / total, 0), 1)
    }
}

struct IslandGeometry: Equatable {
    var size: CGSize
    var topInset: CGFloat
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    /// 刘海屏上为让相机空隙居中而整体横移的量（SwiftUI 点）
    var xOffset: CGFloat = 0
}

/// 顶部硬件形态：无刘海普通 Mac / 刘海屏 / 灵动岛屏
/// 展开面板的尺寸来源。
///
/// 以前 `geometry` 里每个面板的 h 都是一个孤立的手写数字，内容一改就悄悄溢出，
/// 主页被切掉 27pt、模型下拉被切掉一截，都是这么来的。
/// 现在只维护「内容区需要多高」，外壳高度（顶栏 / 分隔线 / 内边距 / 段间距）只写一次，
/// 面板总高一律由两者相加得出。
/// AI 面板里的工作扩展页：技能商店 / 定时任务。
enum WorkHubMode: Equatable {
    case skills
    case scheduled
    /// 本机别处正在跑的编码代理（Claude Code / Codex / DSH）
    case external
    /// Agent 授权、备份恢复与审计记录
    case agent
    /// 系统权限、本地服务与资源体检
    case health
    /// 面向新用户的三个安全示例流程
    case samples
    /// v1.7 自动化配方与快捷动作
    case recipes
    /// 本地视觉模型 + GUI 工具的受控操控入口
    case visionPilot
}

enum PanelMetrics {
    /// 各面板内容区的设计高度（不含外壳）。数值与 ExpandedViews.content 的布局一一对应。
    enum Content {
        static let launcher: CGFloat = 387
        static let chat: CGFloat = 353
        /// 代码控制台：三栏布局，主对话在中间，左右各留一条辅助栏
        static let coding: CGFloat = 680
        static let files: CGFloat = 275
        /// 工作台菜单态：左文件列表 + 右操作按钮 + 添加/隔空投送两行
        static let workbench: CGFloat = 305
        /// 工作台操作页：左文件列表 + 右源文件/格式进度/产出
        static let filesOp: CGFloat = 310
        /// 待办：空/少量时按行数收缩，最多到 8 行（实测一行含间距 33.5）
        static let todoMax: CGFloat = 324
        static let notes: CGFloat = 295

        /// 速记内容高：随「可见行数」长，最多到 295；一行字也别留一大块空面板
        static func notes(lines n: Int) -> CGFloat {
            let clamped = max(1, min(n, 14))
            return min(notes, max(96, 62 + CGFloat(clamped) * 16))
        }

        /// 待办内容高：输入行 26 + 间距 8 + N 行（23 + 4 间距）+ 页脚 19
        static func todo(rows n: Int, hasFooterButton: Bool) -> CGFloat {
            let footer: CGFloat = hasFooterButton ? 19 : 12
            guard n > 0 else { return 25 + 8 + 44 + 8 + footer }   // 44 = 空态提示块
            // 实测：一行 29 + 行间 4 = 33.5 的步进（含字号 10.5 与上下 5pt 内边距）
            let list = CGFloat(min(n, 8)) * 33.5 - 4
            return min(todoMax, 25 + 8 + list + 8 + footer)
        }

        /// 剪贴板内容高：每行 22，行间 4，页脚 17；空态 44
        static func clipboard(rows n: Int) -> CGFloat {
            guard n > 0 else { return 44 }
            let list = CGFloat(min(n, 4)) * 22 + CGFloat(min(n, 4) - 1) * 4
            return max(56, min(standard, list + 17))
        }
        /// 主页两排：124 + 100，排间 8pt；底部只留 2pt，去掉最后一条空带。
        static let home: CGFloat = 232
        /// 音乐：三列（播放卡 / 歌词 / 播放列表），比单卡片高得多
        static let music: CGFloat = 186
        /// 计时 / 剪贴板这类单卡片面板
        static let standard: CGFloat = 127

        /// Skydive 风格紧凑操控条：顶部居中的宽胶囊，4K 下保持舒适可读宽度。
        static let voicePilotWidth: CGFloat = 420
        static let voicePilotInput: CGFloat = 46
        static let voicePilotStatus: CGFloat = 28

        static func voicePilotAnswerHeight(_ text: String) -> CGFloat {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return 0 }
            let horizontalPadding: CGFloat = 26
            let textWidth = voicePilotWidth - 32 - horizontalPadding
            let font = NSFont.systemFont(ofSize: 12.5, weight: .regular)
            let rect = (trimmed as NSString).boundingRect(
                with: CGSize(width: max(80, textWidth), height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font],
                context: nil
            )
            let lineHeight: CGFloat = 16
            let lines = min(4, max(1, ceil(rect.height / lineHeight)))
            return ceil(lines * lineHeight + 18)
        }

        static func voicePilotHeight(answer: String) -> CGFloat {
            var h: CGFloat = 10 + voicePilotInput + 8
                + voicePilotStatus + 12
            let answerH = voicePilotAnswerHeight(answer)
            if answerH > 0 { h += 8 + answerH }
            return h.rounded()
        }
    }

    // 外壳（ExpandedViews.content 里写死的那些数）
    static let topPad: CGFloat = 12
    static let bottomPad: CGFloat = 16
    /// 聊天缩放条的底部间距。按 12pt 热区计算，2pt 是几何居中值；
    /// 外框底部描边和投影会影响视觉重心，真机微调为 3pt。
    static let chatResizeHandleBottomPad: CGFloat = 3
    /// 主页只把「底部」收干净；顶部必须和其他面板一样，
    /// 否则顶栏切页时整条菜单会上下跳 6pt（主页 6、别的页 12）。
    static let homeTopPad: CGFloat = 12
    /// 底部留 8pt：第二排卡片的下沿以前正好贴在岛的圆角上，
    /// 「还有 3 项」这种末行会被圆角削掉半个字，看起来像被裁了。
    static let homeBottomPad: CGFloat = 8
    static let header: CGFloat = 24
    static let divider: CGFloat = 0.8
    static let gap: CGFloat = 6
    /// 顶栏 + 分隔线 + 两段间距 + 上下内边距 = 64.8
    static var chrome: CGFloat { topPad + bottomPad + header + divider + gap * 2 }
    static var homeChrome: CGFloat { homeTopPad + homeBottomPad + header + divider + gap * 2 }

    /// 面板总高 = 内容 + 外壳（取整到整点，避免半像素描边发虚）
    static func height(_ content: CGFloat) -> CGFloat { height(content, chrome: chrome) }
    static func height(_ content: CGFloat, chrome: CGFloat) -> CGFloat { (content + chrome).rounded() }
    static var homeHeight: CGFloat { height(Content.home, chrome: homeChrome) }

    /// 给一个面板总高，真正能放内容的净高
    static func room(_ height: CGFloat) -> CGFloat { height - chrome }
}

extension PanelMetrics {
    /// 自查表：每个面板的总高、净高、内容设计高、余量。
    /// 用 `--layout-audit` 启动会打印这张表；改了某个面板的内容就重跑一次，
    /// 余量变成负数就是又要被圆角切了。
    static func auditReport() -> String {
        let rows: [(String, CGFloat)] = [
            ("home", Content.home),
            ("launcher", Content.launcher),
            ("chat", Content.chat),
            ("coding", Content.coding),
            ("files", Content.files),
            ("todo", Content.todo(rows: 8, hasFooterButton: true)),
            ("notes", Content.notes),
            ("clipboard(4)", Content.clipboard(rows: 4)),
            ("music/timer", Content.standard)
        ]
        var out = "panel                    h      room   content   slack"
        for (name, content) in rows {
            let isHome = name == "home"
            let h = isHome ? homeHeight : height(content)
            let room = isHome ? (homeHeight - homeChrome) : self.room(h)
            let slack = room - content
            let pad = String(repeating: " ", count: max(1, 24 - name.count))
            out += "\n\(name)\(pad)\(String(format: "%.1f", h))   \(String(format: "%.1f", room))   \(String(format: "%.1f", content))   \(String(format: "%.1f", slack))\(slack < 0 ? "  ⚠ 溢出" : "")"
        }
        return out
    }
}

enum DeviceKind {
    case standard
    case notch
    case dynamicIsland
}

/// 显示屏精确档案：原生像素、逻辑点（2x）、顶部形态。
/// 用于按机型精准适配，保证岛体与屏幕完全契合。
struct DisplayProfile {
    let nativeWidth: Int        // 物理像素（横）
    let nativeHeight: Int       // 物理像素（纵）
    let pointWidth: CGFloat    // 逻辑点（横）
    let pointHeight: CGFloat   // 逻辑点（纵）
    let backingScale: CGFloat
    let form: DeviceKind
    let touch: Bool
    /// 顶部相机遮挡的宽、高（逻辑点）；无刘海为 0
    var notchWidth: CGFloat = 0
    var notchHeight: CGFloat = 0

    /// 已知机型精确档案（按原生像素匹配）
    static let known: [DisplayProfile] = [
        // 2026.10 PROLED XDR 触控 + 灵动岛
        DisplayProfile(nativeWidth: 3024, nativeHeight: 1986, pointWidth: 1512, pointHeight: 993,
                       backingScale: 2, form: .dynamicIsland, touch: true),
        DisplayProfile(nativeWidth: 3472, nativeHeight: 2266, pointWidth: 1736, pointHeight: 1133,
                       backingScale: 2, form: .dynamicIsland, touch: true),
        // 2026.03 Liquid Retina XDR 刘海（无触控）：14" 185×32 / 16" 220×38
        DisplayProfile(nativeWidth: 3024, nativeHeight: 1964, pointWidth: 1512, pointHeight: 982,
                       backingScale: 2, form: .notch, touch: false,
                       notchWidth: 185, notchHeight: 32),
        DisplayProfile(nativeWidth: 3456, nativeHeight: 2234, pointWidth: 1728, pointHeight: 1117,
                       backingScale: 2, form: .notch, touch: false,
                       notchWidth: 220, notchHeight: 38),
        // MacBook Air 13.6 / 15.3（M2 起）：原生 2560×1664 / 2880×1864，刘海约屏宽 12.2%
        DisplayProfile(nativeWidth: 2560, nativeHeight: 1664, pointWidth: 1280, pointHeight: 832,
                       backingScale: 2, form: .notch, touch: false,
                       notchWidth: 176, notchHeight: 32),
        DisplayProfile(nativeWidth: 2880, nativeHeight: 1864, pointWidth: 1440, pointHeight: 932,
                       backingScale: 2, form: .notch, touch: false,
                       notchWidth: 196, notchHeight: 32)
    ]

    static func match(nativeWidth: Int, nativeHeight: Int) -> DisplayProfile? {
        known.first { $0.nativeWidth == nativeWidth && $0.nativeHeight == nativeHeight }
    }
}

@MainActor
final class IslandModel: ObservableObject {
    private static var motionSpeed: Double {
        let value = UserDefaults.standard.object(forKey: "tune.animSpeed") as? Double ?? 1.0
        return min(1.5, max(0.5, value))
    }

    private static var prefersReducedMotion: Bool {
        UserDefaults.standard.object(forKey: "tune.reduceMotion") as? Bool ?? false
    }

    /// 面板尺寸/位置主动画：比旧参数更收一点，减少末尾轻微回弹和拖尾。
    static var spring: Animation {
        prefersReducedMotion
            ? .easeOut(duration: 0.18)
            : .spring(response: 0.34 * motionSpeed, dampingFraction: 0.94, blendDuration: 0.16)
    }

    /// 页内切换、卡片/侧栏展开：短而稳，避免内容比外壳晚半拍。
    static var quick: Animation {
        prefersReducedMotion
            ? .easeOut(duration: 0.14)
            : .spring(response: 0.29 * motionSpeed, dampingFraction: 0.94)
    }

    /// 岛内下拉开关：用苹果给系统控件的 snappy 档，短、稳、几乎不回弹。
    static var menuSpring: Animation {
        prefersReducedMotion
            ? .easeOut(duration: 0.12)
            : .snappy(duration: 0.21 * motionSpeed, extraBounce: 0.01)
    }

    /// 浮层背板淡入比卡片更短，避免整块面板先暗一下再亮起来
    static var menuScrim: Animation {
        prefersReducedMotion
            ? .linear(duration: 0.08)
            : .easeOut(duration: 0.12 * motionSpeed)
    }

    /// 岛体外框形变专用：高度动画不使用回弹，避免底边在目标高度附近上下窜。
    static var geometrySpring: Animation {
        prefersReducedMotion
            ? .easeOut(duration: 0.16)
            : .spring(response: 0.34 * motionSpeed, dampingFraction: 1.0, blendDuration: 0.14)
    }

    /// 任务岛：本地模型提出的任务与授权单都在这里
    let taskEngine = TaskEngine()
    @Published var showTaskShelf = false

    /// 实时活动：电源 / 蓝牙 / 麦克风的系统状态变化
    private let liveCenter = LiveActivityCenter()

    init() {
        taskEngine.requestKeyboard = { [weak self] in self?.onNeedKeyboard?() }
        loadChatHistory()
        startLiveActivities()
        startExtensions()
        primeCloudCatalog()
        // 启动后把填过 Key 的服务商拉一遍，清单永远来自厂商
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.refreshAllCloudModels()
        }
        // 调试入口：带这个环境变量启动就直接落在任务层
        if ProcessInfo.processInfo.environment["ISLAND_TASKS"] == "1" {
            pinned = true
            panel = .chat
            showTaskShelf = true
        }
        // 端到端自检：带这个变量启动就自动建一条任务并立刻跑一次
        if ProcessInfo.processInfo.environment["ISLAND_TASKS_DEMO"] == "1" {
            let engine = taskEngine
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                engine.draft = "每 5 分钟看看下载文件夹"
                engine.createFromDraft()
                if let id = engine.tasks.first?.id { engine.runNow(id) }
            }
        }
        // 自检：拆不干净的句子应该被挂起、进「问豆包」
        if ProcessInfo.processInfo.environment["ISLAND_TASKS_ASK"] == "1" {
            let engine = taskEngine
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                engine.draft = "每周备份一下照片"
                engine.submitDraft()
            }
        }
    }

    @Published var screenScale: CGFloat = 1.1
    @Published var windowSize: CGSize = CGSize(width: 760, height: 480)

    /// 岛背后那块壁纸的亮度（0 暗 – 1 亮）。亮壁纸才会给主页卡片压深色底，暗壁纸维持原样。
    @Published var backdropLuma: Double = 0

    /// 主页卡片的深色底强度：亮度 0.62 以下一律不加，越白压得越重，上限 0.72
    var homeCardScrim: Double {
        guard backdropLuma > 0.62 else { return 0 }
        return min(0.72, (backdropLuma - 0.62) / 0.38 * 0.72)
    }

    private var backdropWatch: Timer?
    private var backdropRequestKey: String?

    /// 量一次岛背后那块壁纸的亮度；换壁纸、展开主页时调用。
    /// 大图解码放到后台，避免展开动画第一帧被壁纸 IO/缩放卡住。
    func refreshBackdropLuma() {
        if let debug = BackdropTone.debugOverride() {
            if abs(debug - backdropLuma) > 0.01 { backdropLuma = debug }
            return
        }

        guard let screen = NSScreen.main else { return }
        let band = CGRect(x: screen.frame.midX - 320, y: screen.frame.maxY - 360,
                          width: 640, height: 300)
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else {
            if abs(backdropLuma) > 0.01 { backdropLuma = 0 }
            return
        }

        let frame = screen.frame
        let key = BackdropTone.cacheKey(url: url, screenFrame: frame, rect: band)
        if let cached = BackdropTone.cachedLuma(forKey: key) {
            if abs(cached - backdropLuma) > 0.01 { backdropLuma = cached }
            return
        }
        guard backdropRequestKey != key else { return }
        backdropRequestKey = key

        DispatchQueue.global(qos: .utility).async {
            let value = BackdropTone.luma(url: url, screenFrame: frame, rect: band)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.backdropRequestKey == key else { return }
                self.backdropRequestKey = nil
                if abs(value - self.backdropLuma) > 0.01 {
                    self.backdropLuma = value
                }
            }
        }
    }

    /// 主页露着的时候低频复查，换了壁纸不用重开 App
    func startBackdropWatch() {
        refreshBackdropLuma()
        guard backdropWatch == nil else { return }
        backdropWatch = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in
            // Timer 挂在主 RunLoop；显式回主线程调用 MainActor 方法，消除跨 actor 调用。
            Task { @MainActor [weak self] in self?.refreshBackdropLuma() }
        }
    }

    func stopBackdropWatch() {
        backdropWatch?.invalidate()
        backdropWatch = nil
    }

    // 顶部硬件适配（repositionIsland 时按当前屏幕写入）
    @Published var deviceKind: DeviceKind = .standard
    /// 顶部刘海/灵动岛的高度（屏幕逻辑点，未乘 screenScale）
    @Published var topCutout: CGFloat = 0
    /// 顶部相机遮挡的宽度（屏幕逻辑点）；0 = 没有遮挡
    @Published var notchWidth: CGFloat = 0
    /// 是否存在顶部遮挡
    var hasTopCutout: Bool { topCutout > 0.5 }

    /// 收起态要躲开的相机宽度（SwiftUI 点，已乘 screenScale）；0 = 不用躲
    var collapsedNotchGap: CGFloat {
        // 刘海和「灵动岛」机型都可能压着摄像头；没有实测遮挡（notchWidth=0）时自然为 0
        guard effectiveDeviceKind != .standard, !expanded else { return 0 }
        // 手动切到刘海模式（普通屏预览）时按 14" 的 185pt 演练
        let width = notchWidth > 1 ? notchWidth : (forceNotchMode ? 185 : 0)
        guard width > 1 else { return 0 }
        // 相机是硬件尺寸，单位就是 pt，不能跟着界面缩放走，否则小屏会把文字重新塞回相机下面
        return width
    }

    /// 收起态是否真的有内容要躲（没内容时让黑条自然藏在相机后面就行）
    var collapsedHasContent: Bool {
        transient != nil || timer.running || nowPlaying != nil || cameraMirrorOpen
    }

    /// 刘海态左右分栏：相机左边放一个状态图标，文字全部挪到相机右边。
    /// 镜子要拍相机本身，不参与分栏。
    var isNotchSplit: Bool {
        collapsedNotchGap > 0 && collapsedHasContent && !cameraMirrorOpen
    }

    /// 分栏时相机左侧图标槽的宽度（SwiftUI 点）
    var notchLeadingSlot: CGFloat { isNotchSplit ? 32 * screenScale : 0 }

    /// 机型是否为 MacBook（笔记本：刘海/灵动岛在屏幕顶部，需要把内容向下避让）
    private static let hardwareIsMacBook = detectMacBook()

    #if DEBUG
    /// 诊断缝：离屏模拟 MacBook 机型（生产不编译）
    var debugForceMacBook: Bool? = nil
    #endif

    var isMacBook: Bool {
        #if DEBUG
        if let forced = debugForceMacBook { return forced }
        #endif
        return Self.hardwareIsMacBook
    }

    /// 读取 hw.model 机型标识，如 MacBookPro18,3 / MacBookAir10,1 / Mac14,3
    private static func detectMacBook() -> Bool {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var machine = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &machine, &size, nil, 0)
        let model = String(cString: machine)
        return model.contains("MacBook")
    }

    // MARK: 顶部形态手动开关（刘海 / 灵动岛）

    /// 开关：打开=强制按刘海适配，关闭=灵动岛（默认，跟随自动检测）
    @Published var forceNotchMode: Bool = UserDefaults.standard.bool(forKey: "hardware.forceNotch")

    /// 当前屏幕是否支持触控（PROLED XDR 灵动岛机型为 true）。
    /// 触控没有鼠标悬停，岛体改用点按展开/收起，不依赖 hover。
    @Published var touchScreen: Bool = false

    func setForceNotch(_ on: Bool) {
        forceNotchMode = on
        UserDefaults.standard.set(on, forKey: "hardware.forceNotch")
    }

    /// 显式收起（触控关闭按钮 / 岛外点击共用）：锁住时不收起
    private var healthTimer: Timer?
    /// 设置窗口是否开着；只有 AI 界面可见时才做高频模型健康探测。
    var settingsVisible = false

    private var llamaHealthVisible: Bool {
        settingsVisible || (expanded && !codingMode && panel == .chat)
    }

    /// AI 界面可见时每 5 秒探测；不可见时彻底停掉定时器，避免收起后仍周期性唤醒。
    func startLlamaHealthWatch() {
        updateLlamaHealthTimer()
    }

    func updateLlamaHealthTimer() {
        guard llamaHealthVisible else {
            healthTimer?.invalidate()
            healthTimer = nil
            return
        }
        guard healthTimer == nil else { return }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                guard self.llamaHealthVisible else {
                    self.healthTimer?.invalidate()
                    self.healthTimer = nil
                    return
                }
                await self.probeLlamaHealth()
            }
        }
        timer.tolerance = 1.0
        RunLoop.main.add(timer, forMode: .common)
        healthTimer = timer
    }

    func probeLlamaHealth() async {
        updateLlamaHealthTimer()
        guard !chatBusy else { return }          // 正在生成时不掺一脚，免得抢连接
        guard let base = LlamaService.baseURL(llamaEndpoint) else {
            llamaConnected = false
            llamaHealthChecked = true
            return
        }
        let result = await LlamaService.ping(baseURL: base)
        llamaHealthChecked = true
        llamaLatencyMs = result.ms
        if llamaConnected != result.ok {
            llamaConnected = result.ok
            if result.ok {
                if llamaError != nil { llamaError = nil }
            } else {
                llamaError = "Ollama 没在响应"
            }
        }
    }

    func collapse() {
        guard !locked else { return }
        collapseWork?.cancel()
        panelSwitchWork?.cancel()
        panelSwitchWork = nil
        panelSwitchGraceUntil = Date.distantPast
        fullScreenPeek = false
        withAnimation(Self.spring) {
            cameraMirrorOpen = false
            hovered = false
            pinned = false
        }
    }

    /// Esc：先关最上面一层浮层；都关掉了返回 false，让调用方去收起岛
    func dismissTopLayer() -> Bool {
        if showModelPicker { showModelPicker = false; return true }
        if showReasoningPanel { showReasoningPanel = false; return true }
        if showAttachMenu { showAttachMenu = false; return true }
        if showTaskShelf { showTaskShelf = false; return true }
        if editingEndpoint { editingEndpoint = false; return true }
        if chatBusy { stopChat(); return true }
        return false
    }

    /// 全屏时快速双击 Shift：第一次把岛叫出来并展开，再双击收回。
    /// 只对“全屏 App 里被隐藏”的岛生效，平时双击 Shift 不会有任何动作。
    func toggleFullScreenPeek() {
        guard peekOnFullScreen else { return }
        if fullScreenPeek {
            fullScreenPeek = false
            locked = false
            collapse()
            return
        }
        guard isFullScreenApp else { return }
        fullScreenPeek = true
        collapseWork?.cancel()
        collapseWork = nil
        expandWork?.cancel()
        expandWork = nil
        locked = false
        pinned = true
        withAnimation(Self.spring) {
            hovered = true
            panel = preferredPanel()
        }
        beginMorph()
    }

    /// 当前生效的顶部形态：手动开关优先，否则用自动检测结果
    var effectiveDeviceKind: DeviceKind {
        if forceNotchMode { return .notch }
        return deviceKind
    }

    /// 鼠标当前是否停在岛（或展开面板）内
    var isCursorInside: Bool { cursorInside }

    /// 顶部黑色区域为避开刘海/灵动岛而向下避让的高度（已乘 screenScale，与几何同单位）。
    /// 刘海形态留一行半（36pt），灵动岛形态留一行（24pt）；系统实际上报更高则取更大值。
    /// 普通 Mac（standard）为 0；手动开关强制形态时立即生效，不依赖物理机型检测。
    var notchClearance: CGFloat {
        let measured: CGFloat = (topCutout + 4) * screenScale
        switch effectiveDeviceKind {
        case .notch:
            return max(36 * screenScale, measured)
        case .dynamicIsland:
            return max(24 * screenScale, measured)
        case .standard:
            return hasTopCutout ? measured : 0
        }
    }

    /// 快捷指令默认文案（{clip} 会替换成剪贴板正文）
    static let defaultQuickPrompts: [String] = [
        "总结剪贴板里的内容：{clip}",
        "把这段翻成英文：{clip}",
        "给这个主题列个提纲：{clip}",
        "用三句话解释「{clip}」"
    ]

    @Published var hovered = false
    @Published var pinned = false
    /// 锁头：锁住后岛固定不消失，岛外点击/鼠标移开都不收起
    @Published var locked = false
    @Published var transient: Transient?
    @Published var panel: IslandPanel = .home

    @Published var nowPlaying: NowPlaying?
    /// 当前这首的歌词（时间轴为空时是整段纯文本）
    @Published var lyricLines: [LyricLine] = []
    /// 播放列表：自建的「最近播放」，换歌就记一条，不受平台限制
    @Published var recentTracks: [RecentTrack] = []
    @Published var timer = TimerState()
    @Published var cpu: Double = 0
    @Published var memory: Double = 0
    @Published var diskFree: String = "—"
    @Published var netDown: String = "0 K/s"
    @Published var netUp: String = "0 K/s"
    /// AI 面板的快捷指令（占位符 {clip} 会被替换成剪贴板正文）
    @Published var quickPrompts: [String] =
        UserDefaults.standard.stringArray(forKey: "ai.quickPrompts") ?? IslandModel.defaultQuickPrompts
    @Published var showQuickPrompts: Bool =
        UserDefaults.standard.object(forKey: "ai.quickChips") as? Bool ?? true
    @Published var volume: Double = 0.5
    @Published var clipboardItems: [String] = []
    @Published var accent = Color(red: 0.36, green: 0.66, blue: 1.0)
    @Published var artworkVersion = 0

    // MARK: 本地 llama 后端
    struct ChatTurn: Identifiable, Equatable, Codable {
        var id = UUID()
        var role: String      // "user" / "assistant"
        var text: String
        var thought: String = ""
        /// 这一轮用户发的图（data URL），只用于回看缩略图
        var images: [String] = []
        /// 这一轮生成失败（断网 / 模型挂了 / 被手动停止），气泡上给重试入口
        var failed: Bool = false
    }

    /// 一段完整对话。左侧历史栏按 updatedAt 分层，archived 后进「已归档」。
    struct ChatSession: Identifiable, Equatable, Codable {
        var id = UUID()
        var title: String
        var createdAt = Date()
        var updatedAt = Date()
        var archived = false
        var turns: [ChatTurn]
    }

    private struct ChatArchive: Codable {
        var version = 1
        var currentID: UUID?
        var sessions: [ChatSession]
    }

    @Published var llamaEndpoint: String =
        UserDefaults.standard.string(forKey: "llamaEndpoint") ?? AppEndpoints.ollamaDefault
    @Published var llamaModels: [String] = []
    /// Ollama capabilities 里带 vision / tools 的模型名（真实判定，不靠名字猜）
    @Published var visionModels: Set<String> = []
    @Published var toolModels: Set<String> = []
    @Published var visionCapsLoaded = false
    /// 后端回报的真实输入（prompt）token，用来校准上下文环；输出 token 不计入上下文占用
    @Published var measuredContextTokens: Double = 0
    /// 上一次回复失败，气泡上"重试"可用
    @Published var chatCanRetry = false
    /// 有图正拖在对话区上方
    @Published var dropImagesInside = false
    /// 探活结果：Ollama 一次往返多少毫秒
    @Published var llamaLatencyMs: Int = 0
    /// 至少探过一次，界面上不再显示"检测中"
    @Published var llamaHealthChecked = false
    @Published var llamaModel: String = UserDefaults.standard.string(forKey: "llamaModel") ?? ""
    /// 视觉操控专用端点与模型：留空就沿用上面的本地 Ollama 槽位，互不抢占
    @Published var guiEndpoint: String = UserDefaults.standard.string(forKey: "guiEndpoint") ?? ""
    @Published var guiModel: String = UserDefaults.standard.string(forKey: "guiModel") ?? ""
    /// 只有在「视觉操控」页点开始时置位，普通对话不受影响
    @Published var visionUsesGuiEndpoint = false

    /// 专用端点是否已配好（地址和模型名都不为空）
    var guiEndpointActive: Bool {
        !guiEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !guiModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 视觉操控入口统一打标记：紧凑语音条和完整视觉页都调它，避免两条路径漏掉
    func markVisionRun(needsScreenVision: Bool = true) {
        visionUsesGuiEndpoint = needsScreenVision && guiEndpointActive
    }

    /// 专用端点按 Ollama 协议访问（路径拼 api/chat），所以末尾的 /v1 要去掉，
    /// 用户填 8099 或 8099/v1 都当同一个服务。
    var guiEndpointBase: URL? {
        var raw = guiEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        while raw.hasSuffix("/") { raw.removeLast() }
        if raw.hasSuffix("/v1") { raw.removeLast(3) }
        return LlamaService.baseURL(raw)
    }

    /// 哪些模型被用户点名「改用神经引擎版」，按模型名记，切回来还记得
    /// 设置页里「+」弹出的本机模型清单
    @Published var anePickerOpen = false

    @Published var anePreferred: Set<String> =
        Set(UserDefaults.standard.stringArray(forKey: "anePreferred") ?? [])

    func toggleANE() {
        guard !llamaModel.isEmpty else { return }
        if anePreferred.contains(llamaModel) { anePreferred.remove(llamaModel) }
        else { anePreferred.insert(llamaModel) }
        UserDefaults.standard.set(Array(anePreferred), forKey: "anePreferred")
    }

    /// 这一次对话到底走不走 ANE：得同时满足「用户点亮了」和「盘上真的有能跑的包」
    var aneActive: Bool {
        guard !usingCloudChat, !llamaModel.isEmpty else { return false }
        guard ANEModelStore.shared.entry(for: llamaModel) != nil else { return false }
        return anePreferred.contains(llamaModel)
    }
    @Published var llamaConnected = false
    @Published var llamaError: String?
    @Published var chatTurns: [ChatTurn] = []

    // MARK: 屏幕感知 / 语音 / 记忆

    /// 这次提问挂上的屏幕上下文（发完即清）
    @Published var screenContextBlock: String?
    @Published var screenSnapshot: ScreenSnapshot?
    @Published var screenCapturing = false
    /// 这轮回复参考了几条旧记忆，用来在气泡旁提示
    @Published var memoryHits = 0
    /// 回复自动朗读
    @Published var autoSpeak: Bool = UserDefaults.standard.bool(forKey: "speech.auto") {
        didSet { UserDefaults.standard.set(autoSpeak, forKey: "speech.auto") }
    }
    /// 当前会话的呈现方式：默认「对话」，切过去是原始「轨迹」。
    @Published var chatShowsTrajectory = false
    /// 所有留档对话；chatTurns 始终是当前正在看的那一段。
    @Published var chatSessions: [ChatSession] = []
    @Published var currentChatID: UUID?
    @Published var chatSearchVisible = false
    @Published var chatSearchText = ""
    @Published var workHubMode: WorkHubMode? = nil

    /// 视觉操控的紧凑语音云会话。激活后顶部岛体从大面板切到中等云，而不是停留在完整工作台。
    @Published var voicePilotActive = false
    /// 本轮语音是否更像电脑操控任务；仅用于状态文案，最终分流仍走 sendChat/Agent 工具链。
    @Published var voicePilotControlHint = false
    var voicePilotStartTurnIndex = 0
    private var voicePilotToken = UUID()
    private var voicePilotTransitionUntil = Date.distantPast

    /// 外部 CLI 会话列表，打开「外部会话」页时现扫一次
    @Published var externalSessions: [ExternalSession] = []
    @Published var externalSessionsLoading = false
    @Published var chatDraft: String = ""
    @Published var chatBusy = false
    @Published var editingEndpoint = false

    // MARK: 编码控制台 / 语音听写
    let codingAgent = CodingAgentService()
    let dictation = DictationService()
    /// 岛体已经扩大成代码控制台
    @Published var codingMode = false
    /// 在岛内选项目文件夹的那一步
    @Published var codingSetup = false
    @Published var codingSetupPath = ""
    @Published var codingSetupFolders: [CodingFolder] = []
    @Published var codingSetupError: String?
    /// 控制台里正在跑的状态
    @Published var codingStatus = ""
    /// 控制台里的对话 / 命令 / 文件变更
    @Published var codingTurns: [CodingEntry] = []
    /// 编码会话这一轮真正发给模型的提示词 tokens（由 CodingAgentService 每步回报）
    @Published var codingPromptTokens: Double = 0
    /// 左侧执行进度
    @Published var codingSteps: [CodingStep] = []
    /// 模型先给出的执行计划；有它时左栏优先显示真实计划
    @Published var codingPlan: [CodingPlanItem] = []
    private var codingPlanCursor = 0
    /// 左侧模型说明 / 思考
    @Published var codingThought = ""
    @Published var codingThoughtStartedAt = Date()
    /// 模型当前这段思考是否已经返回；用于及时显示“思考完成”，不等整个任务结束
    @Published var codingThoughtDone = false
    /// 右侧上卡片的三页：0 文件 / 1 Git / 2 端口
    @Published var codingRightTab: Int =
        UserDefaults.standard.integer(forKey: "coding.rightTab") {
        didSet { UserDefaults.standard.set(codingRightTab, forKey: "coding.rightTab") }
    }
    @Published var codingCommitDraft = ""
    @Published var codingCommitEditing = false
    /// 右侧项目文件树与改动
    @Published var codingProjectFiles: [CodingProjectFile] = []
    @Published var codingChangedFiles: Set<String> = []
    private var codingFilesGeneration = 0
    private var codingFilesWork: DispatchWorkItem?
    /// 右侧运行区
    @Published var codingLastCommand = ""
    @Published var codingLastRunOutput = ""
    @Published var codingRunActive = false
    private var codingAwaitingRunOutput = false
    @Published var codingDraft = ""
    @Published var codingModelMenu = false
    /// 云端编码模型的账户余额；只在选云端时显示
    @Published var codingQuota: CodingQuota?
    @Published var codingQuotaLoading = false
    @Published var codingQuotaNote = ""
    private var codingQuotaTask: Task<Void, Never>?
    @Published var codingKeyEditor = false
    @Published var codingKeyDraft = ""
    @Published var codingCustomBase = UserDefaults.standard.string(forKey: "coding.custom.base") ?? ""
    @Published var codingCustomModel = UserDefaults.standard.string(forKey: "coding.custom.model") ?? ""
    @Published var codingCustomKey = UserDefaults.standard.string(forKey: "coding.custom.key") ?? ""
    @Published var codingSource: CodingSource =
        CodingSource(rawValue: UserDefaults.standard.string(forKey: "coding.source") ?? "local") ?? .local
    @Published var codingLocalModel: String =
        UserDefaults.standard.string(forKey: "coding.local.model") ?? ""
    @Published var codingCloudID: UUID? = {
        guard let s = UserDefaults.standard.string(forKey: "coding.cloud.id"),
              let u = UUID(uuidString: s) else { return nil }
        return u
    }()
    /// 编码代理只能动这个目录；存在 UserDefaults 里
    @Published var codexWorkspace: String =
        UserDefaults.standard.string(forKey: "codex.workspace") ?? ""
    /// 听写开始时输入框里已有的字；识别结果接在它后面
    private var dictationBase = ""
    private var codexHasOutput = false
    /// 空格已经按住、正在等长按阈值 / 已经在听写
    @Published private(set) var spaceDictating = false
    private var spacePressedAt: Date?
    private var spaceHoldWork: DispatchWorkItem?

    /// 正在跑的回复任务，用来支持「停止生成」
    private var chatTask: Task<Void, Never>?
    /// 上一次失败的请求，原样重放（不重复插入用户气泡）
    private var lastFailed: (text: String, images: [String], request: ([ChatMessage]) async throws -> Void)?

    /// 待发送的图片（最多 3 张，data URL）
    @Published var pendingImages: [String] = []
    /// 回复完成后自动生成的追问建议
    @Published var followUps: [String] = []
    @Published var followUpsLoading = false
    /// 输入行左侧附件菜单是否展开
    @Published var showAttachMenu = false
    /// 发图时若当前模型不带视觉，会自动换成视觉模型，这里留一句说明给界面
    @Published var visionNotice: String?
    /// 正在系统框选取屏：这段时间鼠标怎么晃都不展开岛，免得挡画面
    @Published var regionSelecting = false

    /// ANE 跑不起来时给用户看的原因（不静默吞掉）
    @Published var aneFallbackNotice: String = ""

    // MARK: 电脑操控
    /// 内置 AI 是否自动判断「这句话要不要动电脑」
    @Published var aiAutoControl: Bool =
        (UserDefaults.standard.object(forKey: "ai.autoControl") as? Bool) ?? true
    /// 攒着等用户点头的步骤（跑命令、跑脚本）
    @Published var pendingApproval: [ControlStep] = []
    /// 0.5B 小模型压缩出来的一句话（审批卡片首屏就靠它）
    @Published var approvalBrief: String?
    /// 审批卡里需要直接展示的正文（写入内容 / 命令等），和审批单文件里的 detail 一致
    @Published var approvalDetail: String?
    /// Agent 主动向用户提问时，输入框上方显示的问题卡
    @Published var pendingAgentQuestion: AgentQuestionRequest?
    /// 摘要还在路上：卡片先显示占位，不让用户干等
    @Published var approvalBriefLoading = false
    /// 点小圆弹出来的推理强度滑块
    @Published var showReasoningPanel = false
    /// 防止「判定完再走聊天」时又进一次判定
    private var controlCheckDone = false
    /// 最近一次操控指令原文，审批通过后写进 MD
    private var lastControlRequest = ""
    /// 当前挂着的审批单 / 盯批复的定时器
    private var pendingTicket: ApprovalTicket?
    private var approvalTimer: Timer?
    /// MCP 调用被审批卡住时，把原来的工具循环挂在这里；批了以后从同一轮回填结果。
    private struct PendingMCPCall {
        let ticketID: String
        let call: MCPToolSyntax.Call
        let continuation: CheckedContinuation<String, Never>
    }
    private var pendingMCPCall: PendingMCPCall?

    /// 内置写文件 / shell 工具等待审批时的挂起点。
    private struct PendingAgentToolCall {
        let ticketID: String
        let call: MCPToolSyntax.Call
        let snapshot: Bool
        let continuation: CheckedContinuation<String, Never>
    }
    private var pendingAgentToolCall: PendingAgentToolCall?
    /// 最近一次内置工具返回的图片（如 GUI 截图），由 Agent 工具循环取走。
    private var lastAgentToolImages: [String] = []

    /// `local.ask_user` 等待用户在输入框 / 快捷按钮回答时的挂起点。
    private var pendingQuestionContinuation: CheckedContinuation<String, Never>?

    /// 首次文件 / 命令变更前的备份策略确认；本会话只问一次。
    private enum AgentBackupPolicy {
        case userVerifiedSystemBackup
        case automaticSnapshot
    }
    private var agentBackupPolicy: AgentBackupPolicy?
    private var pendingBackupContinuation: CheckedContinuation<AgentBackupPolicy?, Never>?
    /// 点“始终允许”时，把授权类别随本次批复带到执行回调。
    private var rememberNextAgentApproval = false

    // MARK: 云端 AI
    @Published var cloudProviders: [CloudProvider] = IslandModel.loadCloudProviders()
    @Published var activeCloudID: UUID? = {
        guard let s = UserDefaults.standard.string(forKey: "cloud.active"),
              let u = UUID(uuidString: s) else { return nil }
        return u
    }()

    /// 当前用于聊天的云端服务商；nil 表示走本地 llama
    var activeCloudProvider: CloudProvider? {
        guard let id = activeCloudID else { return nil }
        return cloudProviders.first { $0.id == id }
    }

    var usingCloudChat: Bool { activeCloudProvider != nil }

    // MARK: 云端模型清单（只认厂商 /models，不摆预设）
    /// 每家服务商一份：设置页和岛内下拉共用同一份，改一处两边都跟着变
    @Published var cloudCatalog: [UUID: CloudModelCatalog.State] = [:]
    /// 设置页里模型下拉的开合与搜索词（本机编译环境没有 @State）
    @Published var cloudPickerOpen: Set<UUID> = []
    @Published var cloudModelQuery: [UUID: String] = [:]
    private var cloudFetchTasks: [UUID: Task<Void, Never>] = [:]
    private var cloudDebounce: [UUID: DispatchWorkItem] = [:]

    /// 界面读这个：优先实时状态，其次上次缓存的真实清单
    func cloudState(_ p: CloudProvider) -> CloudModelCatalog.State {
        if let s = cloudCatalog[p.id] { return s }
        let cached = CloudModelsCache.load()[CloudModelsCache.stamp(for: p.baseURL)] ?? []
        return CloudModelCatalog.State(models: cached)
    }

    /// 把缓存里的清单先塞进状态，打开界面就有东西看，随后再刷新
    private func primeCloudCatalog() {
        let cache = CloudModelsCache.load()
        for p in cloudProviders {
            let m = cache[CloudModelsCache.stamp(for: p.baseURL)] ?? []
            if !m.isEmpty { cloudCatalog[p.id] = CloudModelCatalog.State(models: m) }
        }
    }

    func refreshAllCloudModels() {
        for p in cloudProviders where !p.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            startCloudFetch(p)
        }
    }

    /// 重新问厂商要清单；debounce 用来扛住输入 Key 时的手抖
    func refreshCloudModels(_ p: CloudProvider, debounce: TimeInterval = 0) {
        cloudDebounce[p.id]?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.startCloudFetch(p) }
        cloudDebounce[p.id] = work
        if debounce > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + debounce, execute: work)
        } else {
            work.perform()
        }
    }

    private func startCloudFetch(_ p: CloudProvider) {
        cloudFetchTasks[p.id]?.cancel()
        var st = cloudCatalog[p.id] ?? cloudState(p)
        guard !p.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            st.models = []; st.loading = false; st.errorText = ""; st.fetchedAt = nil
            cloudCatalog[p.id] = st
            return
        }
        st.loading = true
        st.errorText = ""
        cloudCatalog[p.id] = st

        let task = Task { [weak self] in
            do {
                let r = try await CloudModelCatalog.fetch(p)
                if Task.isCancelled { return }
                DispatchQueue.main.async {
                    guard let self else { return }
                    var s = self.cloudCatalog[p.id] ?? CloudModelCatalog.State()
                    s.models = r.models
                    s.hidden = r.hiddenCount
                    s.loading = false
                    s.errorText = ""
                    s.fetchedAt = Date()
                    self.cloudCatalog[p.id] = s
                    self.persistCloudModelsCache()
                    self.adoptFetchedModel(p, models: r.models)
                }
            } catch {
                if Task.isCancelled { return }
                DispatchQueue.main.async {
                    guard let self else { return }
                    var s = self.cloudCatalog[p.id] ?? CloudModelCatalog.State()
                    s.loading = false
                    s.errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    self.cloudCatalog[p.id] = s
                }
            }
        }
        cloudFetchTasks[p.id] = task
    }

    /// 拉回来的清单里没有当前选中的模型，就落到厂商给的第一项（不猜、不编）
    private func adoptFetchedModel(_ p: CloudProvider, models: [String]) {
        guard let first = models.first else { return }
        guard !models.contains(p.model) else { return }
        var updated = p
        updated.model = first
        updateProvider(updated, refetch: false)
    }

    private func persistCloudModelsCache() {
        var map = CloudModelsCache.load()
        for p in cloudProviders {
            guard let s = cloudCatalog[p.id], !s.models.isEmpty else { continue }
            map[CloudModelsCache.stamp(for: p.baseURL)] = s.models
        }
        CloudModelsCache.store(map)
    }

    private static func loadCloudProviders() -> [CloudProvider] {
        guard let data = UserDefaults.standard.data(forKey: "cloud.providers"),
              let list = try? JSONDecoder().decode([CloudProvider].self, from: data) else {
            return []
        }
        return list
    }

    // MARK: 视频生成（本机 MLX）
    /// 一轮出片：那句话 + 成片路径（或失败原因）
    struct VideoTurn: Identifiable, Equatable {
        var id = UUID()
        var prompt: String
        var startedAt = Date()
        var path: String?
        var failed: String?
        /// 这一轮用的后端，重试时照抄，别拿现在选的顶替
        var backend: VideoBackend = .ltx
        var width: Int = 704
        var height: Int = 384
        var frames: Int = 49
        var fps: Int = 24
        /// 卡片按自己的画幅站
        var aspect: CGFloat { height > 0 ? CGFloat(width) / CGFloat(height) : 16.0 / 9.0 }
        var seconds: Double { fps > 0 ? Double(frames) / Double(fps) : 0 }
    }

    /// 两个本地后端：一个主质量，一个主速度
    enum VideoBackend: String, CaseIterable {
        case ltx = "LTX-2 int4"
        case fast = "FastMetal 5B"

        var chip: String { rawValue }

        var hint: String {
            switch self {
            case .ltx: return "画质最好，一条两三分钟起"
            case .fast: return "按当前画幅减半，先看运镜对不对"
            }
        }

        /// 实际送进模型的画幅（两段采样会把尺寸吸到 64 的整数倍，这里直接给准数）
        var size: (w: Int, h: Int) {
            switch self {
            case .ltx: return (704, 384)
            case .fast: return (512, 256)
            }
        }
    }

    /// 视频画幅：默认 16:9，能给到 21:9 这种电影比例
    enum VideoRatio: String, CaseIterable {
        case r16x9 = "16:9"
        case r21x9 = "21:9"
        case r1x1 = "1:1"
        case r9x16 = "9:16"

        var aspect: Double {
            switch self {
            case .r16x9: return 16.0 / 9
            case .r21x9: return 21.0 / 9
            case .r1x1: return 1
            case .r9x16: return 9.0 / 16
            }
        }
    }

    /// 视频档位：只留三档。再往上 24G 的统一内存就要换页了
    enum VideoTier: String, CaseIterable {
        case small = "小"
        case medium = "中"
        case large = "大"

        /// 长边基准（像素）
        var longEdge: Double {
            switch self {
            case .small: return 512
            case .medium: return 704
            case .large: return 896
            }
        }

        var note: String {
            switch self {
            case .small: return "先看运镜，出得快"
            case .medium: return "默认，画质和速度都还行"
            case .large: return "最清楚，机器会热"
            }
        }
    }

    /// 画幅 + 档位 → 真实像素。两段采样只吃 64 的整数倍，所以在这里一次算准，
    /// 界面显示的和送进模型的必须是同一个数。
    static func videoSize(_ ratio: VideoRatio, _ tier: VideoTier) -> (width: Int, height: Int) {
        let long = tier.longEdge
        var w = long
        var h = long
        if ratio.aspect >= 1 { h = long / ratio.aspect } else { w = long * ratio.aspect }
        // 总面积封顶：1:1 这种会三倍于 16:9，不压一下容易把内存吃穿
        let cap = 896.0 * 512.0
        if w * h > cap {
            let k = (cap / (w * h)).squareRoot()
            w *= k
            h *= k
        }
        func snap(_ v: Double) -> Int { max(256, Int((v / 64).rounded()) * 64) }
        return (snap(w), snap(h))
    }

    // MARK: 图片生成（本机 ComfyUI）
    /// 一轮出图：用户那句话 + 成片路径（或失败原因）
    struct ImageTurn: Identifiable, Equatable {
        var id = UUID()
        var prompt: String
        /// 这一轮什么时候开跑的：进度卡上的「已用多少秒」要真实
        var startedAt = Date()
        /// 成片落地的本地路径；还在跑或失败了就是 nil
        var path: String?
        var failed: String?
        /// 这一轮用的步数，失败重跑时照抄
        var steps: Int = 10
        /// 这一轮用的画幅与档位：卡片要按它自己的比例站，不能拿当前设置凑
        var ratio: ImageRatio = .r9x16
        var tier: ImageTier = .hd
        /// 这一轮收尾走的哪条路，重试时照抄
        var detail: ImageDetail = .single
        /// 这一轮是谁画的，重试时照抄，别拿现在选的模型顶替
        var model: ImageModel = .flux3
        /// 这一轮是不是照着某张图改的
        var refPath: String? = nil
        /// 结果页要不要显示「改这张」按钮（有参考图时按钮文案不同）
        var edited: Bool { refPath != nil }

        var aspect: CGFloat { ratio.aspect }
    }

    /// 画幅：出图前选，卡片与请求都跟着它走
    enum ImageRatio: String, CaseIterable {
        case r9x16 = "9:16"
        case r1x1 = "1:1"
        case r16x9 = "16:9"
        case r3x4 = "3:4"

        /// 宽 / 高，画进度框用
        var aspect: CGFloat {
            switch self {
            case .r9x16: return 9.0 / 16.0
            case .r1x1: return 1
            case .r16x9: return 16.0 / 9.0
            case .r3x4: return 3.0 / 4.0
            }
        }
    }

    /// 档位：短边按档位走，长边由画幅算出来，全部对齐到 16 的倍数
    enum ImageTier: String, CaseIterable {
        case standard = "标准"
        case hd = "高清"
        case ultra = "超清"

        /// 竖图高度 / 方图边长 / 横图宽度
        var longEdge: Int {
            switch self {
            case .standard: return 768
            case .hd: return 1024
            case .ultra: return 1360
            }
        }
    }

    /// 精细程度：成片收尾走哪条路。三档的差别就是「方块用什么方式消失」。
    /// 无 = 原图直出；单图超分 = Real-ESRGAN 4 倍后收回 2560；
    /// 生成式超分 = 先拿原图和原提示词低 denoise 重画一遍，再超分。
    enum ImageDetail: String, CaseIterable {
        case off = "无"
        case single = "单图超分"
        case generative = "生成式超分"

        /// 胶囊上只放窄文案，完整名字留给下拉，顶栏才挤得下三个
        var chip: String {
            switch self {
            case .off: return "无"
            case .single: return "单图"
            case .generative: return "生成式"
            }
        }

        var symbol: String {
            switch self {
            case .off: return "circle.slash"
            case .single: return "wand.and.rays"
            case .generative: return "sparkles.rectangle.stack"
            }
        }

        /// 下拉里每行的小字：只放代价，说明留给悬停
        var note: String {
            switch self {
            case .off: return "最快"
            case .single: return "约 20 秒"
            case .generative: return "约 3 分钟"
            }
        }
    }

    /// 出图交给哪个模型。三个都跑在本机 ComfyUI 上，只是权重和链路不同：
    /// FLUX 3 Klein 通用、Qwen 2.1 Turbo 生成+编辑一体、Mage-Flow Turbo 四步极快。
    enum ImageModel: String, CaseIterable {
        case flux3
        case qwen
        case mage

        /// 下拉里的全名
        var title: String {
            switch self {
            case .flux3: return "FLUX 3 Klein"
            case .qwen: return "Qwen 2.1 Turbo"
            case .mage: return "Mage-Flow Turbo"
            }
        }

        /// 顶栏胶囊上的窄名字：位置就那么点，认得出是谁就行
        var chip: String {
            switch self {
            case .flux3: return "FLUX 3"
            case .qwen: return "Qwen 2.1"
            case .mage: return "Mage"
            }
        }

        /// 每行右侧的小字：只说代价和长处
        var note: String {
            switch self {
            case .flux3: return "通用"
            case .qwen: return "生成 + 编辑"
            case .mage: return "四步，最快"
            }
        }

        var symbol: String {
            switch self {
            case .flux3: return "sparkles"
            case .qwen: return "wand.and.stars"
            case .mage: return "bolt.fill"
            }
        }
    }

    /// 按画幅 + 档位算出给模型的实际像素（都是 16 的倍数，FLUX 对不齐会糊）
    static func imageSize(_ ratio: ImageRatio, _ tier: ImageTier) -> (width: Int, height: Int) {
        switch (ratio, tier) {
        case (.r9x16, .standard): return (432, 768)
        case (.r9x16, .hd): return (576, 1024)
        case (.r9x16, .ultra): return (768, 1360)
        case (.r1x1, .standard): return (512, 512)
        case (.r1x1, .hd): return (768, 768)
        case (.r1x1, .ultra): return (1024, 1024)
        case (.r16x9, .standard): return (768, 432)
        case (.r16x9, .hd): return (1024, 576)
        case (.r16x9, .ultra): return (1360, 768)
        case (.r3x4, .standard): return (480, 640)
        case (.r3x4, .hd): return (576, 768)
        case (.r3x4, .ultra): return (768, 1024)
        }
    }

    /// 输入框现在是在跟「图片模型」说话，还是在跟文字模型说话
    @Published var imageMode = false
    @Published var imageBusy = false
    /// 真实采样进度 0…1，来自 ComfyUI 的 ws progress 帧
    @Published var imageProgress: Double = 0
    @Published var imageTurns: [ImageTurn] = []

    // MARK: 视频生成（本机 MLX，权重在外置盘）

    /// 输入框现在是不是在跟「视频模型」说话
    @Published var videoMode = false
    @Published var videoBusy = false
    /// 0…1，来自推理进程吐出来的采样步数
    @Published var videoProgress: Double = 0
    @Published var videoTurns: [VideoTurn] = []
    /// 视频模式下那行小字：正在编码 / 正在采样 / 正在写盘
    @Published var videoStatus = ""

    /// 用哪个后端：默认 LTX-2 int4（质量好），草稿切 5B
    @Published var videoBackend: VideoBackend =
        VideoBackend(rawValue: UserDefaults.standard.string(forKey: "videogen.backend") ?? "") ?? .ltx {
        didSet { UserDefaults.standard.set(videoBackend.rawValue, forKey: "videogen.backend") }
    }

    /// 视频画幅与档位：跟图片那两颗胶囊一样，改一次记住一次
    @Published var videoRatio: VideoRatio =
        VideoRatio(rawValue: UserDefaults.standard.string(forKey: "videogen.ratio") ?? "") ?? .r16x9 {
        didSet { UserDefaults.standard.set(videoRatio.rawValue, forKey: "videogen.ratio") }
    }
    @Published var videoTier: VideoTier =
        VideoTier(rawValue: UserDefaults.standard.string(forKey: "videogen.tier") ?? "") ?? .small {
        didSet { UserDefaults.standard.set(videoTier.rawValue, forKey: "videogen.tier") }
    }

    /// 当前设置对应的真实像素，界面与请求都从这里取
    var videoPixelSize: (width: Int, height: Int) {
        Self.videoSize(videoRatio, videoTier)
    }

    func setVideoRatio(_ r: VideoRatio) {
        withAnimation(Self.menuSpring) { videoRatio = r; imageMenu = nil }
    }

    func setVideoTier(_ t: VideoTier) {
        withAnimation(Self.menuSpring) { videoTier = t; imageMenu = nil }
    }

    /// 画幅与档位：改了立刻记住，下次打开还是这个
    @Published var imageRatio: ImageRatio =
        ImageRatio(rawValue: UserDefaults.standard.string(forKey: "imggen.ratio") ?? "") ?? .r9x16 {
        didSet { UserDefaults.standard.set(imageRatio.rawValue, forKey: "imggen.ratio") }
    }
    @Published var imageTier: ImageTier =
        ImageTier(rawValue: UserDefaults.standard.string(forKey: "imggen.tier") ?? "") ?? .hd {
        didSet { UserDefaults.standard.set(imageTier.rawValue, forKey: "imggen.tier") }
    }

    /// 精细程度：默认单图超分（老行为不变，谁升级上来都不至于突然慢三分钟）
    @Published var imageDetail: ImageDetail =
        ImageDetail(rawValue: UserDefaults.standard.string(forKey: "imggen.detail") ?? "") ?? .single {
        didSet { UserDefaults.standard.set(imageDetail.rawValue, forKey: "imggen.detail") }
    }

    /// 出图模型：换了立刻记住，下次进图片模式还是它
    @Published var imageModel: ImageModel =
        ImageModel(rawValue: UserDefaults.standard.string(forKey: "imggen.model") ?? "") ?? .flux3 {
        didSet { UserDefaults.standard.set(imageModel.rawValue, forKey: "imggen.model") }
    }

    /// 参考图：有它这次就不是「画一张」而是「改这张」，三个模型都有各自的编辑链路
    @Published var imageRefPath: String? {
        didSet { imageMenu = nil }
    }

    /// 三个胶囊共用一个下拉：同一时刻只开一个，点外面就收
    enum ImageMenu: String { case ratio, tier, detail, model, vratio, vsize }

    @Published var imageMenu: ImageMenu? {
        didSet {
            guard oldValue != imageMenu else { return }
            if imageMenu != nil {
                if !pinned { pinned = true; menuPinnedByUs = true }
            } else if menuPinnedByUs {
                menuPinnedByUs = false
                if !locked { pinned = false }
            }
        }
    }
    private var menuPinnedByUs = false

    func toggleImageMenu(_ m: ImageMenu) {
        withAnimation(Self.menuSpring) { imageMenu = (imageMenu == m) ? nil : m }
    }

    func closeImageMenu() {
        withAnimation(Self.menuSpring) { imageMenu = nil }
    }

    /// 当前设置对应的真实像素，界面和请求都从这里取，避免两处各算一遍
    var imagePixelSize: (width: Int, height: Int) {
        Self.imageSize(imageRatio, imageTier)
    }

    /// 下拉里点一项：落定 + 收浮层，一步到位
    func setImageRatio(_ r: ImageRatio) {
        withAnimation(Self.menuSpring) { imageRatio = r; imageMenu = nil }
    }

    func setImageTier(_ t: ImageTier) {
        withAnimation(Self.menuSpring) { imageTier = t; imageMenu = nil }
    }

    func setImageDetail(_ d: ImageDetail) {
        withAnimation(Self.menuSpring) { imageDetail = d; imageMenu = nil }
    }

    func setImageModel(_ m: ImageModel) {
        withAnimation(Self.menuSpring) { imageModel = m; imageMenu = nil }
    }

    private var imageTask: Task<Void, Never>?
    private var videoTask: Task<Void, Never>?

    // 卡片本地 UI 状态（当前编译环境无 SwiftUI 宏，不能用 @State，统一放 model）
    @Published var cloudShowKey: Set<UUID> = []

    // 自绘模型下拉
    @Published var showModelPicker = false {
        didSet {
            guard oldValue != showModelPicker else { return }
            if showModelPicker {
                pickerContentHeight = 0
                // 开着下拉时临时钉住：鼠标顺着列表滑到岛边缘/外侧也不会把岛收掉
                if !pinned { pinned = true; pickerPinnedByUs = true }
            } else if pickerPinnedByUs {
                pickerPinnedByUs = false
                if !locked { pinned = false }
            }
        }
    }

    /// 下拉列表的实际内容高度：短列表按内容收高，长列表才滚动
    @Published var pickerContentHeight: CGFloat = 0
    /// 模型按钮在面板坐标系里的位置：下拉要正对着它、从它正下方展开
    @Published var pickerAnchor: CGRect = .zero

    /// 下拉是不是我们自己钉住的（不是用户点锁或同步钉住），关掉时只还原这一层
    private var pickerPinnedByUs = false
    /// 标签栏「更多」是否展开（放不下的标签点对号后再显示第二行）

    /// 某服务商在下拉里要展示的模型：只来自厂商 /models（含上次缓存），当前模型兜个底
    func availableModels(_ provider: CloudProvider) -> [String] {
        let st = cloudState(provider)
        if !st.models.isEmpty { return st.models }
        return provider.model.isEmpty ? [] : [provider.model]
    }

    /// 选中某个云端具体模型：切到该服务商并把它的当前模型设为所选
    func chooseCloudModel(_ provider: CloudProvider, _ modelName: String) {
        var updated = provider
        updated.model = modelName
        updateProvider(updated)
        setActiveCloud(provider.id)
        showModelPicker = false
    }

    /// 选中本地模型
    func chooseLocalModel(_ name: String) {
        setActiveCloud(nil)
        chooseModel(name)
        showModelPicker = false
    }

    /// 有 Key 时拉取并缓存某服务商的全模型
    func toggleCloudKeyVisible(_ id: UUID) {
        if cloudShowKey.contains(id) { cloudShowKey.remove(id) } else { cloudShowKey.insert(id) }
    }

    // MARK: 主页 / 启动台 / 暂存 / 设置
    @Published var weather: WeatherNow?
    @Published var weatherLoading = false
    private var lastWeatherRefresh = Date.distantPast
    @Published var launchApps: [LauncherApp] = []
    @Published var launcherQuery = ""
    @Published var notes: [QuickNote] = []
    @Published var noteDraft = ""
    @Published var stashedFiles: [StashedFile] = []
    @Published var dropTargeted = false
    @Published var airDropTargeted = false
    /// 零件工作台浮层开关 + 左栏当前选中的暂存文件
    @Published var partsWorkbenchOpen = false
    @Published var selectedStashedID: UUID?
    /// 操作页源文件槽：只有把左列表文件拖进来才赋值，不再点一下就自动带入
    @Published var opSourceFile: StashedFile? = nil
    /// 源文件槽是否正被拖放悬停（高亮虚线用）
    @Published var opSourceTargeted = false
    /// 内部拖拽开始时记下的源文件 id，落地时不依赖 pasteboard 表示
    var dragSourceID: UUID?

    // MARK: - 工作台操作页状态（压缩 / 转换）
    /// 当前进入的操作；nil 表示停留在操作列表
    @Published var activeOp: WorkbenchOp?
    @Published var opRunning = false
    @Published var opPhase = ""
    /// 真实进度（0...1）；图片/打包类拿不到实时进度时保持 indeterminate
    @Published var opProgress: Double = 0
    @Published var opPercent: Int = 0
    @Published var opETA = ""
    @Published var opOutput: StashedFile?
    @Published var opTargetFormat: String?

    // 待办事项
    @Published var todos: [TodoItem] = []
    @Published var todoDraft = ""

    // 速记草稿
    @Published var scratchpad: String = StashStore.shared.scratchpad

    /// 速记文本的可见行数（按 78 字一行估算折行，至少 1 行）：面板高度跟着它走
    var scratchpadLines: Int {
        guard !scratchpad.isEmpty else { return 1 }
        return scratchpad.split(separator: "\n", omittingEmptySubsequences: false)
            .reduce(0) { $0 + max(1, Int(ceil(Double($1.count) / 78.0))) }
    }

    // 摄像头镜子
    @Published var cameraMirrorOpen = false
    @Published var cameraDenied = false
    /// 系统相机授权弹窗正在显示，此时点“允许/拒绝”的全局点击不应被当成岛外点击而收起
    @Published var cameraAuthInFlight = false

    // 健康提醒（开关与间隔，UserDefaults 持久化）
    @Published var waterReminderOn: Bool =
        UserDefaults.standard.object(forKey: "health.waterOn") as? Bool ?? false
    @Published var waterReminderInterval: Double =
        UserDefaults.standard.object(forKey: "health.waterInterval") as? Double ?? 60
    @Published var sedentaryReminderOn: Bool =
        UserDefaults.standard.object(forKey: "health.sedentaryOn") as? Bool ?? false
    @Published var sedentaryReminderInterval: Double =
        UserDefaults.standard.object(forKey: "health.sedentaryInterval") as? Double ?? 50
    private var lastWaterAt = Date()
    private var lastActiveAt = Date()
    private var lastTransientAt = Date()

    // MARK: 可持久化设置
    @Published var compactRatio: Double =
        UserDefaults.standard.object(forKey: "ui.compactRatio") as? Double ?? 0.80
    @Published var panelWidth: Double =
        UserDefaults.standard.object(forKey: "ui.panelWidth") as? Double ?? 404
    /// AI 面板底部红条向上/下拉后的额外高度（设计 pt）。只作用于 chat 面板。
    @Published var chatExtraHeight: Double =
        UserDefaults.standard.object(forKey: "ui.chatExtraHeight") as? Double ?? 0
    var chatResizeStart: Double?
    var chatResizeAnchorY: CGFloat?
    /// 正在拖拽底条：这期间面板高度直接跟手，不走弹簧动画
    @Published var chatResizing = false
    @Published var glassStrength: Double =
        UserDefaults.standard.object(forKey: "ui.glass") as? Double ?? 0.30
    /// 官方液态玻璃边缘带的宽度（pt，设计值）
    @Published var glassBand: Double =
        UserDefaults.standard.object(forKey: "ui.band") as? Double ?? 24
    /// 玻璃 tint 的基准亮度：0 = 近黑 tint，1 = 纯白。
    /// 纯黑桌面下官方折射材质几乎无采样信息，默认垫一点亮度让玻璃表面可被读出。
    @Published var glassTintLuma: Double =
        UserDefaults.standard.object(forKey: "ui.glassLuma") as? Double ?? 0.14
    /// 玻璃顶部镜面高光强度：0 = 关闭；默认保留克制的边缘反光。
    @Published var glassHighlight: Double =
        UserDefaults.standard.object(forKey: "ui.glassHighlight") as? Double ?? 0.18
    /// 展开态是否使用官方液态玻璃材质；关掉则透明区像素级透出壁纸（零模糊）
    @Published var glassExpanded: Bool =
        UserDefaults.standard.object(forKey: "ui.glassExpanded") as? Bool ?? false
    /// 展开面板整体缩放（1.0 为设计尺寸）
    @Published var panelScale: Double =
        UserDefaults.standard.object(forKey: "ui.panelScale") as? Double ?? 1.0
    /// 展开面板圆角（设计值，再乘屏幕缩放）
    @Published var cornerRadius: Double =
        UserDefaults.standard.object(forKey: "ui.radius") as? Double ?? 24
    /// 收起小胶囊与屏幕顶部的距离（设计值）
    @Published var compactTopInset: Double =
        UserDefaults.standard.object(forKey: "ui.compactTop") as? Double ?? 5
    /// 收起小胶囊的基准长度（左右两端）
    @Published var compactWidth: Double =
        UserDefaults.standard.object(forKey: "ui.compactWidth") as? Double ?? 180
    /// 收起小胶囊的厚度（高度）
    @Published var compactHeight: Double =
        UserDefaults.standard.object(forKey: "ui.compactHeight") as? Double ?? 36
    @Published var hiddenTabs: [String] =
        UserDefaults.standard.stringArray(forKey: "ui.hiddenTabs") ?? []
    /// 顶部第一行常驻的主标签数量（其余收进「更多」菜单，避免按钮堆成一片）
    @Published var primaryTabCount: Int =
        UserDefaults.standard.object(forKey: "ui.primaryTabs") as? Int ?? 5
    /// 顶部是否显示日期
    @Published var showHeaderDate: Bool =
        UserDefaults.standard.object(forKey: "ui.headerDate") as? Bool ?? true
    /// 顶部当前展开的浮层菜单
    @Published var headerMenu: HeaderMenuKind = .none
    /// 主页宫格里当前悬停的格子
    @Published var hoveredTile: IslandPanel?
    @Published var weatherCity: String =
        UserDefaults.standard.string(forKey: "weather.city") ?? "沈阳"
    @Published var weatherLat: Double =
        UserDefaults.standard.object(forKey: "weather.lat") as? Double ?? 41.80
    @Published var weatherLon: Double =
        UserDefaults.standard.object(forKey: "weather.lon") as? Double ?? 123.43

    // MARK: 地区与语言（由开箱向导写入，决定日期写法、温度单位、天气城市）
    /// ISO 3166-1 地区代码
    @Published var regionCode: String =
        UserDefaults.standard.string(forKey: "locale.region") ?? "CN"
    /// ISO 639 语言代码
    @Published var languageCode: String =
        UserDefaults.standard.string(forKey: "locale.lang") ?? "zh"

    /// 界面所用 Locale：语言_地区，例如 zh_CN / ja_JP / en_US
    var appLocale: Locale { Locale(identifier: "\(languageCode)_\(regionCode)") }

    /// 温度单位符号
    var tempUnitSymbol: String { temperatureUnit == 0 ? "℃" : "℉" }

    /// 摄氏度 → 当前单位下的整数字符串
    func tempValue(_ celsius: Int) -> String {
        let v = temperatureUnit == 0 ? celsius : Int((Double(celsius) * 9 / 5 + 32).rounded())
        return "\(v)".replacingOccurrences(of: "-", with: "−")
    }

    /// 天气城市名（存中文，按界面语言显示）
    var cityText: String { L10n.city(weatherCity) }

    /// 天气小时标签：中文「07时」、日文「07時」、英文「7AM」
    func hourText(_ label: String) -> String {
        let digits = label.filter { $0.isNumber }
        guard let h = Int(digits) else { return label }
        switch languageCode {
        case "zh": return String(format: "%02d时", h)
        case "ja": return String(format: "%02d時", h)
        case "en":
            if h == 0 { return "12AM" }
            if h < 12 { return "\(h)AM" }
            if h == 12 { return "12PM" }
            return "\(h - 12)PM"
        default: return String(format: "%02d時", h)
        }
    }

    /// 顶栏日期：中文/日文写「11月28日 星期六」「11月28日 土曜日」，其余按该语言习惯
    private static var dateCache: (key: String, fmt: DateFormatter)?
    func dateText(_ date: Date = Date()) -> String {
        let key = "\(languageCode)_\(regionCode)"
        if let c = Self.dateCache, c.key == key { return c.fmt.string(from: date) }
        let locale = appLocale
        let f = DateFormatter()
        f.locale = locale
        if languageCode == "zh" || languageCode == "ja" {
            f.dateFormat = "M月d日 EEEE"
        } else {
            f.dateFormat = "EEEE, MMM d"
        }
        Self.dateCache = (key, f)
        return f.string(from: date)
    }
    @Published var aiNumCtx: Int =
        UserDefaults.standard.object(forKey: "ai.numCtx") as? Int ?? 4096
    @Published var aiTemperature: Double =
        UserDefaults.standard.object(forKey: "ai.temperature") as? Double ?? 0.6

    // MARK: 通用行为（开机自启 / 全局快捷键 / 专注模式 / HUD）
    /// 开机自启由 SMAppService 管理，这里只缓存当前状态供 UI 绑定
    @Published var launchAtLogin = false
    /// 全局快捷键开关
    @Published var hotKeyEnabled: Bool =
        UserDefaults.standard.object(forKey: "hotkey.enabled") as? Bool ?? false
    /// 选中的快捷键预设（HotKeyManager.presets 的下标）
    @Published var hotKeyPreset: Int =
        UserDefaults.standard.object(forKey: "hotkey.preset") as? Int ?? 0
    /// 全屏 App 时自动隐藏灵动岛
    @Published var hideOnFullScreen: Bool =
        UserDefaults.standard.object(forKey: "dnd.fullscreen") as? Bool ?? true
    /// 全屏时快速双击 Shift 呼出（再双击收回）
    @Published var peekOnFullScreen: Bool =
        UserDefaults.standard.object(forKey: "peek.shift") as? Bool ?? true
    /// 全屏里被 Shift「叫出来」的临时状态：为真时即使全屏隐藏也把窗口显示出来
    @Published var fullScreenPeek = false
    /// 免打扰时段开关
    @Published var dndScheduleEnabled: Bool =
        UserDefaults.standard.object(forKey: "dnd.schedule") as? Bool ?? false
    /// 免打扰开始 / 结束小时（24 小时制，支持跨午夜）
    @Published var dndStartHour: Int =
        UserDefaults.standard.object(forKey: "dnd.start") as? Int ?? 22
    @Published var dndEndHour: Int =
        UserDefaults.standard.object(forKey: "dnd.end") as? Int ?? 8
    /// 由 AppDelegate 写入：当前前台 App 是否处于全屏
    @Published var isFullScreenApp = false
    /// 各类自动 HUD 的开关
    @Published var showVolumeHUD: Bool =
        UserDefaults.standard.object(forKey: "hud.volume") as? Bool ?? true
    @Published var showClipboardHUD: Bool =
        UserDefaults.standard.object(forKey: "hud.clipboard") as? Bool ?? true
    @Published var showTimerHUD: Bool =
        UserDefaults.standard.object(forKey: "hud.timer") as? Bool ?? true
    /// HUD 停留时长（秒）
    @Published var hudDuration: Double =
        UserDefaults.standard.object(forKey: "hud.duration") as? Double ?? 1.8

    /// 实时活动开关
    @Published var livePowerOn: Bool =
        UserDefaults.standard.object(forKey: "live.power") as? Bool ?? true
    @Published var liveBluetoothOn: Bool =
        UserDefaults.standard.object(forKey: "live.bluetooth") as? Bool ?? true
    @Published var liveMicOn: Bool =
        UserDefaults.standard.object(forKey: "live.mic") as? Bool ?? false

    /// 扩展：本地 JS 小脚本，定时跑一次，能通过 island.notify 往岛上说话
    @Published var extensionsOn: Bool =
        UserDefaults.standard.object(forKey: "extensions.on") as? Bool ?? true
    @Published var extensions: [IslandExtension] = []
    @Published var disabledExtensions: Set<String> =
        Set(UserDefaults.standard.stringArray(forKey: "extensions.disabled") ?? [])

    /// 当前是否处于免打扰时段（支持跨午夜，如 22 → 8）
    var inQuietHours: Bool {
        guard dndScheduleEnabled else { return false }
        let hour = Calendar.current.component(.hour, from: Date())
        if dndStartHour == dndEndHour { return false }
        if dndStartHour < dndEndHour {
            return hour >= dndStartHour && hour < dndEndHour
        } else {
            // 跨午夜：22 点之后或 8 点之前
            return hour >= dndStartHour || hour < dndEndHour
        }
    }

    /// 全屏隐藏是否生效（开关开着且确实在全屏）
    var shouldHideForFullScreen: Bool { hideOnFullScreen && isFullScreenApp }

    // MARK: 精细调节（视觉，9 项）
    /// 强调色：0 = 跟随专辑封面，1... 为预设色下标
    @Published var customAccent: Int =
        UserDefaults.standard.object(forKey: "tune.accent") as? Int ?? 0
    /// 阴影强度（乘到展开态黑色阴影上）
    @Published var shadowStrength: Double =
        UserDefaults.standard.object(forKey: "tune.shadow") as? Double ?? 0.8
    /// 玻璃边缘描边亮度
    @Published var rimBrightness: Double =
        UserDefaults.standard.object(forKey: "tune.rim") as? Double ?? 0.5
    /// 顶部高光强度
    @Published var sheenStrength: Double =
        UserDefaults.standard.object(forKey: "tune.sheen") as? Double ?? 0.5
    /// 展开面板整体不透明度
    @Published var panelOpacity: Double =
        UserDefaults.standard.object(forKey: "tune.opacity") as? Double ?? 1.0
    /// 动画速度倍率（越小越快）
    @Published var animationSpeed: Double =
        UserDefaults.standard.object(forKey: "tune.animSpeed") as? Double ?? 1.0
    /// 减弱动态效果
    @Published var reduceMotion: Bool =
        UserDefaults.standard.object(forKey: "tune.reduceMotion") as? Bool ?? false
    /// 收起态圆角风格：0 = 全圆，1 = 连续圆角
    @Published var compactRoundStyle: Int =
        UserDefaults.standard.object(forKey: "tune.roundStyle") as? Int ?? 0
    /// 字体基准倍率
    @Published var textSizeBase: Double =
        UserDefaults.standard.object(forKey: "tune.textSize") as? Double ?? 1.0

    /// 实际生效的强调色（跟随封面或手动预设）
    /// 推理强度五档，档位就是温度
    static let reasoningTemps: [Double] = [0.10, 0.30, 0.60, 0.90, 1.20]
    static let reasoningNames = ["Off", "Low", "Medium", "High", "Max"]

    /// 当前温度落在哪一档
    var reasoningIndex: Int {
        var best = 0
        for (i, v) in Self.reasoningTemps.enumerated() {
            if abs(v - aiTemperature) < abs(Self.reasoningTemps[best] - aiTemperature) { best = i }
        }
        return best
    }

    func setReasoningIndex(_ i: Int) {
        let idx = max(0, min(Self.reasoningTemps.count - 1, i))
        aiTemperature = Self.reasoningTemps[idx]
        UserDefaults.standard.set(aiTemperature, forKey: "ai.temperature")
    }

    /// 上下文占用 token：有后端真实输入用量就用真实值；没有就按这一轮真正要发的提示词
    /// （系统 + 历史）兜底折算，不计正在生成的助手回复。
    var chatContextTokens: Double {
        if measuredContextTokens > 0 { return measuredContextTokens }
        return estimatedPromptTokens()
    }

    /// 兜底估算：口径对齐真正发给模型的提示词，不把本轮输出算进上下文。
    private func estimatedPromptTokens() -> Double {
        var parts = [islandContextSystem()]
        if let block = screenContextBlock, !block.isEmpty { parts.append(block) }
        var turns = chatTurns
        // 生成中的最后一条 assistant 是在飞回复，不算历史上下文
        if let last = turns.last, last.role == "assistant", chatBusy {
            turns.removeLast()
        }
        for t in turns {
            parts.append(t.text)
            if !t.thought.isEmpty { parts.append(t.thought) }
        }
        return ContextMeter.tokens(in: parts)
    }

    /// 控制台上下文占用：用这一轮真正发出去的提示词（系统提示 + 任务 + 目录树 + 观测结果），
    /// 不再只数界面上那几行字——那样会出现「一条消息 1%、两条消息 2%」的假数字。
    var codingContextTokens: Double {
        if codingPromptTokens > 0 { return codingPromptTokens }
        return ContextMeter.tokens(in: codingTurns.map { $0.text })
    }

    var effectiveAccent: Color {
        if customAccent == 0 { return accent }
        return Self.accentPresets[min(max(customAccent - 1, 0), Self.accentPresets.count - 1)]
    }

    static let accentPresets: [Color] = [
        Color(red: 0.36, green: 0.66, blue: 1.0),   // 蓝
        Color(red: 0.96, green: 0.42, blue: 0.24),   // 橙红
        Color(red: 0.30, green: 0.85, blue: 0.55),   // 绿
        Color(red: 0.69, green: 0.52, blue: 0.95),   // 紫
        Color(red: 0.99, green: 0.78, blue: 0.27),   // 黄
        Color(red: 0.18, green: 0.82, blue: 0.82)    // 青
    ]

    // MARK: 精细调节（行为，15 项）
    /// 菜单栏图标显示
    @Published var showMenuBarIcon: Bool =
        UserDefaults.standard.object(forKey: "tune.menuBar") as? Bool ?? true
    /// 点击岛外区域自动收起
    @Published var clickOutsideCollapse: Bool =
        UserDefaults.standard.object(forKey: "tune.clickOutside") as? Bool ?? true
    /// 悬停展开延迟（秒）
    @Published var hoverExpandDelay: Double =
        UserDefaults.standard.object(forKey: "tune.hoverDelay") as? Double ?? 0.08
    /// 收起延迟（秒）
    @Published var collapseDelay: Double =
        UserDefaults.standard.object(forKey: "tune.collapseDelay") as? Double ?? 0.35
    /// 剪贴板历史最大条数
    @Published var clipboardMaxCount: Int =
        UserDefaults.standard.object(forKey: "tune.clipMax") as? Int ?? 6
    /// 剪贴板自动去重
    @Published var clipboardDedup: Bool =
        UserDefaults.standard.object(forKey: "tune.clipDedup") as? Bool ?? true
    /// 主页迷你卡最多显示几条：待办
    @Published var todoVisibleCount: Int =
        UserDefaults.standard.object(forKey: "ui.todoVisible") as? Int ?? 2
    /// 主页迷你卡最多显示几条：最近笔记
    @Published var noteVisibleCount: Int =
        UserDefaults.standard.object(forKey: "ui.noteVisible") as? Int ?? 2
    /// 主页迷你卡最多显示几条：文件暂存
    @Published var fileVisibleCount: Int =
        UserDefaults.standard.object(forKey: "ui.fileVisible") as? Int ?? 2
    /// 番茄钟默认时长（分钟）
    @Published var pomodoroDefaultMinutes: Double =
        UserDefaults.standard.object(forKey: "tune.pomoDefault") as? Double ?? 25
    /// 番茄钟短休息时长（分钟）
    @Published var pomodoroBreakMinutes: Double =
        UserDefaults.standard.object(forKey: "tune.pomoBreak") as? Double ?? 5
    /// 番茄钟时长选择浮层是否展开（临时状态，不持久化）
    @Published var pomodoroSheet: Bool = false
    /// 计时结束播放提示音
    @Published var timerSoundEnabled: Bool =
        UserDefaults.standard.object(forKey: "tune.timerSound") as? Bool ?? true
    /// 提示音名称
    @Published var timerSoundName: String =
        UserDefaults.standard.string(forKey: "tune.timerSoundName") ?? "Glass"
    /// 天气自动刷新间隔（分钟）
    @Published var weatherRefreshMinutes: Int =
        UserDefaults.standard.object(forKey: "tune.weatherRefresh") as? Int ?? 60
    /// 温度单位：0 摄氏度，1 华氏度
    @Published var temperatureUnit: Int =
        UserDefaults.standard.object(forKey: "tune.tempUnit") as? Int ?? 0
    /// 24 小时制
    @Published var use24Hour: Bool =
        UserDefaults.standard.object(forKey: "tune.hour24") as? Bool ?? true
    /// AI 保留的对话轮数
    @Published var aiHistoryTurns: Int =
        UserDefaults.standard.object(forKey: "tune.aiHistory") as? Int ?? 10
    /// 音量 HUD 显示百分比数字
    @Published var volumeShowPercent: Bool =
        UserDefaults.standard.object(forKey: "tune.volumePercent") as? Bool ?? true

    static let timerSoundOptions = ["Glass", "Ping", "Hero", "Funk", "Pop", "Basso"]

    /// 由 AppDelegate 注入：打开设置窗口
    var onOpenSettings: (() -> Void)?
    /// 由 AppDelegate 注入：切到 AI 页签时让窗口拿到键盘焦点
    var onNeedKeyboard: (() -> Void)?

    private var collapseWork: DispatchWorkItem?
    private var expandWork: DispatchWorkItem?
    /// 切换页签/进入控制台后的短暂防误收窗口：尺寸正在变，先别判定“鼠标离开”。
    private var panelSwitchWork: DispatchWorkItem?
    private var panelSwitchGraceUntil = Date.distantPast
    private var cursorInside = false
    private var transientWork: DispatchWorkItem?
    private var tickCount = 0
    private var lastVolume: Double = -1
    private var lastPasteboardCount = NSPasteboard.general.changeCount
    private var selfAdjustingVolume = false
    private var copyingFromIsland = false

    // MARK: - 几何

    /// 展开 = 鼠标悬停 或 被点击固定
    /// 调试/自检用：强制常驻展开，不受鼠标位置影响
    var forceExpanded = false

    var expanded: Bool { hovered || pinned || forceExpanded }

    /// 形变过渡进行中：此时关掉液态玻璃与阴影，避免每帧重新栅格化掉帧
    @Published private(set) var morphing = false
    private var morphWork: DispatchWorkItem?

    /// 正在逐字吐东西（AI 回答 / 控制台思考 / 代码流）：
    /// 玻璃层的交互高光这时会每帧重算，直接关掉，等停下再恢复。
    var streamingHot: Bool { chatBusy || codingRunActive || !codingThoughtDone }

    func beginMorph(_ seconds: Double = 0.62) {
        morphWork?.cancel()
        if !morphing { morphing = true }
        // 形变状态只用于临时关闭昂贵材质/阴影，时长跟随主动画与“减弱动态效果”，
        // 避免界面已经落稳后还多挂半秒低质量状态。
        let resolved = reduceMotion ? min(seconds, 0.18) : seconds * animationSpeed
        let work = DispatchWorkItem { [weak self] in self?.morphing = false }
        morphWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + resolved, execute: work)
    }

    var hitRect: CGRect {
        let g = geometry
        // 刘海态整条黑条会右移让开相机，命中框必须跟着走，否则点不到
        return CGRect(x: (windowSize.width - g.size.width) / 2 + g.xOffset,
                      y: g.topInset,
                      width: g.size.width,
                      height: g.size.height)
    }

    /// 悬停判定的边缘缓冲（点）：展开后鼠标要超出视觉边缘这么多才算离开，
    /// 用迟滞打破「在边缘反复进/出」的放大缩小抖动。
    let hoverEdgeMargin: CGFloat = 14

    /// 供 hosting 视图判断光标是否算悬停（含迟滞边距），坐标为窗口视图点
    func isHoverPointInside(_ p: CGPoint) -> Bool {
        let m: CGFloat = expanded ? hoverEdgeMargin : 0
        return hitRect.insetBy(dx: -m, dy: -m).contains(p)
    }

    /// 锁头圆按钮的边长（点）
    var lockSize: CGFloat { 22 * screenScale }

    /// 锁头在窗口视图坐标下的命中框（浮在面板右下角外侧）；收起时为零
    var lockRect: CGRect {
        guard expanded else { return .zero }
        let ls = lockSize
        let h = hitRect
        let center = CGPoint(x: h.maxX + ls * 0.35, y: h.maxY + ls * 0.15)
        return CGRect(x: center.x - ls / 2, y: center.y - ls / 2, width: ls, height: ls)
    }

    /// 收起小岛用的更小缩放（展开面板保持 screenScale 原尺寸）
    var compactScale: CGFloat { screenScale * CGFloat(compactRatio) }

    // 离屏逐帧录制：用外部计算好的几何覆盖真实几何，并关闭隐式动画，保证逐帧确定
    var snapshotMode = false
    var snapshotOverride: IslandGeometry?
    var snapshotHideLock = false

    /// 紧凑语音云只展示本次进入后最新一条可阅读的 AI 文本；工具 JSON/思考块不进回答条。
    var voicePilotAnswer: String {
        guard voicePilotActive, voicePilotStartTurnIndex < chatTurns.count else { return "" }
        for turn in chatTurns[voicePilotStartTurnIndex...].reversed() where turn.role == "assistant" {
            var text = MCPToolSyntax.strip(turn.text)
            text = text.replacingOccurrences(
                of: #"(?s)<think>.*?(</think>|$)"#,
                with: "",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
        }
        return ""
    }

    var geometry: IslandGeometry {
        if let o = snapshotOverride { return o }
        // 展开态：标准面板 404×192；启动台 / AI 对话单独放大，看得清
        if expanded && transient == nil {
            let base = CGFloat(panelWidth)
            var w = base
            var h: CGFloat = 192
            // 代码控制台可能从主页/聊天任何位置进入，尺寸只认 codingMode，
            // 不再依赖 panel 恰好停在 .chat；否则会按主页高度收尾，下半截直接透明。
            if voicePilotActive {
                w = PanelMetrics.Content.voicePilotWidth
                h = PanelMetrics.Content.voicePilotHeight(answer: voicePilotAnswer)
            } else if codingMode {
                w = base + 680
                h = PanelMetrics.height(PanelMetrics.Content.coding)
            } else {
                // 所有普通面板共用同一个宽度：切页只改高度，不再横向收缩。
                // 宽度固定后，鼠标在顶栏切页时始终留在岛内，不会被“缩窄”甩到外面。
                w = max(base + 292, 680)
                switch panel {
                case .launcher:
                    h = PanelMetrics.height(PanelMetrics.Content.launcher)   // 452
                case .chat:
                    h = PanelMetrics.height(PanelMetrics.Content.chat) + CGFloat(chatExtraHeight)
                case .files:
                    if partsWorkbenchOpen {
                        h = activeOp != nil
                            ? PanelMetrics.height(PanelMetrics.Content.filesOp)
                            : PanelMetrics.height(PanelMetrics.Content.workbench)
                    } else {
                        h = PanelMetrics.height(PanelMetrics.Content.files)
                    }
                case .music:
                    h = PanelMetrics.height(PanelMetrics.Content.music)
                case .todo:
                    // 行数少的时候面板跟着收，别让空着的地方留一大块死黑
                    h = PanelMetrics.height(PanelMetrics.Content.todo(
                        rows: min(todos.count, 8),
                        hasFooterButton: todos.contains(where: { $0.done })))
                case .notes:
                    h = PanelMetrics.height(PanelMetrics.Content.notes(lines: scratchpadLines))
                case .home:
                    h = PanelMetrics.homeHeight                              // 276，底边贴住第二排
                case .clipboard:
                    h = PanelMetrics.height(PanelMetrics.Content.clipboard(rows: clipboardItems.count))
                case .timer:
                    h = PanelMetrics.height(PanelMetrics.Content.standard)   // 192
                }
            }
            let k = CGFloat(panelScale)
            // MacBook 刘海/灵动岛避让：面板向下长，顶部仍贴边，内容同步下推
            let extraH = notchClearance
            let headerExtra: CGFloat = 0
            let size = CGSize(width: w * k * screenScale,
                              height: h * k * screenScale + extraH + headerExtra)
            let radius = min(CGFloat(cornerRadius), h * k / 2) * screenScale
            let attachedToTop = effectiveDeviceKind == .notch
            let topInset = CGFloat(WindowGeometry.outerTopInset(
                attachedToTop: attachedToTop,
                userTopInset: compactTopInset,
                compactScale: Double(compactScale)
            ))
            // 刘海形态：贴住屏幕最顶（无 topInset），上圆角为 0 像真刘海；灵动岛形态悬浮全圆角。
            // 悬浮形态不能再写死 8pt：必须与收起胶囊的顶部锚点一致，展开时才不会向下跳。
            if attachedToTop {
                return IslandGeometry(size: size, topInset: topInset, topRadius: 0, bottomRadius: radius)
            }
            return IslandGeometry(size: size, topInset: topInset, topRadius: radius, bottomRadius: radius)
        }

        // 收起态 / 临时 HUD：更小、更贴近屏幕顶部
        let c = compactScale
        var w: CGFloat
        var h: CGFloat
        var r: CGFloat

        let baseW = CGFloat(compactWidth)
        let baseH = CGFloat(compactHeight)
        // 刘海形态（仅静态收起态，HUD 临时态仍用胶囊）：贴顶、上圆角为 0、整体加宽
        let notchForm = effectiveDeviceKind == .notch && transient == nil

        switch transient {
        case .volume:
            w = baseW + 44; h = baseH
        case .clipboard:
            w = baseW + 76; h = baseH
        case .timerDone:
            w = baseW + 120; h = baseH + 4
        case .notice:
            w = baseW + 92; h = baseH
        case .live(let ev):
            // 扩展可以随便写标题，宽度跟着字走，长到 260 就打住
            let chars = ev.title.count + ev.detail.count
            let extra = 96 + CGFloat(max(0, chars - 18)) * 6.2
            w = baseW + min(260, extra); h = baseH
        case .none:
            if timer.running {
                w = baseW + 52; h = baseH
            } else if nowPlaying != nil {
                w = baseW + 120; h = baseH
            } else {
                w = notchForm ? baseW + 44 : baseW; h = baseH
            }
        }
        r = h / 2

        // 刘海屏：相机位置不能显示任何像素，给它留一条正中空隙，内容整体挪到右侧。
        // 空隙宽度来自系统实测（NSScreen 辅助区），不是猜的。
        let gap = collapsedNotchGap
        var xOffset: CGFloat = 0
        if gap > 0, collapsedHasContent {
            let contentW = w * c
            let lead = notchLeadingSlot
            // 左右分栏：图标在相机左，文字在相机右，空隙始终压在屏幕正中。
            // 空隙在整条里的中心是 lead + gap/2，比黑条中心偏左 (lead-content)/2，
            // 所以整条要往右挪同样多，符号不能反。
            xOffset = (contentW - lead) / 2
            w = (lead + gap + contentW) / c
        } else if gap > 0, w * c < gap {
            w = gap / c                     // 空闲态：黑条正好和刘海一样宽，不露肩
        }

        let size = CGSize(width: w * c, height: h * c)
        if notchForm {
            // 真刘海：贴住屏幕最顶（无 topInset），上圆角 0，底部保留小圆角
            let bottomR = min(10, h / 2) * c
            return IslandGeometry(size: size, topInset: 0, topRadius: 0,
                                  bottomRadius: bottomR, xOffset: xOffset)
        }
        let radius = r * c
        let topInset = CGFloat(WindowGeometry.outerTopInset(
            attachedToTop: false,
            userTopInset: compactTopInset,
            compactScale: Double(c)
        ))
        return IslandGeometry(size: size, topInset: topInset,
                              topRadius: radius, bottomRadius: radius, xOffset: xOffset)
    }

    // MARK: - 生命周期

    func start() {
        notes = StashStore.shared.notes
        stashedFiles = StashStore.shared.files
        todos = StashStore.shared.todos
        LauncherService.shared.loadIfNeeded()
        launchApps = LauncherService.shared.apps
        refreshWeather()
        volume = AudioService.shared.volume()
        lastVolume = volume
        // 【对标 Veylit】音量由 CoreAudio 设备/音量/静音事件推送；共享时钟不再周期读取。
        AudioService.shared.startMonitoring { [weak self] value in
            self?.receiveVolume(value)
        }
        refreshStats()
        pollNowPlaying()

        // 不再单开 4Hz 定时器：挂到全 App 唯一的时钟上，每 5 帧跑一次（20Hz ÷ 5 = 250ms）
        PointerClock.shared.addEvery(frames: 5) { [weak self] dt in
            MainActor.assumeIsolated { self?.tick(dt: dt) }
        }
    }

    private func tick(dt: TimeInterval = 0.25) {
        tickCount += 1
        // 用真实经过时长扣倒计时：鼠标静止时时钟会降频，
        // 固定扣 0.25 秒会让番茄钟跟着变慢。
        let elapsed = min(2, max(0.05, dt))

        if timer.running {
            timer.remaining = max(0, timer.remaining - elapsed)
            if timer.remaining <= 0 { finishTimer() }
        }
        // 音量由 CoreAudio 属性监听推送，不再挂在共享时钟上周期读取。
        // 音乐没在放、也没开着音乐面板时，没必要每秒去问一遍 MediaRemote / QuickTime（AX 遍历不便宜）
        let musicHot = (nowPlaying?.isPlaying ?? false) || panel == .music || !lyricLines.isEmpty
        if tickCount % (musicHot ? 4 : 12) == 0 { pollNowPlaying() }
        if tickCount % 4 == 0 { refreshStatsIfVisible() }
        if tickCount % 4 == 0 { healCodingState() }
        if tickCount % 240 == 0 { refreshWeatherIfNeeded() }
        if tickCount % 3 == 0 { pollClipboard() }
        if tickCount % 4 == 0 { checkHealthReminders() }
    }

    /// 真实输入（鼠标/键盘）时调用，用于久坐计时复位
    func markUserActivity() { lastActiveAt = Date() }

    // MARK: - 展开 / 收起

    /// 面板尺寸切换时先稳住，不让光标因为旧边界消失而被判成“离开”。
    /// 这里只负责挡住动画期间的误收；宽限期结束后也不主动收起，
    /// 等鼠标真正移动、由下一次悬停判定决定，避免“点完就消失”。
    private func armPanelSwitchGrace(_ seconds: Double = 0.5) {
        panelSwitchWork?.cancel()
        collapseWork?.cancel()
        collapseWork = nil
        panelSwitchGraceUntil = Date().addingTimeInterval(seconds)
        let work = DispatchWorkItem { [weak self] in
            self?.panelSwitchWork = nil
        }
        panelSwitchWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.08, execute: work)
    }

    func setHover(_ inside: Bool) {
        cursorInside = inside
        // 框选进行中：岛必须一直收着，鼠标扫过来也不许弹出来遮挡选框
        if regionSelecting { return }
        if inside {
            collapseWork?.cancel()
            collapseWork = nil
            // 视觉操控入口需要先真的收回药丸，再向下长成云；这半秒内光标仍在原面板区域，
            // 不能被悬停检测立刻拉回大面板。
            if Date() < voicePilotTransitionUntil { return }
            guard !hovered else { return }
            guard expandWork == nil else { return }
            if hoverExpandDelay > 0 {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.cursorInside, !self.hovered else { return }
                    withAnimation(Self.spring) {
                        self.hovered = true
                        if !self.pinned { self.panel = self.preferredPanel() }
                    }
                    self.expandWork = nil
                }
                expandWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + hoverExpandDelay, execute: work)
            } else {
                withAnimation(Self.spring) {
                    hovered = true
                    if !pinned { panel = preferredPanel() }
                }
            }
        } else {
            expandWork?.cancel()
            expandWork = nil
            guard !locked else { return }          // 锁住时鼠标移开也不收起
            guard !cameraMirrorOpen else { return } // 镜子打开时鼠标移开不收起，只能叉掉或点外面
            guard !forceExpanded else { return }
            guard hovered else { return }        // 已经收起了
            if Date() < panelSwitchGraceUntil {  // 面板正在换尺寸，先别收
                collapseWork?.cancel()
                collapseWork = nil
                return
            }
            guard collapseWork == nil else { return }  // 已在排队，别反复重排
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.locked, !self.blockingCollapse, !self.fullScreenPeek else { return }
                withAnimation(Self.spring) {
                    // 真离开岛了：先把模型下拉关掉，别让它跟着岛一起消失留下半开状态
                    self.showModelPicker = false
                    self.hovered = false
                    self.pinned = false
                }
                self.collapseWork = nil
            }
            collapseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + collapseDelay, execute: work)
        }
    }

    /// 任务结束/停止时鼠标已经在外面：重新走一遍离开判定。
    /// 之前生成中把收起请求挡掉了，结束后又没人再触发，面板就会一直挂着。
    private func recheckCollapseAfterBusy() {
        guard hovered, !cursorInside, !locked else { return }
        setHover(false)
    }

    private func preferredPanel() -> IslandPanel {
        if timer.running { return .timer }
        if nowPlaying != nil { return .music }
        return panel
    }

    // MARK: - 视觉操控紧凑语音云

    /// 从 AI 大面板进入：先收回普通药丸，再展开成中等云，保留用户要求的两段形变。
    func enterVoicePilot() {
        let token = UUID()
        voicePilotToken = token
        workHubMode = .visionPilot
        voicePilotAnswerReset()

        if expanded {
            voicePilotTransitionUntil = Date().addingTimeInterval(0.52)
            expandWork?.cancel()
            collapseWork?.cancel()
            withAnimation(Self.geometrySpring) {
                hovered = false
                pinned = false
            }
            beginMorph(0.42)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.46) { [weak self] in
                self?.openVoicePilot(token: token)
            }
        } else {
            openVoicePilot(token: token)
        }
    }

    private func openVoicePilot(token: UUID) {
        guard voicePilotToken == token else { return }
        voicePilotTransitionUntil = .distantPast
        voicePilotActive = true
        voicePilotAnswerReset()
        workHubMode = nil
        panel = .chat
        pinned = true
        hovered = true
        armPanelSwitchGrace(0.65)
        beginMorph(0.56)
    }

    private func voicePilotAnswerReset() {
        voicePilotStartTurnIndex = chatTurns.count
        voicePilotControlHint = false
    }

    /// 用户主动展开完整对话，或出现审批/Agent 提问时回到既有聊天界面，绝不绕过批准链路。
    func exitVoicePilotToChat() {
        voicePilotToken = UUID()
        voicePilotTransitionUntil = .distantPast
        voicePilotActive = false
        workHubMode = nil
        panel = .chat
        pinned = true
        hovered = true
        armPanelSwitchGrace(0.55)
        beginMorph(0.5)
    }

    func closeVoicePilot() {
        voicePilotToken = UUID()
        voicePilotTransitionUntil = .distantPast
        voicePilotActive = false
        workHubMode = nil
        withAnimation(Self.geometrySpring) {
            hovered = false
            pinned = false
        }
        beginMorph(0.42)
    }

    /// 正在生成回答时，鼠标移出也不收起（免得打断）；草稿不算。
    private var blockingCollapse: Bool {
        // 只有真的在生成时才阻止收起。输入框里有草稿不算——草稿会保留，
        // 鼠标移开就应该收，不然用户会觉得面板“焊死”在屏幕上。
        if chatBusy { return codingMode ? codingAgent.running : true }
        if !pendingApproval.isEmpty || pendingAgentQuestion != nil { return true }
        if editingEndpoint { return true }
        return false
    }

    /// Agent 弹出审批 / 问题时，把岛带到对话页并保持展开；不抢键盘焦点，避免打断当前 App。
    private func presentAgentIntervention() {
        collapseWork?.cancel()
        collapseWork = nil
        if panel != .chat {
            armPanelSwitchGrace()
            panel = .chat
        }
        withAnimation(Self.spring) {
            pinned = true
            hovered = true
        }
    }

    func toggleExpanded() {
        collapseWork?.cancel()
        if pinned {
            withAnimation(Self.spring) {
                pinned = false
                hovered = false
            }
        } else {
            withAnimation(Self.spring) {
                panel = preferredPanel()
                pinned = true
                hovered = true
            }
        }
    }

    /// 锁头：锁住固定不消失；解锁后按光标位置决定是否收起
    func toggleLock() {
        withAnimation(Self.quick) {
            locked.toggle()
            if locked {
                hovered = true
                pinned = true
            } else {
                pinned = false
                if !cursorInside { hovered = false }
            }
        }
    }

    /// 全局快捷键触发：展开 / 收起明确切换，不依赖鼠标当前位置
    func hotKeyToggle() {
        collapseWork?.cancel()
        withAnimation(Self.spring) {
            if expanded {
                hovered = false
                pinned = false
            } else {
                panel = preferredPanel()
                pinned = true
                hovered = true
            }
        }
    }

    func select(_ p: IslandPanel) {
        if p != panel { armPanelSwitchGrace() }
        withAnimation(Self.spring) { panel = p }
        headerMenu = .none
        if p == .chat {
            pinned = true          // 提问时别被鼠标移出收起来
            onNeedKeyboard?()      // 让窗口拿到键盘焦点
            if llamaModels.isEmpty { refreshLlamaModels() }
        }
    }

    /// 带着文件拖进岛时：自动展开并直接跳到文件栏（空手悬停不走这里）
    func presentFilesForDrop() {
        guard !expanded || panel != .files else { return }
        armPanelSwitchGrace()
        withAnimation(Self.quick) {
            hovered = true
            panel = .files
        }
    }

    // MARK: - 本地 llama 后端

    func refreshLlamaModels() {
        guard let base = LlamaService.baseURL(llamaEndpoint) else {
            llamaConnected = false
            llamaError = "地址格式不对"
            return
        }
        Task {
            do {
                let models = try await LlamaService.models(baseURL: base)
                llamaModels = models
                if llamaModel.isEmpty || !models.contains(llamaModel) {
                    llamaModel = models.first ?? ""
                    UserDefaults.standard.set(llamaModel, forKey: "llamaModel")
                }
                llamaConnected = true
                llamaError = nil
                await ensureVisionCaps()
            } catch {
                llamaConnected = false
                llamaError = "连不上 \(llamaEndpoint)"
            }
        }
    }

    func chooseModel(_ name: String) {
        llamaModel = name
        UserDefaults.standard.set(name, forKey: "llamaModel")
    }

    func saveEndpoint(_ value: String) {
        llamaEndpoint = value
        UserDefaults.standard.set(value, forKey: "llamaEndpoint")
        llamaConnected = false
        refreshLlamaModels()
    }

    /// 视觉操控专用端点：不动 Ollama 那个槽位
    func saveGuiEndpoint(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guiEndpoint = trimmed
        UserDefaults.standard.set(trimmed, forKey: "guiEndpoint")
    }

    func saveGuiModel(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guiModel = trimmed
        UserDefaults.standard.set(trimmed, forKey: "guiModel")
    }

    func collapseIfIdleAndAway() {
        guard !hovered, !blockingCollapse else { return }
        withAnimation(Self.spring) {
            hovered = false
            pinned = false
        }
    }

    // MARK: 编码控制台

    var codexWorkspaceName: String {
        guard !codexWorkspace.isEmpty else { return "选项目" }
        return (codexWorkspace as NSString).lastPathComponent
    }

    var codexWorkspaceIsValid: Bool {
        guard !codexWorkspace.isEmpty else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: codexWorkspace, isDirectory: &isDir)
            && isDir.boolValue
    }

    /// 本地 Ollama 的 OpenAI 兼容入口
    private var localCodingBase: String {
        var base = llamaEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if !base.hasSuffix("/v1") { base += "/v1" }
        return base
    }

    /// 控制台当前选中的模型连接；nil 表示还没选好
    var codingConfig: CodingModelConfig? {
        switch codingSource {
        case .local:
            let picked = codingLocalModel.isEmpty
                ? (llamaModel.isEmpty ? (llamaModels.first { !Self.isVisionModel($0) } ?? llamaModels.first ?? "") : llamaModel)
                : codingLocalModel
            guard !picked.isEmpty else { return nil }
            return CodingModelConfig(source: .local, providerName: "本地 Ollama",
                                     baseURL: localCodingBase, apiKey: "", model: picked,
                                     providerID: nil)
        case .cloud:
            guard let id = codingCloudID,
                  let p = cloudProviders.first(where: { $0.id == id }) else { return nil }
            guard !p.model.isEmpty else { return nil }
            return CodingModelConfig(source: .cloud, providerName: p.name,
                                     baseURL: p.baseURL, apiKey: p.apiKey, model: p.model,
                                     providerID: p.id, presetId: p.presetId)
        case .custom:
            let base = codingCustomBase.trimmingCharacters(in: .whitespacesAndNewlines)
            let model = codingCustomModel.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !base.isEmpty, !model.isEmpty else { return nil }
            return CodingModelConfig(source: .custom, providerName: "自定义 API",
                                     baseURL: base, apiKey: codingCustomKey, model: model,
                                     providerID: nil)
        }
    }

    var codingModelLabel: String {
        guard let c = codingConfig else { return "选模型" }
        return c.displayName
    }

    /// 当前云端厂商的余额接口不支持时，让卡片能把用户送到厂商控制台。
    var codingQuotaConsoleURL: URL? {
        guard let id = codingCloudID,
              let p = cloudProviders.first(where: { $0.id == id }),
              let preset = p.presetId.flatMap({ pid in CloudPresets.all.first { $0.id == pid } })
        else { return nil }
        return URL(string: preset.keyURL)
    }

    /// 进控制台、切换云端模型、填完 Key、每次任务结束后各刷一次。
    func refreshCodingQuota() {
        codingQuotaTask?.cancel()
        guard let config = codingConfig, config.source == .cloud else {
            codingQuota = nil
            codingQuotaLoading = false
            codingQuotaNote = codingSource == .cloud ? "先选一个云端模型" : ""
            return
        }
        codingQuotaLoading = true
        codingQuotaNote = ""
        let task = Task { [weak self] in
            do {
                let quota = try await CodingQuotaService.fetch(config)
                guard !Task.isCancelled, let self else { return }
                self.codingQuota = quota
                self.codingQuotaNote = ""
                self.codingQuotaLoading = false
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.codingQuota = nil
                self.codingQuotaNote = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
                self.codingQuotaLoading = false
            }
        }
        codingQuotaTask = task
    }

    var codingNeedsKey: Bool {
        guard let c = codingConfig else { return false }
        return c.source != .local && c.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 点顶栏那枚代码图标：先开岛内的项目选择，不直接进控制台
    func toggleCodingMode() {
        // 先允许关闭：任务卡住时也必须有一条明确退路，不能被 chatBusy 拦住。
        if codingMode { closeCodingConsole(); return }
        guard !chatBusy else { return }
        if codingSetup { codingSetup = false; return }
        openCodingSetup()
    }

    func openCodingSetup() {
        guard !chatBusy else { return }
        pinned = true
        codingSetup = true
        codingModelMenu = false
        codingKeyEditor = false
        codingSetupError = nil
        let start = codexWorkspaceIsValid
            ? codexWorkspace
            : NSHomeDirectory()
        setCodingBrowse(start)
        if llamaModels.isEmpty { refreshLlamaModels() }
    }

    /// 岛内文件夹浏览：只列目录，不弹系统面板也能选
    func setCodingBrowse(_ path: String) {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            codingSetupError = "这个路径不是文件夹"
            return
        }
        codingSetupPath = url.path
        codingSetupError = nil
        do {
            let items = try FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles])
            codingSetupFolders = items.compactMap { item in
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey])
                guard values?.isDirectory == true else { return nil }
                return CodingFolder(name: item.lastPathComponent, path: item.path)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } catch {
            codingSetupFolders = []
            codingSetupError = "读不了这个文件夹：\(error.localizedDescription)"
        }
    }

    func codingBrowseUp() {
        let parent = URL(fileURLWithPath: codingSetupPath).deletingLastPathComponent().path
        guard parent != codingSetupPath else { return }
        setCodingBrowse(parent)
    }

    func codingBrowseInto(_ folder: CodingFolder) {
        setCodingBrowse(folder.path)
    }

    /// 选中文件夹后，岛体立刻长成代码控制台
    func enterCodingConsole(path: String? = nil) {
        let target = path ?? codingSetupPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target, isDirectory: &isDir), isDir.boolValue else {
            codingSetupError = "这个路径不是文件夹"
            return
        }
        let changed = codexWorkspace != target
        codexWorkspace = target
        UserDefaults.standard.set(target, forKey: "codex.workspace")
        if changed { codingTurns.removeAll(); codingPromptTokens = 0 }
        codingSteps.removeAll()
        codingThought = ""
        codingThoughtDone = false
        codingChangedFiles.removeAll()
        codingLastCommand = ""
        codingLastRunOutput = ""
        codingRunActive = false
        codingProjectFiles = []
        ProjectToolkit.shared.refresh(workspace: target)
        ProjectToolkit.shared.refreshGit()
        codingSetup = false
        codingSetupError = nil
        // 先把面板长开，文件树在后台扫；之前同步递归扫描会把主线程按住，
        // 选完文件夹后展开就“卡顿一下子”。
        beginMorph(0.45)
        armPanelSwitchGrace(0.75)
        // 内容切换不再套弹簧：三栏第一次布局很重，交给外层窗口/裁剪做形变，
        // 内部直接换好，展开过程就不会一边长框架一边重排三栏。
        var swap = Transaction()
        swap.animation = nil
        withTransaction(swap) {
            imageMode = false
            codingMode = true
            panel = .chat
            showModelPicker = false
            showAttachMenu = false
            showReasoningPanel = false
            showTaskShelf = false
        }
        pinned = true
        refreshCodingFiles()
        if llamaModels.isEmpty { refreshLlamaModels() }
        persistCodingChoice()
        refreshCodingQuota()
    }

    func closeCodingConsole() {
        // 关闭时必须把 busy / 计划一起收尾；否则 chatBusy 永远为 true，
        // 鼠标移出不会收起，代码图标也再也点不开。
        armPanelSwitchGrace()
        stopCodingTask()
        codingStatus = ""
        withAnimation(Self.quick) { codingMode = false }
    }

    /// 控制台里换项目：先缩回聊天面板，再展开岛内文件夹选择
    func changeCodingProject() {
        guard !chatBusy else { return }
        armPanelSwitchGrace()
        withAnimation(Self.quick) { codingMode = false }
        openCodingSetup()
    }

    /// 控制台右上角的「换项目」：系统面板选完也直接进入
    func chooseCodexWorkspace(start: Bool = false) {
        guard !chatBusy else { return }
        pinned = true
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "打开编码控制台"
        panel.message = "模型只会在这个文件夹里读写代码"
        panel.directoryURL = codexWorkspaceIsValid
            ? URL(fileURLWithPath: codexWorkspace)
            : FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first

        guard panel.runModal() == .OK, let url = panel.url else { return }
        enterCodingConsole(path: url.path)
    }

    // MARK: 控制台模型选择

    func selectCodingLocal(_ name: String) {
        codingSource = .local
        codingLocalModel = name
        persistCodingChoice()
        withAnimation(Self.quick) { codingModelMenu = false }
    }

    func selectCodingCloud(_ provider: CloudProvider) {
        codingSource = .cloud
        codingCloudID = provider.id
        persistCodingChoice()
        withAnimation(Self.quick) { codingModelMenu = false }
        if provider.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            codingKeyDraft = ""
            codingKeyEditor = true
        }
        refreshCodingQuota()
    }

    func selectCodingCustom() {
        codingSource = .custom
        codingKeyDraft = codingCustomKey
        persistCodingChoice()
        withAnimation(Self.quick) { codingModelMenu = false; codingKeyEditor = true }
    }

    func saveCodingKey() {
        let key = codingKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        switch codingSource {
        case .cloud:
            guard let id = codingCloudID,
                  let idx = cloudProviders.firstIndex(where: { $0.id == id }) else { return }
            cloudProviders[idx].apiKey = key
            persistCloudProviders()
        case .custom:
            codingCustomKey = key
            UserDefaults.standard.set(key, forKey: "coding.custom.key")
        case .local:
            break
        }
        withAnimation(Self.quick) { codingKeyEditor = false }
        if codingSource == .cloud { refreshCodingQuota() }
    }

    func saveCodingCustomEndpoint() {
        codingCustomBase = codingCustomBase.trimmingCharacters(in: .whitespacesAndNewlines)
        codingCustomModel = codingCustomModel.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(codingCustomBase, forKey: "coding.custom.base")
        UserDefaults.standard.set(codingCustomModel, forKey: "coding.custom.model")
    }

    private func persistCodingChoice() {
        UserDefaults.standard.set(codingSource.rawValue, forKey: "coding.source")
        UserDefaults.standard.set(codingLocalModel, forKey: "coding.local.model")
        if let id = codingCloudID {
            UserDefaults.standard.set(id.uuidString, forKey: "coding.cloud.id")
        }
        UserDefaults.standard.set(codingCustomBase, forKey: "coding.custom.base")
        UserDefaults.standard.set(codingCustomModel, forKey: "coding.custom.model")
        UserDefaults.standard.set(codingCustomKey, forKey: "coding.custom.key")
    }

    // MARK: 控制台发送

    func sendCodingConsolePrompt() {
        let text = codingDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !chatBusy else { return }
        guard codexWorkspaceIsValid else {
            appendCoding(.error, "先选一个项目文件夹。")
            return
        }
        guard let config = codingConfig else {
            appendCoding(.error, "先选一个能用的模型。")
            return
        }
        if codingNeedsKey {
            appendCoding(.error, "这个云端模型还没填 API Key。")
            codingKeyDraft = ""
            codingKeyEditor = true
            return
        }

        codingDraft = ""
        pinned = true
        chatBusy = true
        codingStatus = "连接 \(config.model)"
        resetCodingProgress(task: text)
        codingTurns.append(.init(kind: .user, text: text))
        codingTurns.append(.init(kind: .system, text: "模型：\(config.displayName) · 目录：\(codexWorkspaceName)"))

        let workspace = URL(fileURLWithPath: codexWorkspace)
        codingPromptTokens = 0
        codingAgent.start(prompt: text, workspace: workspace, config: config,
                          temperature: aiTemperature,
                          onContext: { [weak self] tokens in
            Task { @MainActor in self?.codingPromptTokens = tokens }
        }) { [weak self] event in
            guard let self else { return }
            switch event {
            case .status(let s):
                self.codingStatus = s
                if s == "思考中" {
                    self.codingThoughtDone = false
                    self.noteRunningCodingStep("模型正在决定下一步")
                } else if s == "已停止" {
                    self.finishRunningCodingSteps(failed: true)
                    self.finishPlan(failed: true)
                    if self.codingPlan.isEmpty {
                        self.appendCodingStep("已停止", detail: "任务被手动停止", state: .failed)
                    }
                } else {
                    self.noteRunningCodingStep(s)
                }
            case .thoughtDelta(let delta):
                if self.codingThought.isEmpty {
                    self.codingThought = delta
                    self.codingThoughtStartedAt = Date()
                } else {
                    self.codingThought += delta
                }
                self.codingThoughtDone = false
            case .thoughtDone:
                self.codingThoughtDone = true
            case .thought(let thought):
                let trimmed = thought.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    if self.codingThought.isEmpty {
                        self.codingThought = trimmed
                        self.codingThoughtStartedAt = Date()
                    } else if !self.codingThought.contains(trimmed) {
                        let oldCount = self.codingThought.count
                        self.codingThoughtStartedAt = Date().addingTimeInterval(-Double(oldCount) / 240.0)
                        self.codingThought += "\n\n—— 下一步 ——\n" + trimmed
                    }
                }
                // 模型这一段推理已经返回，思考阶段就结束了；不等执行/主对话收尾。
                self.codingThoughtDone = true
                self.noteRunningCodingStep(thought)
            case .sayDelta(let delta):
                // 真流式 token 直接进同一段话，不再等整段回来再假打字。
                self.streamCodingAssistant(delta)
            case .say(let text):
                // 正式对话/代码走主对话；思考只留在左栏。
                self.finalizeCodingAssistant(text)
            case .plan(let titles):
                self.applyCodingPlan(titles)
            case .step(let index, let phase):
                self.updatePlanStep(index, phase: phase)
            case .command(let cmd):
                self.appendCoding(.command, "$ \(cmd)")
                self.codingStatus = "执行命令"
                self.codingLastCommand = cmd
                self.codingLastRunOutput = ""
                self.codingRunActive = true
                self.codingAwaitingRunOutput = true
                if self.codingPlan.isEmpty {
                    self.appendCodingStep("运行命令", detail: cmd, state: .running)
                }
            case .output(let output):
                self.appendCoding(.output, output)
                if self.codingAwaitingRunOutput {
                    self.codingLastRunOutput = output
                    self.codingAwaitingRunOutput = false
                    self.codingRunActive = false
                    self.finishRunningCodingSteps()
                }
            case .codeDraft(let path, let code):
                self.updateCodingCodeDraft(path: path, code: code)
            case .file(let path, let action, let before, let after):
                // 流式草稿已经占了这个文件的位置：直接定稿，不再追加第二张代码卡。
                if let idx = self.codingTurns.lastIndex(where: {
                    $0.kind == .code && $0.code?.path == path && $0.streaming
                }) {
                    self.codingTurns[idx].code = .init(path: path, action: action,
                                                      before: before, after: after)
                    // 定稿后要摘掉“写入中”，否则跑完了头部还挂着流式状态。
                    self.codingTurns[idx].streaming = false
                    if idx > 0, self.codingTurns[idx - 1].kind == .file {
                        self.codingTurns[idx - 1].text = "\(action) \(path)"
                    }
                } else {
                    self.appendCoding(.file, "\(action) \(path)")
                    self.appendCoding(.code, "", code: .init(path: path, action: action,
                                                             before: before, after: after))
                }
                self.codingStatus = "改文件"
                self.codingChangedFiles.insert(path)
                if self.codingPlan.isEmpty {
                    self.appendCodingStep("\(action)文件", detail: path, state: .done)
                }
                self.refreshCodingFiles()
            case .messageDelta(let delta):
                self.streamCodingAssistant(delta)
            case .message(let message):
                self.finalizeCodingAssistant(message)
                self.codingStatus = "完成"
                self.finishRunningCodingSteps()
                // finish 的总结就是计划里的“报告结果”这一步；把它标成完成，而不是未执行。
                if !self.codingPlan.contains(where: { $0.state == .failed }),
                   let lastPending = self.codingPlan.lastIndex(where: { $0.state == .pending || $0.state == .running }) {
                    self.codingPlan[lastPending].state = .done
                }
                self.finishPlan(failed: false)
                // 不把模型总结原样当成步骤文案：模型可能声称写了文件，但实际没有触发 write。
                if self.codingPlan.isEmpty {
                    let changed = self.codingChangedFiles.count
                    self.appendCodingStep("完成",
                                          detail: changed > 0 ? "本轮改动 \(changed) 个文件"
                                                              : "本轮完成，未改动文件",
                                          state: .done)
                }
                if self.codingThought.isEmpty {
                    self.codingThought = "模型没有提供逐步说明，结果见中间对话。"
                    self.codingThoughtStartedAt = Date()
                }
                self.codingThoughtDone = true
            case .failed(let reason):
                self.appendCoding(.error, reason)
                self.codingStatus = "出错了"
                self.finishRunningCodingSteps(failed: true)
                self.finishPlan(failed: true)
                if self.codingPlan.isEmpty {
                    self.appendCodingStep("失败", detail: reason, state: .failed)
                }
                if self.codingThought.isEmpty {
                    self.codingThought = reason
                    self.codingThoughtStartedAt = Date()
                } else {
                    let oldCount = self.codingThought.count
                    self.codingThoughtStartedAt = Date().addingTimeInterval(-Double(oldCount) / 240.0)
                    self.codingThought += "\n\n[错误] \(reason)"
                }
                self.codingThoughtDone = true
            case .finished:
                self.chatBusy = false
                self.codingThoughtDone = true
                // 兜底：任何没等到 .file 的流式代码卡，在任务结束时都停止“写入中”。
                for i in self.codingTurns.indices where self.codingTurns[i].streaming {
                    self.codingTurns[i].streaming = false
                }
                self.codingRunActive = false
                self.codingAwaitingRunOutput = false
                if self.codingStatus != "出错了" { self.codingStatus = "空闲" }
                self.finishRunningCodingSteps()
                self.recheckCollapseAfterBusy()
                self.refreshCodingQuota()
            }
        }
    }

    /// 模型还在吐 write 动作的 content：先占一张代码卡，跟着 token 长。
    private func updateCodingCodeDraft(path: String, code: String) {
        let path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, !code.isEmpty else { return }
        if let idx = codingTurns.lastIndex(where: {
            $0.kind == .code && $0.code?.path == path && $0.streaming
        }) {
            codingTurns[idx].code = .init(path: path, action: "写入", before: nil, after: code)
        } else {
            appendCoding(.file, "正在写入 \(path)")
            var entry = CodingEntry(kind: .code, text: "",
                                    code: .init(path: path, action: "写入", before: nil, after: code))
            entry.streaming = true
            codingTurns.append(entry)
            if codingTurns.count > 120 { codingTurns.removeFirst(codingTurns.count - 120) }
        }
        codingStatus = "写代码"
    }

    private func appendCoding(_ kind: CodingEntry.Kind, _ text: String,
                              code: CodingCodeBlock? = nil) {
        codingTurns.append(.init(kind: kind, text: text, code: code))
        if codingTurns.count > 120 { codingTurns.removeFirst(codingTurns.count - 120) }
    }

    /// 模型对用户说的正式话术进主对话；连续重复的同一段不重复追加。
    private func appendCodingAssistant(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let last = codingTurns.last, last.kind == .assistant, last.text == trimmed { return }
        appendCoding(.assistant, trimmed)
    }

    /// token 流：没有正在写的助手气泡就新建一个，否则把增量接在末尾。
    private func streamCodingAssistant(_ delta: String) {
        guard !delta.isEmpty else { return }
        if let last = codingTurns.last, last.kind == .assistant, last.streaming {
            codingTurns[codingTurns.count - 1].text += delta
        } else {
            var entry = CodingEntry(kind: .assistant, text: delta)
            entry.streaming = true
            codingTurns.append(entry)
            if codingTurns.count > 120 { codingTurns.removeFirst(codingTurns.count - 120) }
        }
    }

    /// 整段文本最终到达：把流式气泡定稿，避免和增量拼成两段。
    private func finalizeCodingAssistant(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let last = codingTurns.last, last.kind == .assistant, last.streaming {
            codingTurns[codingTurns.count - 1].text = trimmed
            codingTurns[codingTurns.count - 1].streaming = false
            return
        }
        appendCoding(.assistant, trimmed)
    }

    // MARK: 控制台左右栏

    private func resetCodingProgress(task: String) {
        codingSteps = [.init(title: "理解任务",
                             detail: String(task.prefix(90)),
                             state: .running)]
        codingPlan = []
        codingPlanCursor = 0
        codingThought = ""
        codingThoughtStartedAt = Date()
        codingThoughtDone = false
        codingLastCommand = ""
        codingLastRunOutput = ""
        codingRunActive = false
        codingAwaitingRunOutput = false
        codingChangedFiles.removeAll()
        refreshCodingFiles()
    }

    /// 模型在 thought 里写好计划后，用 plan 数组发过来。
    /// 一个任务只认第一份计划：后面模型再发新计划也不改，避免步骤序号和状态错位。
    private func applyCodingPlan(_ titles: [String]) {
        guard codingPlan.isEmpty else { return }
        let normalized = titles.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !normalized.isEmpty else { return }
        codingPlan = normalized.map { .init(title: $0) }
        codingPlanCursor = 0
    }

    /// index 从 1 开始；0 表示让界面顺延到下一个未完成项。
    private func updatePlanStep(_ index: Int, phase: String) {
        guard !codingPlan.isEmpty else { return }
        var target: Int?
        if index >= 1 && index <= codingPlan.count {
            target = index - 1
        } else if index == 0 {
            switch phase {
            case "running":
                target = codingPlan.indices.first {
                    $0 >= codingPlanCursor && codingPlan[$0].state == .pending
                } ?? codingPlan.indices.first { codingPlan[$0].state == .pending }
            case "done", "failed":
                target = codingPlan.indices.last { codingPlan[$0].state == .running }
            default:
                break
            }
        }
        guard let i = target, codingPlan.indices.contains(i) else { return }

        switch phase {
        case "running":
            for j in codingPlan.indices where codingPlan[j].state == .running && j != i {
                codingPlan[j].state = .done
            }
            codingPlan[i].state = .running
            codingPlan[i].detail = ""
            codingPlanCursor = i
        case "done":
            if codingPlan[i].state != .skipped { codingPlan[i].state = .done }
            codingPlanCursor = min(i + 1, codingPlan.count)
        case "failed":
            codingPlan[i].state = .failed
            codingPlanCursor = min(i + 1, codingPlan.count)
        default:
            break
        }
    }

    /// 任务结束时：正在跑的收尾；没跑的停止转圈，标记为未执行，不伪造对勾。
    private func finishPlan(failed: Bool) {
        for i in codingPlan.indices {
            switch codingPlan[i].state {
            case .running:
                codingPlan[i].state = failed ? .failed : .done
            case .pending:
                codingPlan[i].state = .skipped
            case .done, .failed, .skipped:
                break
            }
        }
    }

    private func appendCodingStep(_ title: String, detail: String, state: CodingStep.State) {
        codingSteps.append(.init(title: title, detail: detail, state: state))
        if codingSteps.count > 12 { codingSteps.removeFirst(codingSteps.count - 12) }
    }

    private func finishRunningCodingSteps(failed: Bool = false) {
        let placeholders: Set<String> = ["模型正在决定下一步", "思考中", "准备中", "执行命令", "改文件"]
        for i in codingSteps.indices where codingSteps[i].state == .running {
            codingSteps[i].state = failed ? .failed : .done
            if failed {
                if codingSteps[i].detail.isEmpty { codingSteps[i].detail = "失败" }
            } else if placeholders.contains(codingSteps[i].detail) {
                codingSteps[i].detail = "已完成"
            }
        }
    }

    private func noteRunningCodingStep(_ detail: String) {
        guard let i = codingSteps.lastIndex(where: { $0.state == .running }) else { return }
        codingSteps[i].detail = detail
    }

    /// 后台扫描项目树。文件多的时候同步递归会把主线程按住几百毫秒，
    /// 展开动画正好卡在那一下；现在改成 80ms 合并 + 后台线程，结果回主线程。
    func refreshCodingFiles() {
        codingFilesWork?.cancel()
        codingFilesWork = nil
        codingFilesGeneration += 1
        let generation = codingFilesGeneration

        guard codexWorkspaceIsValid else {
            codingProjectFiles = []
            return
        }
        let rootPath = codexWorkspace
        let work = DispatchWorkItem { [weak self] in
            let rows = Self.scanCodingFiles(rootPath: rootPath)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self,
                          self.codingFilesGeneration == generation,
                          self.codexWorkspace == rootPath else { return }
                    self.codingProjectFiles = rows
                }
            }
        }
        codingFilesWork = work
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    nonisolated private static func scanCodingFiles(rootPath: String) -> [CodingProjectFile] {
        let root = URL(fileURLWithPath: rootPath).standardizedFileURL
        let skip: Set<String> = [".git", ".build", ".swiftpm", "node_modules", "Library",
                                 "DerivedData", ".next", "dist", "build", ".venv", "__pycache__"]
        var rows: [CodingProjectFile] = []
        let limit = 260

        func walk(_ dir: URL, depth: Int) {
            guard rows.count < limit, depth <= 3 else { return }
            let items = (try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles])) ?? []
            let sorted = items.sorted { a, b in
                let ad = (try? a.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                let bd = (try? b.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if ad != bd { return ad && !bd }
                return a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
            }
            for item in sorted {
                guard rows.count < limit else { break }
                let name = item.lastPathComponent
                if skip.contains(name) { continue }
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                var rel = item.standardizedFileURL.path
                let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
                if rel.hasPrefix(base) { rel = String(rel.dropFirst(base.count)) }
                rows.append(.init(path: rel, name: name, depth: depth, isDir: isDir))
                if isDir { walk(item, depth: depth + 1) }
            }
        }

        walk(root, depth: 0)
        return rows
    }

    /// 结束事件丢了时的兜底：代理已经不在跑，就不要让 busy 把面板焊住。
    private func healCodingState() {
        guard codingMode, chatBusy, !codingAgent.running else { return }
        chatBusy = false
        codingRunActive = false
        codingAwaitingRunOutput = false
        if codingStatus != "出错了" { codingStatus = "已结束" }
        finishRunningCodingSteps(failed: true)
        finishPlan(failed: true)
        recheckCollapseAfterBusy()
    }

    /// 兼容旧聊天入口：编码模式下也把话交给控制台
    private func sendCodingPrompt(_ text: String) {
        codingDraft = text
        sendCodingConsolePrompt()
    }

    private func appendCodex(_ text: String) {
        appendCoding(.assistant, text)
    }

    // MARK: 空格长按听写

    /// 按住空格：先等 0.32s，确认不是打字时顺手一个空格，再开麦。
    func spaceDown() {
        guard !chatBusy, spacePressedAt == nil else { return }
        pinned = true
        spacePressedAt = Date()
        spaceDictating = false

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.spacePressedAt != nil else { return }
            self.spaceDictating = true
            self.beginDictation()
        }
        spaceHoldWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: work)
    }

    /// 松开空格：长按了就在这儿停；只是轻点时返回 true，让界面补一个空格。
    @discardableResult
    func spaceUp() -> Bool {
        guard spacePressedAt != nil else { return false }
        let quickTap = !spaceDictating
        spacePressedAt = nil
        spaceHoldWork?.cancel()
        spaceHoldWork = nil

        if spaceDictating {
            dictation.stop()
            spaceDictating = false
            return false
        }
        return quickTap
    }

    /// 面板收起 / 切到后台：别让麦克风一直开着
    func cancelSpaceDictation() {
        spacePressedAt = nil
        spaceHoldWork?.cancel()
        spaceHoldWork = nil
        spaceDictating = false
        dictation.stop()
    }

    private func beginDictation() {
        dictationBase = chatDraft
        dictation.onText = { [weak self] text in
            guard let self else { return }
            self.chatDraft = self.dictationBase.isEmpty
                ? text
                : self.dictationBase + " " + text
        }
        dictation.start()
    }

    func sendChat() {
        let text = chatDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let images = ChatImage.appendingScreenImage(screenSnapshot?.image, to: pendingImages)
        guard (!text.isEmpty || !images.isEmpty), !chatBusy else { return }
        visionNotice = nil

        // 编码模式下，输入框里的这句话交给 Codex，不再走普通聊天
        if codingMode {
            guard images.isEmpty else {
                visionNotice = "编码代理只接文字任务，先把图片撤掉"
                return
            }
            sendCodingPrompt(text)
            return
        }

        // Agent 正在等用户回答：这一轮输入不是新任务，而是恢复工具循环的答案
        if pendingAgentQuestion != nil {
            if !text.isEmpty {
                answerAgentQuestion(text)
                return
            }
            if !images.isEmpty {
                visionNotice = "先回答上面的问题；图片可以在下一条消息里发。"
                return
            }
        }

        // 有待审批的步骤：先看这句是点头还是放弃
        if !pendingApproval.isEmpty, !text.isEmpty {
            if ComputerControl.isApproval(text) {
                let remember = text.contains("始终") || text.contains("本会话")
                    || text.contains("以后都") || text.contains("下次都")
                resolveApproval(remember: remember)
                return
            }
            if ComputerControl.isCancel(text) {
                if pendingTicket != nil {
                    cancelApproval()
                } else {
                    pendingApproval.removeAll()
                    chatDraft = ""
                    appendAssistant("已取消，那些动作没有执行。")
                }
                return
            }
        }

        // 先自己判断：这句是要我操作电脑，还是普通聊天
        if aiAutoControl, !text.isEmpty, !controlCheckDone {
            // 用户这句话立刻上屏，别让人以为消息没发出去
            chatDraft = ""
            pendingImages.removeAll()
            showAttachMenu = false
            followUps.removeAll()
            followUpsLoading = false
            pinned = true
            chatTurns.append(.init(role: "user", text: text, images: images))
            // 判定在后台跑，界面上不写"正在判断"，只留一个空的回复位
            chatTurns.append(.init(role: "assistant", text: ""))

            let base = LlamaService.baseURL(llamaEndpoint)
            let chosen = llamaModel.isEmpty ? (llamaModels.first ?? "") : llamaModel
            let useAgentLoop = agentLoopEnabled
            chatBusy = true
            Task {
                // 本地规则只用于语音云状态提示；启用 Agent 工具循环时不再先跑一遍
                // 旧的“判定→审批卡→单步执行”链路，避免“打开微信”被误判后直接弹审批/画叉。
                let ruleVerdict = ComputerControl.ruleJudge(text)
                if useAgentLoop {
                    await MainActor.run {
                        self.controlCheckDone = false
                        self.chatBusy = false
                        if self.voicePilotActive {
                            self.voicePilotControlHint = ruleVerdict.isControl
                        }
                        self.chatWithTools(prompt: text, images: images, alreadyAppended: true)
                    }
                    return
                }

                var verdict = ruleVerdict
                // 规则已经定死要执行、且动作拆得出来，就不再多问模型
                if !verdict.isControl || verdict.steps.isEmpty {
                    if let base, !chosen.isEmpty,
                       let mv = await ComputerControl.modelJudge(text, baseURL: base, model: chosen) {
                        if mv.isControl || !verdict.isControl { verdict = mv }
                    }
                }
                await MainActor.run {
                    self.controlCheckDone = false
                    self.chatBusy = false
                    if self.voicePilotActive {
                        self.voicePilotControlHint = verdict.isControl
                    }
                    if verdict.isControl {
                        self.runControl(text: text, images: images, verdict: verdict, alreadyAppended: true)
                    } else {
                        self.plainChat(prompt: text, images: images, alreadyAppended: true)
                    }
                }
            }
            return
        }
        controlCheckDone = false

        // 只发图不打字时给一句默认问法，避免空 prompt
        let prompt = text.isEmpty ? "看看这张图，你看到什么？" : text
        if self.agentLoopEnabled {
            chatWithTools(prompt: prompt, images: images)
        } else {
            plainChat(prompt: prompt, images: images)
        }
    }

    /// 普通聊天：云端优先，否则打本机模型。带图且还没查过能力时，先问一遍 Ollama 再发
    private func plainChat(prompt: String, images: [String], alreadyAppended: Bool = false) {
        if images.isEmpty || visionCapsLoaded {
            plainChatNow(prompt: prompt, images: images, alreadyAppended: alreadyAppended)
            return
        }
        Task { @MainActor [weak self] in
            await self?.ensureVisionCaps()
            self?.plainChatNow(prompt: prompt, images: images, alreadyAppended: alreadyAppended)
        }
    }

    private func plainChatNow(prompt: String, images: [String], alreadyAppended: Bool = false) {
        if let cloud = activeCloudProvider {
            guard !cloud.apiKey.isEmpty else { chatDraft = prompt; llamaError = "先填 API Key"; return }
            guard !cloud.model.isEmpty else { chatDraft = prompt; llamaError = "先选或填一个模型"; return }
        } else {
            guard LlamaService.baseURL(llamaEndpoint) != nil else { return }
            let chosen = llamaModel.isEmpty ? (llamaModels.first ?? "") : llamaModel
            guard !chosen.isEmpty else {
                llamaError = "先选一个模型"
                return
            }
        }
        runChat(text: prompt, images: images, alreadyAppended: alreadyAppended) { [weak self] history in
            guard let self else { return }
            _ = try await self.streamIntoLastTurn(history: history, images: images)
        }
    }

    /// 走一次 CoreML（ANE）。成功返回 true；失败把原因写进 aneFallbackNotice 并回退 GGUF
    private func tryANE(history: [ChatMessage], chosen: String) async throws -> Bool {
        guard anePreferred.contains(chosen) else { return false }
        guard let entry = ANEModelStore.shared.entry(for: chosen) else { return false }
        do {
            let prompt = Self.plainPrompt(history)
            try await ANEEngine.chat(dir: entry.dir, prompt: prompt,
                                     temperature: aiTemperature) { [weak self] delta in
                guard let self, let idx = self.chatTurns.indices.last else { return }
                self.chatTurns[idx].text += delta
            }
            return true
        } catch {
            aneFallbackNotice = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
            return false
        }
    }

    /// CoreML 那条路只认纯文本，把历史拼成「角色: 内容」的朴素提示
    static func plainPrompt(_ history: [ChatMessage]) -> String {
        var lines: [String] = []
        for m in history {
            let role: String = (m.role == "user") ? L("用户") : L("助手")
            lines.append(role + "：" + m.text)
        }
        lines.append(L("助手") + "：")
        return lines.joined(separator: "\n")
    }

    /// 把一轮回复流进最后那条 assistant 气泡。
    /// 云端和本地共用一条出口，MCP 工具循环和普通聊天都走它。
    private func streamIntoLastTurn(history: [ChatMessage],
                                    images: [String],
                                    preferStructuredOutput: Bool = false,
                                    nativeTools: [LlamaService.ToolDefinition]? = nil,
                                    maxTokens: Int? = nil,
                                    timeout: TimeInterval = 300) async throws -> [LlamaService.ToolCall] {
        if let cloud = activeCloudProvider {
            try await CloudChatService.chat(
                provider: cloud, messages: history, temperature: aiTemperature,
                onDelta: { [weak self] delta in
                    guard let self, let idx = self.chatTurns.indices.last else { return }
                    self.chatTurns[idx].text += delta
                    if self.autoSpeak { StreamingSpeaker.shared.append(delta) }
                },
                onMetrics: { [weak self] promptTokens, _ in
                    self?.measuredContextTokens = Double(promptTokens)
                })
            return []
        }

        // 视觉操控页单独配了端点时走那一条，普通对话继续用本地 Ollama 槽位
        let usingGuiEndpoint = visionUsesGuiEndpoint && guiEndpointActive
        let targetEndpoint = usingGuiEndpoint ? guiEndpoint : llamaEndpoint
        let resolved = usingGuiEndpoint ? (guiEndpointBase ?? LlamaService.baseURL(guiEndpoint)) : LlamaService.baseURL(targetEndpoint)
        guard let base = resolved else { return [] }
        var chosen = usingGuiEndpoint
            ? guiModel
            : (llamaModel.isEmpty ? (llamaModels.first ?? "") : llamaModel)
        // 带图但当前模型看不了图时，自动换成列表里的视觉模型，别让模型瞎编
        if !usingGuiEndpoint, !images.isEmpty, !canSeeImages(chosen) {
            if let vision = pickVisionModel(excluding: chosen) {
                visionNotice = "已临时改用视觉模型 \(vision)"
                chosen = vision
            } else {
                visionNotice = "当前的模型没有视觉投影层（缺 mmproj），装一个带 vision 的模型就能识图"
                throw LlamaError.visionUnsupported(chosen)
            }
        }
        // 原生工具只发给确实支持 tools 的最终模型；截图回灌后若降级到纯视觉模型，则退回文本协议。
        let effectiveTools = (nativeTools?.isEmpty == false && supportsNativeTools(chosen)) ? nativeTools : nil
        // Agent 循环需要容纳截图 token、工具 schema 和多轮结果；普通聊天仍沿用用户设置。
        let effectiveCtx = preferStructuredOutput ? max(aiNumCtx, 8192) : aiNumCtx
        let effectiveTemperature = preferStructuredOutput ? min(aiTemperature, 0.2) : aiTemperature
        // 点亮闪电且盘上真有 CoreML 包时，改走神经引擎；结构化 Agent 循环不能走无工具协议的 ANE 快路。
        if !preferStructuredOutput, images.isEmpty, try await tryANE(history: history, chosen: chosen) {
            return []
        }
        return try await LlamaService.chat(
            baseURL: base, model: chosen, messages: history,
            numCtx: effectiveCtx, temperature: effectiveTemperature,
            maxTokens: maxTokens,
            think: preferStructuredOutput ? false : nil,
            tools: effectiveTools,
            timeout: timeout,
            onDelta: { [weak self] delta in
                guard let self, let idx = self.chatTurns.indices.last else { return }
                self.chatTurns[idx].text += delta
                if self.autoSpeak { StreamingSpeaker.shared.append(delta) }
            },
            onMetrics: { [weak self] promptTokens, _ in
                self?.measuredContextTokens = Double(promptTokens)
            },
            onThinking: { [weak self] thought in
                guard let self, let idx = self.chatTurns.indices.last else { return }
                if self.chatTurns[idx].text.isEmpty {
                    self.chatTurns[idx].thought += thought
                }
            })
    }

    // MARK: 屏幕上下文

    /// 抓一份当前前台窗口的上下文，挂到这次提问上
    func attachScreenContext() {
        screenCapturing = true
        ScreenContext.capture(includeOCR: true) { [weak self] snap in
            guard let self else { return }
            self.screenCapturing = false
            guard !snap.isEmpty else {
                self.visionNotice = "没读到东西：请给「灵动岛」开辅助功能 / 屏幕录制权限"
                return
            }
            self.screenSnapshot = snap
            self.screenContextBlock = snap.promptBlock()
            self.visionNotice = "已把「\(snap.appName)」的屏幕内容捎上"
        }
    }

    func clearScreenContext() {
        screenSnapshot = nil
        screenContextBlock = nil
    }

    // MARK: 框选取屏

    /// 点一下取屏键：岛先缩回去让出画面 → 系统十字框选 → 松手就抓这一块 → 岛带着截图回来。
    /// 截图走 pendingImages，和手动附件同一条多模态通道。
    func captureScreenRegion() {
        guard !regionSelecting else { return }
        regionSelecting = true
        let wasLocked = locked
        if wasLocked { locked = false }

        // 1. 收岛：鼠标手离开的收起逻辑要先让开，不然收一半又弹回来
        collapseWork?.cancel()
        collapseWork = nil
        expandWork?.cancel()
        expandWork = nil
        withAnimation(Self.spring) {
            hovered = false
            pinned = false
            showAttachMenu = false
        }

        // 2. 等岛缩完再起框选，否则会把自己正在缩小的样子截进去
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { [weak self] in
            ScreenContext.captureRegion { [weak self] image in
                guard let self else { return }
                self.regionSelecting = false

                // 3. 松手就回来：岛先展开，再挂图
                self.collapseWork?.cancel()
                self.collapseWork = nil
                withAnimation(Self.spring) {
                    self.panel = self.preferredPanel()
                    self.hovered = true
                    self.pinned = true
                }
                self.locked = wasLocked

                guard let image else {
                    self.visionNotice = "没框到东西：Esc 取消过，或者「灵动岛」还没拿到屏幕录制权限"
                    return
                }
                if let dataURL = ChatImage.dataURL(from: image) {
                    self.appendPendingImage(dataURL)
                    let w = Int(image.size.width.rounded())
                    let h = Int(image.size.height.rounded())
                    self.visionNotice = "已框选 \(w)×\(h) 的一块屏幕，跟这条一起发给 AI"
                } else {
                    self.visionNotice = "框到了，但转不成图片，再框一次试试"
                }
            }
        }
    }

    /// 发完这条就把屏幕上下文撤掉，别让它污染后面几轮
    private func screenCleanupAfterSend() {
        screenSnapshot = nil
        screenContextBlock = nil
    }

    // MARK: 语音播报

    func speak(_ text: String) {
        SpeechService.shared.speak(text)
    }

    func speakLastAnswer() {
        guard let answer = chatTurns.last(where: { $0.role == "assistant" })?.text, !answer.isEmpty else { return }
        SpeechService.shared.toggle(answer)
    }

    // MARK: MCP 工具循环

    /// 带工具的一轮对话：模型说要调工具 → 真去调 → 结果回填 → 再让它收尾，最多三轮。
    /// 工具循环开关：MCP 自动调用，或云端 / 本地模型使用内置 Agent 工具。
    private var agentLoopEnabled: Bool {
        let mcp = MCPHub.shared.hasTools && MCPHub.shared.autoCall
        let builtin = AgentToolCenter.isEnabled
            && (activeCloudProvider != nil || localChatConfigured)
        return mcp || builtin
    }

    /// 本地对话模型是否已配置（不代表 Ollama 一定在线；在线状态由普通请求报错链路处理）。
    private var localChatConfigured: Bool {
        guard LlamaService.baseURL(llamaEndpoint) != nil else { return false }
        return !llamaModel.isEmpty || !llamaModels.isEmpty
    }

    func chatWithTools(prompt: String, images initialImages: [String], alreadyAppended: Bool = false) {
        var images = initialImages
        chatDraft = ""
        pendingImages.removeAll()
        showAttachMenu = false
        followUps.removeAll()
        followUpsLoading = false
        pinned = true
        if alreadyAppended {
            if let idx = chatTurns.indices.last { chatTurns[idx].text = "" }
        } else {
            chatTurns.append(.init(role: "user", text: prompt, images: images))
            chatTurns.append(.init(role: "assistant", text: ""))
        }
        chatBusy = true
        chatCanRetry = false
        lastFailed = nil

        let task = Task { [weak self] in
            guard let self else { return }
            var extra: [ChatMessage] = []
            var failure: String?
            var executedToolCalls = 0
            var autoContinuations = 0

            // 打开自动朗读时改成「边生成边念」：不再等整段说完
            let live = self.autoSpeak
            if live {
                StreamingSpeaker.shared.begin(rate: SpeechService.shared.rate,
                                              voice: SpeechService.shared.voiceID)
            }

            // 长流程需要「截图 → 点击 → 再截图」多轮；本地模型也给足步数，靠审批和结果裁剪控风险。
            let maxToolRounds = self.activeCloudProvider != nil ? 18 : 10
            GUILoopGuard.shared.reset()
            GUICandidates.focusHint = prompt
            // 本机内置工具优先走原生 function-calling；MCP 外部工具仍可由文本协议补充。
            // 原生工具定义只传给确实支持 tools 的本地模型，不影响云端或纯文本链路。
            let nativeBuiltinTools = self.activeCloudProvider == nil && AgentToolCenter.isEnabled
            // 本机内置工具走原生 function-calling；外部 MCP 工具继续由文本协议补充。
            let useNativeTools = nativeBuiltinTools
            let nativeDefinitions = nativeBuiltinTools ? AgentToolCenter.ollamaTools(for: prompt) : nil
            for round in 0..<maxToolRounds {
                let history = self.buildHistory(extra: extra,
                                                includeAgentTools: true,
                                                nativeToolProtocol: useNativeTools,
                                                compactExecution: true)
                if round == 0 { self.screenCleanupAfterSend() }
                let nativeCalls: [LlamaService.ToolCall]
                do {
                    nativeCalls = try await self.streamIntoLastTurn(
                        history: history,
                        images: images,
                        preferStructuredOutput: true,
                        nativeTools: nativeDefinitions,
                        maxTokens: 900,
                        timeout: 300
                    )
                } catch {
                    let cancelled = Task.isCancelled || (error as? URLError)?.code == .cancelled
                    if !cancelled { failure = "（生成失败：\(error.localizedDescription)）" }
                    else { failure = "（已停止生成）" }
                    break
                }

                let answer = self.chatTurns.last?.text ?? ""
                let canCallMoreTools = round < maxToolRounds - 1
                let textCall = MCPToolSyntax.parse(answer)
                let nativeCall = nativeCalls
                    .first(where: { !$0.toolName.isEmpty })
                    .map { MCPToolSyntax.Call(tool: $0.toolName, argsJSON: $0.argumentsJSON) }
                let call = canCallMoreTools ? (nativeCall ?? textCall) : nil
                if call != nil, live {
                    // 这一段是给工具用的，不是给人听的话，别把工具名念出来
                    StreamingSpeaker.shared.stop()
                }

                if call == nil {
                    let strippedAnswer = MCPToolSyntax.strip(answer)
                    // 原生 tool_calls 模式下，模型没有发起调用通常就是最终答复；
                    // 不再用关键词启发式强行续跑，避免完成后又多打两三轮到上下文爆满。
                    let shouldNudge = !useNativeTools
                        && canCallMoreTools
                        && AgentToolCenter.shouldAutoContinue(
                            prompt: prompt,
                            answer: strippedAnswer,
                            executedToolCalls: executedToolCalls,
                            autoContinuationCount: autoContinuations
                        )
                    guard shouldNudge else { break }

                    autoContinuations += 1
                    extra.append(ChatMessage("assistant", strippedAnswer))
                    extra.append(ChatMessage("user", """
                    【系统续跑】不要把控制权交还给用户，也不要等待用户补充下一步。
                    原始目标：\(prompt)

                    如果目标还没完成，立刻选择并调用下一个最合适的工具；若确实遇到密码、支付、验证码、系统授权、最终保存/下载确认或用户明确要求停下的节点，再说明阻塞原因。不要重复已经成功完成的动作。
                    """))
                    if let idx = self.chatTurns.indices.last { self.chatTurns[idx].text = "" }
                    continue
                }

                guard let call else { break }
                if live {
                    StreamingSpeaker.shared.begin(rate: SpeechService.shared.rate,
                                                  voice: SpeechService.shared.voiceID)
                }

                // 先把调用状态显出来，别让界面空着
                if let idx = self.chatTurns.indices.last {
                    let label = AgentToolCenter.displayName(for: call.tool)
                        ?? "用 \(call.tool)"
                    self.chatTurns[idx].text = "正在\(label)…"
                }

                if let blocked = GUILoopGuard.shared.beforeRun(call) {
                    if let idx = self.chatTurns.indices.last {
                        self.chatTurns[idx].text = blocked + "试过的编号：\(GUILoopGuard.shared.blockedIndices)。"
                    }
                    failure = nil
                    break
                }

                let result: String
                if AgentToolCenter.isBuiltin(call.tool) {
                    if AgentToolCenter.isInteractive(call.tool) {
                        result = await requestAgentQuestion(call)
                    } else if AgentToolCenter.requiresApproval(call.tool) {
                        // 文件 / 命令类工具先确认备份策略；GUI 操控不产生文件快照。
                        let snapshot: Bool? = AgentToolCenter.needsBackupConfirmation(call.tool)
                            ? await ensureBackupPolicy(for: call.tool)
                            : false
                        if let snapshot {
                            let category = AgentToolCenter.category(for: call.tool)
                            let grants = AgentGrantStore.shared
                            if grants.isGranted(category) {
                                let approvalMode = grants.isExplicitlyGranted(category)
                                    ? "本会话已授权：\(category)"
                                    : "低风险自动执行：\(category)"
                                result = await executeAgentCall(
                                    call,
                                    snapshot: snapshot,
                                    approvalMode: approvalMode)
                            } else {
                                result = await requestAgentApproval(call,
                                                                    originalPrompt: prompt,
                                                                    snapshot: snapshot)
                            }
                        } else {
                            result = "用户取消了备份确认，本次操作没有执行。请询问用户是否要先配置时间机器或外置盘备份。"
                        }
                    } else {
                        result = await executeAgentCall(call, snapshot: false, approvalMode: "只读自动执行")
                    }
                } else if MCPToolPolicy.requiresApproval(tool: call.tool) {
                    result = await requestMCPApproval(call, originalPrompt: prompt)
                } else {
                    do {
                        result = try await MCPHub.shared.callTool(id: call.tool, argumentsJSON: call.argsJSON)
                    } catch {
                        result = "工具调用失败：\(error.localizedDescription)"
                    }
                }

                GUILoopGuard.shared.afterRun(call, result: result)
                executedToolCalls += 1
                let toolImages = self.lastAgentToolImages
                self.lastAgentToolImages = []

                // 长任务可能连续截图/读目录；只保留最新图片，并把较早的大段工具输出裁短。
                for index in extra.indices where extra[index].role == "user" {
                    extra[index].images = []
                    if extra[index].text.hasPrefix("【工具"), extra[index].text.count > 2200 {
                        extra[index].text = String(extra[index].text.prefix(2200))
                            + "\n〔较早的工具返回已精简，只保留前段关键信息〕"
                    }
                }
                if !toolImages.isEmpty { images = toolImages }

                let userRejected = result.contains("用户拒绝") || result.contains("用户取消")
                let continuationInstruction: String
                if userRejected {
                    continuationInstruction = "用户没有批准本次操作。不要重复请求同一个动作；直接说明已停止，并询问是否换一种方式。"
                } else {
                    continuationInstruction = """
                    这是中间结果，不是任务结束。不要复述结果，不要写长段解释；下一步必须直接调用最合适的工具。需要观察就截图/查状态，需要操作就调用 GUI、浏览器或文件工具；普通步骤之间不要询问用户是否继续。只有任务完成、到达用户指定停止点，或遇到密码、支付、验证码、系统授权、最终保存/下载确认时才用简短文字停下说明。
                    """
                }

                // 命中明确错误签名时，追加针对性恢复动作，避免小模型无视报错重复同一调用。
                let recoveryHint = userRejected
                    ? nil
                    : AgentRecoveryHint.hint(tool: call.tool, result: result)

                let assistantEcho = nativeCall != nil
                    ? "调用工具 \(call.tool)"
                    : MCPToolSyntax.strip(answer)
                extra.append(ChatMessage("assistant", assistantEcho))
                extra.append(ChatMessage("user", """
                【原始目标】
                \(prompt)

                【工具 \(call.tool) 的返回】
                \(String(result.prefix(5000)))

                \(continuationInstruction)
                \(recoveryHint.map { "\n【针对本次结果的恢复要求】\n\($0)\n" } ?? "")
                还需要工具就立即发起下一次调用；不要再重复已经完成的调用。
                \(GUILoopGuard.shared.blockedIndices.isEmpty ? "" : "已经点过但没进展的编号：\(GUILoopGuard.shared.blockedIndices)，换一个目标或先滚动/展开再试。")
                """, images: toolImages))

                if let idx = self.chatTurns.indices.last { self.chatTurns[idx].text = "" }
            }

            if let idx = self.chatTurns.indices.last {
                self.chatTurns[idx].text = MCPToolSyntax.strip(self.chatTurns[idx].text)
                if self.chatTurns[idx].text.isEmpty, let failure {
                    self.chatTurns[idx].text = failure
                } else if self.chatTurns[idx].text.isEmpty, failure == nil, executedToolCalls > 0 {
                    self.chatTurns[idx].text = "已完成本轮 \(executedToolCalls) 个操作。"
                    self.chatTurns[idx].thought = ""
                }
                self.chatTurns[idx].failed = (failure != nil)
            }
            if failure == nil { self.llamaConnected = true }
            self.chatBusy = false
            self.chatTask = nil
            self.persistChatSoon()

            let answer = self.chatTurns.last?.text ?? ""
            if live { StreamingSpeaker.shared.finish() }
            if failure == nil, !answer.isEmpty {
                MemoryStore.shared.remember(question: prompt, answer: answer)
            }
            // 这一轮操控结束，专用端点不再影响后续对话
            self.visionUsesGuiEndpoint = false
        }
        chatTask = task
    }

    /// 非只读 MCP 工具复用现有审批卡。工具循环在这里挂起，批准后才真正调用；
    /// 拒绝也会作为工具结果回填给模型，不会偷偷执行，更不会把整轮聊天卡死。
    private func requestMCPApproval(_ call: MCPToolSyntax.Call, originalPrompt: String) async -> String {
        guard pendingMCPCall == nil else { return "已有另一个工具在等审批，这次调用没有执行。" }
        let args = call.argsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = call.tool + (args.isEmpty || args == "{}" ? "" : "\n\(args)")
        let step = ControlStep(action: .mcp, arg: display, intent: "调用 \(call.tool)")
        let ticket = ApprovalTicket(
            id: ApprovalBridge.newID(),
            createdAt: ApprovalBridge.nowText(),
            request: originalPrompt,
            reason: "MCP 工具不是明确的只读操作",
            steps: [ApprovalStep(action: ControlAction.mcp.rawValue, arg: display,
                                 intent: step.intent, needsApproval: true)],
            status: "pending")
        pendingTicket = ticket
        pendingApproval = [step]
        approvalBrief = "这个外部工具可能写文件、改数据或执行命令，确认后再运行。"
        approvalBriefLoading = false
        presentAgentIntervention()
        ApprovalBridge.submit(ticket)
        NotifyService.approvalPending(count: 1, reason: ticket.reason)
        if let idx = chatTurns.indices.last {
            chatTurns[idx].text = L("工具还没运行。先看下面审批卡里的工具名和参数，点「同意」我才继续。")
        }
        chatBusy = false
        startApprovalWatch()
        return await withCheckedContinuation { continuation in
            pendingMCPCall = PendingMCPCall(ticketID: ticket.id, call: call, continuation: continuation)
        }
    }

    /// 内置变更工具的审批入口；批准后在 executeTicket 中执行。
    private func executeAgentCall(_ call: MCPToolSyntax.Call,
                                  snapshot: Bool,
                                  approvalMode: String) async -> String {
        do {
            let execution = try await AgentToolCenter.call(
                tool: call.tool,
                argumentsJSON: call.argsJSON,
                approved: true,
                snapshotBeforeMutation: snapshot)
            AgentAudit.log(tool: call.tool,
                           category: AgentToolCenter.category(for: call.tool),
                           target: call.tool,
                           argumentsJSON: call.argsJSON,
                           approval: approvalMode,
                           backupDir: execution.backupDir,
                           result: execution.text)
            self.lastAgentToolImages = execution.images
            return execution.text
        } catch {
            self.lastAgentToolImages = []
            if error is AgentBackupError {
                // 快照过大等策略错误后，下一次变更重新询问备份方式，而不是一直沿用自动快照。
                agentBackupPolicy = nil
            }
            AgentAudit.log(tool: call.tool,
                           category: AgentToolCenter.category(for: call.tool),
                           target: call.tool,
                           argumentsJSON: call.argsJSON,
                           approval: approvalMode + " / 失败",
                           backupDir: nil,
                           result: error.localizedDescription)
            return "工具调用失败：\(error.localizedDescription)"
        }
    }

    /// 首次变更前确认系统备份策略。返回是否需要自动快照；nil 表示用户取消本次操作。
    private func ensureBackupPolicy(for toolID: String) async -> Bool? {
        if let policy = agentBackupPolicy {
            return policy == .automaticSnapshot
        }

        let question = AgentQuestionRequest(
            question: "让 AI 改动文件前，先确认备份：这台 Mac 的时间机器和外置盘备份是否已经就绪？",
            options: ["都有备份，继续", "没有，改动前自动备份", "取消本次操作"],
            title: "操作前备份确认")
        pendingAgentQuestion = question
        presentAgentIntervention()
        NotifyService.agentQuestion(question.question)
        chatBusy = false

        let choice = await withCheckedContinuation { continuation in
            pendingBackupContinuation = continuation
        }
        chatBusy = true
        pendingAgentQuestion = nil
        guard let choice else { return nil }
        agentBackupPolicy = choice
        return choice == .automaticSnapshot
    }

    private func requestAgentApproval(_ call: MCPToolSyntax.Call,
                                      originalPrompt: String,
                                      snapshot: Bool) async -> String {
        guard pendingAgentToolCall == nil, pendingMCPCall == nil else {
            return "已有另一个操作在等审批，这次调用没有执行。"
        }

        let preview: AgentApprovalPreview
        do {
            preview = try AgentToolCenter.approvalPreview(id: call.tool, argumentsJSON: call.argsJSON)
                ?? AgentApprovalPreview(target: call.tool, summary: "需要批准后执行", detail: nil)
        } catch {
            return "工具参数无效，未执行：\(error.localizedDescription)"
        }

        let reason: String
        switch call.tool {
        case "local.run_shell": reason = "终端命令可能修改文件或系统状态"
        case "local.delete_file": reason = "删除文件需要你确认"
        case "local.move_file", "local.batch_rename": reason = "移动 / 改名文件需要你确认"
        case "local.open_app", "local.open_url": reason = "打开应用或网页会离开当前工作区，需要你确认"
        case "local.mouse_action": reason = "虚拟鼠标可能点错按钮，需要你确认"
        case "local.keyboard_action": reason = "虚拟键盘可能输入或触发快捷键，需要你确认"
        default: reason = "写入 / 覆盖文件需要你确认"
        }

        let step = ControlStep(action: .agentTool, arg: preview.target, intent: preview.summary)
        let ticket = ApprovalTicket(
            id: ApprovalBridge.newID(),
            createdAt: ApprovalBridge.nowText(),
            request: originalPrompt,
            reason: reason,
            steps: [ApprovalStep(action: ControlAction.agentTool.rawValue,
                                 arg: preview.target,
                                 intent: preview.summary,
                                 needsApproval: true,
                                 detail: preview.detail)],
            status: "pending")

        let brief: String
        switch call.tool {
        case "local.run_shell":
            brief = "这条命令会在你的 Mac 上运行，确认参数和输出目标后再同意。"
        case "local.delete_file":
            brief = "会先移入废纸篓；若未确认系统备份，还会在 Agent 备份目录留一份删除前副本。"
        case "local.move_file", "local.batch_rename":
            brief = "移动 / 改名前会按备份策略保存原文件，目标重名时请确认是否覆盖。"
        case "local.open_app":
            brief = "批准后会启动指定应用；应用内的点击、输入和下载仍会逐步请求确认。"
        case "local.open_url":
            brief = "批准后会用默认浏览器打开这个网址；网页中的下载、支付或授权操作仍需你确认。"
        case "local.mouse_action":
            brief = "批准后会把鼠标移动到指定位置并发送点击 / 滚动事件；涉及支付、删除、授权弹窗时请直接接管。"
        case "local.keyboard_action":
            brief = "批准后会向当前前台 App 发送文字或快捷键；密码、验证码和系统授权请由你手动输入。"
        default:
            brief = "文件内容会按下面的正文写入；覆盖已有文件前请确认。"
        }

        pendingTicket = ticket
        pendingApproval = [step]
        approvalDetail = preview.detail
        if ["local.open_app", "local.open_url", "local.mouse_action", "local.keyboard_action"].contains(call.tool) {
            approvalBrief = brief
        } else if call.tool == "local.run_shell" {
            approvalBrief = brief + (snapshot
                ? " 终端命令可能改到无法预判的文件，自动快照不能覆盖命令内部行为，请谨慎确认。"
                : " 你已确认时间机器 / 外置盘备份就绪。")
        } else {
            approvalBrief = brief + (snapshot
                ? " 本次会自动备份受影响原文件。"
                : " 你已确认时间机器 / 外置盘备份就绪。")
        }
        approvalBriefLoading = false
        presentAgentIntervention()
        ApprovalBridge.submit(ticket)
        NotifyService.approvalPending(count: 1, reason: ticket.reason)

        if let idx = chatTurns.indices.last {
            chatTurns[idx].text = L("先没动手。看清楚下面卡片里的内容，点「同意」我才继续。")
        }
        chatBusy = false
        startApprovalWatch()

        return await withCheckedContinuation { continuation in
            pendingAgentToolCall = PendingAgentToolCall(ticketID: ticket.id,
                                                        call: call,
                                                        snapshot: snapshot,
                                                        continuation: continuation)
        }
    }

    /// Agent 主动提问：问题卡 + 系统通知；用户回答后从同一轮工具循环继续。
    private func requestAgentQuestion(_ call: MCPToolSyntax.Call) async -> String {
        let request: AgentQuestionRequest
        do {
            request = try AgentToolCenter.questionRequest(argumentsJSON: call.argsJSON)
        } catch {
            return "提问工具参数无效：\(error.localizedDescription)"
        }
        guard pendingQuestionContinuation == nil else {
            return "已有一个问题在等待用户回答。"
        }

        pendingAgentQuestion = request
        presentAgentIntervention()
        NotifyService.agentQuestion(request.question)
        if let idx = chatTurns.indices.last {
            chatTurns[idx].text = request.question
        }
        chatBusy = false

        return await withCheckedContinuation { continuation in
            pendingQuestionContinuation = continuation
        }
    }

    /// 用户在输入框或快捷按钮里回答 Agent 的问题。
    func answerAgentQuestion(_ answer: String) {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let backupContinuation = pendingBackupContinuation {
            pendingBackupContinuation = nil
            pendingAgentQuestion = nil
            chatDraft = ""
            chatBusy = true
            let choice: AgentBackupPolicy
            if trimmed.contains("取消") {
                backupContinuation.resume(returning: nil)
                return
            } else if trimmed.contains("自动备份") || trimmed.contains("没有") || trimmed.contains("快照") {
                choice = .automaticSnapshot
            } else {
                // “都有备份 / 时间机器 / 外置盘”或其他肯定答复，按用户已确认系统级备份处理。
                choice = .userVerifiedSystemBackup
            }
            backupContinuation.resume(returning: choice)
            return
        }

        guard let continuation = pendingQuestionContinuation else { return }

        pendingQuestionContinuation = nil
        pendingAgentQuestion = nil
        chatDraft = ""

        // 保留“AI 问 → 用户答”的界面记录，并补一个空回复位给后续模型输出。
        chatTurns.append(.init(role: "user", text: trimmed))
        chatTurns.append(.init(role: "assistant", text: ""))
        chatBusy = true
        continuation.resume(returning: """
        用户回答：\(trimmed)

        请基于这个回答继续；如果信息已经足够，就直接完成任务或给出最终答复。
        """)
    }

    /// 用户取消回答时不要让工具循环永久挂起。
    func cancelAgentQuestion() {
        if let backupContinuation = pendingBackupContinuation {
            pendingBackupContinuation = nil
            pendingAgentQuestion = nil
            chatDraft = ""
            chatBusy = true
            backupContinuation.resume(returning: nil)
            return
        }

        guard let continuation = pendingQuestionContinuation else {
            pendingAgentQuestion = nil
            return
        }
        pendingQuestionContinuation = nil
        pendingAgentQuestion = nil
        chatDraft = ""
        continuation.resume(returning: "用户取消了回答，没有提供更多信息。请停止追问，基于现有信息给出保守结论或询问是否换一种方式。")
    }


    // MARK: 电脑操控

    /// 判定为「要动电脑」后走这里：先写审批单，谁都没批之前一步都不执行
    private func runControl(text: String, images: [String], verdict: ControlVerdict, alreadyAppended: Bool = false) {
        lastControlRequest = text
        chatDraft = ""
        pendingImages.removeAll()
        showAttachMenu = false
        followUps.removeAll()
        followUpsLoading = false
        pinned = true
        if alreadyAppended {
            if let idx = chatTurns.indices.last { chatTurns[idx].text = "" }
        } else {
            chatTurns.append(.init(role: "user", text: text, images: images))
            chatTurns.append(.init(role: "assistant", text: ""))
        }

        // 参数不像真命令的步骤先剔掉，免得审批单里全是废话
        let steps = verdict.steps.filter { step in
            switch step.action {
            case .shell:       return ComputerControl.looksLikeCommand(step.arg)
            case .applescript: return !step.arg.trimmingCharacters(in: .whitespaces).isEmpty
            case .openURL:     return URL(string: step.arg)?.scheme != nil
            case .openApp:     return !step.arg.trimmingCharacters(in: .whitespaces).isEmpty
            default:           return true
            }
        }

        guard !steps.isEmpty else {
            if let idx = chatTurns.indices.last {
                chatTurns[idx].text = "判断是要动电脑，但拿不出能执行的东西。说细点：打开哪个 App、音量调到多少、跑哪条命令。"
            }
            chatBusy = false
            return
        }

        let ticket = ApprovalTicket(
            id: ApprovalBridge.newID(),
            createdAt: ApprovalBridge.nowText(),
            request: text,
            reason: verdict.reason,
            steps: steps.map { ApprovalStep(action: $0.action.rawValue, arg: $0.arg,
                                           intent: $0.intent, needsApproval: $0.needsApproval) },
            status: "pending")
        pendingTicket = ticket
        pendingApproval = steps
        approvalDetail = nil
        ApprovalBridge.submit(ticket)
        NotifyService.approvalPending(count: steps.count, reason: verdict.reason)
        presentAgentIntervention()

        // 首屏只放一句话摘要 + 两个按钮。完整审批单（JSON + MD）照旧落盘，
        // 但不再往聊天里贴路径：那条路径点不开，用户也不需要读它。
        approvalBrief = nil
        approvalBriefLoading = true
        let briefSteps = ticket.steps
        let briefRequest = ticket.request
        let endpoint = llamaEndpoint
        Task {
            let brief = await ApprovalBrief.make(baseURL: LlamaService.baseURL(endpoint),
                                                 steps: briefSteps, request: briefRequest)
            await MainActor.run {
                if self.pendingTicket?.id == ticket.id {
                    self.approvalBrief = brief
                    self.approvalBriefLoading = false
                }
            }
        }

        if let idx = chatTurns.indices.last {
            chatTurns[idx].text = L("先没动手。要害都摘在下边那张卡上，点「同意」我才执行，点「取消」就作废。")
        }
        chatBusy = false
        startApprovalWatch()

        // 自检用：带 --auto-approve 时自己写一份批复，走完整链路
        if CommandLine.arguments.contains("--auto-approve") {
            let id = ticket.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                ApprovalBridge.writeReply(id: id, approved: true, approver: "自检", note: L("命令行自动批准"))
            }
        }
    }

    /// 盯审批箱：看到批复就照办
    private func startApprovalWatch() {
        approvalTimer?.invalidate()
        approvalTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                guard let ticket = self.pendingTicket else { return }
                guard let reply = ApprovalBridge.poll(id: ticket.id) else { return }
                self.approvalTimer?.invalidate()
                self.approvalTimer = nil
                self.executeTicket(ticket, reply: reply)
            }
        }
    }

    /// 照批复执行（不批就作废），过程另存一份 MD
    private func executeTicket(_ ticket: ApprovalTicket, reply: ApprovalReply) {
        pendingTicket = nil
        pendingApproval.removeAll()
        approvalBrief = nil
        approvalBriefLoading = false
        approvalDetail = nil
        let rememberAgentGrant = rememberNextAgentApproval
        rememberNextAgentApproval = false

        if let pending = pendingAgentToolCall, pending.ticketID == ticket.id {
            pendingAgentToolCall = nil
            ApprovalBridge.archive(id: ticket.id)
            let agentCategory = AgentToolCenter.category(for: pending.call.tool)
            guard reply.approved else {
                AgentAudit.logApproval(ticketID: ticket.id,
                                       tool: pending.call.tool,
                                       approved: false,
                                       approver: reply.approver,
                                       scope: "内置工具",
                                       note: reply.note,
                                       argumentsJSON: pending.call.argsJSON)
                pending.continuation.resume(returning: "用户拒绝了这次操作，工具没有执行。请直接说明未执行，并询问是否要换一种方式。")
                return
            }
            if rememberAgentGrant {
                AgentGrantStore.shared.grant(agentCategory)
            }
            AgentAudit.logApproval(ticketID: ticket.id,
                                   tool: pending.call.tool,
                                   approved: true,
                                   approver: reply.approver,
                                   scope: rememberAgentGrant ? "本会话允许 \(agentCategory)" : "单次批准",
                                   note: reply.note,
                                   argumentsJSON: pending.call.argsJSON)
            chatBusy = true
            Task {
                let result = await self.executeAgentCall(
                    pending.call,
                    snapshot: pending.snapshot,
                    approvalMode: rememberAgentGrant
                        ? "用户批准并在本会话允许 \(agentCategory)"
                        : "用户单次批准")
                pending.continuation.resume(returning: result)
            }
            return
        }

        if let pending = pendingMCPCall, pending.ticketID == ticket.id {
            pendingMCPCall = nil
            ApprovalBridge.archive(id: ticket.id)
            guard reply.approved else {
                AgentAudit.logApproval(ticketID: ticket.id,
                                       tool: pending.call.tool,
                                       approved: false,
                                       approver: reply.approver,
                                       scope: "MCP 工具",
                                       note: reply.note,
                                       argumentsJSON: pending.call.argsJSON)
                pending.continuation.resume(returning: "用户拒绝了这次 MCP 工具调用，工具没有执行。请直接说明未执行，并询问是否要换一种方式。")
                return
            }
            AgentAudit.logApproval(ticketID: ticket.id,
                                   tool: pending.call.tool,
                                   approved: true,
                                   approver: reply.approver,
                                   scope: "MCP 单次批准",
                                   note: reply.note,
                                   argumentsJSON: pending.call.argsJSON)
            chatBusy = true
            Task {
                let result: String
                do {
                    result = try await MCPHub.shared.callTool(id: pending.call.tool,
                                                              argumentsJSON: pending.call.argsJSON)
                    AgentAudit.log(tool: pending.call.tool,
                                   category: "MCP",
                                   target: pending.call.tool,
                                   argumentsJSON: pending.call.argsJSON,
                                   approval: "MCP 用户批准",
                                   backupDir: nil,
                                   result: result)
                } catch {
                    let failure = "工具调用失败：\(error.localizedDescription)"
                    AgentAudit.log(tool: pending.call.tool,
                                   category: "MCP",
                                   target: pending.call.tool,
                                   argumentsJSON: pending.call.argsJSON,
                                   approval: "MCP 用户批准 / 执行失败",
                                   backupDir: nil,
                                   result: failure)
                    result = failure
                }
                await MainActor.run { pending.continuation.resume(returning: result) }
            }
            return
        }

        let legacyArguments = ticket.steps
            .map { "\($0.action): \($0.arg)" }
            .joined(separator: "\n")
        guard reply.approved else {
            AgentAudit.logApproval(ticketID: ticket.id,
                                   tool: "computer_control",
                                   approved: false,
                                   approver: reply.approver,
                                   scope: "传统控制单",
                                   note: reply.note,
                                   argumentsJSON: legacyArguments)
            appendAssistant("「\(reply.approver)」没批：\(reply.note.isEmpty ? "没写理由" : reply.note)。单子作废，电脑一下都没动。")
            ApprovalBridge.archive(id: ticket.id)
            return
        }

        AgentAudit.logApproval(ticketID: ticket.id,
                               tool: "computer_control",
                               approved: true,
                               approver: reply.approver,
                               scope: "传统控制单",
                               note: reply.note,
                               argumentsJSON: legacyArguments)
        chatBusy = true
        chatTurns.append(.init(role: "assistant", text: ""))

        Task {
            var done: [ControlStep] = []
            for s in ticket.steps {
                guard let action = ControlAction(rawValue: s.action) else { continue }
                let step = ControlStep(action: action, arg: s.arg, intent: s.intent)
                done.append(await ComputerControl.execute(step, approved: true))
            }
            await MainActor.run {
                let verdict = ControlVerdict(isControl: true, confidence: 1,
                                             reason: "批复：\(reply.approver)", steps: done)
                let url = ComputerControl.writeReport(request: ticket.request, verdict: verdict,
                                                      steps: done, pending: [],
                                                      note: "\(reply.approver) 批复通过，已执行")
                var lines: [String] = ["\(reply.approver) 批了，照单执行："]
                for (i, s) in done.enumerated() {
                    let mark = s.ok == true ? "✅" : "❌"
                    lines.append("\(i + 1). \(mark) \(s.intent)\(s.ok == true ? "" : "：\(s.output ?? "没跑成")")")
                }
                if let url {
                    lines.append("")
                    lines.append("过程 MD：\(url.path)")
                }
                AgentAudit.log(tool: "computer_control",
                               category: "电脑控制",
                               target: ticket.id,
                               argumentsJSON: legacyArguments,
                               approval: "用户单次批准",
                               backupDir: nil,
                               result: lines.joined(separator: "\n"))
                if let idx = chatTurns.indices.last {
                    chatTurns[idx].text = lines.joined(separator: "\n")
                }
                chatBusy = false
                ApprovalBridge.archive(id: ticket.id)
                collapseIfIdleAndAway()
            }
        }
    }

    // MARK: 底部白条拖拽（屏幕坐标跟手）

    private static var resizeMonitor: Any?

    /// 按下白条：装一个窗口级监听，之后每一帧都按屏幕坐标算增量
    func beginChatResize() {
        guard IslandModel.resizeMonitor == nil else { return }
        chatResizing = true
        pinned = true
        let startHeight = chatExtraHeight
        let anchorY = NSEvent.mouseLocation.y
        let unit = max(0.2, screenScale * CGFloat(panelScale))
        IslandModel.resizeMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                if event.type == .leftMouseUp {
                    self.endChatResize()
                    return
                }
                let delta = Double(anchorY - NSEvent.mouseLocation.y)   // 往下拖为正
                let target = min(340, max(0, startHeight + delta / Double(unit)))
                let rounded = (target * 2).rounded() / 2
                if abs(rounded - self.chatExtraHeight) > 0.4 {
                    self.chatExtraHeight = rounded
                }
            }
            return event
        }
    }

    /// 松手：拆监听、存盘
    func endChatResize() {
        if let m = IslandModel.resizeMonitor {
            NSEvent.removeMonitor(m)
            IslandModel.resizeMonitor = nil
        }
        guard chatResizing else { return }
        chatResizing = false
        saveSettings()
    }

    /// 自检：造一张审批单，用来核对卡片和小模型摘要（--demo-approval）
    func demoApproval() {
        // 演示用：步骤必须是无害的，点「同意」也不会真删东西
        let steps = [
            ControlStep(action: .shell, arg: "say 灵动岛审批测试", intent: "播报一句测试语音"),
            ControlStep(action: .openApp, arg: "计算器", intent: "打开计算器")
        ]
        pendingApproval = steps
        pendingTicket = ApprovalTicket(id: ApprovalBridge.newID(),
                                       createdAt: ApprovalBridge.nowText(),
                                       request: "演示一份审批单",
                                       reason: "演示",
                                       steps: steps.map {
                                           ApprovalStep(action: $0.action.rawValue, arg: $0.arg,
                                                        intent: $0.intent, needsApproval: $0.needsApproval)
                                       },
                                       status: "pending")
        approvalBrief = nil
        approvalBriefLoading = true
        let endpoint = llamaEndpoint
        Task {
            let brief = await ApprovalBrief.make(baseURL: LlamaService.baseURL(endpoint),
                                                 steps: steps.map {
                                                     ApprovalStep(action: $0.action.rawValue, arg: $0.arg,
                                                                  intent: $0.intent,
                                                                  needsApproval: $0.needsApproval)
                                                 },
                                                 request: "播报一句测试语音，再打开计算器")
            await MainActor.run {
                self.approvalBrief = brief
                self.approvalBriefLoading = false
            }
        }
    }

    /// 岛内审批卡「同意」。remember=true 时本会话同类操作不再弹卡。
    func approveFromIsland(remember: Bool = false) { resolveApproval(remember: remember) }

    /// 岛内审批卡「取消」
    func cancelFromIsland() { cancelApproval() }

    /// 用户在本地点「批准」：当成一份本人批复
    private func resolveApproval(remember: Bool = false) {
        guard let ticket = pendingTicket else { return }
        rememberNextAgentApproval = remember
        chatDraft = ""
        approvalTimer?.invalidate()
        approvalTimer = nil
        executeTicket(ticket, reply: ApprovalReply(id: ticket.id, approved: true,
                                                   approver: "用户本人", note: L("聊天里点了批准"),
                                                   issuedAt: ApprovalBridge.nowText()))
    }

    /// 用户在本地点「取消」：写一份驳回批复，单子归档
    private func cancelApproval() {
        guard let ticket = pendingTicket else { return }
        rememberNextAgentApproval = false
        chatDraft = ""
        approvalTimer?.invalidate()
        approvalTimer = nil
        executeTicket(ticket, reply: ApprovalReply(id: ticket.id, approved: false,
                                                   approver: "用户本人", note: L("聊天里取消了"),
                                                   issuedAt: ApprovalBridge.nowText()))
    }

    private func appendAssistant(_ text: String) {
        chatTurns.append(.init(role: "assistant", text: text))
    }

    /// 逐个问 Ollama：这个模型带不带 vision
    func ensureVisionCaps(force: Bool = false) async {
        if visionCapsLoaded && !force { return }
        guard let base = LlamaService.baseURL(llamaEndpoint) else { return }
        let models = llamaModels.isEmpty ? ((try? await LlamaService.models(baseURL: base)) ?? []) : llamaModels
        guard !models.isEmpty else { return }
        var vision: Set<String> = []
        var tools: Set<String> = []
        await withTaskGroup(of: (String, Bool, Bool).self) { group in
            for m in models {
                group.addTask {
                    let caps = (try? await LlamaService.capabilities(baseURL: base, model: m)) ?? []
                    return (m, caps.contains("vision"), caps.contains("tools"))
                }
            }
            for await (name, canVision, canTool) in group {
                if canVision { vision.insert(name) }
                if canTool { tools.insert(name) }
            }
        }
        visionModels = vision
        toolModels = tools
        visionCapsLoaded = true
    }

    /// 当前模型是否支持 Ollama 原生工具调用；能力未拉取时只对已知本机模型保守开启。
    private func supportsNativeTools(_ name: String) -> Bool {
        if visionCapsLoaded { return toolModels.contains(name) }
        return name.contains("qwen") || name.contains("gemma") || name.contains("gpt-oss")
    }

    /// 这个模型能不能看图：能力表拉到就以能力表为准，没拉到才退回按名字猜
    func canSeeImages(_ name: String) -> Bool {
        visionCapsLoaded ? visionModels.contains(name) : Self.isVisionModel(name)
    }

    /// 挑一个能看图的模型：优先名字带 vl 的专用视觉模型
    private func pickVisionModel(excluding chosen: String) -> String? {
        let candidates: [String]
        if visionCapsLoaded {
            candidates = llamaModels.filter { visionModels.contains($0) && $0 != chosen }
        } else {
            candidates = llamaModels.filter { Self.isVisionModel($0) && $0 != chosen }
        }
        return candidates.first { $0.lowercased().contains("vl") } ?? candidates.first
    }

    /// 名字里带 vl / vision / llava 的才算能看图（拿不到 capabilities 时的兜底）
    static func isVisionModel(_ name: String) -> Bool {
        let lower = name.lowercased()
        // gemma3/4 这类本身也带视觉，一并算进去，免得误报"看不了图"
        return ["vl", "vision", "llava", "minicpm", "gemma", "moondream", "pixtral", "internvl", "llama3.2"]
            .contains { lower.contains($0) }
    }

    /// 从 "qwen3.5:9b" / "gemma4:e2b" 的冒号后半段抠数字，用来挑最轻的模型
    private static func modelWeight(_ name: String) -> Int {
        let lower = name.lowercased()
        let tail = lower.split(separator: ":").last.map(String.init) ?? lower
        let digits = tail.filter { $0.isNumber }
        return Int(digits) ?? 999
    }

    /// 点追问建议：直接变成下一条提问
    func sendFollowUp(_ text: String) {
        guard !chatBusy else { return }
        chatDraft = text
        sendChat()
    }

    /// 聊天的公共流程：追加用户/助手占位、构造历史、执行请求闭包并处理状态
    private func runChat(text: String, images: [String] = [],
                         alreadyAppended: Bool = false,
                         request: @escaping ([ChatMessage]) async throws -> Void) {
        chatDraft = ""
        pendingImages.removeAll()
        showAttachMenu = false
        followUps.removeAll()
        followUpsLoading = false
        chatBusy = true
        pinned = true
        if alreadyAppended {
            // 这条用户消息判定前已经上屏了，把「正在判断」那行换成空的回复位
            if let idx = chatTurns.indices.last { chatTurns[idx].text = "" }
        } else {
            chatTurns.append(.init(role: "user", text: text, images: images))
            chatTurns.append(.init(role: "assistant", text: ""))
        }
        let history = buildHistory()
        screenCleanupAfterSend()
        lastFailed = nil
        chatCanRetry = false
        measuredContextTokens = 0

        let task = Task { [weak self] in
            guard let self else { return }
            var failure: String?
            do {
                try await request(history)
                self.llamaConnected = true
                self.llamaError = nil
            } catch {
                let cancelled = Task.isCancelled
                    || (error as? URLError)?.code == .cancelled
                if !cancelled {
                    self.llamaConnected = false
                    self.llamaError = error.localizedDescription
                }
                failure = cancelled ? "（已停止生成）" : "（生成失败：\(error.localizedDescription)）"
            }

            if let idx = self.chatTurns.indices.last {
                self.chatTurns[idx].failed = (failure != nil)
                if self.chatTurns[idx].text.isEmpty, let failure {
                    self.chatTurns[idx].text = failure
                }
            }
            if failure != nil {
                // 留一份原样的请求，气泡上的「重试」直接重放，不再插一条新的用户消息
                self.lastFailed = (text, images, request)
                self.chatCanRetry = true
            } else {
                self.chatCanRetry = false
            }
            self.chatBusy = false
            self.chatTask = nil
            self.persistChatSoon()

            // 记忆入库 + 需要时朗读
            let spoken = self.chatTurns.last?.text ?? ""
            if failure == nil, !spoken.isEmpty {
                MemoryStore.shared.remember(question: text, answer: spoken)
                if self.autoSpeak { SpeechService.shared.speak(spoken) }
            }

            // 回复落地后再生成追问，失败静默
            let answer = self.chatTurns.last?.text ?? ""
            if failure == nil, !answer.isEmpty, !answer.hasPrefix("（") {
                self.followUpsLoading = true
                let items = await self.makeFollowUps(question: text, answer: answer)
                // 期间若用户又发了新消息，就别把旧追问贴上去
                if self.chatTurns.last?.text == answer, !self.chatBusy { self.followUps = items }
                self.followUpsLoading = false
            }
            self.collapseIfIdleAndAway()
        }
        chatTask = task
    }

    /// 停止当前生成（气泡保留已生成的部分，可重试）
    func stopChat() {
        if codingMode || codingAgent.running {
            stopCodingTask()
            appendCoding(.system, "已停止")
            return
        }
        if pendingAgentQuestion != nil {
            cancelAgentQuestion()
        }
        if pendingMCPCall != nil || pendingAgentToolCall != nil {
            cancelApproval()
        }
        chatTask?.cancel()
    }

    /// 代码代理的统一停止入口：不管任务是正常结束、被手动停、还是窗口先关了，
    /// 都把 busy / 运行卡 / 步进状态收干净，保证能重新展开。
    private func stopCodingTask() {
        codingAgent.stop()
        chatBusy = false
        codingRunActive = false
        codingAwaitingRunOutput = false
        if codingStatus != "出错了" { codingStatus = "已停止" }
        finishRunningCodingSteps(failed: true)
        finishPlan(failed: true)
        recheckCollapseAfterBusy()
    }

    // MARK: 图片模式

    /// 图片图标点一下：输入框从「跟文字模型聊」切到「跟图片模型聊」，再点回去
    func toggleImageMode() {
        withAnimation(Self.quick) {
            imageMode.toggle()
            imageMenu = nil
            showModelPicker = false
            showAttachMenu = false
            showReasoningPanel = false
            showQuickPrompts = false
            if imageMode { codingMode = false; videoMode = false }
        }
        pinned = true
        if imageMode { followUps.removeAll() }
    }

    func sendImagePrompt() {
        let text = chatDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !imageBusy else { return }

        chatDraft = ""
        pinned = true
        imageProgress = 0
        imageBusy = true

        let index = imageTurns.count
        let ratio = imageRatio
        let tier = imageTier
        let detail = imageDetail
        let model = imageModel
        let ref = imageRefPath
        let size = Self.imageSize(ratio, tier)
        imageTurns.append(ImageTurn(prompt: text, ratio: ratio, tier: tier,
                                    detail: detail, model: model, refPath: ref))

        imageTask?.cancel()
        imageTask = Task { [weak self] in
            var job = ImageGenService.Job(prompt: text)
            job.width = size.width
            job.height = size.height
            job.detail = detail
            job.model = model
            job.referencePath = ref
            do {
                let url = try await ImageGenService.shared.generate(job) { p in
                    Task { @MainActor in self?.imageProgress = p }
                }
                await MainActor.run {
                    guard let self else { return }
                    if index < self.imageTurns.count {
                        self.imageTurns[index].path = url.path
                    }
                    self.imageProgress = 1
                    self.imageBusy = false
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.imageBusy = false
                    self.imageProgress = 0
                    let msg = (error as? LocalizedError)?.errorDescription ?? "出图失败"
                    if index < self.imageTurns.count {
                        self.imageTurns[index].failed = msg
                    }
                }
            }
        }
    }

    // MARK: 参考图（编辑入口）

    /// 挑一张本地图当参考：接了它，这次出图就从「画一张」变成「改这张」
    func pickImageReference() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .webP]
        panel.prompt = "用这张"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        withAnimation(Self.quick) { imageRefPath = url.path }
    }

    /// 上一张成片直接回填成参考图——改自己画的东西是最常见的一步
    func useLastImageAsReference() {
        guard let last = imageTurns.last(where: { $0.path != nil }),
              let path = last.path else { return }
        withAnimation(Self.quick) { imageRefPath = path }
    }

    func clearImageReference() {
        withAnimation(Self.quick) { imageRefPath = nil }
    }

    var lastImagePath: String? {
        imageTurns.last(where: { $0.path != nil })?.path
    }

    func stopImageGen() {        ImageGenService.shared.stop()
        imageTask?.cancel()
        imageTask = nil
        imageBusy = false
        imageProgress = 0
        // 半成品那一轮直接撤掉，别在对话里留一个停住的进度卡
        if let last = imageTurns.last, last.path == nil {
            imageTurns.removeLast()
        }
    }

    /// 失败了点重试：原话重发一遍
    func retryImageGen(_ turn: ImageTurn) {
        guard !imageBusy else { return }
        if let i = imageTurns.firstIndex(where: { $0.id == turn.id }) {
            imageTurns.remove(at: i)
        }
        chatDraft = turn.prompt
        // 重试按当初那张的画幅、档位、模型重来，不跟着现在的设置跑偏
        imageRatio = turn.ratio
        imageTier = turn.tier
        imageDetail = turn.detail
        imageModel = turn.model
        imageRefPath = turn.refPath
        sendImagePrompt()
    }

    func clearImageTurns() {
        imageTurns.removeAll()
    }

    // MARK: 视频模式

    /// 视频图标点一下：输入框改成跟本机视频模型说话，再点回去。
    /// 跟图片模式互斥——同一句话不可能既要出图又要出片。
    func toggleVideoMode() {
        withAnimation(Self.quick) {
            videoMode.toggle()
            imageMenu = nil
            showModelPicker = false
            showAttachMenu = false
            showReasoningPanel = false
            showQuickPrompts = false
            if videoMode {
                imageMode = false
                codingMode = false
            }
        }
        pinned = true
        if videoMode { followUps.removeAll() }
    }

    func sendVideoPrompt() {
        let text = chatDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !videoBusy else { return }

        chatDraft = ""
        pinned = true
        videoProgress = 0
        videoBusy = true
        videoStatus = "准备模型"

        let index = videoTurns.count
        let backend = videoBackend
        let px = videoPixelSize
        videoTurns.append(VideoTurn(prompt: text,
                                    backend: backend,
                                    width: px.width,
                                    height: px.height,
                                    frames: 33))

        videoTask?.cancel()
        videoTask = Task { [weak self] in
            let job = VideoGenService.Job(prompt: text,
                                          width: px.width,
                                          height: px.height,
                                          frames: 33,
                                          fps: 24,
                                          backend: backend)
            do {
                let url = try await VideoGenService.shared.generate(job) { p in
                    Task { @MainActor in
                        self?.videoProgress = p
                        if p < 0.05 { self?.videoStatus = "加载权重" }
                        else if p < 0.9 { self?.videoStatus = "采样中" }
                        else if p < 0.99 { self?.videoStatus = "解码" }
                        else { self?.videoStatus = "写盘" }
                    }
                }
                await MainActor.run {
                    guard let self else { return }
                    if index < self.videoTurns.count {
                        self.videoTurns[index].path = url.path
                    }
                    self.videoProgress = 1
                    self.videoBusy = false
                    self.videoStatus = ""
                }
            } catch is CancellationError {
                // 用户主动停止：卡片已由 stopVideoGen 收起，不再弹错误
            } catch {
                if let genError = error as? VideoGenService.GenError,
                   case .cancelled = genError { return }
                await MainActor.run {
                    guard let self else { return }
                    self.videoBusy = false
                    self.videoProgress = 0
                    self.videoStatus = ""
                    let msg = (error as? LocalizedError)?.errorDescription ?? "出片失败：\(error.localizedDescription)"
                    if index < self.videoTurns.count {
                        self.videoTurns[index].failed = msg
                    }
                }
            }
        }
    }

    func stopVideoGen() {
        VideoGenService.shared.stop()
        videoTask?.cancel()
        videoTask = nil
        videoBusy = false
        videoProgress = 0
        videoStatus = ""
        if let last = videoTurns.last, last.path == nil {
            videoTurns.removeLast()
        }
    }

    func retryVideoGen(_ turn: VideoTurn) {
        guard !videoBusy else { return }
        if let i = videoTurns.firstIndex(where: { $0.id == turn.id }) {
            videoTurns.remove(at: i)
        }
        chatDraft = turn.prompt
        videoBackend = turn.backend
        sendVideoPrompt()
    }

    var lastVideoPath: String? {
        videoTurns.last(where: { $0.path != nil })?.path
    }

    /// 重试上一次失败的请求
    func retryLast() {
        guard let last = lastFailed, !chatBusy else { return }
        runChat(text: last.text, images: last.images, alreadyAppended: true, request: last.request)
    }

    /// 组历史：system 里带灵动岛实时数据；只有最新一轮保留图片，旧的用占位文字省 token
    private func buildHistory(extra: [ChatMessage] = [],
                              includeAgentTools: Bool = false,
                              nativeToolProtocol: Bool = false,
                              compactExecution: Bool = false) -> [ChatMessage] {
        var system: String
        if compactExecution {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.dateFormat = "yyyy-MM-dd HH:mm EEEE"
            system = """
            你是灵动岛的本机操作 Agent，当前时间：\(formatter.string(from: Date()))。
            只围绕用户的完整目标和最新工具结果行动；不要输出与任务无关的应用介绍、天气、记忆或长篇计划。
            """
        } else {
            system = islandContextSystem()
        }

        // 屏幕上下文：这一次提问临时挂上的，发完就撤。GUI Agent 直接使用截图，不再重复注入 OCR 大文本。
        if !compactExecution, let block = screenContextBlock, !block.isEmpty {
            system += "\n\n" + block
        }

        // 长期记忆：按这条问题去翻旧账；紧凑执行循环中跳过，降低每轮 prompt 预处理耗时。
        let question = chatTurns.dropLast().last { $0.role == "user" }?.text ?? ""
        if !compactExecution, MemoryStore.shared.enabled, !question.isEmpty {
            let block = MemoryStore.shared.contextBlock(for: question)
            memoryHits = block.isEmpty ? 0 : block.components(separatedBy: "\n").filter { $0.hasPrefix("· ") }.count
            if !block.isEmpty { system += "\n\n" + block }
        }

        // 外部 MCP 工具清单：原生 function-calling 只映射内置工具，MCP 仍以文本说明补充。
        if MCPHub.shared.autoCall, MCPHub.shared.hasTools {
            let block = MCPHub.shared.promptBlock()
            if !block.isEmpty { system += "\n\n" + block }
        }

        // 内置 Agent 工具：原生 tools 只注入行为规则和 API schema；文本协议注入完整 JSON 说明。
        if includeAgentTools, (activeCloudProvider != nil || localChatConfigured),
           let block = nativeToolProtocol ? AgentToolCenter.behaviorPromptBlock() : AgentToolCenter.promptBlock() {
            system += "\n\n" + block
        }

        var out: [ChatMessage] = [ChatMessage("system", system)]
        let turns = Array(chatTurns.dropLast().suffix(aiHistoryTurns))
        for (i, t) in turns.enumerated() {
            var msg = ChatMessage(t.role, t.text.isEmpty ? "…" : t.text)
            if !t.images.isEmpty {
                if i == turns.count - 1, t.role == "user" {
                    msg.images = t.images
                } else {
                    msg.text = "〔用户发过一张图片〕\n" + msg.text
                }
            }
            out.append(msg)
        }
        out.append(contentsOf: extra)
        return out
    }

    /// 把灵动岛里的东西读成一段话塞进 system：问待办/笔记/暂存/剪贴板/计时器都能直接答
    func islandContextSystem() -> String {
        var parts: [String] = []
        let answerLang = languageCode == "zh" ? "中文"
            : (Locale(identifier: appLocale.identifier).localizedString(forLanguageCode: languageCode) ?? "中文")
        parts.append("你是「灵动岛」这个 Mac 顶部小工具内置的随身助理。回答用\(answerLang)，短句，默认控制在 100 字内，除非用户要求展开。")
        parts.append("下面是你现在能直接看到的、用户灵动岛里的实时数据。用户问起这些内容时，直接依据数据回答，不要说看不到，也不要编造数据里没有的东西。")

        let now = DateFormatter()
        now.locale = appLocale
        now.dateFormat = "M月d日 EEEE HH:mm"
        parts.append("现在：" + now.string(from: Date()))

        // 待办
        let undone = todos.filter { !$0.done }
        if todos.isEmpty {
            parts.append("待办：空")
        } else {
            let list = todos.prefix(10).map { ($0.done ? "✓ " : "○ ") + $0.title }.joined(separator: "｜")
            parts.append("待办（未完成 \(undone.count) / 共 \(todos.count)）：" + list)
        }

        // 笔记
        if notes.isEmpty {
            parts.append("速记笔记：空")
        } else {
            let list = notes.prefix(5).map { "「" + String($0.text.replacingOccurrences(of: "\n", with: " ").prefix(60)) + "」" }
                .joined(separator: " ")
            parts.append("速记笔记（\(notes.count) 条，最近）：" + list)
        }

        // 文件暂存
        if stashedFiles.isEmpty {
            parts.append("文件暂存：空")
        } else {
            parts.append("文件暂存（\(stashedFiles.count) 个）：" + stashedFiles.prefix(6).map(\.name).joined(separator: "｜"))
        }

        // 剪贴板
        if clipboardItems.isEmpty {
            parts.append("剪贴板历史：空")
        } else {
            let list = clipboardItems.prefix(3)
                .map { "「" + String($0.replacingOccurrences(of: "\n", with: " ").prefix(50)) + "」" }
                .joined(separator: " ")
            parts.append("剪贴板最近 \(clipboardItems.count) 条：" + list)
        }

        // 计时器
        let remain = Int(ceil(timer.remaining))
        if timer.running {
            parts.append("番茄钟：进行中，还剩 \(remain / 60) 分 \(remain % 60) 秒")
        } else if timer.remaining > 0, timer.remaining < timer.total {
            parts.append("番茄钟：暂停中，还剩 \(remain / 60) 分 \(remain % 60) 秒")
        } else {
            parts.append("番茄钟：未开始（默认 \(Int(pomodoroDefaultMinutes)) 分钟专注 / \(Int(pomodoroBreakMinutes)) 分钟休息）")
        }

        // 天气
        if let w = weather, !w.city.isEmpty {
            parts.append("天气：\(w.city) \(tempValue(w.temp))\(tempUnitSymbol)，今天 \(tempValue(w.low))~\(tempValue(w.high))\(tempUnitSymbol)")
        }

        parts.append("用户可能在对话里发图片，先读懂图里的文字和界面再回答。")
        return parts.joined(separator: "\n")
    }

    /// 让模型自己给 3 个「接着问什么」，只发一问一答的摘要，省 token
    private func makeFollowUps(question: String, answer: String) async -> [String] {
        let probe: [ChatMessage] = [
            ChatMessage("system", "根据对话，写出用户最可能接着追问的 3 个问题。只输出 3 行纯文本，每行一个问题，每行不超过 14 个字，不要编号、不要引号、不要句末标点。"),
            ChatMessage("user", "我问：\(String(question.prefix(160)))\n你答：\(String(answer.prefix(320)))")
        ]

        do {
            let raw: String
            if let cloud = activeCloudProvider {
                raw = try await CloudChatService.complete(provider: cloud, messages: probe,
                                                          temperature: 0.5, maxTokens: 200)
                return Self.parseFollowUps(raw)
            }
            guard let base = LlamaService.baseURL(llamaEndpoint) else { return [] }

            // 先用当前聊天模型；它是视觉模型或抽风时，退到列表里最轻的纯文本模型再试一次
            var candidates: [String] = []
            let current = llamaModel.isEmpty ? (llamaModels.first ?? "") : llamaModel
            if !current.isEmpty { candidates.append(current) }
            // 视觉模型答"写三个反问句"这类活容易空转，另备一个最轻的纯文本模型兜底
            if Self.isVisionModel(current) {
                let texts = llamaModels.filter { !Self.isVisionModel($0) && $0 != current }
                    .sorted { Self.modelWeight($0) < Self.modelWeight($1) }
                if let light = texts.first { candidates.append(light) }
            }
            guard !candidates.isEmpty else { return [] }

            for model in candidates.prefix(2) {
                // num_ctx 必须和聊天一致，否则 Ollama 会把模型重载一遍，追问要等十几秒
                if let out = try? await LlamaService.complete(baseURL: base, model: model, messages: probe,
                                                              numCtx: self.aiNumCtx, temperature: 0.5,
                                                              maxTokens: 100, timeout: 45) {
                    let parsed = Self.parseFollowUps(out)
                    if !parsed.isEmpty { return parsed }
                }
            }
            return []
        } catch {
            return []
        }
    }

    /// 清掉编号、引号、空行，留下 2~3 条像人话的短问题
    static func parseFollowUps(_ raw: String) -> [String] {
        var items: [String] = []
        for line in raw.components(separatedBy: .newlines) {
            var t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { continue }
            // 去掉 "1." "1、" "-" "•" "Q:" 之类前缀
            t = t.replacingOccurrences(of: #"^[\-\*•\s]+"#, with: "", options: .regularExpression)
            t = t.replacingOccurrences(of: #"^[0-9一二三四五六七八九十]+[\.、\)]?\s*"#, with: "", options: .regularExpression)
            t = t.replacingOccurrences(of: #"^(Q|q|问)[:：]\s*"#, with: "", options: .regularExpression)
            t = t.trimmingCharacters(in: CharacterSet(charactersIn: "「」\"'“”。？?！!：: "))
            guard t.count >= 2, t.count <= 24 else { continue }
            guard !items.contains(t) else { continue }
            items.append(t)
            if items.count == 3 { break }
        }
        return items
    }

    // MARK: - 图片附件

    var clipboardHasImage: Bool {
        let pb = NSPasteboard.general
        return pb.data(forType: .png) != nil || pb.data(forType: .tiff) != nil
    }

    func attachFromPasteboard() {
        showAttachMenu = false
        guard let dataURL = ChatImage.fromPasteboard() else {
            llamaError = "剪贴板里没有图片"
            return
        }
        appendPendingImage(dataURL)
    }

    func pickImageFiles() {
        showAttachMenu = false
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "添加"
        panel.message = "选择要发给 AI 的图片"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        for url in panel.urls.prefix(max(0, 3 - pendingImages.count)) {
            if let dataURL = ChatImage.dataURL(fromFile: url) { appendPendingImage(dataURL) }
        }
    }

    func appendPendingImage(_ dataURL: String) {
        guard pendingImages.count < 3, !pendingImages.contains(dataURL) else { return }
        pendingImages.append(dataURL)
    }

    func removePendingImage(_ index: Int) {
        guard pendingImages.indices.contains(index) else { return }
        pendingImages.remove(at: index)
    }

    /// 新对话 / 清空时结束“本段会话”的授权与备份选择，不把它带到下一段对话。
    private func resetAgentAuthorizationSession() {
        AgentGrantStore.shared.revokeAll()
        agentBackupPolicy = nil
    }

    func clearChat() {
        chatTask?.cancel()
        resetAgentAuthorizationSession()
        chatTurnDown()
        if let id = currentChatID {
            chatSessions.removeAll { $0.id == id }
            currentChatID = nil
        }
        chatTurns.removeAll()
        chatShowsTrajectory = false
        lastFailed = nil
        chatCanRetry = false
        measuredContextTokens = 0
        persistChatSoon()
    }

    private func chatTurnDown() {
        chatBusy = false
        followUps.removeAll()
        followUpsLoading = false
    }

    // MARK: - 聊天记录落盘

    private static var chatDirURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DynamicIsland", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var chatFileURL: URL { chatDirURL.appendingPathComponent("chat.json") }
    private static var chatSessionsURL: URL { chatDirURL.appendingPathComponent("chat-sessions.json") }

    private var chatSaveWork: DispatchWorkItem?
    /// 聊天 JSON 落盘放到后台串行队列，避免长会话 atomic write 卡主线程。
    private let chatWriteQueue = DispatchQueue(label: "local.niuniu.dynamicisland.chat-write",
                                               qos: .utility)

    /// 聊天变动后延迟落盘，避免每个流式 token 都写一次
    func persistChatSoon() {
        chatSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveChatNow() }
        chatSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// 只留最近 40 条；图片的 base64 太大，进盘时换成一句占位。
    private static func persistableTurns(_ turns: [ChatTurn]) -> [ChatTurn] {
        turns.suffix(40).map { turn -> ChatTurn in
            var t = turn
            if !t.images.isEmpty {
                t.text = "〔用户发过一张图片〕\n" + t.text
                t.images = []
            }
            return t
        }
    }

    private static func sessionTitle(for turns: [ChatTurn]) -> String {
        let first = turns.first(where: { $0.role == "user" })?.text ?? ""
        let clean = first
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return "新对话" }
        return clean.count > 18 ? String(clean.prefix(18)) + "…" : clean
    }

    /// 把当前 chatTurns 写回它所属的会话；没有会话就新建一条。
    private func syncCurrentSession() {
        guard !chatTurns.isEmpty else { return }
        let turns = Self.persistableTurns(chatTurns)
        let title = Self.sessionTitle(for: chatTurns)
        if let id = currentChatID, let idx = chatSessions.firstIndex(where: { $0.id == id }) {
            chatSessions[idx].turns = turns
            chatSessions[idx].title = title
            chatSessions[idx].updatedAt = Date()
        } else {
            let session = ChatSession(title: title, turns: turns)
            chatSessions.insert(session, at: 0)
            currentChatID = session.id
        }
    }

    private func saveChatNow() {
        syncCurrentSession()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let sessionsURL = Self.chatSessionsURL
        let legacyURL = Self.chatFileURL
        if let data = try? encoder.encode(ChatArchive(currentID: currentChatID, sessions: chatSessions)) {
            chatWriteQueue.async { try? data.write(to: sessionsURL, options: .atomic) }
        }
        // 老文件继续写，回滚旧版本时也能看到最近一段对话
        if let data = try? encoder.encode(Self.persistableTurns(chatTurns)) {
            chatWriteQueue.async { try? data.write(to: legacyURL, options: .atomic) }
        }
    }

    /// 老版本把工具调用块、纯标点回复都原样存在历史里，
    /// 加载时顺手洗一遍，别让用户点开历史先看到一坨 JSON。
    private func sanitizedTurns(_ turns: [ChatTurn]) -> [ChatTurn] {
        var out: [ChatTurn] = []
        var lastUser: String?
        for turn in turns {
            var t = turn
            if t.role == "assistant" {
                let cleaned = MCPToolSyntax.strip(t.text)
                if cleaned.isEmpty { continue }
                if !MemoryStore.meaningful(cleaned) { continue }
                t.text = cleaned
                lastUser = nil
            } else if t.role == "user" {
                // 中间那条回复被洗掉后，会出现连着好几条一模一样的提问，折叠掉
                if t.text == lastUser { continue }
                lastUser = t.text
            }
            out.append(t)
        }
        return out
    }

    private func loadChatHistory() {
        let decoder = JSONDecoder()
        if let data = try? Data(contentsOf: Self.chatSessionsURL),
           let archive = try? decoder.decode(ChatArchive.self, from: data) {
            chatSessions = archive.sessions.map { session in
                var s = session
                s.turns = sanitizedTurns(s.turns)
                return s
            }
            let id = archive.currentID
                ?? chatSessions.first(where: { !$0.archived })?.id
            if let id, let session = chatSessions.first(where: { $0.id == id }) {
                currentChatID = id
                chatTurns = sanitizedTurns(session.turns)
            }
            return
        }
        // 老版本只有一个 chat.json：迁成第一段会话
        guard let data = try? Data(contentsOf: Self.chatFileURL),
              let saved = try? decoder.decode([ChatTurn].self, from: data),
              !saved.isEmpty else { return }
        let clean = sanitizedTurns(saved)
        let session = ChatSession(title: Self.sessionTitle(for: clean), turns: clean)
        chatSessions = [session]
        currentChatID = session.id
        chatTurns = clean
    }

    /// 新对话：把当前这轮收进历史，清空界面
    func startNewChat() {
        guard !chatBusy else { return }
        syncCurrentSession()
        chatTask?.cancel()
        resetAgentAuthorizationSession()
        chatTurnDown()
        chatTurns.removeAll()
        currentChatID = nil
        chatShowsTrajectory = false
        lastFailed = nil
        chatCanRetry = false
        measuredContextTokens = 0
        persistChatSoon()
    }

    /// 切到某段历史对话；切换前先把当前这段落档。
    func selectChat(_ id: UUID) {
        guard !chatBusy, id != currentChatID,
              let session = chatSessions.first(where: { $0.id == id }) else { return }
        syncCurrentSession()
        chatTask?.cancel()
        chatTurnDown()
        chatTurns = sanitizedTurns(session.turns)
        currentChatID = id
        chatShowsTrajectory = false
        lastFailed = nil
        chatCanRetry = false
        measuredContextTokens = 0
        persistChatSoon()
    }

    /// 归档 / 取消归档。当前对话也可以先归档，内容不会丢。
    func toggleChatArchive(_ id: UUID) {
        syncCurrentSession()
        guard let idx = chatSessions.firstIndex(where: { $0.id == id }) else { return }
        chatSessions[idx].archived.toggle()
        chatSessions[idx].updatedAt = Date()
        saveChatNow()
    }

    /// 彻底删除一段对话（不可恢复）。删的是当前会话就切到下一段；没有就清空界面。
    func deleteChat(_ id: UUID) {
        guard !chatBusy else { return }
        syncCurrentSession()
        guard let idx = chatSessions.firstIndex(where: { $0.id == id }) else { return }
        chatSessions.remove(at: idx)
        if id == currentChatID {
            chatTask?.cancel()
            chatTurnDown()
            if let next = chatSessions.first(where: { !$0.archived }) ?? chatSessions.first {
                chatTurns = sanitizedTurns(next.turns)
                currentChatID = next.id
            } else {
                chatTurns.removeAll()
                currentChatID = nil
            }
            chatShowsTrajectory = false
            lastFailed = nil
            chatCanRetry = false
            measuredContextTokens = 0
        }
        saveChatNow()
    }

    // MARK: - 图片拖入

    /// 把拖进面板的图片加进待发送列表（最多 3 张）
    func addImages(from providers: [NSItemProvider]) {
        let slots = max(0, 3 - pendingImages.count)
        guard slots > 0 else { return }
        for provider in providers.prefix(slots) {
            guard provider.canLoadObject(ofClass: NSImage.self) else { continue }
            provider.loadObject(ofClass: NSImage.self) { [weak self] obj, _ in
                guard let image = obj as? NSImage,
                      let dataURL = ChatImage.dataURL(from: image) else { return }
                DispatchQueue.main.async { self?.appendPendingImage(dataURL) }
            }
        }
    }

    // MARK: - 云端服务商管理

    /// 按预设添加；同一预设已存在则不重复添加
    func addPreset(_ preset: CloudPreset) {
        guard cloudProviders.allSatisfy({ $0.presetId != preset.id }) else { return }
        cloudProviders.append(CloudProvider(
            name: preset.name, baseURL: preset.baseURL,
            presetId: preset.id))
        persistCloudProviders()
    }

    /// 添加一个空白的自定义服务商
    func addCustomProvider() {
        cloudProviders.append(CloudProvider(name: "自定义服务商", baseURL: "https://",
                                           model: "", presetId: nil))
        persistCloudProviders()
    }

    func updateProvider(_ provider: CloudProvider, refetch: Bool = true) {
        guard let idx = cloudProviders.firstIndex(where: { $0.id == provider.id }) else { return }
        let old = cloudProviders[idx]
        cloudProviders[idx] = provider
        persistCloudProviders()

        // Key 或地址一变，等手停下来就去厂商重新拉清单；清空 Key 则把清单一起收掉
        guard refetch, old.apiKey != provider.apiKey || old.baseURL != provider.baseURL else { return }
        if provider.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cloudCatalog[provider.id] = CloudModelCatalog.State()
        } else {
            refreshCloudModels(provider, debounce: 0.9)
        }
    }

    func removeProvider(_ id: UUID) {
        cloudDebounce[id]?.cancel()
        cloudFetchTasks[id]?.cancel()
        cloudCatalog[id] = nil
        cloudProviders.removeAll { $0.id == id }
        if activeCloudID == id { setActiveCloud(nil) }
        persistCloudProviders()
    }

    /// 选择聊天用的云端服务商；传 nil 切回本地
    func setActiveCloud(_ id: UUID?) {
        activeCloudID = id
        UserDefaults.standard.set(id?.uuidString, forKey: "cloud.active")
    }

    private func persistCloudProviders() {
        guard let data = try? JSONEncoder().encode(cloudProviders) else { return }
        UserDefaults.standard.set(data, forKey: "cloud.providers")
    }

    // MARK: - 瞬时提示

    func showTransient(_ t: Transient, duration: TimeInterval = 1.8) {
        transientWork?.cancel()
        withAnimation(Self.quick) { transient = t }
        let work = DispatchWorkItem { [weak self] in
            withAnimation(Self.spring) { self?.transient = nil }
        }
        transientWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    // MARK: - 实时活动

    private func startLiveActivities() {
        liveCenter.onEvent = { [weak self] event in
            guard let self else { return }
            guard self.liveEnabled(event.kind) else { return }
            guard !self.inQuietHours else { return }
            let base = max(2.2, self.hudDuration + 0.6)
            // 电池类要留够时间看脉冲/电量变化
            let batteryLive: Set<LiveEvent.Kind> = [.charging, .batteryFull, .batteryLow, .lowPower]
            let duration = batteryLive.contains(event.kind) ? max(6.0, base) : base
            self.showTransient(.live(event), duration: duration)
        }
        liveCenter.start()

        // 自检：带这个变量启动就演示一次实时活动胶囊
        if ProcessInfo.processInfo.environment["ISLAND_LIVE_DEMO"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                let demo = LiveEvent(kind: .charging, title: L("正在充电"), detail: "68%", symbol: "bolt.fill", batteryPercent: 68)
                self?.showTransient(.live(demo), duration: 6)
            }
        }

        // 录屏演示：按 iPhone 的节奏轮播电池四态，不依赖本机是否有电池
        if ProcessInfo.processInfo.environment["ISLAND_LIVE_DEMO"] == "battery" {
            playBatteryDemo()
        }
    }

    private func playBatteryDemo() {
        let demos: [LiveEvent] = [
            LiveEvent(kind: .charging, title: L("正在充电"), detail: "68%",
                      symbol: "bolt.fill", batteryPercent: 68),
            LiveEvent(kind: .lowPower, title: L("低电量模式"), detail: L("已开启"),
                      symbol: "battery.50", batteryPercent: 18),
            LiveEvent(kind: .batteryLow, title: L("电量不足"), detail: L("剩余 18%"),
                      symbol: "battery.25", batteryPercent: 18),
            LiveEvent(kind: .batteryUnplugged, title: L("已断开电源"), detail: "68%",
                      symbol: "powerplug.fill", brightness: 62, batteryPercent: 68),
            LiveEvent(kind: .batteryFull, title: L("已充满"), detail: "100%",
                      symbol: "battery.100.bolt", batteryPercent: 100)
        ]
        for round in 0..<3 {
            for (i, event) in demos.enumerated() {
                let delay = 1.2 + Double(round * demos.count + i) * 7.0
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.showTransient(.live(event), duration: 6.4)
                }
            }
        }
    }

    private func liveEnabled(_ kind: LiveEvent.Kind) -> Bool {
        switch kind {
        case .charging, .batteryFull, .batteryLow, .batteryUnplugged, .lowPower: return livePowerOn
        case .bluetoothOn, .bluetoothOff: return liveBluetoothOn
        case .micOn: return liveMicOn
        case .extensionEvent: return extensionsOn
        }
    }

    // MARK: - 扩展

    private func startExtensions() {
        ExtensionCenter.shared.seedExampleIfNeeded()
        ExtensionCenter.shared.onNotify = { [weak self] title, detail, symbol, seconds in
            self?.postExtensionEvent(title: title, detail: detail, symbol: symbol, seconds: seconds)
        }
        ExtensionCenter.shared.stateJSON = { [weak self] in
            self?.extensionStateJSON() ?? "{}"
        }
        reloadExtensions()
    }

    /// 重新扫扩展目录，并按开关起停
    func reloadExtensions() {
        extensions = ExtensionCenter.shared.scan()
        applyExtensionRunState()
    }

    private func applyExtensionRunState() {
        let enabled: Set<String> = extensionsOn
            ? Set(extensions.map(\.id)).subtracting(disabledExtensions)
            : []
        ExtensionCenter.shared.reload(extensions, enabled: enabled)
    }

    func setExtensionsOn(_ on: Bool) {
        extensionsOn = on
        saveSettings()
        applyExtensionRunState()
    }

    func setExtension(_ id: String, enabled: Bool) {
        if enabled { disabledExtensions.remove(id) } else { disabledExtensions.insert(id) }
        saveSettings()
        applyExtensionRunState()
    }

    func openExtensionsFolder() {
        ExtensionCenter.shared.openFolder()
    }

    private func postExtensionEvent(title: String, detail: String, symbol: String, seconds: Double) {
        guard extensionsOn, !inQuietHours else { return }
        let event = LiveEvent(kind: .extensionEvent, title: title, detail: detail, symbol: symbol)
        showTransient(.live(event), duration: seconds)
    }

    /// 给脚本读的一份系统状态（主线程组装，扩展在后台线程就会同步要）
    private func extensionStateJSON() -> String {
        let build: () -> String = { [weak self] in
            guard let self else { return "{}" }
            var dict: [String: Any] = [:]
            if let b = LiveActivityCenter.battery() {
                dict["battery"] = b.percent
                dict["charging"] = b.charging
                dict["full"] = b.full
                dict["onAC"] = b.external
            }
            dict["bluetooth"] = LiveActivityCenter.connectedBluetoothNames().sorted()
            dict["micInUse"] = LiveActivityCenter.micInUse()
            dict["quiet"] = self.inQuietHours
            dict["hour"] = Calendar.current.component(.hour, from: Date())
            dict["minute"] = Calendar.current.component(.minute, from: Date())
            if let np = self.nowPlaying, !np.title.isEmpty {
                dict["music"] = [
                    "title": np.title,
                    "artist": np.artist,
                    "playing": np.isPlaying,
                    "elapsed": np.liveElapsed,
                    "duration": np.duration
                ]
            }
            guard let data = try? JSONSerialization.data(withJSONObject: dict),
                  let s = String(data: data, encoding: .utf8) else { return "{}" }
            return s
        }

        if Thread.isMainThread { return build() }
        return DispatchQueue.main.sync(execute: build)
    }

    // MARK: - 音乐

    func pollNowPlaying() {
        NowPlayingService.shared.fetch { [weak self] np in
            guard let self else { return }
            let changed = np != self.nowPlaying
            // 暂停且进度没动时不要重复 @Published，否则音乐卡每秒仍会整卡重算。
            guard changed else { return }
            self.nowPlaying = np
            self.updateAccent(from: np)
            self.artworkVersion += 1
            self.reloadLyrics(for: np)
            self.rememberTrack(np)
        }
    }

    private func reloadLyrics(for np: NowPlaying?) {
        guard let np, !np.title.isEmpty else {
            lyricLines = []
            return
        }
        let title = np.title, artist = np.artist, platform = np.platformName
        LyricsService.shared.fetch(title: title, artist: artist, platform: platform) { [weak self] lines in
            guard let self else { return }
            // 换歌了就别把上一首的歌词塞进来
            guard self.nowPlaying?.title == title else { return }
            self.lyricLines = lines
        }
    }

    private func rememberTrack(_ np: NowPlaying?) {
        guard let np, !np.title.isEmpty else { return }
        let item = RecentTrack(title: np.title, artist: np.artist,
                               platform: np.platformName, artwork: np.artwork)
        if let idx = recentTracks.firstIndex(where: { $0.key == item.key }) {
            recentTracks.remove(at: idx)
        }
        recentTracks.insert(item, at: 0)
        if recentTracks.count > 20 { recentTracks.removeLast(recentTracks.count - 20) }
    }


    private func updateAccent(from np: NowPlaying?) {
        if let color = np?.artwork.flatMap({ ColorExtractor.dominantColor(from: $0) }) {
            accent = color
        } else {
            accent = Color(red: 0.36, green: 0.66, blue: 1.0)
        }
    }

    func togglePlayPause() {
        NowPlayingService.shared.send(.toggle)
        if var np = nowPlaying {
            np.elapsed = np.liveElapsed
            np.capturedAt = Date()
            np.playbackRate = np.playbackRate > 0 ? 0 : 1
            nowPlaying = np
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.pollNowPlaying() }
    }

    func nextTrack() {
        NowPlayingService.shared.send(.next)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.pollNowPlaying() }
    }

    func previousTrack() {
        NowPlayingService.shared.send(.previous)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.pollNowPlaying() }
    }

    // MARK: - 计时器

    func startTimer(minutes: Double) {
        timer = TimerState(running: true, total: minutes * 60, remaining: minutes * 60)
        withAnimation(Self.spring) {
            panel = .timer
            pinned = true
            hovered = true
        }
    }

    func toggleTimer() {
        if timer.running {
            timer.running = false
        } else {
            if timer.remaining <= 0 { timer.remaining = timer.total }
            timer.running = true
        }
    }

    func resetTimer() {
        timer.running = false
        timer.remaining = timer.total
    }

    private func finishTimer() {
        timer.running = false
        timer.remaining = 0
        if timerSoundEnabled { NSSound(named: NSSound.Name(timerSoundName))?.play() }
        // HUD 受开关和免打扰时段控制，计时结束给足阅读时间
        if showTimerHUD && !inQuietHours {
            showTransient(.timerDone, duration: max(3.0, hudDuration + 1.2))
        }
    }

    // MARK: - 音量

    private func receiveVolume(_ v: Double) {
        guard v.isFinite else { return }
        let value = min(max(v, 0), 1)
        if lastVolume < 0 {
            lastVolume = value
            volume = value
            return
        }
        if abs(value - lastVolume) > 0.012 {
            lastVolume = value
            volume = value
            if !selfAdjustingVolume && showVolumeHUD && !inQuietHours {
                showTransient(.volume, duration: hudDuration)
            }
        } else if abs(value - volume) > 0.0005 {
            // 外部音量可能在阈值内缓慢变化；但数值真没变时不要重复 @Published 唤醒整棵视图树。
            volume = value
        }
    }

    func setVolume(_ v: Double) {
        selfAdjustingVolume = true
        volume = v
        lastVolume = v
        AudioService.shared.setVolume(v)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            self?.selfAdjustingVolume = false
        }
    }

    // MARK: - 系统状态

    private var statsPass = 0

    /// CPU/内存/网速卡片只在主页展示；岛收起或停在其他面板时不做 host 统计和网卡遍历。
    var statsVisible: Bool {
        expanded && !codingMode && panel == .home
    }

    func refreshStatsIfVisible(force: Bool = false) {
        guard force || statsVisible else { return }
        refreshStats()
    }

    func refreshStats() {
        // 数值没变就不赋值：这几个 @Published 一赋值就会把整个岛重算一遍，
        // 每秒白刷 5 次正是桌宠偶发掉一帧的来源之一
        let newCPU = SystemStats.shared.cpuUsage()
        if abs(newCPU - cpu) > 0.005 { cpu = newCPU }
        let newMem = SystemStats.shared.memoryUsage()
        if abs(newMem - memory) > 0.005 { memory = newMem }
        // 磁盘可用空间几秒内不会变（statfs 也是次次真跑），降到 4 秒一次
        statsPass += 1
        if statsPass % 4 == 1 {
            let newDisk = SystemStats.shared.diskFree()
            if newDisk != diskFree { diskFree = newDisk }
        }

        NetworkStats.shared.sample()
        let nd = NetworkStats.pretty(NetworkStats.shared.downPerSec)
        if nd != netDown { netDown = nd }
        let nu = NetworkStats.pretty(NetworkStats.shared.upPerSec)
        if nu != netUp { netUp = nu }
    }

    /// 快捷指令：{clip} 自动带入剪贴板正文，没有内容就用指令原样问
    func runQuickPrompt(_ prompt: String) {
        var text = prompt
        if prompt.contains("{clip}") {
            let clip = (NSPasteboard.general.string(forType: .string) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if clip.isEmpty {
                text = prompt
                    .replacingOccurrences(of: "：{clip}", with: "")
                    .replacingOccurrences(of: "{clip}", with: "")
            } else {
                text = prompt.replacingOccurrences(of: "{clip}", with: String(clip.prefix(1500)))
            }
        }
        chatDraft = text
        pinned = true
        sendChat()
    }

    // MARK: - 剪贴板

    private func pollClipboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastPasteboardCount else { return }
        lastPasteboardCount = pb.changeCount
        guard !copyingFromIsland else {
            copyingFromIsland = false
            return
        }
        guard let raw = pb.string(forType: .string) else { return }
        clipboardItems = ClipboardHistory.merge(
            clipboardItems,
            new: raw,
            maxCount: clipboardMaxCount,
            dedupe: clipboardDedup
        )
        if !expanded && showClipboardHUD && !inQuietHours {
            showTransient(.clipboard, duration: hudDuration)
        }
    }

    func copyToPasteboard(_ text: String) {
        copyingFromIsland = true
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        lastPasteboardCount = pb.changeCount
        showTransient(.notice("已复制到剪贴板"), duration: 1.2)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.copyingFromIsland = false
        }
    }

    // MARK: - 天气

    /// 主页可见且超过设置间隔时才后台拉天气；岛收起或停在其他面板时不做无意义网络刷新。
    func refreshWeatherIfNeeded() {
        guard expanded, panel == .home else { return }
        let interval = TimeInterval(max(1, weatherRefreshMinutes) * 60)
        guard Date().timeIntervalSince(lastWeatherRefresh) >= interval else { return }
        refreshWeather(silent: weather != nil)
    }

    func refreshWeather(silent: Bool = false) {
        lastWeatherRefresh = Date()
        if !silent { weatherLoading = true }
        WeatherService.shared.refresh(latitude: weatherLat,
                                      longitude: weatherLon,
                                      city: weatherCity) { [weak self] value in
            guard let self else { return }
            self.weatherLoading = false
            if let value { self.weather = value }
        }
    }

    // MARK: - 启动台

    func launch(_ app: LauncherApp) {
        LauncherService.shared.launch(app)
        showTransient(.notice("正在打开 \(app.name)"), duration: 1.4)
    }

    func appIcon(_ app: LauncherApp) -> NSImage? {
        LauncherService.shared.icon(for: app)
    }

    var filteredApps: [LauncherApp] {
        let q = launcherQuery.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return launchApps }
        return launchApps.filter {
            $0.name.localizedCaseInsensitiveContains(q)
        }
    }

    // MARK: - 快速笔记

    func addNote() {
        guard StashStore.shared.addNote(noteDraft) else { return }
        noteDraft = ""
        notes = StashStore.shared.notes
        if let last = notes.first, MemoryStore.shared.enabled {
            MemoryStore.shared.rememberNote(last.text, id: last.id.uuidString)
        }
    }

    func clearNotes() {
        StashStore.shared.clearNotes()
        notes = StashStore.shared.notes
    }

    // MARK: - 待办事项

    func addTodo() {
        guard StashStore.shared.addTodo(todoDraft) else { return }
        todoDraft = ""
        todos = StashStore.shared.todos
    }

    func toggleTodo(_ item: TodoItem) {
        StashStore.shared.toggleTodo(item)
        todos = StashStore.shared.todos
    }

    func deleteTodo(_ item: TodoItem) {
        StashStore.shared.removeTodo(item)
        todos = StashStore.shared.todos
    }

    func clearDoneTodos() {
        StashStore.shared.clearDoneTodos()
        todos = StashStore.shared.todos
    }

    /// 速记内容变化即自动保存
    func updateScratchpad(_ text: String) {
        scratchpad = text
        StashStore.shared.saveScratchpad(text)
    }

    // MARK: - 摄像头镜子

    func openCameraMirror() {
        cameraDenied = false
        cameraAuthInFlight = false
        withAnimation(Self.quick) {
            cameraMirrorOpen = true
            hovered = true
        }
    }

    func openCameraPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
            NSWorkspace.shared.open(url)
        }
    }

    func closeCameraMirror() {
        withAnimation(Self.quick) {
            cameraMirrorOpen = false
            // 光标已不在岛里、也没锁定，就顺手收起，让它真正“消失”
            if !cursorInside && !locked {
                hovered = false
                pinned = false
            }
        }
    }

    // MARK: - 健康提醒

    func setWaterReminder(on: Bool) {
        waterReminderOn = on
        UserDefaults.standard.set(on, forKey: "health.waterOn")
        lastWaterAt = Date()
    }

    func setWaterInterval(_ v: Double) {
        waterReminderInterval = v
        UserDefaults.standard.set(v, forKey: "health.waterInterval")
        lastWaterAt = Date()
    }

    func setSedentaryReminder(on: Bool) {
        sedentaryReminderOn = on
        UserDefaults.standard.set(on, forKey: "health.sedentaryOn")
        lastActiveAt = Date()
    }

    func setSedentaryInterval(_ v: Double) {
        sedentaryReminderInterval = v
        UserDefaults.standard.set(v, forKey: "health.sedentaryInterval")
        lastActiveAt = Date()
    }

    func checkHealthReminders(now: Date = Date()) {
        if waterReminderOn {
            if now.timeIntervalSince(lastWaterAt) >= waterReminderInterval * 60 {
                showTransient(.notice("该喝水啦，补充一杯水吧"), duration: 2.2)
                lastWaterAt = now
            }
        }
        if sedentaryReminderOn {
            if now.timeIntervalSince(lastActiveAt) >= sedentaryReminderInterval * 60 {
                showTransient(.notice("坐太久啦，起来活动一下"), duration: 2.2)
                lastActiveAt = now
            }
        }
    }

    #if DEBUG
    func debugSetHealthBaseline(water: Date, active: Date) {
        lastWaterAt = water; lastActiveAt = active
    }
    #endif

    // MARK: - 文件暂存

    @discardableResult
    func stash(urls: [URL]) -> Int {
        let added = StashStore.shared.stash(urls)
        stashedFiles = StashStore.shared.files
        if added > 0 {
            showTransient(.notice("已暂存 \(added) 项"), duration: 1.4)
        }
        return added
    }

    func removeStashed(_ file: StashedFile) {
        StashStore.shared.removeFile(file)
        stashedFiles = StashStore.shared.files
        if opSourceFile?.id == file.id { opSourceFile = nil }
        if selectedStashedID == file.id { selectedStashedID = nil }
        if dragSourceID == file.id { dragSourceID = nil }
    }

    func clearStashed() {
        StashStore.shared.clearFiles()
        stashedFiles = []
        opSourceFile = nil
        selectedStashedID = nil
        dragSourceID = nil
    }

    func revealStashFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([StashStore.shared.directory])
    }

    // MARK: - 零件工作台

    /// 暂存文件的类别：工作台按类别自动选压缩 / 转换 / 问 AI 路线
    enum StashFileKind {
        case image, video, audio, archive, other
    }

    /// 工作台左栏当前选中的文件；没选就取第一条
    var selectedStashedFile: StashedFile? {
        if let id = selectedStashedID, let f = stashedFiles.first(where: { $0.id == id }) { return f }
        return stashedFiles.first
    }

    private static let imageExts: Set<String> =
        ["png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "bmp", "tiff", "tif", "svg"]
    private static let videoExts: Set<String> =
        ["mp4", "mov", "m4v", "avi", "mkv", "webm", "flv", "wmv", "mpeg", "mpg", "3gp"]
    private static let audioExts: Set<String> =
        ["mp3", "wav", "aac", "m4a", "flac", "ogg", "wma", "opus", "aiff", "ape"]
    private static let archiveExts: Set<String> =
        ["zip", "rar", "7z", "tar", "gz", "bz2", "xz"]

    static func classify(_ url: URL) -> StashFileKind {
        let e = url.pathExtension.lowercased()
        if imageExts.contains(e) { return .image }
        if videoExts.contains(e) { return .video }
        if audioExts.contains(e) { return .audio }
        if archiveExts.contains(e) { return .archive }
        return .other
    }

    static func kindLabel(_ kind: StashFileKind) -> String {
        switch kind {
        case .image: return L("图片")
        case .video: return L("视频")
        case .audio: return L("音频")
        case .archive: return L("压缩包")
        case .other: return L("文件")
        }
    }

    /// 找可用的 ffmpeg：App 包内 → 外置 DynamicIsland/bin → Homebrew → /usr/local。
    /// 路径解析统一走 `AppLocations`，兼容非 `macos` 卷名的外置数据盘。
    private static var ffmpegURL: URL? {
        AppLocations.bundledTool(named: "ffmpeg")
    }

    /// 问 AI：图片进多模态附件，可读文本塞进输入草稿，再切到对话页
    func askAIAboutStashed(_ file: StashedFile) {
        if Self.classify(file.url) == .image {
            guard let dataURL = ChatImage.dataURL(fromFile: file.url) else {
                showTransient(.notice("这张图读不出来"), duration: 1.4)
                return
            }
            appendPendingImage(dataURL)
        } else if let content = try? String(contentsOf: file.url, encoding: .utf8) {
            let body = String(content.prefix(4000))
            let snippet = "〔文件 \(file.name)〕\n" + body
            chatDraft = chatDraft.isEmpty ? snippet : chatDraft + "\n" + snippet
        } else {
            showTransient(.notice("这种类型暂时没法发给 AI"), duration: 1.4)
            return
        }
        partsWorkbenchOpen = false
        panel = .chat
    }

    // MARK: - v1.7 快捷动作

    enum QuickTextAction {
        case summarize
        case translate
    }

    /// 从系统文件选择器明确挑文件，再进入对应工作台操作页。
    /// 这里不自动把文件塞进源槽：仍需用户从左列拖入，保持工作台统一交互。
    func pickFilesForQuickOp(_ op: WorkbenchOp) {
        let openPanel = NSOpenPanel()
        openPanel.allowsMultipleSelection = true
        openPanel.canChooseDirectories = false
        openPanel.canChooseFiles = true
        openPanel.prompt = op == .compress ? "压缩这些文件" : "转换这些文件"
        guard openPanel.runModal() == .OK, !openPanel.urls.isEmpty else { return }

        stash(urls: openPanel.urls)
        workHubMode = nil
        panel = .files
        partsWorkbenchOpen = true
        openOp(op)
        showTransient(.notice(L("文件已加入左列，请拖入源槽")), duration: 1.8)
    }

    /// 读取剪贴板并生成可确认的 AI 草稿；不自动发送，避免误消耗模型或覆盖当前对话。
    func prepareClipboardAction(_ action: QuickTextAction) {
        let raw = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else {
            showTransient(.notice(L("剪贴板里没有可用文字")), duration: 1.5)
            return
        }

        let clipped = String(raw.prefix(12_000))
        switch action {
        case .summarize:
            chatDraft = L("请总结下面的剪贴板内容，保留关键结论、数字和待办：\n\n") + clipped
        case .translate:
            chatDraft = L("请翻译下面的内容：如果主要是中文就译成自然英文，否则译成简体中文；保留原有分段和术语：\n\n") + clipped
        }
        workHubMode = nil
        panel = .chat
    }

    // MARK: - URL Scheme / CLI 路由

    /// 处理 `dynamicisland://` 深链。外部入口只做导航、草稿和预览，不直接执行危险操作。
    func handleRoute(_ route: IslandRoute) {
        switch route {
        case let .open(panelName, hubName):
            if let hubName {
                openHub(named: hubName)
            } else {
                workHubMode = nil
                if let panelName, let target = IslandPanel(rawValue: panelName) {
                    panel = target
                }
            }
            revealFromExternalRoute()

        case .ask(let text):
            workHubMode = nil
            panel = .chat
            chatDraft = text
            revealFromExternalRoute()

        case .clipboard(let action):
            revealFromExternalRoute()
            prepareClipboardAction(action == "translate" ? .translate : .summarize)

        case .workbench(let opName):
            revealFromExternalRoute()
            pickFilesForQuickOp(opName == "convert" ? .convert : .compress)

        case .recipe(let id):
            openHub(named: "recipes")
            RecipeStore.shared.focusRecipe(id: id)
            revealFromExternalRoute()

        case .settings(let rawSection):
            let section = rawSection.flatMap { SettingsSection(rawValue: $0) }
            openSettings(section: section)
        }
    }

    @discardableResult
    func openHub(named id: String) -> Bool {
        let mode: WorkHubMode?
        switch id {
        case "skills": mode = .skills
        case "scheduled": mode = .scheduled
        case "external": mode = .external
        case "agent": mode = .agent
        case "health": mode = .health
        case "samples": mode = .samples
        case "recipes": mode = .recipes
        default: mode = nil
        }
        guard let mode else { return false }
        panel = .chat
        workHubMode = mode
        return true
    }

    private func revealFromExternalRoute() {
        collapseWork?.cancel()
        collapseWork = nil
        expandWork?.cancel()
        expandWork = nil
        locked = true
        pinned = true
        withAnimation(Self.spring) {
            hovered = true
        }
        beginMorph()
    }

    // MARK: - 操作页（压缩 / 转换）

    /// 工作台可进入的两种操作
    enum WorkbenchOp: Equatable { case compress, convert }

    /// 进入某个操作页：清掉上一次的进度、产出和所选格式
    func openOp(_ op: WorkbenchOp) {
        activeOp = op
        opRunning = false
        opPhase = ""
        opProgress = 0
        opPercent = 0
        opETA = ""
        opOutput = nil
        opTargetFormat = nil
        // 进入操作页时源文件槽留空，必须从左列表拖文件进来
        opSourceFile = nil
        opSourceTargeted = false
    }

    /// 退出操作页，回到操作列表
    func closeOp() {
        activeOp = nil
        opRunning = false
        opOutput = nil
        opETA = ""
        opSourceFile = nil
        opSourceTargeted = false
        dragSourceID = nil
    }

    /// 把拖进源文件槽的文件记为当前操作文件；命中暂存项则复用，否则包一个临时项
    /// 内部拖拽落地时回发源文件 URL（不依赖 pasteboard）
    func dragSourceURL() -> URL? {
        guard let id = dragSourceID else { return nil }
        return stashedFiles.first(where: { $0.id == id })?.url
    }

    func acceptOpSource(url: URL) {
        if let existing = stashedFiles.first(where: { $0.url == url || $0.path == url.path }) {
            opSourceFile = existing
        } else if FileManager.default.fileExists(atPath: url.path) {
            opSourceFile = StashedFile(path: url.path, addedAt: Date())
        }
        opSourceTargeted = false
        dragSourceID = nil
    }

    /// 当前类别支持的目标格式（格式选择 chips 用）
    func targetFormats(for kind: StashFileKind) -> [String] {
        switch kind {
        case .image: return ["PNG", "JPG"]
        case .video: return ["MP4"]
        case .audio: return ["MP3", "AAC"]
        case .archive, .other: return []
        }
    }

    private static func defaultFormat(for kind: StashFileKind) -> String {
        switch kind {
        case .image: return "PNG"
        case .video: return "MP4"
        case .audio: return "MP3"
        case .archive, .other: return ""
        }
    }

    /// 启动当前操作；源文件取已拖进槽里的文件
    func startOp() {
        guard let op = activeOp, let file = opSourceFile else { return }
        opRunning = true
        opOutput = nil
        opProgress = 0
        opPercent = 0
        opETA = ""
        opPhase = L("正在准备…")
        switch op {
        case .compress: runCompress(file)
        case .convert:  runConvert(file)
        }
    }

    /// 压缩成 ZIP：在源文件同目录打同名 .zip，后台执行
    private func runCompress(_ file: StashedFile) {
        let parent = file.url.deletingLastPathComponent()
        let out = parent.appendingPathComponent(
            file.url.deletingPathExtension().lastPathComponent + ".zip")
        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            proc.arguments = ["-c", "-k", "--sequesterRsrc", file.path, out.path]
            let ok = Self.runProc(proc)
            DispatchQueue.main.async {
                self.finishOp(ok: ok, out: out,
                              okMsg: "已压缩：\(out.lastPathComponent)",
                              failMsg: "压缩失败")
            }
        }
    }

    /// 格式转换：图片走 sips，视频/音频走 ffmpeg；目标格式取 opTargetFormat
    private func runConvert(_ file: StashedFile) {
        let kind = Self.classify(file.url)
        let parent = file.url.deletingLastPathComponent()
        let base = file.url.deletingPathExtension().lastPathComponent
        let format = opTargetFormat ?? Self.defaultFormat(for: kind)

        switch kind {
        case .image:
            let ext = format.uppercased() == "JPG" ? "jpg" : "png"
            let sipsFmt = ext == "jpg" ? "jpeg" : "png"
            let out = parent.appendingPathComponent(base + "-converted.\(ext)")
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/sips")
                p.arguments = ["-s", "format", sipsFmt, file.path, "--out", out.path]
                let ok = Self.runProc(p)
                DispatchQueue.main.async {
                    self.finishOp(ok: ok, out: out,
                                  okMsg: "已转成 \(ext.uppercased())：\(out.lastPathComponent)",
                                  failMsg: "图片转换失败")
                }
            }
        case .video:
            guard let ffmpeg = Self.ffmpegURL else {
                DispatchQueue.main.async {
                    self.opRunning = false
                    self.opPhase = L("没找到 ffmpeg，无法转换视频")
                    self.showTransient(.notice(self.opPhase), duration: 1.4)
                }
                return
            }
            let out = parent.appendingPathComponent(base + "-converted.mp4")
            runFFmpeg(ffmpeg, file: file, out: out,
                      extraArgs: ["-c:v", "h264_videotoolbox", "-b:v", "2M",
                                  "-c:a", "aac"],
                      phase: L("正在编码视频…"))
        case .audio:
            guard let ffmpeg = Self.ffmpegURL else {
                DispatchQueue.main.async {
                    self.opRunning = false
                    self.opPhase = L("没找到 ffmpeg，无法转换音频")
                    self.showTransient(.notice(self.opPhase), duration: 1.4)
                }
                return
            }
            if format.uppercased() == "AAC" {
                let out = parent.appendingPathComponent(base + "-converted.m4a")
                runFFmpeg(ffmpeg, file: file, out: out,
                          extraArgs: ["-c:a", "aac", "-b:a", "192k"],
                          phase: L("正在编码音频…"))
            } else {
                let out = parent.appendingPathComponent(base + "-converted.mp3")
                runFFmpeg(ffmpeg, file: file, out: out,
                          extraArgs: ["-c:a", "libmp3lame", "-q:a", "2"],
                          phase: L("正在编码音频…"))
            }
        case .archive, .other:
            DispatchQueue.main.async {
                self.opRunning = false
                self.opPhase = L("这种类型暂不支持转换")
                self.showTransient(.notice(self.opPhase), duration: 1.4)
            }
        }
    }

    /// ffmpeg 编码：用 `-progress pipe:1` 读 out_time，配合探到的时长算真实进度和剩余
    private func runFFmpeg(_ ffmpeg: URL, file: StashedFile, out: URL,
                           extraArgs: [String], phase: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            // 探时长本身也要起一次 ffmpeg，一并放后台，别阻塞主线程
            let duration = Self.probeDuration(ffmpeg, file: file)
            let p = Process()
            p.executableURL = ffmpeg
            var args: [String] = ["-y", "-i", file.path]
            args += extraArgs
            args += ["-progress", "pipe:1", out.path]
            p.arguments = args

            let outPipe = Pipe()
            p.standardOutput = outPipe
            p.standardError = nil

            let startSec = Date().timeIntervalSince1970
            do {
                try p.run()
            } catch {
                DispatchQueue.main.async {
                    self.finishOp(ok: false, out: out, okMsg: "", failMsg: "启动编码器失败")
                }
                return
            }

            let reader = outPipe.fileHandleForReading
            var lastTime: Double = 0
            while true {
                let data = reader.availableData
                if data.isEmpty { break }
                if let s = String(data: data, encoding: .utf8) {
                    for component in s.split(separator: "\n") {
                        let kv = component.split(separator: "=", maxSplits: 1)
                        guard kv.count == 2 else { continue }
                        if kv[0] == "out_time" {
                            lastTime = Self.parseTimestamp(String(kv[1]))
                            self.updateProgress(duration: duration,
                                                outTime: lastTime,
                                                startSec: startSec)
                        }
                    }
                }
            }
            p.waitUntilExit()
            let ok = p.terminationStatus == 0
            DispatchQueue.main.async {
                self.finishOp(ok: ok, out: out,
                              okMsg: "已产出：\(out.lastPathComponent)",
                              failMsg: "编码失败")
            }
        }
    }

    /// 同步等待一个命令跑完；纯进程操作、不碰界面状态，所以设为 nonisolated，
    /// 允许在后台队列直接调用。
    nonisolated private static func runProc(_ proc: Process) -> Bool {
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    nonisolated private static func parseTimestamp(_ hhmmss: String) -> Double {
        let parts = hhmmss.split(separator: ":")
        guard parts.count == 3 else { return 0 }
        guard let h = Double(parts[0]), let m = Double(parts[1]),
              let s = Double(parts[2].prefix(5)) else { return 0 }
        return h * 3600 + m * 60 + s
    }

    /// 用 ffmpeg -i 探源文件时长（秒）；探不到返回 0，进度就走 indeterminate
    nonisolated private static func probeDuration(_ ffmpeg: URL, file: StashedFile) -> Double {
        let p = Process()
        p.executableURL = ffmpeg
        p.arguments = ["-i", file.path]
        let errPipe = Pipe()
        p.standardError = errPipe
        p.standardOutput = Pipe()
        try? p.run()
        p.waitUntilExit()
        let data = errPipe.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8),
              let range = text.range(of: "Duration: ") else { return 0 }
        let tail = text[range.upperBound...].prefix(12)
        return parseTimestamp(String(tail))
    }

    /// 进度数值计算是纯逻辑，可在 ffmpeg 后台读取线程调用；只有写 @Published 时回主线程。
    nonisolated private func updateProgress(duration: Double, outTime: Double, startSec: Double) {
        guard duration > 0 else { return }
        let pct = min(1.0, outTime / duration)
        let elapsedSec = Date().timeIntervalSince1970 - startSec
        let eta: String
        if elapsedSec > 1 && pct > 0.02 {
            let remaining = (duration - outTime) / max(elapsedSec, 0.001)
            eta = Self.formatETA(remaining)
        } else {
            eta = ""
        }
        DispatchQueue.main.async {
            self.opProgress = pct
            self.opPercent = Int((pct * 100).rounded())
            self.opETA = eta
        }
    }

    nonisolated private static func formatETA(_ seconds: Double) -> String {
        guard seconds > 1 else { return "" }
        let total = Int(seconds.rounded())
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func finishOp(ok: Bool, out: URL, okMsg: String, failMsg: String) {
        opRunning = false
        opPhase = L("已完成")
        if ok {
            opProgress = 1
            opPercent = 100
            opETA = ""
            let entry = StashedFile(path: out.path, addedAt: Date())
            opOutput = entry
            // 产出文件一并进暂存列表，方便再次操作或隔空投送
            if !stashedFiles.contains(where: { $0.path == out.path }) {
                StashStore.shared.stash([out])
                stashedFiles = StashStore.shared.files
            }
            // 成品直接落在产出槽里，不再弹「已完成」把整块内容替掉、造成收缩一下
        } else {
            opPhase = failMsg
            showTransient(.notice(failMsg), duration: 1.6)
        }
    }

    /// 在访达里定位到某个暂存文件
    func revealStashedFile(_ file: StashedFile) {
        NSWorkspace.shared.activateFileViewerSelecting([file.url])
    }

    /// 隔空投送：优先投已暂存文件；没有则先选文件再投
    func airDrop(urls provided: [URL]? = nil) {
        var urls = provided ?? stashedFiles.map { $0.url }
        if urls.isEmpty {
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = true
            panel.canChooseDirectories = true
            panel.canChooseFiles = true
            panel.prompt = "隔空投送"
            panel.message = "选择要隔空投送的文件或文件夹"
            guard panel.runModal() == .OK else { return }
            urls = panel.urls
        }
        guard !urls.isEmpty else { return }
        if let service = NSSharingService(named: .sendViaAirDrop) {
            service.perform(withItems: urls)
        } else {
            showTransient(.notice("这台 Mac 不支持隔空投送"), duration: 1.6)
        }
    }

    // MARK: - 设置

    // MARK: - 设置备份

    /// 导出全部界面/行为设置为一个 JSON，方便换机或回滚
    func exportSettingsFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "灵动岛设置.json"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let values = SettingsSnapshot.export(from: .standard)
        guard let data = SettingsSnapshot.encode(values) else {
            showTransient(.notice(L("导出失败")), duration: 1.6)
            return
        }
        do {
            try data.write(to: url, options: .atomic)
            showTransient(.notice(L("设置已导出")), duration: 1.4)
        } catch {
            showTransient(.notice(L("导出失败")), duration: 1.6)
        }
    }

    /// 从 JSON 恢复设置：只写白名单前缀，写完整页刷新
    func importSettingsFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url),
              let values = SettingsSnapshot.decode(data) else {
            showTransient(.notice(L("这个文件读不出来")), duration: 1.8)
            return
        }
        let count = SettingsSnapshot.write(values, to: .standard)
        // 不逐个回灌已加载的 @Published：字段太多，漏一个就是「一半新一半旧」
        // 更糟；统一提示重启，重启时会从 UserDefaults 完整读一遍。
        showTransient(.notice(L("已恢复 \(count) 项设置，重启灵动岛后生效")), duration: 2.4)
    }

    /// 扫本机外部会话（读盘，放后台，不进主线程）
    func refreshExternalSessions() {
        guard !externalSessionsLoading else { return }
        externalSessionsLoading = true
        Task.detached(priority: .utility) {
            let list = ExternalSessions.scan()
            await MainActor.run { [weak self] in
                self?.externalSessions = list
                self?.externalSessionsLoading = false
            }
        }
    }

    func saveSettings() {
        let d = UserDefaults.standard
        d.set(compactRatio, forKey: "ui.compactRatio")
        d.set(panelWidth, forKey: "ui.panelWidth")
        d.set(chatExtraHeight, forKey: "ui.chatExtraHeight")
        d.set(glassStrength, forKey: "ui.glass")
        d.set(glassExpanded, forKey: "ui.glassExpanded")
        d.set(glassBand, forKey: "ui.band")
        d.set(glassTintLuma, forKey: "ui.glassLuma")
        d.set(glassHighlight, forKey: "ui.glassHighlight")
        d.set(panelScale, forKey: "ui.panelScale")
        d.set(cornerRadius, forKey: "ui.radius")
        d.set(compactTopInset, forKey: "ui.compactTop")
        d.set(compactWidth, forKey: "ui.compactWidth")
        d.set(compactHeight, forKey: "ui.compactHeight")
        d.set(hiddenTabs, forKey: "ui.hiddenTabs")
        d.set(primaryTabCount, forKey: "ui.primaryTabs")
        d.set(showHeaderDate, forKey: "ui.headerDate")
        d.set(weatherCity, forKey: "weather.city")
        d.set(weatherLat, forKey: "weather.lat")
        d.set(weatherLon, forKey: "weather.lon")
        d.set(regionCode, forKey: "locale.region")
        d.set(languageCode, forKey: "locale.lang")
        d.set(aiNumCtx, forKey: "ai.numCtx")
        d.set(aiTemperature, forKey: "ai.temperature")
        d.set(quickPrompts, forKey: "ai.quickPrompts")
        d.set(showQuickPrompts, forKey: "ai.quickChips")
        d.set(hotKeyEnabled, forKey: "hotkey.enabled")
        d.set(hotKeyPreset, forKey: "hotkey.preset")
        d.set(hideOnFullScreen, forKey: "dnd.fullscreen")
        d.set(peekOnFullScreen, forKey: "peek.shift")
        d.set(dndScheduleEnabled, forKey: "dnd.schedule")
        d.set(dndStartHour, forKey: "dnd.start")
        d.set(dndEndHour, forKey: "dnd.end")
        d.set(showVolumeHUD, forKey: "hud.volume")
        d.set(showClipboardHUD, forKey: "hud.clipboard")
        d.set(showTimerHUD, forKey: "hud.timer")
        d.set(hudDuration, forKey: "hud.duration")
        d.set(livePowerOn, forKey: "live.power")
        d.set(liveBluetoothOn, forKey: "live.bluetooth")
        d.set(liveMicOn, forKey: "live.mic")
        d.set(extensionsOn, forKey: "extensions.on")
        d.set(Array(disabledExtensions).sorted(), forKey: "extensions.disabled")

        // 精细调节
        d.set(customAccent, forKey: "tune.accent")
        d.set(shadowStrength, forKey: "tune.shadow")
        d.set(rimBrightness, forKey: "tune.rim")
        d.set(sheenStrength, forKey: "tune.sheen")
        d.set(panelOpacity, forKey: "tune.opacity")
        d.set(animationSpeed, forKey: "tune.animSpeed")
        d.set(reduceMotion, forKey: "tune.reduceMotion")
        d.set(compactRoundStyle, forKey: "tune.roundStyle")
        d.set(textSizeBase, forKey: "tune.textSize")
        d.set(showMenuBarIcon, forKey: "tune.menuBar")
        d.set(clickOutsideCollapse, forKey: "tune.clickOutside")
        d.set(hoverExpandDelay, forKey: "tune.hoverDelay")
        d.set(collapseDelay, forKey: "tune.collapseDelay")
        d.set(clipboardMaxCount, forKey: "tune.clipMax")
        d.set(clipboardDedup, forKey: "tune.clipDedup")
        d.set(todoVisibleCount, forKey: "ui.todoVisible")
        d.set(noteVisibleCount, forKey: "ui.noteVisible")
        d.set(fileVisibleCount, forKey: "ui.fileVisible")
        d.set(pomodoroDefaultMinutes, forKey: "tune.pomoDefault")
        d.set(pomodoroBreakMinutes, forKey: "tune.pomoBreak")
        d.set(timerSoundEnabled, forKey: "tune.timerSound")
        d.set(timerSoundName, forKey: "tune.timerSoundName")
        d.set(weatherRefreshMinutes, forKey: "tune.weatherRefresh")
        d.set(temperatureUnit, forKey: "tune.tempUnit")
        d.set(use24Hour, forKey: "tune.hour24")
        d.set(aiHistoryTurns, forKey: "tune.aiHistory")
        d.set(volumeShowPercent, forKey: "tune.volumePercent")
    }

    func toggleTab(_ p: IslandPanel, visible: Bool) {
        if visible {
            hiddenTabs.removeAll { $0 == p.rawValue }
        } else if !hiddenTabs.contains(p.rawValue) {
            hiddenTabs.append(p.rawValue)
            if panel == p { panel = visiblePanels.first ?? .home }
        }
        saveSettings()
    }

    /// 页签在顶部的固定优先次序：主页与本地 AI 是主入口，其余小功能收进主页宫格
    static let headerPriority: [IslandPanel] = [
        .home, .chat, .files, .music, .todo, .notes, .timer, .clipboard, .launcher
    ]

    var visiblePanels: [IslandPanel] {
        let list = IslandModel.headerPriority.filter { !hiddenTabs.contains($0.rawValue) }
        return list.isEmpty ? IslandPanel.allCases : list
    }

    /// 常驻在第一行的主标签：按顺序取前 N 个；当前面板若不在其中，替换末位，保证它始终可见可点
    var primaryPanels: [IslandPanel] {
        let all = visiblePanels
        let n = max(1, min(primaryTabCount, min(6, all.count)))
        var head = Array(all.prefix(n))
        if !head.contains(panel), let idx = all.firstIndex(of: panel) {
            if head.count == n { head[n - 1] = all[idx] } else { head.append(all[idx]) }
        }
        return head
    }

    /// 收进「更多」菜单的其余页签
    var overflowPanels: [IslandPanel] {
        let head = Set(primaryPanels.map { $0.id })
        return visiblePanels.filter { !head.contains($0.id) }
    }

    // MARK: - 开机自启 / 快捷键

    /// 启动时同步一次当前登录项状态
    func syncLaunchAtLogin() {
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // 注册失败时回退到真实状态，让开关停在正确位置
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func openSettings(section: SettingsSection? = nil, anchor: String? = nil) {
        let targetSection = section ?? SettingsState.shared.section
        if let section {
            SettingsState.shared.section = section
        }
        if let anchor {
            SettingsSearchCenter.shared.jump = .init(section: targetSection, anchor: anchor)
        }
        onOpenSettings?()
    }

    // MARK: - 其它

    func openApp(path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    func quit() {
        NSApp.terminate(nil)
    }
}
