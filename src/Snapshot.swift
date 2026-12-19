import AppKit
import SwiftUI

/// 离屏渲染：把各个状态画成一张预览图（用于自检与效果确认，不影响正常使用）
enum SnapshotMode {
    @MainActor
    static func run(outputPath: String) {
        let model = IslandModel()
        model.screenScale = 1.0
        model.windowSize = CGSize(width: 760, height: 300)

        let artwork = SampleArtwork.make()

        var scenes: [(String, String, NSImage)] = []

        // 1. 空闲刘海
        scenes.append(("01", "待机 · 仿 MacBook 刘海", render(model)))


        // 3. 播放中（收起）
        model.nowPlaying = sampleNowPlaying(artwork: artwork, playing: true)
        scenes.append(("03", "播放中 · 收起态", render(model)))

        // 4. 展开 · 音乐
        model.pinned = true
        model.panel = .music
        scenes.append(("04", "展开 · 正在播放", render(model)))

        // 5. 展开 · 计时器
        model.panel = .timer
        model.timer = TimerState(running: true, total: 600, remaining: 372)
        scenes.append(("05", "展开 · 计时器", render(model)))

        // 6. 展开 · 主页
        model.panel = .home
        model.timer = TimerState()
        model.cpu = 0.37
        model.memory = 0.62
        model.diskFree = "412 GB"
        model.volume = 0.55
        model.weather = WeatherNow(temp: 13, code: 2, high: 16, low: 4, hours: [
            WeatherHour(label: L("14时"), temp: 1, code: 2),
            WeatherHour(label: L("15时"), temp: 2, code: 2),
            WeatherHour(label: L("16时"), temp: 3, code: 1),
            WeatherHour(label: L("17时"), temp: 2, code: 3),
            WeatherHour(label: L("18时"), temp: 1, code: 3),
            WeatherHour(label: L("19时"), temp: 0, code: 3)
        ], city: "沈阳")
        model.notes = [QuickNote(text: "给灵动岛加一个文件暂存面板", date: Date())]
        model.noteDraft = "顺手把设置窗口也做了"
        scenes.append(("06", "展开 · 主页", render(model)))

        // 6b. 展开 · 启动台
        model.panel = .launcher
        scenes.append(("06b", "展开 · 应用启动台", render(model)))

        // 6c. 展开 · 文件暂存
        model.panel = .files
        model.stashedFiles = [
            StashedFile(path: "/Users/niuniu/Desktop/截屏2026-11-07 13.08.09.png", addedAt: Date()),
            StashedFile(path: "/Applications/Safari.app", addedAt: Date())
        ]
        scenes.append(("06c", "展开 · 文件暂存", render(model)))

        // 7. 展开 · 剪贴板
        model.panel = .clipboard
        model.clipboardItems = [
            "https://www.apple.com/mac-mini/",
            "git commit -m \"feat: dynamic island\"",
            "明天 10:00 和产品对齐灵动岛交互细节",
            "brew install --cask sf-symbols"
        ]
        scenes.append(("07", "展开 · 剪贴板", render(model)))

        // 8. 音量 HUD
        model.pinned = false
        model.hovered = false
        model.nowPlaying = nil
        model.transient = .volume
        model.volume = 0.62
        scenes.append(("08", "音量 HUD", render(model)))

        // 9. 实时活动
        model.transient = .live(LiveEvent(kind: .charging, title: L("正在充电"), detail: "68%", symbol: "bolt.fill", batteryPercent: 68))
        scenes.append(("09", "实时活动 · 充电", render(model)))

        // 10. 扩展弹的提示（宽度跟着文案走）
        model.transient = .live(LiveEvent(kind: .extensionEvent,
                                          title: L("整点报时"), detail: "14 点整",
                                          symbol: "clock.fill"))
        scenes.append(("10", "扩展 · 整点报时", render(model)))

        // 11/12. 真刘海机型（14"：相机 185×32），内容要让开相机
        // 14" 实际逻辑宽 1512pt，界面缩放 0.875，和真机一致
        model.screenScale = 0.875
        model.deviceKind = .notch
        model.forceNotchMode = false
        model.topCutout = 32
        model.notchWidth = 185
        model.transient = .live(LiveEvent(kind: .charging, title: L("正在充电"), detail: "68%", symbol: "bolt.fill", batteryPercent: 68))
        scenes.append(("11", "刘海 14\" · 实时活动让开相机", render(model)))
        model.transient = .live(LiveEvent(kind: .extensionEvent,
                                          title: L("整点报时"), detail: "14 点整",
                                          symbol: "clock.fill"))
        scenes.append(("12", "刘海 14\" · 扩展气泡让开相机", render(model)))

        // 13–16. 实时活动的四种专属排版
        model.screenScale = 1.0
        model.deviceKind = .standard
        model.forceNotchMode = false
        model.topCutout = 0
        model.notchWidth = 0

        model.transient = .live(LiveEvent(kind: .lowPower, title: L("低电量模式"), detail: L("已开启"), symbol: "battery.50", batteryPercent: 18))
        scenes.append(("13", "低电量模式", render(model)))

        model.transient = .live(LiveEvent(kind: .batteryLow, title: L("电量不足"), detail: "剩余 18%", symbol: "battery.25", batteryPercent: 18))
        scenes.append(("14", "电量不足", render(model)))

        model.transient = .live(LiveEvent(kind: .batteryUnplugged, title: L("已断开电源"), detail: "68%",
                                          symbol: "powerplug.fill", brightness: 62, batteryPercent: 68))
        scenes.append(("15", "拔电 · 亮度 / 电量", render(model)))

        model.transient = .live(LiveEvent(kind: .bluetoothOn, title: "AirPods Pro", detail: L("已连接"),
                                          symbol: "antenna.radiowaves.left.and.right"))
        scenes.append(("16", "蓝牙 · 设备名", render(model)))

        // 17. 播放：封面在左，波形跟着音乐跳
        model.transient = nil
        model.nowPlaying = sampleNowPlaying(artwork: artwork, playing: true)
        scenes.append(("17", "播放 · 封面 + 波形", render(model)))

        compose(scenes: scenes, to: outputPath)
    }

