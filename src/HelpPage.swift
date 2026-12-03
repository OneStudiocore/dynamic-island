import SwiftUI
import AppKit
import Combine

// MARK: - 本地排障模型（DeepSeek 1.5B，走本机 Ollama）

@MainActor
final class HelpCenter: ObservableObject {
    static let shared = HelpCenter()

    enum Mode { case guide, troubleshoot }
    enum ModelState { case unknown, checking, ready, missing, offline, pulling }

    struct Bubble: Identifiable {
        let id = UUID()
        var role: String          // "user" / "assistant" / "note"
        var text: String
        var openRaw: String?      // 这一条回复对应的设置页
        var actions: Bool = false // 排障建议的操作行
    }

    static let modelName = "deepseek-r1:1.5b"

    @Published var mode: Mode = .guide
    @Published var messages: [Bubble] = []
    @Published var busy = false
    @Published var status = ""
    @Published var modelState: ModelState = .unknown
    @Published var checks: [HelpCheck] = []
    @Published var reportText = ""
    @Published var symptom = ""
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

    // MARK: 功能导航

    private var sectionTitles: [String: String] {
        var out: [String: String] = [:]
        for s in SettingsSection.allCases { out[s.rawValue] = s.title }
        return out
    }

    func send(_ text: String) async {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy else { return }
        messages.append(Bubble(role: "user", text: q))
        busy = true
        status = L("DeepSeek 1.5B 正在想…")
        defer { busy = false; status = "" }

        guard modelState == .ready else {
            messages.append(Bubble(role: "note", text: modelState == .offline
                ? L("连不上本机 Ollama，先打开 Ollama 再试。")
                : L("还差 DeepSeek 1.5B 模型，点上面的「下载模型」。")))
            return
        }

        let system = """
        你是「灵动岛」macOS App 的设置导航助手，只回答这个 App 的功能位置。
        设置页一览：
        \(HelpIntent.mapText(sectionTitles))
        规则：
        1. 回答不超过三句，直接说在哪一页、点哪个开关。
        2. 如果问题对应某个设置页，在最后单独一行输出指令 [OPEN:raw]，raw 用上面括号前的英文；只输出一个。
        3. 不要编造不存在的功能；不确定就说到「精细调节」页找。
        """
        var history: [ChatMessage] = [ChatMessage("system", system)]
        for b in messages.suffix(6) where b.role != "note" {
            history.append(ChatMessage(b.role == "user" ? "user" : "assistant", b.text))
        }

        do {
            let raw = try await LlamaService.complete(baseURL: endpoint, model: Self.modelName,
                                                      messages: history, numCtx: 4096,
                                                      temperature: 0.3, maxTokens: 700, timeout: 120)
            let answer = HelpIntent.stripDirective(HelpIntent.finalAnswer(raw))
            let directive = HelpIntent.parseDirective(raw)
                ?? (q.contains("哪") || q.contains("怎么") ? HelpIntent.localMatch(q) : nil)
            messages.append(Bubble(role: "assistant", text: answer.isEmpty ? L("我在，但这次没想出答案。再说细一点？") : answer,
                                   openRaw: directive))
            if let directive { scheduleOpen(directive) }
        } catch {
            messages.append(Bubble(role: "note", text: L("模型没有响应：") + error.localizedDescription))
        }
    }

    private func scheduleOpen(_ raw: String) {
        guard let sec = SettingsSection(rawValue: raw) else { return }
        lastOpenedTitle = sec.title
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

    // MARK: 故障排查

    func runChecks() async {
        guard !busy else { return }
        busy = true
        status = L("正在体检…")
        defer { busy = false; status = "" }
        let results = await HelpDiagnostics.run()
        checks = results
        reportText = results.map { "\($0.ok ? "OK" : "FAIL") · \($0.name)：\($0.detail)" }
            .joined(separator: "\n")
    }

    func analyze() async {
        let text = symptom.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            messages.append(Bubble(role: "note", text: L("先描述一下故障，或粘贴报错文字。")))
            return
        }
        guard !busy else { return }
        messages.append(Bubble(role: "user", text: text))
        busy = true
        defer { busy = false }

        guard modelState == .ready else {
            messages.append(Bubble(role: "note", text: L("排障需要 DeepSeek 1.5B，先在上面装好模型。")))
            return
        }
        if checks.isEmpty { await runChecks() }

        let source = loadSourceIndex()
        let excerpt = source.isEmpty ? "" : SourceDigest.retrieve(index: source, query: text + "\n" + reportText)
        let system = """
        你是「灵动岛」macOS App 的排障助手。根据用户描述、体检结果和源码片段，找出最可能的原因，给出 2~4 步可执行的处理办法；如果问题在代码里，给出最小修改点（文件名 + 函数）。不确定就说不确定，不要编造文件和命令。
        """
        var prompt = """
        应用版本：\(UpdateChecker.currentVersion)
        故障描述：\(text)
        体检结果：
        \(reportText.isEmpty ? "（还没跑体检）" : reportText)
        """
        if !excerpt.isEmpty {
            prompt += "\n\n相关源码片段（来自当前构建）：\n\(excerpt)"
        }
        messages.append(Bubble(role: "assistant", text: L("正在分析…"), actions: false))
        let index = messages.count - 1
        status = L("对照源码排查中…")

        do {
            var acc = ""
            try await LlamaService.chat(baseURL: endpoint, model: Self.modelName,
                                        messages: [ChatMessage("system", system), ChatMessage("user", prompt)],
                                        numCtx: 8192, temperature: 0.35,
                                        onDelta: { delta in
                acc += delta
                if index < self.messages.count {
                    self.messages[index].text = HelpIntent.finalAnswer(acc)
                }
            })
            if index < messages.count, acc.isEmpty {
                messages[index].text = L("模型这次没有给出内容，试试把报错贴得更具体些。")
            } else if index < messages.count {
                messages[index].actions = true
            }
        } catch {
            if index < messages.count {
                messages[index].text = L("分析失败：") + error.localizedDescription
            }
        }
        status = ""
    }

