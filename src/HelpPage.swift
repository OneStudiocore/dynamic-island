import SwiftUI
import AppKit
import Combine

// MARK: - 本地排障模型（DeepSeek 1.5B，走本机 Ollama）

@MainActor
final class HelpCenter: ObservableObject {
    static let shared = HelpCenter()

    enum ModelState { case unknown, checking, ready, missing, offline, pulling }

    /// 对话模式：自动按问题判断，或手动固定为「找功能 / 排障」
    enum HelpMode: String, CaseIterable {
        case auto, guide, diagnose

        var label: String {
            switch self {
            case .auto: return L("智能识别")
            case .guide: return L("找功能")
            case .diagnose: return L("排障")
            }
        }
    }

    struct Bubble: Identifiable {
        let id = UUID()
        var role: String          // "user" / "assistant" / "note"
        var text: String
        var openRaw: String?      // 这一条回复对应的设置页
        var thinking = false      // 还在思考/刚起头，气泡里显示占位
        var showChecks = false    // 这条回复后面附体检结果与动作
    }

    nonisolated static let modelName = "deepseek-r1:1.5b"

    @Published var messages: [Bubble] = []
    @Published var busy = false
    @Published var status = ""
    @Published var modelState: ModelState = .unknown
    @Published var mode: HelpMode = {
        HelpMode(rawValue: UserDefaults.standard.string(forKey: "help.mode") ?? "") ?? .auto
    }() {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "help.mode") }
    }
    @Published var checks: [HelpCheck] = []
    @Published var reportText = ""
    @Published var draft = ""
    @Published var lastOpenedTitle: String?

    private let endpoint = URL(string: "http://127.0.0.1:11434")!

    private init() {}

    // MARK: 后端与模型

    func prepare() async {
        guard !busy else { return }
        modelState = .checking
        let up = await ensureBackend()
        guard up else { modelState = .offline; return }
        do {
            let models = try await LlamaService.models(baseURL: endpoint)
            if models.contains(where: { $0 == Self.modelName || $0.hasPrefix(Self.modelName) }) {
                modelState = .ready
            } else {
                modelState = .missing
            }
        } catch {
            modelState = .offline
        }
    }

    private func ensureBackend() async -> Bool {
        if await LlamaService.ping(baseURL: endpoint).ok { return true }
        let paths = ["/usr/local/bin/ollama", "/opt/homebrew/bin/ollama", "/Applications/Ollama.app/Contents/Resources/ollama"]
        if let cli = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: cli)
            p.arguments = ["serve"]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
        } else if FileManager.default.fileExists(atPath: "/Applications/Ollama.app") {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-g", "-a", "Ollama"]
            try? p.run()
        }
        for _ in 0..<10 {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if await LlamaService.ping(baseURL: endpoint).ok { return true }
        }
        return false
    }

    func downloadModel() {
        guard modelState != .pulling else { return }
        modelState = .pulling
        ModelInstaller.shared.start()
    }

    /// 下载完成后由页面轮询调用
    func refreshAfterPull() async {
        let svc = ModelPullService.shared
        if svc.finished {
            await prepare()
        } else if !svc.isRunning && !svc.errorText.isEmpty {
            modelState = .missing
        }
    }

    // MARK: 统一对话：问了就自动判断是「找功能」还是「出故障」

    private var sectionTitles: [String: String] {
        var out: [String: String] = [:]
        for s in SettingsSection.sidebarCases { out[s.rawValue] = s.sidebarTitle }
        return out
    }

    private var guideSystem: String {
        """
        你是「灵动岛」macOS App 的设置助手，既能带用户找功能，也能判断用户是不是遇到了故障。
        设置页一览：
        \(HelpIntent.mapText(sectionTitles))
        规则：
        1. 用户问某个功能在哪、怎么用：回答不超过三句，直接说在哪一页、点哪个开关；如果对应某个设置页，在最后单独一行输出 [OPEN:raw]，raw 用上面括号前的英文，只输出一个。
        2. 用户其实在描述故障（崩溃、卡顿、没反应、报错、某个功能坏了）：不要猜位置，先在回答开头单独输出一行 [DIAG]，再用两句话说明你打算怎么查。
        3. 不要编造不存在的功能；不确定就说到「外观与调节」页里找。
        """
    }

    private var diagnoseSystem: String {
        """
        你是「灵动岛」macOS App 的排障助手。根据用户描述、体检结果和源码片段，找出最可能的原因，给出 2~4 步可执行的处理办法；如果问题在代码里，给出最小修改点（文件名 + 函数）。不确定就说不确定，不要编造文件和命令。
        """
    }

    func send(_ text: String) async {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy else { return }
        messages.append(Bubble(role: "user", text: q))
        busy = true
        defer { busy = false; status = "" }

        guard modelState == .ready else {
            messages.append(Bubble(role: "note", text: modelState == .offline
                ? L("连不上本机 Ollama，先打开 Ollama 再试。")
                : L("还差 DeepSeek 1.5B 模型，点上方的「下载模型」。")))
            return
        }

        // 模式：手动指定优先；智能模式下明显的故障描述直接进排障流程，别让 1.5B 猜位置
        let byRule: Bool
        switch mode {
        case .diagnose: byRule = true
        case .guide: byRule = false
        case .auto: byRule = HelpIntent.looksLikeTrouble(q)
        }
        var prompt = q
        if byRule {
            status = L("先做一次体检…")
            await refreshChecks()
            prompt = diagnosticContext(for: q)
            status = L("对照源码排查中…")
        }

        var history: [ChatMessage] = [ChatMessage("system", byRule ? diagnoseSystem : guideSystem)]
        for b in messages.dropLast().suffix(6) where b.role != "note" && !b.thinking {
            history.append(ChatMessage(b.role == "user" ? "user" : "assistant", b.text))
        }
        history.append(ChatMessage("user", prompt))

        messages.append(Bubble(role: "assistant", text: "", thinking: true))
        let index = messages.count - 1

        do {
            var acc = ""
            _ = try await LlamaService.chat(baseURL: endpoint, model: Self.modelName,
                                        messages: history,
                                        numCtx: byRule ? 8192 : 4096,
                                        temperature: byRule ? 0.35 : 0.3,
                                        maxTokens: byRule ? 1100 : 900,
                                        onDelta: { delta in
                acc += delta
                guard index < self.messages.count else { return }
                if HelpIntent.hasAnswer(acc) {
                    self.messages[index].text = HelpIntent.stripDirective(HelpIntent.finalAnswer(acc))
                    self.messages[index].thinking = false
                }
            })

            guard index < messages.count else { return }
            var answer = HelpIntent.stripDirective(HelpIntent.finalAnswer(acc))
            var open = HelpIntent.parseDirective(acc)
            let local = HelpIntent.localMatch(q)
            if open == nil, !byRule, q.contains("哪") || q.contains("怎么") || q.contains("在") {
                open = local
            }
            // 1.5B 偶尔只吐一句没用的结论：导航场景直接用关键词兜底成一句可读的话
            if !byRule, answer.count < 12, let raw = open ?? local, let title = sectionTitles[raw] {
                answer = L("在「") + title + L("」页里找这一项，往下翻就能看到对应的开关。")
                open = raw
            }
            messages[index].text = answer.isEmpty
                ? L("这次没想出答案，把问题再说细一点？")
                : answer
            messages[index].thinking = false
            messages[index].openRaw = open

            // 模型自己也可能判定这是故障：看到 [DIAG] 就把体检结果一起摆出来
            // （已经有明确设置页跳转时不动它，避免把「找功能」误判成故障）
            let selfDiag = !byRule && open == nil && (acc.contains("[DIAG]") || acc.contains("【DIAG】"))
            if byRule || selfDiag {
                if !byRule { await refreshChecks() }
                messages[index].showChecks = true
            }
            if let open { scheduleOpen(open) }
        } catch {
            if index < messages.count {
                messages[index].thinking = false
                messages[index].text = L("模型没有响应：") + error.localizedDescription
            }
        }
    }

    private func refreshChecks() async {
        if checks.isEmpty { checks = await HelpDiagnostics.run() }
        reportText = checks.map { "\($0.ok ? "OK" : "FAIL") · \($0.name)：\($0.detail)" }
            .joined(separator: "\n")
    }

    private func diagnosticContext(for q: String) -> String {
        let source = loadSourceIndex()
        let excerpt = source.isEmpty ? "" : SourceDigest.retrieve(index: source, query: q + "\n" + reportText)
        var prompt = """
        应用版本：\(UpdateChecker.currentVersion)
        故障描述：\(q)
        体检结果：
        \(reportText.isEmpty ? "（还没跑体检）" : reportText)
        """
        if !excerpt.isEmpty {
            prompt += "\n\n相关源码片段（来自当前构建）：\n\(excerpt)"
        }
        return prompt
    }

    private func loadSourceIndex() -> String {
        if let url = Bundle.main.url(forResource: "SourceIndex", withExtension: "txt"),
           let s = try? String(contentsOf: url, encoding: .utf8) {
            return s
        }
        return ""
    }

    private func scheduleOpen(_ raw: String) {
        guard let sec = SettingsSection(rawValue: raw) else { return }
        lastOpenedTitle = sec.sidebarTitle
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            // 用户可能已经手动切走，或这 1.8 秒里又问了别的
            if SettingsState.shared.section == .help {
                SettingsState.shared.section = sec
            }
        }
    }

    func openNow(_ raw: String) {
        guard let sec = SettingsSection(rawValue: raw) else { return }
        SettingsState.shared.section = sec
    }

    // MARK: 修复动作

    func restartApp() {
        let bundle = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-n", bundle]
        try? p.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { NSApp.terminate(nil) }
    }

    func openLogFolder() {
        let dir = ("~/Library/Logs/DiagnosticReports" as NSString).expandingTildeInPath
        NSWorkspace.shared.open(URL(fileURLWithPath: dir))
    }

    func copyReport() {
        let text = """
        灵动岛 \(UpdateChecker.currentVersion) · \(ProcessInfo.processInfo.operatingSystemVersionString)
        \(reportText)
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// 导出本地诊断文件夹（体检文本 + 端点探测 + 白名单配置 + 审计尾部），并在 Finder 中定位。
    /// 只请求本机模型健康路径；失败时弹本地提示，不改变既有体检状态。
    func exportDiagnostics() {
        Task { @MainActor in
            let health = await EndpointProbe.probeConfigured()
            do {
                let url = try DiagnosticExporter.writeBundle(
                    version: UpdateChecker.currentVersion,
                    reportText: reportText,
                    health: health
                )
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                let alert = NSAlert()
                alert.messageText = L("诊断包导出失败")
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                alert.addButton(withTitle: L("好"))
                alert.runModal()
            }
        }
    }
}

// MARK: - 模型安装（ModelScope 直下，再交给 Ollama 注册）

final class ModelInstaller: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = ModelInstaller()

    @Published var running = false
    @Published var progress: Double = 0
    @Published var status = ""
    @Published var bytesText = ""
    @Published var finished = false
    @Published var errorText = ""
    @Published var speedText = ""

    private var session: URLSession?
    private var lastDate = Date()
    private var lastBytes: Int64 = 0
    private var smoothSpeed: Double = 0

    private let url = URL(string: "https://modelscope.cn/models/unsloth/DeepSeek-R1-Distill-Qwen-1.5B-GGUF/resolve/master/DeepSeek-R1-Distill-Qwen-1.5B-Q4_K_M.gguf")!
    private var dest: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("灵动岛/Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("DeepSeek-R1-Distill-Qwen-1.5B-Q4_K_M.gguf")
    }

    func start() {
        guard !running else { return }
        running = true
        finished = false
        progress = 0
        errorText = ""
        bytesText = ""
        speedText = ""
        status = L("正在下载 DeepSeek 1.5B…")
        lastDate = Date()
        lastBytes = 0
        smoothSpeed = 0
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 3600 * 4
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        session = s
        s.downloadTask(with: url).resume()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let now = Date()
        let dt = now.timeIntervalSince(lastDate)
        if dt >= 0.5 {
            let inst = Double(totalBytesWritten - lastBytes) / dt
            smoothSpeed = smoothSpeed == 0 ? inst : smoothSpeed * 0.7 + inst * 0.3
            lastDate = now
            lastBytes = totalBytesWritten
        }
        DispatchQueue.main.async {
            self.progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            self.bytesText = String(format: "%.0f / %.0f MB", Double(totalBytesWritten) / 1e6, Double(totalBytesExpectedToWrite) / 1e6)
            if self.smoothSpeed > 0 {
                self.speedText = String(format: "%.1f MB/s", self.smoothSpeed / 1e6)
            }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: location, to: dest)
        } catch {
            finishWith(error.localizedDescription)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finishWith(error.localizedDescription)
            return
        }
        DispatchQueue.main.async {
            self.status = L("正在注册到 Ollama…")
            self.progress = 1
        }
        register()
    }

    private func register() {
        guard let ollama = ["/usr/local/bin/ollama", "/opt/homebrew/bin/ollama"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            finishWith(L("没找到 ollama 命令，请先安装 Ollama。"))
            return
        }
        let modelfile = FileManager.default.temporaryDirectory.appendingPathComponent("island-modelfile")
        let template = #"""
        <｜begin▁of▁sentence｜>{{ range .Messages }}{{ if eq .Role "system" }}{{ .Content }}{{ else if eq .Role "user" }}<｜User｜>{{ .Content }}{{ else if eq .Role "assistant" }}<｜Assistant｜>{{ .Content }}<｜end▁of▁sentence｜>{{ end }}{{ end }}<｜Assistant｜>
        """#
        let body = "FROM \(dest.path)\nTEMPLATE \"\"\"\(template)\n\"\"\"\nPARAMETER temperature 0.6\nPARAMETER stop \"<｜end▁of▁sentence｜>\"\nPARAMETER stop \"<｜User｜>\"\n"
        try? body.write(to: modelfile, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ollama)
        p.arguments = ["create", HelpCenter.modelName, "-f", modelfile.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.terminationHandler = { proc in
            if proc.terminationStatus == 0 {
                DispatchQueue.main.async {
                    self.running = false
                    self.finished = true
                    self.status = L("模型已就绪")
                }
            } else {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let text = String(data: data, encoding: .utf8) ?? ""
                self.finishWith(text.isEmpty ? L("Ollama 注册失败") : String(text.prefix(180)))
            }
        }
        do { try p.run() } catch { finishWith(error.localizedDescription) }
    }

    private func finishWith(_ message: String) {
        DispatchQueue.main.async {
            self.running = false
            self.finished = false
            self.errorText = message
            self.status = message
        }
    }
}

// MARK: - 体检

struct HelpCheck: Identifiable {
    let id = UUID()
    var name: String
    var ok: Bool
    var detail: String
}

enum HelpDiagnostics {
    static func run() async -> [HelpCheck] {
        var out: [HelpCheck] = []

        let bundle = Bundle.main.bundlePath as NSString
        let required = ["Contents/Info.plist", "Contents/MacOS/DynamicIsland", "Contents/Resources/AppIcon.icns",
                        "Contents/Resources/SourceIndex.txt"]
        let missing = required.filter { !FileManager.default.fileExists(atPath: bundle.appendingPathComponent($0)) }
        let complete = missing.isEmpty
        out.append(.init(name: "App 完整性", ok: complete,
                         detail: complete ? "4 个必需文件都在" : "缺少 " + missing.joined(separator: "、")))

        let sign = await shell("/usr/bin/codesign", ["--verify", "--deep", "--strict", Bundle.main.bundlePath])
        out.append(.init(name: "代码签名", ok: sign.code == 0,
                         detail: sign.code == 0 ? "签名有效" : (sign.out.isEmpty ? "验证失败（可能被改动）" : sign.out)))

        let up = await LlamaService.ping(baseURL: URL(string: "http://127.0.0.1:11434")!)
        var modelOK = false
        if up.ok, let list = try? await LlamaService.models(baseURL: URL(string: "http://127.0.0.1:11434")!) {
            modelOK = list.contains(where: { $0 == HelpCenter.modelName })
        }
        out.append(.init(name: "本地模型", ok: up.ok && modelOK,
                         detail: !up.ok ? "Ollama 没在运行" : (modelOK ? "DeepSeek 1.5B 已就绪" : "模型未下载")))

        let crashes = crashCount()
        out.append(.init(name: "崩溃记录", ok: crashes == 0,
                         detail: crashes == 0 ? "最近 7 天没有崩溃" : "最近 7 天 \(crashes) 次崩溃报告"))

        let free = diskFreeGB()
        out.append(.init(name: "磁盘空间", ok: free > 2,
                         detail: String(format: "可用 %.1f GB", free)))

        let defaultsOK = UserDefaults.standard.object(forKey: "settings.section") != nil
        out.append(.init(name: "设置存储", ok: true,
                         detail: defaultsOK ? "偏好可读写" : "还没有保存过设置（首次使用）"))

        return out
    }

    private static func crashCount() -> Int {
        let dir = ("~/Library/Logs/DiagnosticReports" as NSString).expandingTildeInPath
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return 0 }
        let cutoff = Date().addingTimeInterval(-7 * 24 * 3600)
        return files.filter { name in
            guard name.contains("DynamicIsland") || name.contains("灵动岛") else { return false }
            let path = (dir as NSString).appendingPathComponent(name)
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let date = attrs[.modificationDate] as? Date else { return false }
            return date > cutoff
        }.count
    }

    private static func diskFreeGB() -> Double {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        if let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let bytes = v.volumeAvailableCapacityForImportantUsage {
            return Double(bytes) / 1_000_000_000
        }
        return 0
    }

    private static func shell(_ path: String, _ args: [String]) async -> (code: Int32, out: String) {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            p.terminationHandler = { proc in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                cont.resume(returning: (proc.terminationStatus, String(text.prefix(220))))
            }
            do { try p.run() } catch { cont.resume(returning: (-1, error.localizedDescription)) }
        }
    }
}

// MARK: - 设置页界面

/// 一个对话面板搞定两件事：问功能在哪就带你跳页，描述故障就体检 + 对照源码排查。
/// 视觉对齐岛内 AI 面板：用户气泡靠右染蓝，模型回答左侧无底、正文按 Markdown 渲染。
struct HelpPage: View {
    @ObservedObject private var center = HelpCenter.shared
    @ObservedObject private var pull = ModelPullService.shared
    @ObservedObject private var installer = ModelInstaller.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            modeBar
            chatCard
        }
        .task {
            if center.modelState == .unknown { await center.prepare() }
        }
        .onReceive(pull.$finished) { done in
            if done { Task { await center.prepare() } }
        }
        .onReceive(ModelInstaller.shared.$finished) { done in
            if done { Task { await center.prepare() } }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 顶栏：标题 + 模型状态

    private var header: some View {
        HStack(spacing: 8) {
            Text(L("排查与帮助"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.9))
            Spacer()
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 5, height: 5)
                Text(statusLine)
                    .font(.system(size: 10.5))
                    .foregroundColor(.white.opacity(0.45))
                    .monospacedDigit()
            }
            if center.modelState == .missing || center.modelState == .offline {
                Button {
                    if center.modelState == .offline {
                        Task { await center.prepare() }
                    } else {
                        center.downloadModel()
                    }
                } label: {
                    Text(center.modelState == .offline ? L("重连") : L("下载模型"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(Tokens.Control.onAccent)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: Tokens.R.field, style: .continuous)
                            .fill(Color.white.opacity(0.92)))
                }
                .buttonStyle(IslandPressStyle(scale: 0.97))
            }
            if center.modelState == .pulling {
                Text(installer.progress > 0 ? "\(Int(installer.progress * 100))%" : installer.status)
                    .font(.system(size: 10.5))
                    .foregroundColor(.white.opacity(0.5))
                    .monospacedDigit()
            }
        }
    }

    // MARK: 模式切换

    private var modeBar: some View {
        HStack(spacing: 6) {
            ForEach(HelpCenter.HelpMode.allCases, id: \.self) { m in
                modeChip(m.label, on: center.mode == m) {
                    guard !center.busy else { return }
                    center.mode = m
                }
            }
            Spacer()
        }
        .opacity(center.busy ? 0.55 : 1)
        .allowsHitTesting(!center.busy)
    }

    private func modeChip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: on ? .semibold : .medium))
                .foregroundColor(.white.opacity(on ? 0.92 : 0.45))
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(RoundedRectangle(cornerRadius: Tokens.R.field, style: .continuous)
                    .fill(on ? Tokens.Control.fillActive : Tokens.Control.fill))
                .overlay(RoundedRectangle(cornerRadius: Tokens.R.field, style: .continuous)
                    .strokeBorder(on ? Tokens.S.strokeStrong : Tokens.S.stroke, lineWidth: 0.7))
        }
        .buttonStyle(IslandPressStyle(scale: 0.97))
    }

    private var dotColor: Color {
        switch center.modelState {
        case .ready: return Color(red: 0.2, green: 0.78, blue: 0.45)
        case .checking, .pulling, .unknown: return Color(red: 0.95, green: 0.7, blue: 0.2)
        case .missing, .offline: return Color(red: 0.95, green: 0.35, blue: 0.35)
        }
    }

    private var statusLine: String {
        switch center.modelState {
        case .ready: return L("DeepSeek 1.5B · 已就绪")
        case .checking: return L("正在连接本机 Ollama…")
        case .pulling: return L("正在下载模型…")
        case .missing: return L("未安装模型（约 1.1 GB）")
        case .offline: return L("Ollama 没有运行")
        case .unknown: return L("尚未检查")
        }
    }

    // MARK: 对话

    private var chatCard: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        if center.messages.isEmpty { intro }
                        ForEach(center.messages) { b in
                            bubble(b)
                                .id(b.id)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
                .frame(maxHeight: .infinity)
                .onChange(of: center.messages.count) { _, _ in
                    if let last = center.messages.last {
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
                .onChange(of: center.messages.last?.text) { _, _ in
                    if let last = center.messages.last {
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
                .onChange(of: center.busy) { _, _ in
                    if let last = center.messages.last {
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
            Divider().overlay(Color.white.opacity(0.07))
            inputRow
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 468)
        .background(RoundedRectangle(cornerRadius: Tokens.R.card, style: .continuous).fill(Tokens.S.card))
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.R.card, style: .continuous)
                .strokeBorder(Tokens.S.stroke, lineWidth: 0.7)
        )
    }

    private var introCopy: (title: String, desc: String, examples: [String]) {
        switch center.mode {
        case .guide:
            return (L("想找哪个功能，直接问"),
                    L("告诉你它在哪一页、点哪个开关；需要时可以直接帮你跳过去。"),
                    [L("剪贴板历史在哪看？"), L("怎么设置开机自动启动？"), L("外观和圆角在哪调？")])
        case .diagnose:
            return (L("哪里不对劲，直接说"),
                    L("先说现象，再给修法：会先跑一遍体检，再对照当前源码找出最可能的原因，给出可以照着做的几步。"),
                    [L("展开面板后鼠标移动会卡一下"), L("岛收不起来，一直悬在顶上"), L("朗读没声音")])
        case .auto:
            return (L("找功能，或直接说故障"),
                    L("问功能在哪会带你跳页；描述崩溃、卡顿、没反应这类问题时，会先体检再对照源码给修法。"),
                    [L("剪贴板历史在哪看？"), L("点开设置就闪退"), L("展开面板后鼠标移动会卡一下")])
        }
    }

    private var placeholderText: String {
        switch center.mode {
        case .guide: return L("想找哪个功能？比如：剪贴板历史在哪开")
        case .diagnose: return L("说说哪里不对劲，比如：点开设置就闪退")
        case .auto: return L("找功能，或描述故障，比如：点开设置就闪退")
        }
    }

    private var intro: some View {
        let copy = introCopy
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.4))
                Text(copy.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white.opacity(0.75))
            }
            Text(copy.desc)
                .font(.system(size: 10.5))
                .foregroundColor(.white.opacity(0.42))
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(copy.examples, id: \.self) { q in
                    Button {
                        Task { send(q) }
                    } label: {
                        HStack(spacing: 5) {
                            Text(q)
                                .font(.system(size: 11.5))
                                .foregroundColor(.white.opacity(0.72))
                            Spacer()
                            Image(systemName: "arrow.turn.down.right")
                                .font(.system(size: 9))
                                .foregroundColor(.white.opacity(0.3))
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: Tokens.R.field, style: .continuous)
                            .fill(Tokens.Control.fill))
                        .overlay(RoundedRectangle(cornerRadius: Tokens.R.field, style: .continuous)
                            .strokeBorder(Tokens.S.stroke, lineWidth: 0.7))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(IslandPressStyle(scale: 0.98))
                }
            }
            .padding(.top, 2)
        }
    }

    private var inputRow: some View {
        HStack(spacing: 8) {
            TextField("", text: $center.draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .overlay(alignment: .leading) {
                    if center.draft.isEmpty {
                        Text(placeholderText)
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.25))
                            .padding(.leading, 12)
                            .allowsHitTesting(false)
                    }
                }
                .background(RoundedRectangle(cornerRadius: Tokens.R.field, style: .continuous)
                    .fill(Tokens.S.sunken))
                .overlay(RoundedRectangle(cornerRadius: Tokens.R.field, style: .continuous)
                    .strokeBorder(Tokens.S.stroke, lineWidth: 0.7))
                .onSubmit { submit() }

            if center.busy {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text(center.status.isEmpty ? L("正在想…") : center.status)
                        .font(.system(size: 10.5))
                        .foregroundColor(.white.opacity(0.45))
                        .lineLimit(1)
                }
            } else {
                Button(action: submit) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(center.draft.isEmpty ? Color.white.opacity(Tokens.A.faint) : Tokens.Control.onAccent)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(center.draft.isEmpty ? Tokens.Control.fill : Color.white))
                }
                .buttonStyle(IslandPressStyle(scale: 0.92))
                .disabled(center.draft.isEmpty)
                .accessibilityLabel(L("发送"))
            }
        }
        .padding(10)
    }

    private func submit() {
        let text = center.draft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        center.draft = ""
        Task { send(text) }
    }

    private func send(_ text: String) {
        Task { await HelpCenter.shared.send(text) }
    }

    // MARK: 气泡

    @ViewBuilder
    private func bubble(_ b: HelpCenter.Bubble) -> some View {
        if b.role == "user" {
            HStack {
                Spacer(minLength: 44)
                Text(b.text)
                    .font(.system(size: 11.5))
                    .foregroundColor(.white.opacity(0.92))
                    .lineSpacing(2)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: Tokens.R.card, style: .continuous)
                        .fill(Color.white.opacity(0.16)))
                    .overlay(RoundedRectangle(cornerRadius: Tokens.R.card, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if b.role == "note" {
            Text(b.text)
                .font(.system(size: 10.5))
                .foregroundColor(.white.opacity(0.45))
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if b.thinking {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text(center.status.isEmpty ? L("正在想…") : center.status)
                            .font(.system(size: 10.5))
                            .foregroundColor(.white.opacity(0.34))
                    }
                } else {
                    Text(markdown(b.text))
                        .font(.system(size: 11.5))
                        .foregroundColor(.white.opacity(0.80))
                        .lineSpacing(2.5)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }

                if let raw = b.openRaw, let sec = SettingsSection(rawValue: raw) {
                    Button {
                        center.openNow(raw)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.right.circle.fill").font(.system(size: 9))
                            Text(L("打开「") + sec.sidebarTitle + L("」"))
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundColor(.white.opacity(Tokens.A.secondary))
                    }
                    .buttonStyle(IslandPressStyle(scale: 0.98))
                }

                if b.showChecks && !center.checks.isEmpty {
                    checksCard
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 体检结果 + 修复动作，跟在排障回答后面
    private var checksCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("体检结果"))
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.white.opacity(0.45))
                .padding(.bottom, 1)
            ForEach(center.checks) { c in
                HStack(spacing: 6) {
                    Image(systemName: c.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 9.5))
                        .foregroundColor(c.ok ? Color(red: 0.2, green: 0.78, blue: 0.45) : Color(red: 0.95, green: 0.4, blue: 0.4))
                    Text(c.name)
                        .font(.system(size: 10.5))
                        .foregroundColor(.white.opacity(0.7))
                    Spacer(minLength: 8)
                    Text(c.detail)
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.4))
                        .lineLimit(1)
                }
            }
            HStack(spacing: 6) {
                smallAction(L("重启灵动岛")) { center.restartApp() }
                smallAction(L("打开崩溃日志")) { center.openLogFolder() }
                smallAction(L("复制报告")) { center.copyReport() }
                smallAction(L("导出诊断包")) { center.exportDiagnostics() }
            }
            .padding(.top, 3)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.05)))
    }

    private func smallAction(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundColor(.white.opacity(0.7))
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(Capsule().fill(Color.white.opacity(0.07)))
        }
        .buttonStyle(.plain)
    }

    /// 模型常输出 **加粗** / `代码`：渲染成真实样式
    private func markdown(_ raw: String) -> AttributedString {
        let opts = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        if let parsed = try? AttributedString(markdown: raw, options: opts) { return parsed }
        return AttributedString(raw)
    }
}