    @MainActor
    static func render(_ model: IslandModel) -> NSImage {
        let geo = model.geometry
        let size = CGSize(width: model.windowSize.width, height: geo.size.height + geo.topInset + 10)
        let host = NSHostingView(rootView: SnapshotScene(model: model))
        host.frame = CGRect(origin: .zero, size: size)
        host.wantsLayer = true

        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: [.borderless],
                              backing: .buffered,
                              defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.alphaValue = 0.02
        window.hasShadow = false
        window.contentView = host
        window.orderFrontRegardless()

        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()

        let image = NSImage(size: size)
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            rep.size = size
            image.addRepresentation(rep)
        }
        window.orderOut(nil)
        return image
    }

    private static func compose(scenes: [(String, String, NSImage)], to path: String) {
        let cellW: CGFloat = 800
        let cellH: CGFloat = 196
        let columns = 2
        let rows = Int(ceil(Double(scenes.count) / Double(columns)))
        let canvasSize = CGSize(width: cellW * CGFloat(columns), height: cellH * CGFloat(rows) + 28)
        let scale: CGFloat = 1.5

        let pxW = Int(canvasSize.width * scale)
        let pxH = Int(canvasSize.height * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: pxW,
                                         pixelsHigh: pxH,
                                         bitsPerSample: 8,
                                         samplesPerPixel: 4,
                                         hasAlpha: true,
                                         isPlanar: false,
                                         colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0,
                                         bitsPerPixel: 0) else { return }
        rep.size = canvasSize

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

        // 背景：模拟深色桌面 + 菜单栏
        let bg = NSGradient(colors: [
            NSColor(calibratedRed: 0.05, green: 0.07, blue: 0.10, alpha: 1),
            NSColor(calibratedRed: 0.10, green: 0.13, blue: 0.18, alpha: 1)
        ])
        bg?.draw(in: CGRect(origin: .zero, size: canvasSize), angle: -90)

        // 菜单栏示意条
        NSColor(calibratedWhite: 0.02, alpha: 0.55).setFill()
        CGRect(x: 0, y: canvasSize.height - 24, width: canvasSize.width, height: 24).fill()

        for (index, scene) in scenes.enumerated() {
            let col = index % columns
            let row = index / columns
            // 画布坐标原点在左下角
            let originX = CGFloat(col) * cellW
            let originY = canvasSize.height - CGFloat(row + 1) * cellH - 28

            let title = "\(scene.0)  \(scene.1)"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10, weight: .medium),
                .foregroundColor: NSColor(calibratedWhite: 1, alpha: 0.42)
            ]
            title.draw(at: NSPoint(x: originX + 18, y: originY + cellH - 34), withAttributes: attrs)

            // 岛在画布顶部居中
            let islandSize = scene.2.size
            let targetRect = CGRect(x: originX + (cellW - islandSize.width) / 2,
                                    y: originY + cellH - 12 - islandSize.height,
                                    width: islandSize.width,
                                    height: islandSize.height)
            scene.2.draw(in: targetRect,
                         from: CGRect(origin: .zero, size: islandSize),
                         operation: .sourceOver,
                         fraction: 1)
        }

        NSGraphicsContext.restoreGraphicsState()

        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
    }

    private static func sampleNowPlaying(artwork: NSImage, playing: Bool) -> NowPlaying {
        var np = NowPlaying()
        np.title = "Blinding Lights"
        np.artist = "The Weeknd"
        np.album = "After Hours"
        np.duration = 200
        np.elapsed = 62
        np.playbackRate = playing ? 1 : 0
        np.capturedAt = Date()
        np.artwork = artwork
        return np
    }
}