    private func loadSourceIndex() -> String {
        if let url = Bundle.main.url(forResource: "SourceIndex", withExtension: "txt"),
           let s = try? String(contentsOf: url, encoding: .utf8) {
            return s
        }
        return ""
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
        <｜begin▁of▁sentence｜>{{ range .Messages }}{{ if eq .Role "system" }}{{ .Content }}{{ else if eq .Role "user" }}<｜User｜>{{ .Content }}{{ else if eq .Role "assistant" }}<｜Assistant｜>{{ .Content }}<｜end▁of▁sentence｜>{{ end }}{{ end }}<｜Assistant｜><think>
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

struct HelpPage: View {
    @ObservedObject private var center = HelpCenter.shared
    @ObservedObject private var pull = ModelPullService.shared
    @ObservedObject private var installer = ModelInstaller.shared

    private let blue = Color(red: 0.04, green: 0.52, blue: 1.0)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(L("排查与帮助"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white.opacity(0.9))
                Spacer()
                modeChip(L("功能导航"), on: center.mode == .guide) { switchMode(.guide) }
                modeChip(L("故障排查"), on: center.mode == .troubleshoot) { switchMode(.troubleshoot) }
            }

            modelStatusCard

            if center.mode == .guide {
                guideBody
            } else {
                troubleshootBody
            }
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
    }

    private func switchMode(_ m: HelpCenter.Mode) {
        center.mode = m
    }

    private func modeChip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: on ? .semibold : .medium))
                .foregroundColor(.white.opacity(on ? 0.92 : 0.45))
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(Capsule().fill(Color.white.opacity(on ? 0.12 : 0.04)))
        }
        .buttonStyle(.plain)
    }

    // MARK: 模型状态

    @ViewBuilder
    private var modelStatusCard: some View {
        HStack(spacing: 9) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
            VStack(alignment: .leading, spacing: 1) {
                Text(L("DeepSeek 1.5B · 本机运行"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.78))
                Text(modelDetail)
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.4))
            }
            Spacer()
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
                        .foregroundColor(.white.opacity(0.9))
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(Capsule().fill(blue.opacity(0.85)))
                }
                .buttonStyle(.plain)
            }
            if center.modelState == .pulling {
                Text(installer.progress > 0 ? "\(Int(installer.progress * 100))%" : installer.status)
                    .font(.system(size: 10.5))
                    .foregroundColor(.white.opacity(0.5))
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.035)))
    }

    private var dotColor: Color {
        switch center.modelState {
        case .ready: return Color(red: 0.2, green: 0.78, blue: 0.45)
        case .checking, .pulling, .unknown: return Color(red: 0.95, green: 0.7, blue: 0.2)
        case .missing, .offline: return Color(red: 0.95, green: 0.35, blue: 0.35)
        }
    }

    private var modelDetail: String {
        switch center.modelState {
        case .ready: return L("已就绪，可离线问答")
        case .checking: return L("正在连接本机 Ollama…")
        case .pulling: return installer.status.isEmpty ? L("正在下载模型…") : installer.status + " · " + installer.bytesText
        case .missing: return L("未安装，需下载约 1.1 GB 模型")
        case .offline: return L("Ollama 没有运行，点重连会自动拉起")
        case .unknown: return L("尚未检查")
        }
    }

    // MARK: 功能导航

    private var guideBody: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 8) {
                        if center.messages.isEmpty {
                            suggestions
                        }
                        ForEach(center.messages) { b in
                            bubble(b)
                                .id(b.id)
                        }
                        if center.busy {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini)
                                Text(center.status)
                                    .font(.system(size: 10.5))
                                    .foregroundColor(.white.opacity(0.5))
                            }
                            .padding(.leading, 2)
                        }
                    }
                    .padding(12)
                }
                .frame(maxHeight: .infinity)
                .onChange(of: center.messages.count) { _, _ in
                    if let last = center.messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            Divider().overlay(Color.white.opacity(0.07))
            inputRow
        }
        .frame(height: 400)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.035)))
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(L("问我在哪，我会直接把你送到那一页"))
                .font(.system(size: 10.5))
                .foregroundColor(.white.opacity(0.45))
            ForEach([L("桌宠大小在哪调？"), L("怎么关掉自动更新？"), L("剪贴板历史在哪里？")], id: \.self) { q in
                Button {
                    Task { await center.send(q) }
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
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.05)))
        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.bottom, 4)
    }

    private var inputRow: some View {
        HStack(spacing: 8) {
            TextField(L("比如：透明度在哪里改？"), text: $center.draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.9))
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8).fill(Tokens.S.sunken))
                .onSubmit { submit() }
            Button(action: submit) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 18))
                    .foregroundColor(center.draft.isEmpty || center.busy ? .white.opacity(0.25) : blue)
            }
            .buttonStyle(.plain)
            .disabled(center.draft.isEmpty || center.busy)
        }
        .padding(10)
    }

    private func submit() {
        let text = center.draft
        center.draft = ""
        Task { await center.send(text) }
    }

    private func bubble(_ b: HelpCenter.Bubble) -> some View {
        HStack(alignment: .top, spacing: 0) {
            if b.role == "user" { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 5) {
                Text(b.text)
                    .font(.system(size: 11.5))
                    .foregroundColor(.white.opacity(b.role == "note" ? 0.5 : 0.86))
                    .lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true)
                if let raw = b.openRaw, let sec = SettingsSection(rawValue: raw) {
                    Button {
                        center.openNow(raw)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.right.circle.fill").font(.system(size: 9))
                            Text(L("打开「") + sec.title + L("」"))
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundColor(blue)
                    }
                    .buttonStyle(.plain)
                }
                if b.actions && b.role == "assistant" {
                    HStack(spacing: 6) {
                        smallAction(L("重启灵动岛")) { center.restartApp() }
                        smallAction(L("打开崩溃日志")) { center.openLogFolder() }
                        smallAction(L("复制报告")) { center.copyReport() }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9)
                .fill(b.role == "user" ? blue.opacity(0.16) : Color.white.opacity(0.05)))
            if b.role != "user" { Spacer(minLength: 30) }
        }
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

    // MARK: 故障排查

    private var troubleshootBody: some View {
        VStack(spacing: 10) {
            VStack(spacing: 0) {
                HStack {
                    Text(L("一键体检"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.8))
                    Spacer()
                    Button {
                        Task { await center.runChecks() }
                    } label: {
                        Text(center.busy ? L("检查中…") : (center.checks.isEmpty ? L("开始体检") : L("再查一次")))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(.white.opacity(0.9))
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .background(Capsule().fill(blue.opacity(0.8)))
                    }
                    .buttonStyle(.plain)
                    .disabled(center.busy)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)

                if center.checks.isEmpty {
                    Text(L("查签名、文件完整性、本地模型、崩溃记录和磁盘空间。"))
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.4))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 11)
                } else {
                    ForEach(center.checks) { c in
                        HStack(spacing: 7) {
                            Image(systemName: c.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 10))
                                .foregroundColor(c.ok ? Color(red: 0.2, green: 0.78, blue: 0.45) : Color(red: 0.95, green: 0.4, blue: 0.4))
                            Text(c.name)
                                .font(.system(size: 11))
                                .foregroundColor(.white.opacity(0.72))
                            Spacer()
                            Text(c.detail)
                                .font(.system(size: 10))
                                .foregroundColor(.white.opacity(0.42))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 25)
                    }
                    .padding(.bottom, 6)
                }
            }
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.035)))

            VStack(alignment: .leading, spacing: 7) {
                Text(L("描述故障或粘贴报错"))
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.4))
                TextEditor(text: $center.symptom)
                    .font(.system(size: 11.5))
                    .scrollContentBackground(.hidden)
                    .foregroundColor(.white.opacity(0.85))
                    .padding(6)
                    .frame(height: 64)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Tokens.S.sunken))

                HStack(spacing: 7) {
                    Button {
                        Task { await center.analyze() }
                    } label: {
                        Text(center.busy ? L("正在排查…") : L("让 DeepSeek 对照源码排查"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .background(Capsule().fill(blue))
                    }
                    .buttonStyle(.plain)
                    .disabled(center.busy)
                    smallAction(L("崩溃日志")) { center.openLogFolder() }
                    smallAction(L("重启")) { center.restartApp() }
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.035)))

            if !center.messages.isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(center.messages) { b in bubble(b) }
                    }
                    .padding(12)
                }
                .frame(maxHeight: 200)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.035)))
            }
        }
    }
}
