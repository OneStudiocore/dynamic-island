import AppKit
import SwiftUI
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var islandWindow: IslandWindow?
    private let model = IslandModel()
    private lazy var settings = SettingsWindowController(model: model)
    private var statusItem: NSStatusItem?
    private let hotKeys = HotKeyManager()
    private var cancellables = Set<AnyCancellable>()
    private let petWindows = PetWindowController()
    private var lastHandledURL: String?
    private var lastHandledURLAt = Date.distantPast

    func applicationWillFinishLaunching(_ notification: Notification) {
        // 兼容 LaunchServices 的经典 GURL Apple Event；只实现 openURLs 在部分
        // 已运行实例/冷启动组合下可能收不到首次回调。
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleURLEvent(_:replyEvent:)),
            forEventClass: UInt32(kInternetEventClass),
            andEventID: UInt32(kAEGetURL)
        )
    }

    /// 系统把 `dynamicisland://` / `lingdongdao://` 交给已运行或刚启动的 App。
    func application(_ application: NSApplication, open urls: [URL]) {
        handleIncomingURLs(urls)
    }

    @objc private func handleURLEvent(_ event: NSAppleEventDescriptor,
                                      replyEvent: NSAppleEventDescriptor) {
        guard let raw = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: raw) else { return }
        handleIncomingURLs([url])
    }

    private func handleIncomingURLs(_ urls: [URL]) {
        for url in urls {
            let raw = url.absoluteString
            // AppleEvent 与 openURLs 在个别系统版本上可能同时投递同一 URL，
            // 短时间去重，避免文件选择器等动作弹两次。
            if raw == lastHandledURL,
               Date().timeIntervalSince(lastHandledURLAt) < 1.5 {
                continue
            }
            guard let route = IslandRouter.parse(url) else { continue }
            lastHandledURL = raw
            lastHandledURLAt = Date()
            NSApp.activate(ignoringOtherApps: true)
            model.handleRoute(route)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installReturnKeyMonitor()
        let window = IslandWindow(contentRect: .zero)
        let host = IslandHostingView(rootView: IslandRootView(model: model))
        host.hitRectProvider = { [weak model] in model?.hitRect ?? .zero }
        host.overlayOpenProvider = { [weak model] in
            guard let model else { return false }
            return model.showModelPicker || model.imageMenu != nil || model.showReasoningPanel
                || model.codingModelMenu || model.codingKeyEditor
        }
        host.lockRectProvider = { [weak model] in model?.lockRect ?? .zero }
        host.hoverInsideProvider = { [weak model] point in
            model?.isHoverPointInside(point) ?? false
        }
        host.hoverHandler = { [weak model] inside in model?.setHover(inside) }
        host.acceptsDropProvider = {
            // 只要拖的是文件就接受；具体面板由 dropEnterHandler 自动切到文件栏
            true
        }
        host.internalDragProvider = { [weak model] in model?.dragSourceID != nil }
        host.dropSourceURLProvider = { [weak model] in model?.dragSourceURL() }
        host.dropHandler = { [weak model] urls in
            guard let model else { return }
            // 在操作页里拖进来的文件直接进源文件槽；菜单态才进暂存列表
            if model.activeOp != nil {
                if let url = urls.first { model.acceptOpSource(url: url) }
            } else {
                model.stash(urls: urls)
            }
        }
        host.dropStateHandler = { [weak model] targeted in
            model?.dropTargeted = targeted
            model?.opSourceTargeted = targeted
        }
        host.dropEnterHandler = { [weak model] in model?.presentFilesForDrop() }
        host.registerForDraggedTypes([.fileURL])
        window.contentView = host
        islandWindow = window
        repositionIsland()
        window.orderFrontRegardless()

        // 「检查更新」页里打开的自动更新：启动后静默查一次，有新版本就停在检查更新页
        if !ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--demo") }) {
            startBackgroundServices()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self else { return }
                Task { @MainActor in
                    guard UpdateChecker.autoCheckEnabled else { return }
                    if let deferDate = UserDefaults.standard.object(forKey: "update.deferUntil") as? Date,
                       deferDate > Date() { return }
                    guard let info = try? await UpdateChecker.latest(
                        includePrerelease: UpdateChecker.includePrereleaseEnabled
                    ),
                          VersionCompare.isNewer(info.version, than: UpdateChecker.currentVersion) else { return }
                    SettingsState.shared.section = .about
                    self.settings.show()
                }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--demo-update")
            || ProcessInfo.processInfo.arguments.contains("--update-page") {
            SettingsState.shared.section = .about
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.settings.show()
            }
        }

        // 面板宽度 / 整体缩放改了以后，窗口也要跟着重算；否则三栏控制台会
        // 被旧的 978pt 窗口裁掉左右两栏，看起来就是“歪的”。
        model.$panelWidth
            .merge(with: model.$panelScale)
            .debounce(for: .milliseconds(24), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.repositionIsland() }
            }
            .store(in: &cancellables)
        // 录屏演示：全屏视频的独立 Space 里也把岛重新提到最前，避免录不到
        if ProcessInfo.processInfo.environment["ISLAND_LIVE_DEMO"] == "battery" {
            Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.islandWindow?.orderFrontRegardless() }
            }
        }
        // 自检：带 ISLAND_TASKS_AUTO_RUN=1 启动就把第一条任务立即跑一次
        if ProcessInfo.processInfo.environment["ISLAND_TASKS_AUTO_RUN"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, let id = self.model.taskEngine.tasks.first?.id else { return }
                self.model.taskEngine.runNow(id)
            }
        }
        DemoRecorder.startIfNeeded(model: model, window: window)

        // 开发/审图用：demo.preview 为 true 时直接展开到指定面板并锁定，方便截图核对
        if UserDefaults.standard.bool(forKey: "demo.preview") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                let name = UserDefaults.standard.string(forKey: "demo.panel") ?? "home"
                if let target = IslandPanel(rawValue: name) { self.model.panel = target }
                withAnimation(IslandModel.spring) {
                    self.model.locked = true
                    self.model.pinned = true
                    self.model.hovered = true
                }
                if let m = UserDefaults.standard.string(forKey: "demo.menu") {
                    self.model.headerMenu = (m == "actions") ? .actions : .tabs
                }
            }
        }
        // 开发/审图用：demo.codingSetup / demo.codingConsole 直接展开代码流程，免点按
        if UserDefaults.standard.bool(forKey: "demo.codingSetup") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.model.openCodingSetup()
            }
        }
        if let path = UserDefaults.standard.string(forKey: "demo.codingConsole"), !path.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.model.enterCodingConsole(path: path)
            }
        }
        // 调试/联调：命令行直接进控制台并提交任务，绕开坐标点击。
        // 例：灵动岛.app/Contents/MacOS/DynamicIsland --coding-console /tmp/x --coding-prompt "..."
        let launchArgs = CommandLine.arguments
        if let i = launchArgs.firstIndex(of: "--coding-console"), i + 1 < launchArgs.count {
            let path = launchArgs[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.model.enterCodingConsole(path: path)
            }
        }
        if let i = launchArgs.firstIndex(of: "--coding-prompt"), i + 1 < launchArgs.count {
            let prompt = launchArgs[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
                guard let self else { return }
                self.model.codingDraft = prompt
                self.model.sendCodingConsolePrompt()
            }
        }
        // 开发/审图用：demo.codingPrompt 直接提交一条编码任务，核对真实时间线
        if let prompt = UserDefaults.standard.string(forKey: "demo.codingPrompt"), !prompt.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                guard let self else { return }
                self.model.codingDraft = prompt
                self.model.sendCodingConsolePrompt()
            }
        }
        // 开发/审图用：demo.chatImage 指向本地图片时先挂到待发附件里，核对识图气泡
        if let imgPath = UserDefaults.standard.string(forKey: "demo.chatImage"), !imgPath.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                if let url = ChatImage.dataURL(fromFile: URL(fileURLWithPath: imgPath)) {
                    self?.model.appendPendingImage(url)
                }
            }
        }
        // 开发/审图用：demo.chatSeed 有值时自动发一条消息，用于核对追问与图片气泡
        if let seed = UserDefaults.standard.string(forKey: "demo.chatSeed"), !seed.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.model.runQuickPrompt(seed)
            }
        }

        // 开发/审图用：demo.attachMenu 为 true 时自动展开附件菜单，核对样式
        if UserDefaults.standard.bool(forKey: "demo.attachMenu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                self?.model.showAttachMenu = true
            }
        }
        // 开发/审图用：demo.pickImage 为 true 时自动拉起选图面板，核对能否弹出
        if UserDefaults.standard.bool(forKey: "demo.pickImage") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                self?.model.pickImageFiles()
            }
        }

        // 开发/审图用：demo.followClick 为 true 时，等追问出现后自动点第一条，验证"点一下就发出去"
        if UserDefaults.standard.bool(forKey: "demo.followClick") {
            var ticks = 0
            Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    ticks += 1
                    guard let self else { timer.invalidate(); return }
                    if let first = self.model.followUps.first, !self.model.chatBusy {
                        timer.invalidate()
                        self.model.sendFollowUp(first)
                    } else if ticks > 90 {
                        timer.invalidate()
                    }
                }
            }
        }

        // 开发/审图用：demo.settings 为 true 时自动打开设置窗口（可指定板块）
        if UserDefaults.standard.bool(forKey: "demo.settings") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                self?.openSettings()
            }
        }

        // 分辨率/显示器数量变化时系统会发这个通知；重算位置，避免窗口停在旧坐标跑到屏幕外
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenParametersChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: NSApp
        )

        // 光标不在岛上时让窗口彻底忽略鼠标事件（点一下直达下面的访达/桌面），
        // 在岛上时再交回给自己。这样窗口再大也不会吞掉别人的点击。
        startHoverTracking()

        // 自检用：记录穿透/悬停状态，便于无人值守验证
        if let logPath = CommandLine.arguments.first(where: { $0.hasPrefix("--hover-log=") })
            .map({ String($0.dropFirst("--hover-log=".count)) }) {
            hoverLogPath = logPath
            FileManager.default.createFile(atPath: logPath, contents: nil)
        }

        // 自检用：直接向本地模型发一问，验证流式链路
        if let ask = CommandLine.arguments.first(where: { $0.hasPrefix("--ask=") }) {
            let text = String(ask.dropFirst("--ask=".count))
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [model] in
                MainActor.assumeIsolated {
                    if !CommandLine.arguments.contains("--keep-panel") { model.panel = .chat }
                    model.pinned = true
                    model.hovered = true
                    model.chatDraft = text
                    model.sendChat()
                }
            }
        }

        if CommandLine.arguments.contains("--demo-approval") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [model] in
                MainActor.assumeIsolated {
                    model.panel = .chat
                    model.pinned = true
                    model.demoApproval()
                }
            }
        }

        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--resolve-app=") }) {
            let raw = String(arg.dropFirst("--resolve-app=".count))
            let name = ComputerControl.canonicalAppName(raw)
            let path = ComputerControl.findApp(named: name)?.path ?? "（没找到）"
            print("RESOLVE raw=\(raw) -> name=\(name) -> \(path)")
        }

        if CommandLine.arguments.contains("--no-control") { model.aiAutoControl = false }

        model.onOpenSettings = { [weak self] in self?.settings.show() }
        model.onNeedKeyboard = { [weak window] in
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
        }
        model.start()
        petWindows.attach(model: model)
        model.syncLaunchAtLogin()
        model.refreshLlamaModels()
        model.startLlamaHealthWatch()
        installStatusItem()
        setupHotKeys()
        startFullScreenDetection()
        startOutsideClickMonitor()
        startAppSwitchMonitor()
        startShiftPeekMonitor()
        startChatKeyMonitor()
        startActivityMonitor()

        // 全屏里被 Shift 叫出来时要立刻把窗口显示出来（而不是等下一次全屏状态变化）
        model.$fullScreenPeek
            .receive(on: RunLoop.main)
            .sink { [weak self] peek in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if peek {
                        self.updateFullScreenVisibility()
                    } else {
                        // 先让面板收回的动画跑完，再把窗口淡出，否则看起来是“啪”一下没了
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                            MainActor.assumeIsolated { self.updateFullScreenVisibility() }
                        }
                    }
                }
            }
            .store(in: &cancellables)

        // 自检用：问一遍 Ollama 每个模型的 capabilities，把结果写文件核对
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--vision-report") }) {
            let path = arg.split(separator: "=").dropFirst().first.map(String.init) ?? "/tmp/vision-report.txt"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [model] in
                Task { @MainActor in
                    await model.ensureVisionCaps(force: true)
                    let text = "capsLoaded: \(model.visionCapsLoaded)\nvision: \(model.visionModels.sorted().joined(separator: ", "))"
                    try? text.write(toFile: path, atomically: true, encoding: .utf8)
                }
            }
        }

        // 自检：展开后报告输入框是否真的拿到键盘焦点
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--focus-report") }) {
            let path = arg.split(separator: "=").dropFirst().first.map(String.init) ?? "/tmp/focus-report.txt"
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self else { return }
                let first = self.islandWindow?.firstResponder
                let key = self.islandWindow?.isKeyWindow ?? false
                let text = "keyWindow: \(key)\nfirstResponder: \(String(describing: first))"
                try? text.write(toFile: path, atomically: true, encoding: .utf8)
            }
        }

        // 自检用：直接弹出推理强度滑块，方便截图核对
        if let rpArg = CommandLine.arguments.first(where: { $0.hasPrefix("--reasoning-panel") }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [model] in
                MainActor.assumeIsolated {
                    model.panel = .chat
                    model.forceExpanded = true
                    model.hovered = true
                    model.pinned = true
                    // 支持 --reasoning-panel=4 直接落到指定档位，方便核对高挡流光
                    if let eq = rpArg.firstIndex(of: "="), let n = Int(rpArg[rpArg.index(after: eq)...]) {
                        model.setReasoningIndex(n)
                    }
                    model.showReasoningPanel = true
                }
            }
        }

        // 自检用：以指定面板的展开态启动，方便截图核对玻璃效果
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--start-expanded") }) {
            let page = arg.split(separator: "=").last.map(String.init) ?? "home"
            switch page {
            case "clipboard": model.panel = .clipboard
            case "timer":     model.panel = .timer; model.startTimer(minutes: 10)
            case "music":     model.panel = .music
            case "chat":      model.panel = .chat
            case "launcher":  model.panel = .launcher
            case "files":     model.panel = .files
            case "todo":      model.panel = .todo
            case "notes":     model.panel = .notes
            case "settings":  model.panel = .home; settings.show()
            default:          model.panel = .home
            }
            if let hub = CommandLine.arguments.first(where: { $0.hasPrefix("--workhub") }) {
                print("WORKHUB ARG:", hub)
                model.workHubMode = hub.contains("scheduled") ? .scheduled
                    : (hub.contains("external") ? .external : .skills)
                if model.workHubMode == .external { model.refreshExternalSessions() }
                print("WORKHUB MODE:", model.workHubMode == .scheduled ? "scheduled" : "skills")
            }
            // 只核对设置窗口时不展开岛，避免高层级面板挡住设置内容
            if page != "settings" {
                model.forceExpanded = true
                model.hovered = true
                model.pinned = true
            }
        }

        // 自检用：不按真实前台判断，始终当作非全屏（核对桌宠自由摆放）
        if CommandLine.arguments.contains("--force-windowed") {
            forceWindowedForTest = true
        }

        // 自检用：假装当前在全屏 App 里，核对「全屏隐藏 + 双击 Shift 呼出」
        if CommandLine.arguments.contains("--force-fullscreen") {
            forceFullScreenForTest = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.model.hideOnFullScreen = true
                    self.model.isFullScreenApp = true
                    self.updateFullScreenVisibility()
                }
            }
        }

        // 自检用：只打开设置窗口，岛保持自然收起，不遮挡设置内容
        if CommandLine.arguments.contains("--open-settings") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                MainActor.assumeIsolated { self?.settings.show() }
            }
        }

        // 自检用：打开设置并把搜索词填好，核对「千问找设置」这条链路
        // 自检：直接落在某一页 / 跑一次 Kokoro 朗读
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--settings-page=") }) {
            let raw = String(arg.dropFirst("--settings-page=".count))
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
                MainActor.assumeIsolated {
                    self.settings.show()
                    if let sec = SettingsSection(rawValue: raw) { SettingsState.shared.section = sec }
                }
            }
        }
        if CommandLine.arguments.contains("--kokoro-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) {
                MainActor.assumeIsolated { KokoroService.shared.prepareIfNeeded() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 9.0) {
                MainActor.assumeIsolated {
                    let ok = KokoroService.shared.speak("你好，我是灵动岛。Kokoro 已经内置好了。")
                    FileHandle.standardError.write(Data("[KOKORO] speak=\(ok) phase=\(KokoroService.shared.phase.rawValue)\n".utf8))
                }
            }
        }

        // 自动朗读会用到 Kokoro：开机把它热起来（没装时什么都不做）
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            MainActor.assumeIsolated { KokoroService.shared.prepareIfNeeded() }
        }

        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--settings-search=") }) {
            let q = String(arg.dropFirst("--settings-search=".count))
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                MainActor.assumeIsolated {
                    self.settings.show()
                    SettingsSearchCenter.shared.update(q)
                    if CommandLine.arguments.contains("--settings-search-focus") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) {
                            MainActor.assumeIsolated {
                                if let hit = SettingsSearchCenter.shared.hits.first {
                                    SettingsSearchCenter.shared.focus(hit)
                                }
                            }
                        }
                    }
                }
            }
        }

        // 自检用：从镜像直接拉一个 CoreML 仓库，核对下载速度与进度
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--ane-install=") }) {
            let repo = String(arg.dropFirst("--ane-install=".count))
            if !repo.isEmpty {
                let params = ANEModelStore.paramsToken(in: repo)
                let item = ANECatalogItem(repo: repo, params: params, bytes: 0,
                                          fileCount: 0, downloads: 0, isChat: true)
                ANEModelStore.shared.install(item)
                FileHandle.standardError.write(Data(("ANE install: " + repo + "\n").utf8))
            }
        }

        // 自检用：直接展开 AI 面板，核对底部工具带
        if CommandLine.arguments.contains("--open-chat") {
            model.panel = .chat
            model.forceExpanded = true
            model.hovered = true
            model.pinned = true
        }

        // 自检/录屏用：直接把出图进度卡展开并让进度自己跑，方便录动效
        if CommandLine.arguments.contains("--demo-image-progress") {
            model.panel = .chat
            model.forceExpanded = true
            model.hovered = true
            model.pinned = true
            model.imageMode = true
            model.imageBusy = true
            model.imageProgress = 0
            model.imageTurns = [.init(prompt: "生成纽约无人机视角夜景", steps: 10)]
            let cycle = 24.0
            var elapsed = 0.0
            let target = model
            Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { _ in
                elapsed += 1.0 / 30.0
                if elapsed > cycle { elapsed = 0 }
                let v = min(1, elapsed / cycle)
                Task { @MainActor in target.imageProgress = v }
            }
        }

        // 自检用：直接展开自绘模型下拉，核对浮层渲染
        if CommandLine.arguments.contains("--layout-audit") {
            // 走 stderr：`open -a` 启动时 stdout 会被丢掉，重定向到文件时 stderr 也不缓冲
            FileHandle.standardError.write(Data(("\n" + PanelMetrics.auditReport() + "\n").utf8))
        }

        if CommandLine.arguments.contains("--open-model-picker") {
            model.panel = .chat
            model.forceExpanded = true
            model.hovered = true
            model.pinned = true
            model.showModelPicker = true
        }

        // 自检用：把「AI 增强」四项跑一遍，结果写 stderr 后退出（不需要点界面）
        if CommandLine.arguments.contains("--selftest-enhance") {
            Task { @MainActor in
                var report: [String] = []
                MCPHub.shared.enabled = true
                MCPHub.shared.reload()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                report.append("MCP 服务：\(MCPHub.shared.statuses.map { "\($0.id)=\($0.running ? "\($0.toolCount)工具" : ($0.error ?? "停"))" }.joined(separator: ", "))")
                report.append("MCP 工具：\(MCPHub.shared.tools.map(\.id).joined(separator: ", "))")
                if let first = MCPHub.shared.tools.first {
                    let out = (try? await MCPHub.shared.callTool(id: first.id, argumentsJSON: "{}")) ?? "调用失败"
                    report.append("调用 \(first.id) → \(out.replacingOccurrences(of: "\n", with: " | "))")
                }
                if MCPHub.shared.tools.contains(where: { $0.id == "demo/shell" }) {
                    let out = (try? await MCPHub.shared.callTool(id: "demo/shell",
                                                                argumentsJSON: "{\"command\":\"date +%H:%M\"}")) ?? "调用失败"
                    report.append("调用 demo/shell → \(out)")
                }

                ScreenContext.capture(includeOCR: true) { snap in
                    report.append("屏幕：\(snap.appName) / \(snap.windowTitle) / 选中 \(snap.selectedText.count) 字 / OCR \(snap.ocrText.count) 字 / 有图 \(snap.image != nil)")
                    let hits = MemoryStore.shared.search("灵动岛 液态玻璃 控制台")
                    report.append("记忆：\(MemoryStore.shared.summary)，命中 \(hits.count) 条")
                    if let h = hits.first {
                        report.append("最相关一条：\(h.doc.text.replacingOccurrences(of: "\n", with: " | ").prefix(60))")
                    }
                    SpeechService.shared.speak("自检：语音播报可用。")
                    report.append("语音：voices=\(SpeechService.shared.voices.count)，speaking=\(SpeechService.shared.speaking)")
                    FileHandle.standardError.write(Data(("\n[SELFTEST]\n" + report.joined(separator: "\n") + "\n").utf8))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        SpeechService.shared.stop()
                        NSApp.terminate(nil)
                    }
                }
            }
        }

        // 自检用：启动即拉取某个模型，核对底部进度条
        if let pullArg = CommandLine.arguments.first(where: { $0.hasPrefix("--pull-model=") }) {
            let name = String(pullArg.dropFirst("--pull-model=".count))
            if !name.isEmpty { ModelPullService.shared.pull(name) }
        }

        // 开箱向导：首次启动自动弹，--welcome 强制重看
        if CommandLine.arguments.contains("--welcome") || UsageStore.isFreshInstall {
            DesktopSnapshot.captureIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    WelcomeWindowController.shared.show(model: self.model)
                    // 自检用：--welcome-page=1 直接停在某一页，--welcome-finale 直接进收尾页
                    if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--welcome-page=") }),
                       let n = Int(arg.dropFirst("--welcome-page=".count)) {
                        WelcomeModel.shared.stage = .guide
                        WelcomeModel.shared.page = min(9, max(0, n))
                    }
                    if CommandLine.arguments.contains("--welcome-finale") {
                        WelcomeModel.shared.stage = .finale
                    }
                }
            }
        }

        // 自检用：--apply-locale=美国,English 直接把地区/语言写进灵动岛（跳过向导）
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--apply-locale=") }) {
            let raw = String(arg.dropFirst("--apply-locale=".count))
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    RegionKit.applyFromCommandLine(raw, island: self.model)
                }
            }
        }

        // 自检用：--pet-frames 记录桌宠每次出帧的真实间隔（毫秒）
        if CommandLine.arguments.contains("--pet-frames") {
            FileManager.default.createFile(atPath: "/tmp/pet_frames.txt", contents: nil)
            PetSwing.frameLog = "/tmp/pet_frames.txt"
        }

        // 自检用：--pet-debug 把桌宠状态定期写进 /tmp/pet_debug.txt
        if CommandLine.arguments.contains("--pet-debug") {
            FileManager.default.createFile(atPath: "/tmp/pet_debug.txt", contents: nil)
            PetClock.debugPath = "/tmp/pet_debug.txt"
        }

        // 自检用：--pet-log=<路径> 记录桌宠摆动触发
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--pet-log=") }) {
            let path = String(arg.dropFirst("--pet-log=".count))
            FileManager.default.createFile(atPath: path, contents: nil)
            PetSwing.logPath = path
        }

        // 自检用：--pet-click 模拟点一下桌宠，核对是否进对话
        if CommandLine.arguments.contains("--pet-click") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                MainActor.assumeIsolated { self?.petWindows.openChatFromPet() }
            }
        }

        // 自检用：--pet-rebuild 拿已导入的原图按当前切分算法重建部件
        if CommandLine.arguments.contains("--pet-rebuild") {
            PetStore.shared.rebuildFromPhotos()
        }

        // 自检用：--pet-import=<图片> 直接建桌面宠物并开启
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--pet-import=") }) {
            let path = String(arg.dropFirst("--pet-import=".count))
            let styleArg = CommandLine.arguments.first(where: { $0.hasPrefix("--pet-style=") })
                .map { String($0.dropFirst("--pet-style=".count)) } ?? "normal"
            PetStore.shared.importPhotos([URL(fileURLWithPath: path)],
                                         style: PetStyle(rawValue: styleArg) ?? .normal)
        }
    }

    @objc private func handleScreenParametersChange() {
        repositionIsland()
    }

    // MARK: 全局快捷键

    private func setupHotKeys() {
        hotKeys.start { [weak self] in self?.model.hotKeyToggle() }

        // 设置里改开关或预设后，自动重新注册，无需重启。
        // combineLatest 订阅时会立即给出当前值，所以不再额外 apply 一次，避免启动重复注册。
        model.$hotKeyEnabled
            .combineLatest(model.$hotKeyPreset)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applyHotKeys() }
            .store(in: &cancellables)
    }

    private func applyHotKeys() {
        if model.hotKeyEnabled {
            let status = hotKeys.register(presetIndex: model.hotKeyPreset)
            if status != noErr {
                let name = hotKeys.presetName(at: model.hotKeyPreset)
                model.showTransient(
                    .notice(L("快捷键注册失败，可能已被其他 App 占用") + "（\(name)）"),
                    duration: 2.8
                )
            }
        } else {
            hotKeys.unregister()
        }
    }

    // MARK: 全屏检测（专注模式）

    /// 启动后拉起后台能力：MCP 子进程 + 历史记忆索引。
    /// 都放到主线程下一拍再做，别跟首帧抢时间。
    private func startBackgroundServices() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self else { return }
            if MCPHub.shared.enabled { MCPHub.shared.reload() }

            guard MemoryStore.shared.enabled else { return }
            let sessions = self.model.chatSessions.map { Self.qaPairs(from: $0.turns) }
            let notes = self.model.notes.map { (id: $0.id.uuidString, text: $0.text) }
            MemoryStore.shared.backfill(sessions: sessions, notes: notes)
        }
    }

    private static func qaPairs(from turns: [IslandModel.ChatTurn]) -> [(q: String, a: String)] {
        var out: [(q: String, a: String)] = []
        var i = 0
        while i + 1 < turns.count {
            if turns[i].role == "user", turns[i + 1].role == "assistant" {
                out.append((turns[i].text, turns[i + 1].text))
                i += 2
            } else {
                i += 1
            }
        }
        return out
    }

    private var lastFullScreenCheck = Date.distantPast

    private func startFullScreenDetection() {
        // 共享时钟仍按墙上时间唤醒；是否真的枚举窗口按场景分频。
        // 用户正在操作、面板展开、提示停留或已经在全屏空间时保持 1s；
        // 长时间静止在普通桌面时放宽到 5s，避免每秒复制整份窗口列表。
        PointerClock.shared.addEvery(seconds: 0.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let active = self.model.expanded || self.model.hovered
                    || self.model.transient != nil || self.model.isFullScreenApp
                    || Date().timeIntervalSince(PointerClock.shared.lastMovementAt ?? .distantPast) < 15
                let interval: TimeInterval = active ? 1.0 : 5.0
                let now = Date()
                guard now.timeIntervalSince(self.lastFullScreenCheck) >= interval else { return }
                self.lastFullScreenCheck = now
                self.checkFullScreen()
            }
        }
        checkFullScreen()

        // 【对标 Atoll 的事件驱动思想，独立实现】App、Space、屏幕变化合并补检；
        // 200ms 内连续通知只复制一次窗口列表，周期兜底仍保留。
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleFullScreenCheck() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleFullScreenCheck() }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleFullScreenCheck() }
        }
    }

    private var fullScreenEventWork: DispatchWorkItem?

    private func scheduleFullScreenCheck() {
        fullScreenEventWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.fullScreenEventWork = nil
                self.checkFullScreen()
            }
        }
        fullScreenEventWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    private var forceFullScreenForTest = false
    private var forceWindowedForTest = false

    private func checkFullScreen() {
        if forceFullScreenForTest {
            model.isFullScreenApp = true
            updateFullScreenVisibility()
            return
        }
        if forceWindowedForTest {
            model.isFullScreenApp = false
            updateFullScreenVisibility()
            return
        }
        let frontApp = NSWorkspace.shared.frontmostApplication
        let frontPID = frontApp?.processIdentifier
        let frontName = frontApp?.localizedName ?? ""
        let scr = islandWindow?.screen ?? NSScreen.main
        let screenFrame = scr?.frame ?? .zero

        // 硬信号：全屏空间里菜单栏会被收掉，visibleFrame 顶到屏幕顶边。
        // 这个判断不看前台是谁，前台被系统报成 loginwindow 时也能兜住。
        var full = false
        if let vf = scr?.visibleFrame,
           WindowGeometry.visibleFrameIndicatesFullScreen(
            screenMaxY: screenFrame.maxY,
            visibleMaxY: vf.maxY,
            visibleHeight: vf.height
           ) {
            full = true
        }

        // 窗口列表只在 visibleFrame 无法直接判定时才复制；全屏视频/演示场景
        // 此前仍会每秒拉一次全量 CGWindowList，是展开外的一条持续唤醒源。
        let windows: [[String: Any]]
        if full {
            windows = []
        } else {
            let options = CGWindowListOption(arrayLiteral: .optionOnScreenOnly, .excludeDesktopElements)
            windows = (CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]) ?? []
        }

        // 前台拿不到、或被报成 loginwindow（锁屏/全屏空间常见）时，
        // 退一步：任何 App 的普通窗口正好铺满屏幕，也当作全屏
        let frontUnknown = (frontPID == nil) || frontName == "loginwindow"

        if !full, frontUnknown {
            for win in windows {
                guard let pid = win[kCGWindowOwnerPID as String] as? Int else { continue }
                if pid == ProcessInfo.processInfo.processIdentifier { continue }
                guard let layer = win[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
                guard let b = win[kCGWindowBounds as String] as? [String: Any],
                      let bw = b["Width"] as? Double, let bh = b["Height"] as? Double,
                      bw > 0, bh > 0 else { continue }
                if abs(bw - screenFrame.width) < 2 && abs(bh - screenFrame.height) < 2 {
                    full = true
                    break
                }
            }
        }

        if !full, let frontPID {
        for win in windows {
            guard let pid = win[kCGWindowOwnerPID as String] as? Int, pid == frontPID else { continue }
            guard let layer = win[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            // kCGWindowBounds 是 CFDictionary，不能直接 as? CGRect，必须按字段取
            guard let b = win[kCGWindowBounds as String] as? [String: Any],
                  let bw = b["Width"] as? Double, let bh = b["Height"] as? Double,
                  bw > 0, bh > 0 else { continue }
            let bs = islandWindow?.screen?.backingScaleFactor ?? 2
            let pw = screenFrame.width * bs, ph = screenFrame.height * bs
            // 前台 App 有一个正好覆盖整块屏幕的普通窗口（点或像素两种坐标都兼容），即视为全屏
            if abs(bw - screenFrame.width) < 2 && abs(bh - screenFrame.height) < 2 {
                full = true
                break
            }
            if abs(bw - pw) < 2 && abs(bh - ph) < 2 {
                full = true
                break
            }
        }
        }

        model.isFullScreenApp = full
        updateFullScreenVisibility()
    }

    private func updateFullScreenVisibility() {
        // 用 alpha 淡出而非关闭窗口，回到桌面时能立刻恢复；淡入淡出带 0.18s 过渡，不要硬切
        guard let w = islandWindow else { return }
        let visible = !model.shouldHideForFullScreen || model.fullScreenPeek
        let target: CGFloat = visible ? 1 : 0
        guard abs(w.alphaValue - target) > 0.001 else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            w.animator().alphaValue = target
        }
    }

    /// 点击岛外区域时自动收起（全局监听，App 不活跃也能收到）
    private func startOutsideClickMonitor() {
        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            MainActor.assumeIsolated {
                guard !GUIControl.synthesizingMouse else { return }
                guard let self, self.model.clickOutsideCollapse, self.model.expanded else { return }
                guard !self.model.cameraAuthInFlight else { return } // 授权弹窗上点允许/拒绝，不当岛外点击
                self.model.collapse()
            }
        }
    }

    // MARK: 全屏双击 Shift 呼出

    private var shiftPressCount = 0
    private var lastShiftPress: TimeInterval = 0
    private var shiftHeld = false

    /// 全屏 App 里连按两下 Shift 把岛叫出来，再连按两下收回。
    /// 用全局 flagsChanged 监听：全局键盘事件需要系统「输入监控」权限，没有就申请一次。
    /// 诊断：把输入监控权限与事件到达情况写一行日志，方便判断"监听失效"是权限还是逻辑
    private func peekLog(_ s: String) {
        // 输入监控排障日志默认关闭；需要排查双击 Shift 唤出时，用
        // ISLAND_PEEK_DEBUG=1 启动 App，日志写到 /tmp/di_peek.log。
        guard ProcessInfo.processInfo.environment["ISLAND_PEEK_DEBUG"] != nil else { return }
        let line = "\(Date().timeIntervalSince1970) \(s)\n"
        let url = URL(fileURLWithPath: "/tmp/di_peek.log")
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
        else { try? line.write(to: url, atomically: true, encoding: .utf8) }
    }

    private func startShiftPeekMonitor() {
        if !CGPreflightListenEventAccess() {
            _ = CGRequestListenEventAccess()
        }
        peekLog("start: listen=\(CGPreflightListenEventAccess()) ax=\(AXIsProcessTrusted())")
        let masks: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        NSEvent.addGlobalMonitorForEvents(matching: masks) { [weak self] event in
            MainActor.assumeIsolated { self?.handleShiftPeek(event) }
        }
        NSEvent.addLocalMonitorForEvents(matching: masks) { [weak self] event in
            MainActor.assumeIsolated { self?.handleShiftPeek(event) }
            return event
        }
    }

    /// 面板里的键盘直达：⌘↩ 发送、Esc 逐层收起
    private func startChatKeyMonitor() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            var swallow = false
            MainActor.assumeIsolated { swallow = self?.handleChatKey(event) ?? false }
            return swallow ? nil : event
        }
    }

    private func handleChatKey(_ event: NSEvent) -> Bool {
        guard model.expanded else { return false }

        // Esc：先关浮层，其次停止生成，最后整个收起；Agent 合成的按键不触发这套本地收起逻辑。
        if event.keyCode == 53, !GUIControl.synthesizingKey {
            if model.dismissTopLayer() { return true }
            model.forceExpanded = false   // 自检里强制展开时，Esc 也应该能收回
            model.collapse()
            return true
        }

        // ⌘↩ 发送（输入框里按普通回车仍是换行/提交，由 TextField 自己处理）
        if event.keyCode == 36, event.modifierFlags.contains(.command) {
            model.sendChat()
            return true
        }
        return false
    }

    /// 找到 SwiftUI TextField 背后的 NSTextField，把第一响应者交给它
    private func focusChatInput() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in
            guard let self, let window = self.islandWindow, let root = window.contentView else { return }
            // 只有真的把 App 拉到前台，NSTextField 才拿得到键盘焦点
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            if let field = Self.firstEditableField(in: root) {
                window.makeFirstResponder(field)
            }
        }
    }

    private static func firstEditableField(in view: NSView) -> NSTextField? {
        if let tf = view as? NSTextField, tf.isEditable, tf.isEnabled,
           !(tf is NSSecureTextField) {
            return tf
        }
        for sub in view.subviews {
            if let found = firstEditableField(in: sub) { return found }
        }
        return nil
    }

    private func handleShiftPeek(_ event: NSEvent) {
        guard model.peekOnFullScreen else { return }
        if event.type == .keyDown {
            shiftPressCount = 0    // 中间按了别的键就重新计数，避免和正常打字混在一起
            return
        }
        guard event.keyCode == 56 || event.keyCode == 60 else { return }  // 左 / 右 Shift
        let down = event.modifierFlags.contains(.shift)
        // 状态自愈：如果 shiftHeld 卡在 true（事件丢过一次就会永久卡死，监听看起来"挂了"），
        // 超过 1.5 秒没新按下就强制复位
        if shiftHeld, event.timestamp - lastShiftPress > 1.5 { shiftHeld = false }
        if down, !shiftHeld {
            shiftHeld = true
            let dt = event.timestamp - lastShiftPress
            if dt > 0, dt < 0.35, shiftPressCount >= 1 {
                shiftPressCount = 0
                peekLog("double shift -> toggle")
                model.toggleFullScreenPeek()
            } else {
                shiftPressCount = 1
            }
            lastShiftPress = event.timestamp
        } else if !down {
            shiftHeld = false
        }
    }

    /// 切到别的 App（比如 Safari）就自动收起，不用等鼠标动作
    private func startAppSwitchMonitor() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                          app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
                    self.model.collapse()
                }
            }
    }

    /// 监听真实鼠标/键盘活动，复位久坐计时（全局+本地，App 是否活跃都能收到）
    private func startActivityMonitor() {
        let masks: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown,
                                           .keyDown, .scrollWheel]
        // 全局鼠标移动在高刷新率鼠标下能到 120Hz：每一下都跨线程跳主线程纯属浪费。
        // 这里只做两件事，各自节流：50ms 内最多 poke 一次时钟（保证悬停跟手），
        // 1s 内最多记一次久坐复位（久坐计时本来就是分钟级）。
        var lastPoke: TimeInterval = 0
        var lastMark: TimeInterval = 0
        NSEvent.addGlobalMonitorForEvents(matching: masks) { [weak self] event in
            let stamp = event.timestamp
            if stamp - lastPoke > 0.05 {
                lastPoke = stamp
                PointerClock.shared.poke()
            }
            guard stamp - lastMark > 1.0 else { return }
            lastMark = stamp
            MainActor.assumeIsolated {
                self?.model.markUserActivity()
            }
        }
        NSEvent.addLocalMonitorForEvents(matching: masks) { [weak self] event in
            PointerClock.shared.poke()
            MainActor.assumeIsolated { self?.model.markUserActivity() }
            return event
        }
    }

    /// 按当前屏幕重新计算缩放与窗口位置；启动时和屏幕参数变化时各调一次。
    /// 位置全部用相对量，不写死任何坐标，这样分辨率怎么改窗口都居中贴顶。
    private func repositionIsland() {
        guard let window = islandWindow else { return }

        // 优先留在窗口原来所在的那块屏；找不到再退回窗口屏、主屏
        let oldCenter = CGPoint(x: window.frame.midX, y: window.frame.midY)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(oldCenter) })
            ?? window.screen
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen else { return }

        let scale = WindowGeometry.scale(screenWidth: screen.frame.width)
        // @Published 相同值也会发通知；只在真实变化时更新，避免窗口重布局唤醒整棵视图树。
        if model.screenScale != scale { model.screenScale = scale }

        // 顶部硬件形态：先按屏幕原生像素精确匹配已知机型（区分灵动岛/刘海），
        // 匹配不到再退回 safeAreaInsets 判断
        let cutout = screen.safeAreaInsets.top
        if model.topCutout != cutout { model.topCutout = cutout }
        let bs = screen.backingScaleFactor
        let nativeW = Int((screen.frame.width * bs).rounded())
        let nativeH = Int((screen.frame.height * bs).rounded())
        let profile = DisplayProfile.match(nativeWidth: nativeW, nativeHeight: nativeH)
        let detectedKind: DeviceKind
        let detectedTouch: Bool
        if let profile {
            detectedKind = profile.form
            detectedTouch = profile.touch
        } else {
            detectedKind = cutout > 0.5 ? .notch : .standard
            detectedTouch = false
        }
        if model.deviceKind != detectedKind { model.deviceKind = detectedKind }
        if model.touchScreen != detectedTouch { model.touchScreen = detectedTouch }

        // 【对标 DynamicNotchKit / NotchIsland】系统辅助区优先，纯函数统一处理降级与异常输入。
        let auxiliaryGap: CGFloat?
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            auxiliaryGap = right.minX - left.maxX
        } else {
            auxiliaryGap = nil
        }
        let notchW = CGFloat(WindowGeometry.notchWidth(
            screenWidth: Double(screen.frame.width),
            safeAreaTop: Double(cutout),
            auxiliaryGap: auxiliaryGap.map(Double.init),
            profileWidth: profile.map { Double($0.notchWidth) }
        ))
        if model.notchWidth != notchW { model.notchWidth = notchW }

        // 窗口必须能装下最大的展开面板（三栏代码控制台），否则 SwiftUI 内容
        // 比窗口宽时会左右对称溢出，左/中/右三栏一起被裁，视觉上就是歪的。
        let size = WindowGeometry.desiredSize(
            screenWidth: screen.frame.width,
            screenHeight: screen.frame.height,
            scale: scale,
            panelWidth: model.panelWidth,
            panelScale: model.panelScale,
            codingPanelHeight: PanelMetrics.height(PanelMetrics.Content.coding),
            notchClearance: model.notchClearance
        )
        let windowSize = CGSize(width: size.width, height: size.height)
        if model.windowSize != windowSize { model.windowSize = windowSize }

        let origin = WindowGeometry.frameOrigin(
            windowWidth: size.width,
            windowHeight: size.height,
            screenX: screen.frame.minX,
            screenWidth: screen.frame.width,
            screenMaxY: screen.frame.maxY
        )
        let frame = NSRect(x: origin.x, y: origin.y, width: size.width, height: size.height)
        // 尺寸没变就别再 setFrame + display:true 了。拖动底条时这条链路会被
        // 每帧触发一次，重复强制整窗重绘就是“闪”的来源。
        if WindowGeometry.needsReframe(
            current: (window.frame.origin.x, window.frame.origin.y, window.frame.width, window.frame.height),
            target: (frame.origin.x, frame.origin.y, frame.width, frame.height)
        ) {
            window.setFrame(frame, display: true)
        }

    }

    /// 菜单栏留一个入口：没 Dock 图标也能打开设置
    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let img = NSImage(systemSymbolName: "capsule.portrait", accessibilityDescription: "灵动岛")
            img?.isTemplate = true
            button.image = img
            button.toolTip = "灵动岛"
        }
        let menu = NSMenu()
        menu.addItem(withTitle: "打开灵动岛设置…", action: #selector(openSettings), keyEquivalent: ",")
            .target = self
        menu.addItem(withTitle: "刷新天气", action: #selector(refreshWeather), keyEquivalent: "")
            .target = self
        menu.addItem(withTitle: "检查更新…", action: #selector(checkForUpdates), keyEquivalent: "")
            .target = self
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "退出灵动岛", action: #selector(quitApp), keyEquivalent: "q")
            .target = self
        item.menu = menu
        item.isVisible = model.showMenuBarIcon
        statusItem = item
        model.$showMenuBarIcon
            .sink { [weak self] in self?.statusItem?.isVisible = $0 }
            .store(in: &cancellables)
    }

    @objc private func openSettings() {
        if let raw = UserDefaults.standard.string(forKey: "demo.settingsSection"),
           let sec = SettingsSection(rawValue: raw) {
            SettingsState.shared.section = sec
        }
        settings.show()
    }
    @MainActor @objc private func checkForUpdates() {
        SettingsState.shared.section = .about
        settings.show()
    }

    @objc private func refreshWeather() { model.refreshWeather() }
    @objc private func quitApp() { NSApp.terminate(nil) }

    private var lastInside = false
    private var hoverLogPath: String?

    private var lastExpanded = false
    /// 上一帧算过的命中区与窗口框；两者都没变、鼠标也没动，就不用再算一遍
    private var lastHitRect: CGRect = .zero
    private var lastWindowFrame: CGRect = .zero

    private func startHoverTracking() {
        // 不再单开 25Hz 定时器：挂在全 App 唯一的鼠标时钟上（PointerClock，20Hz），
        // 和 HoverState 共用同一次 mouseLocation 读取
        PointerClock.shared.add { [weak self] p, moved in
            MainActor.assumeIsolated { self?.pollCursor(p, moved: moved) }
        }
    }

    /// 指针提前多远就解除窗口穿透（pt）
    private let pointerArrivalSlack: CGFloat = 10

    private func pollCursor(_ p: CGPoint, moved: Bool) {
        guard let window = islandWindow else { return }
        let rect = model.hitRect
        guard rect.width > 0 else { window.ignoresMouseEvents = true; return }

        // 鼠标没动、命中区没变、窗口没挪 → 结论一定和上一帧一样，省掉整段换算
        if !moved, lastHitRect == rect, lastWindowFrame == window.frame { return }
        lastHitRect = rect
        lastWindowFrame = window.frame

        // rect 是 SwiftUI 的「距窗口顶部」坐标，窗口 frame 用左下原点，
        // 换算成屏幕左下原点时：y = frame.maxY - rect.minY - rect.height。
        let islandInScreen = CGRect(x: window.frame.minX + rect.minX,
                                    y: window.frame.maxY - rect.minY - rect.height,
                                    width: rect.width,
                                    height: rect.height)
        // 手快速进岛按下时，那一帧窗口可能还是穿透态，点击就漏给了桌面。
        // 所以指针一进「岛边外扩 10pt」就提前解除穿透，不用等真正压到边上。
        let inside = islandInScreen.insetBy(dx: -pointerArrivalSlack, dy: -pointerArrivalSlack).contains(p)

        if inside != lastInside {
            lastInside = inside
            if let path = hoverLogPath {
                let line = "t=\(Date().timeIntervalSince1970) inside=\(inside) ignores=\(!inside) p=\(p.x),\(p.y)\n"
                if let h = FileHandle(forWritingAtPath: path) {
                    h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
                }
            }
        }

        window.ignoresMouseEvents = !inside
        model.setHover(inside)

        // 收起 ↔ 展开的形变开始：交给模型做“降负载”标记
        let nowExpanded = model.expanded
        if nowExpanded != lastExpanded {
            lastExpanded = nowExpanded
            model.beginMorph()
            // 展开到聊天面板时把光标直接放进输入框，抬手就能打字
            if nowExpanded, model.panel == .chat { focusChatInput() }
        }
    }

    /// 自检：报告悬浮窗是否真的建立、层级与命中区域
    var probeDescription: String {
        guard let window = islandWindow else { return "NO WINDOW" }
        let screen = NSScreen.main?.frame ?? .zero
        let geometry = model.geometry
        return [
            "screen: \(screen)",
            "screenScale: \(model.screenScale)",
            "windowFrame: \(window.frame)",
            "windowLevel: \(window.level.rawValue)",
            "visible: \(window.isVisible) occluded: \(!window.occlusionState.contains(.visible))",
            "islandSize: \(geometry.size)",
            "topInset: \(geometry.topInset)",
            "hitRect: \(model.hitRect)",
            "ignoresMouseEvents: \(islandWindow?.ignoresMouseEvents ?? true)",
            "panel: \(model.panel.rawValue)",
            "weather: \(model.weather.map { "\($0.city) \($0.temp)°" } ?? "none")",
            "apps: \(model.launchApps.count)  notes: \(model.notes.count)  stash: \(model.stashedFiles.count)",
            "cursorInside: \(lastInside)",
            "mediaRemote: \(NowPlayingService.shared.isAvailable)"
        ].joined(separator: "\n")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: - 回车发送

    /// 面板是非激活窗口，TextField 的 onSubmit 偶尔收不到回车（焦点被系统抢走），
    /// 于是这里兜一层：面板开着、输入框里有字、没在生成时，裸回车一律当发送。
    private var returnMonitor: Any?

    private func installReturnKeyMonitor() {
        returnMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            guard event.keyCode == 36,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  NSApp.keyWindow === self.islandWindow else {
                return event
            }
            let model = self.model
            if model.panel == .chat, !model.chatBusy,
               !model.chatDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if model.imageMode { model.sendImagePrompt() } else { model.sendChat() }
                return nil
            }
            if model.panel == .todo,
               !model.todoDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                model.addTodo()
                return nil
            }
            return event
        }
    }
}