/// 预览图用的假桌面背景（不影响真实运行时「透视桌面」的效果）
struct SnapshotScene: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            IslandRootView(model: model)
            // 预览专用：把物理相机画出来，方便核对文字有没有真的让开
            if model.deviceKind == .notch, !model.expanded, model.notchWidth > 1 {
                let h = max(26, model.topCutout)
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.black)
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8)
                        )
                        .frame(width: model.notchWidth, height: h)
                    Circle()
                        .fill(Color.white.opacity(0.10))
                        .frame(width: 5, height: 5)
                        .offset(x: model.notchWidth / 2 - 12)
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .accessibilityHidden(true)
            }
        }
    }
}

/// AI 面板专用预览：文字对话 / 点亮图片开关后的空态 / 出图中的 9:16 进度卡。
/// 面板比常规快照的格子高得多，这里按原始尺寸竖排，免得被裁掉下半截。
enum ProgressSeqMode {
    @MainActor
    static func run(dir: String, frames: Int, fps: Double) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let model = IslandModel()
        model.screenScale = 1.0
        model.windowSize = CGSize(width: 760, height: 470)
        model.pinned = true
        model.panel = .chat
        model.forceExpanded = true
        model.hovered = true
        model.llamaConnected = true
        model.llamaHealthChecked = true
        model.imageMode = true
        model.imageBusy = true

        let start = Date()
        var turn = IslandModel.ImageTurn(prompt: "生成纽约无人机视角夜景", steps: 10)
        let cycle = 13.0

        for i in 0..<frames {
            let t = Double(i) / fps
            let v = min(1, t / cycle)
            DotMatrixProgress.frozenTime = t
            turn.startedAt = Date().addingTimeInterval(-t)
            model.imageTurns = [turn]
            model.imageProgress = v
            let image = SnapshotMode.render(model)
            if let tiff = image.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                let path = String(format: "%@/f_%04d.png", dir, i)
                try? png.write(to: URL(fileURLWithPath: path))
            }
        }
        DotMatrixProgress.frozenTime = nil
    }
}

enum ChatPreviewMode {
    @MainActor
    static func run(outputPath: String) {
        let model = IslandModel()
        model.screenScale = 1.0
        model.windowSize = CGSize(width: 760, height: 470)
        model.pinned = true
        model.panel = .chat
        model.llamaConnected = true
        model.llamaHealthChecked = true
        model.llamaLatencyMs = 42
        model.llamaModels = ["gemma4:12b", "qwen3.5:9b"]
        model.llamaModel = "gemma4:12b"

        var scenes: [(String, NSImage)] = []

        model.chatTurns = [
            .init(role: "user", text: "帮我把今天的事排个先后"),
            .init(role: "assistant", text: "先做截止在上午的两件，其余挪到午饭之后；番茄钟已经挂上了。")
        ]
        scenes.append(("01  文字对话（模型名右边那颗照片图标＝图片开关）",
                       SnapshotMode.render(model)))

        model.imageMode = true
        model.imageTurns = []
        scenes.append(("02  点亮图片开关 · 空态（模型名已换成 FLUX 3 Klein）",
                       SnapshotMode.render(model)))

        model.imageBusy = true
        model.imageProgress = 0.42
        model.imageTurns = [.init(prompt: "一只橘猫趴在木桌上打盹，暖光台灯，竖构图", steps: 10)]
        scenes.append(("03  出图中：9:16 竖图空框 + 百分比 + 进度条（没有「生成中」字样）",
                       SnapshotMode.render(model)))

        model.imageBusy = false
        model.imageMenu = .detail
        scenes.append(("04  精细程度下拉：无 / 单图超分 / 生成式超分",
                       SnapshotMode.render(model)))

        model.imageMenu = .model
        model.imageModel = .qwen
        scenes.append(("05  出图模型下拉：FLUX 3 / Qwen 2.1 / Mage-Flow（顶栏胶囊跟着换名）",
                       SnapshotMode.render(model)))

        model.imageMenu = nil
        model.imageRefPath = NSHomeDirectory()
            + "/Library/Application Support/DynamicIsland/images/imggen_20261201_215259.png"
        scenes.append(("06  挂上参考图：缩略图条 + 「用上一张」+ 输入框切到「要改哪里」",
                       SnapshotMode.render(model)))

        model.imageMode = false
        model.imageMenu = nil
        model.imageRefPath = nil
        model.showModelPicker = true
        scenes.append(("07  模型下拉：直接从模型胶囊下方展开，不压暗面板",
                       SnapshotMode.render(model)))

        model.showModelPicker = false
        let project = "/Users/niuniu/DoubaoWork/chats/2026-11-07/new-chat/灵动岛"
        model.codexWorkspace = project
        model.codingMode = false
        model.codingSource = .local
        model.codingLocalModel = "gpt-oss:20b"
        model.codingSetup = true
        model.setCodingBrowse(project)
        scenes.append(("08  点顶栏代码图标：先在岛内选项目文件夹，不用跳系统面板",
                       SnapshotMode.render(model)))

        model.codingSetup = false
        model.codingMode = true
        model.codingStatus = "空闲"
        model.codingTurns = [
            .init(kind: .user, text: "把首页标题改成「今天也要好好用电脑」"),
            .init(kind: .system, text: "本地 Ollama · gpt-oss:20b · 最多 14 步"),
            .init(kind: .command, text: "$ rg -n \"首页\" src"),
            .init(kind: .output, text: "src/HomePanel.swift:12:  Text(\"首页\")"),
            .init(kind: .file, text: "已修改 src/HomePanel.swift"),
            .init(kind: .assistant, text: "改好了：首页标题换成「今天也要好好用电脑」，其余布局没动。")
        ]
        scenes.append(("09  选完文件夹，岛体立刻扩大成代码控制台：时间线 + 模型 + API Key",
                       SnapshotMode.render(model)))

        model.codingSource = .custom
        model.codingCustomBase = "https://api.example.com/v1"
        model.codingCustomModel = "coder-large"
        model.codingKeyDraft = "sk-demo-1234567890"
        model.codingKeyEditor = true
        scenes.append(("10  云端或自定义 API：在岛内填 Base URL、模型名和 Key",
                       SnapshotMode.render(model)))
        model.codingKeyEditor = false
        model.codingSource = .local
        model.codingLocalModel = "gpt-oss:20b"
        model.codingModelMenu = true
        scenes.append(("11  编码模型：本地 Ollama、云端 API、自定义 API 都在同一个下拉里",
                       SnapshotMode.render(model)))

        // 出 README 用的干净截图：不算拼版、不要标题条，每幕单独写一张 PNG
        if let dir = ProcessInfo.processInfo.environment["ISLAND_SHOT_DIR"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            for (i, scene) in scenes.enumerated() {
                guard let tiff = scene.1.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]) else { continue }
                try? png.write(to: URL(fileURLWithPath: "\(dir)/shot-\(i).png"))
            }
            return
        }

        compose(scenes, to: outputPath)
    }

    private static func compose(_ scenes: [(String, NSImage)], to path: String) {
        let margin: CGFloat = 26
        let labelH: CGFloat = 24
        let gap: CGFloat = 12
        let width = (scenes.map { $0.1.size.width }.max() ?? 620) + margin * 2
        let height = scenes.reduce(CGFloat(0)) { $0 + $1.1.size.height + labelH + gap } + margin
        let scale: CGFloat = 2

        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: Int(width * scale),
                                         pixelsHigh: Int(height * scale),
                                         bitsPerSample: 8,
                                         samplesPerPixel: 4,
                                         hasAlpha: true,
                                         isPlanar: false,
                                         colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0,
                                         bitsPerPixel: 0) else { return }
        rep.size = CGSize(width: width, height: height)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

        let bg = NSGradient(colors: [
            NSColor(calibratedRed: 0.05, green: 0.07, blue: 0.10, alpha: 1),
            NSColor(calibratedRed: 0.09, green: 0.12, blue: 0.17, alpha: 1)
        ])
        bg?.draw(in: CGRect(origin: .zero, size: CGSize(width: width, height: height)), angle: -90)

        var y = height - margin
        for (title, image) in scenes {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor(calibratedWhite: 1, alpha: 0.46)
            ]
            y -= labelH
            title.draw(at: NSPoint(x: margin, y: y + 6), withAttributes: attrs)

            let size = image.size
            y -= size.height
            image.draw(in: CGRect(x: (width - size.width) / 2, y: y, width: size.width, height: size.height),
                       from: CGRect(origin: .zero, size: size),
                       operation: .sourceOver,
                       fraction: 1)
            y -= gap
        }

        NSGraphicsContext.restoreGraphicsState()

        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
    }
}

/// 自检：工作台单图（`--preview-workbench <png> [op|grid]`）
enum WorkbenchPreviewMode {
    @MainActor
    static func run(outputPath: String, mode: String) {
        let model = IslandModel()
        model.screenScale = 1.0
        model.windowSize = CGSize(width: 760, height: 480)
        model.pinned = true
        model.panel = .files
        model.partsWorkbenchOpen = true

        let dir = "/Users/niuniu/Library/Mobile Documents/.Trash/录屏"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        model.stashedFiles = names.prefix(12).map { StashedFile(path: dir + "/" + $0, addedAt: Date()) }
        if let first = model.stashedFiles.first { model.selectedStashedID = first.id }

        if mode != "grid" {
            model.activeOp = .convert
            model.opRunning = true
            model.opPhase = L("正在编码视频…")
            model.opProgress = 0.5
            model.opPercent = 50
            model.opETA = "00:03"
            model.opTargetFormat = "JPG"
            if mode != "drop" { model.opSourceFile = model.stashedFiles.first }
        }

        let image = SnapshotMode.render(model)
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let pngData = rep.representation(using: .png, properties: [:]) else { return }
        try? pngData.write(to: URL(fileURLWithPath: outputPath))
    }
}

enum SampleArtwork {
    static func make() -> NSImage {
        let size = CGSize(width: 300, height: 300)
        let image = NSImage(size: size)
        image.lockFocus()
        let gradient = NSGradient(colors: [
            NSColor(calibratedRed: 0.92, green: 0.36, blue: 0.28, alpha: 1),
            NSColor(calibratedRed: 0.55, green: 0.16, blue: 0.45, alpha: 1),
            NSColor(calibratedRed: 0.10, green: 0.06, blue: 0.22, alpha: 1)
        ])
        gradient?.draw(in: CGRect(origin: .zero, size: size), angle: -55)

        let glow = NSGradient(colors: [
            NSColor(calibratedRed: 1.0, green: 0.78, blue: 0.35, alpha: 0.85),
            NSColor(calibratedRed: 1.0, green: 0.78, blue: 0.35, alpha: 0.0)
        ])
        glow?.draw(in: NSBezierPath(ovalIn: CGRect(x: 20, y: 150, width: 240, height: 240)), relativeCenterPosition: .zero)

        let symbol = "♪"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 70, weight: .semibold),
            .foregroundColor: NSColor(calibratedWhite: 1, alpha: 0.85)
        ]
        let textSize = symbol.size(withAttributes: attrs)
        symbol.draw(at: NSPoint(x: (size.width - textSize.width) / 2, y: 118), withAttributes: attrs)
        image.unlockFocus()
        return image
    }
}

/// 离屏渲染设置窗口某一页（自检用：`--settings-shot <png> cloudAI`）
enum SettingsShotMode {
    @MainActor
    static func run(section: String, outputPath: String) {
        SettingsState.shared.section = SettingsSection(rawValue: section) ?? .cloudAI
        // 自检只画图，不动用户真实配置：结束时把这两个键还原
        let savedProviders = UserDefaults.standard.data(forKey: "cloud.providers")
        let savedCache = UserDefaults.standard.data(forKey: "cloud.models.cache")
        let model = IslandModel()
        if model.cloudProviders.isEmpty {
            model.cloudProviders = [
                CloudProvider(name: "DeepSeek 深度求索",
                              baseURL: "https://api.deepseek.com/v1",
                              model: "", presetId: "deepseek")
            ]
        }
        if ProcessInfo.processInfo.environment["ISLAND_STUB_KEY"] == "1" {
            model.cloudProviders = [
                CloudProvider(name: "本地桩", baseURL: "http://127.0.0.1:8899/v1",
                              apiKey: "stub", model: "")
            ]
            model.refreshCloudModels(model.cloudProviders[0])
        }
        let size = CGSize(width: 780, height: 1500)
        let host = NSHostingView(rootView: SettingsView(model: model, onClose: {})
            .frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(3.0))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: outputPath))
            print("settings shot written to \(outputPath)")
        }
        if let savedProviders {
            UserDefaults.standard.set(savedProviders, forKey: "cloud.providers")
        } else {
            UserDefaults.standard.removeObject(forKey: "cloud.providers")
        }
        if let savedCache {
            UserDefaults.standard.set(savedCache, forKey: "cloud.models.cache")
        } else {
            UserDefaults.standard.removeObject(forKey: "cloud.models.cache")
        }
    }
}
