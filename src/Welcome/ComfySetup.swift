import Foundation
import AppKit
import Combine

/// 向导里的「出图的本领」：检测本机 ComfyUI，没装就一键装（下载 → 解压 → 装依赖 → 起服务），
/// 装好之后把三套图像模型的真实文件列出来，走国内镜像（hf-mirror / ModelScope）下载。
@MainActor
final class ComfySetup: ObservableObject {
    static let shared = ComfySetup()

    enum Phase: Equatable {
        case checking
        case found(path: String, running: Bool)
        case missing
        case preparing
        case downloading
        case unpacking
        case deps
        case launching
        case done(path: String)
        case failed(String)
    }

    @Published var phase: Phase = .checking
    @Published var progress: Double = 0
    @Published var receivedText = ""
    @Published var etaText = ""
    @Published var speedText = ""

    /// 唯一的 ComfyUI 源码包：gh-proxy 加速，官方兜底
    static let mirrors: [(String, String)] = [
        ("国内加速", "https://gh-proxy.com/https://github.com/comfyanonymous/ComfyUI/archive/refs/heads/master.zip"),
        ("官方源", "https://github.com/comfyanonymous/ComfyUI/archive/refs/heads/master.zip")
    ]

    var installDir: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DynamicIsland/ComfyUI")
    }

    var modelsRoot: URL { installDir.appendingPathComponent("models") }

    private var downloader: ComfyFileDownload?
    private var server: Process?
    private var ticker: Timer?
    private var lastBytes: Int64 = 0
    private var lastDate = Date()
    private var smoothSpeed: Double = 0
    private var pollTries = 0

    // MARK: - 检测

    /// 自检用：--empty-setup 假装这台机器什么都没装，方便走一遍完整开箱
    static let simulatingEmpty = CommandLine.arguments.contains("--empty-setup")

    func check() {
        if Self.simulatingEmpty {
            phase = .missing
            ImageModelStore.shared.refresh(comfy: installDir)
            return
        }
        phase = .checking
        Task { @MainActor in
            let candidates = Self.candidates()
            let hit = candidates.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("main.py").path) }
            let running = await Self.serverAlive()
            if let hit {
                phase = .found(path: hit.path, running: running)
                if running { ImageModelStore.shared.refresh(comfy: hit) }
            } else if running {
                // 别的地方起着的服务（比如用户自己 brew 装的）
                phase = .found(path: installDir.path, running: true)
                ImageModelStore.shared.refresh(comfy: installDir)
            } else {
                phase = .missing
            }
        }
    }

    /// 找现成的 ComfyUI：先找自己装的，再翻外置盘和家目录
    static func candidates() -> [URL] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var out: [URL] = []
        out.append(home.appendingPathComponent("Library/Application Support/DynamicIsland/ComfyUI"))
        if let vols = try? fm.contentsOfDirectory(atPath: "/Volumes") {
            for v in vols.sorted() where !v.hasPrefix(".") {
                out.append(URL(fileURLWithPath: "/Volumes/\(v)/AI/ComfyUI"))
                out.append(URL(fileURLWithPath: "/Volumes/\(v)/ComfyUI"))
            }
        }
        out.append(home.appendingPathComponent("ComfyUI"))
        out.append(home.appendingPathComponent("Documents/ComfyUI"))
        return out
    }

    static func serverAlive(timeout: TimeInterval = 1.2) async -> Bool {
        guard let url = URL(string: (UserDefaults.standard.string(forKey: "imggen.endpoint") ?? "http://127.0.0.1:8188") + "/system_stats") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            return (resp as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    // MARK: - 安装

    var isBusy: Bool {
        switch phase {
        case .preparing, .downloading, .unpacking, .deps, .launching: return true
        default: return false
        }
    }

    var canUseComfy: Bool {
        if Self.simulatingEmpty { return true }   // 空环境演示：照样把模型清单摆出来
        if case .found(_, let running) = phase { return running }
        if case .done = phase { return true }
        return false
    }

    func install(mirrorIndex: Int = 0) {
        if isBusy { return }
        let urlString = Self.mirrors[min(mirrorIndex, Self.mirrors.count - 1)].1
        guard let url = URL(string: urlString) else { phase = .failed("下载地址无效"); return }

        phase = .preparing
        progress = 0
        receivedText = ""
        speedText = ""
        etaText = L("正在准备…")
        lastBytes = 0
        lastDate = Date()
        smoothSpeed = 0

        let dl = ComfyFileDownload(
            progress: { [weak self] got, total in
                Task { @MainActor in self?.update(got: got, total: total) }
            },
            finish: { [weak self] result in
                Task { @MainActor in self?.downloaded(result, mirrorIndex: mirrorIndex) }
            })
        downloader = dl
        phase = .downloading
        dl.start(url, to: FileManager.default.temporaryDirectory.appendingPathComponent("ComfyUI-\(UUID().uuidString).zip"))
    }

    /// 已经装了但服务没起：直接用它的 venv 拉起来
    func startExisting() {
        guard case .found(let path, let running) = phase, !running else { return }
        let dir = URL(fileURLWithPath: path)
        launch(dir: dir, python: Self.python(in: dir), pip: false)
    }

    private func update(got: Int64, total: Int64) {
        guard case .downloading = phase else { return }
        if total > 0 { progress = min(0.999, Double(got) / Double(total)) }
        receivedText = Self.sizeText(got) + (total > 0 ? " / " + Self.sizeText(total) : "")
        let now = Date()
        let dt = now.timeIntervalSince(lastDate)
        if dt > 0.4 {
            let inst = Double(got - lastBytes) / dt
            smoothSpeed = smoothSpeed == 0 ? inst : smoothSpeed * 0.7 + inst * 0.3
            lastBytes = got
            lastDate = now
            speedText = Self.sizeText(Int64(max(0, smoothSpeed))) + "/s"
            if total > 0, smoothSpeed > 30000 {
                etaText = L("剩余约") + " " + Self.durationText(Double(total - got) / smoothSpeed)
            } else {
                etaText = L("正在计算剩余时间…")
            }
        }
    }

    private func downloaded(_ result: Result<URL, Error>, mirrorIndex: Int) {
        switch result {
        case .success(let zip):
            progress = 1
            etaText = L("下载完成")
            unzip(zip)
        case .failure(let err):
            // 国内加速挂了就换官方源再试一次
            if mirrorIndex + 1 < Self.mirrors.count {
                phase = .missing
                install(mirrorIndex: mirrorIndex + 1)
            } else {
                phase = .failed(err.localizedDescription)
            }
        }
    }

    private func unzip(_ zip: URL) {
        phase = .unpacking
        progress = 0.55
        etaText = L("展开安装包")
        let dir = installDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // ditto 保留权限与符号链接，比 unzip 稳
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", zip.path, dir.path]
        p.terminationHandler = { [weak self] proc in
            try? FileManager.default.removeItem(at: zip)
            Task { @MainActor in
                guard let self else { return }
                if proc.terminationStatus != 0 {
                    self.phase = .failed("解压失败（ditto \(proc.terminationStatus)）")
                    return
                }
                self.flattenIfNeeded()
                self.installDeps()
            }
        }
        do { try p.run() } catch { phase = .failed("解压失败：" + error.localizedDescription) }
    }

    /// GitHub 的 zip 解出来是 ComfyUI-master/，把里头的东西提到根上
    private func flattenIfNeeded() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: installDir.appendingPathComponent("main.py").path) else { return }
        guard let items = try? fm.contentsOfDirectory(at: installDir, includingPropertiesForKeys: nil),
              let inner = items.first(where: { $0.hasDirectoryPath }),
              fm.fileExists(atPath: inner.appendingPathComponent("main.py").path) else { return }
        for item in (try? fm.contentsOfDirectory(at: inner, includingPropertiesForKeys: nil)) ?? [] {
            let dst = installDir.appendingPathComponent(item.lastPathComponent)
            try? fm.removeItem(at: dst)
            try? fm.moveItem(at: item, to: dst)
        }
        try? fm.removeItem(at: inner)
    }

    static func python(in dir: URL) -> URL {
        let venv = dir.appendingPathComponent("venv/bin/python")
        if FileManager.default.isExecutableFile(atPath: venv.path) { return venv }
        for p in ["/usr/local/bin/python3", "/opt/homebrew/bin/python3", "/usr/bin/python3"] {
            if FileManager.default.isExecutableFile(atPath: p) { return URL(fileURLWithPath: p) }
        }
        return URL(fileURLWithPath: "/usr/bin/python3")
    }

    private func installDeps() {
        phase = .deps
        progress = 0.62
        etaText = L("装依赖，约 5–10 分钟")
        speedText = ""

        let dir = installDir
        let venv = dir.appendingPathComponent("venv")
        let base = Self.python(in: dir)
        let mirror = "-i"
        let mirrorURL = "https://pypi.tuna.tsinghua.edu.cn/simple"

        // 1) 建 venv；2) 升 pip；3) 装 torch；4) 装 requirements
        let steps: [[String]] = [
            [base.path, "-m", "venv", venv.path],
            ["__VENV__", "-m", "pip", "install", "-U", "pip", mirror, mirrorURL],
            ["__VENV__", "-m", "pip", "install", "torch", "torchvision", "torchaudio", mirror, mirrorURL],
            ["__VENV__", "-m", "pip", "install", "-r", dir.appendingPathComponent("requirements.txt").path, mirror, mirrorURL]
        ]

        run(step: 0, steps: steps, venv: venv) { [weak self] ok in
            guard let self else { return }
            if !ok {
                self.phase = .failed("装依赖失败，日志在 /tmp/island-comfy-deps.log")
                return
            }
            self.launch(dir: dir, python: venv.appendingPathComponent("bin/python"), pip: false)
        }
    }

    private func run(step: Int, steps: [[String]], venv: URL, done: @escaping (Bool) -> Void) {
        guard step < steps.count else { done(true); return }
        var args = steps[step]
        if args.first == "__VENV__" {
            args[0] = venv.appendingPathComponent("bin/python").path
        }
        progress = 0.62 + 0.03 * Double(step)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: args[0])
        p.arguments = Array(args.dropFirst())
        p.currentDirectoryURL = installDir
        p.standardOutput = Self.logHandle
        p.standardError = Self.logHandle
        // pip 会认这些镜像以外的默认源，禁掉交互
        var env = ProcessInfo.processInfo.environment
        env["PIP_DISABLE_PIP_VERSION_CHECK"] = "1"
        env["PYTHONUNBUFFERED"] = "1"
        p.environment = env
        p.terminationHandler = { proc in
            let ok = proc.terminationStatus == 0
            Task { @MainActor in
                if ok { self.run(step: step + 1, steps: steps, venv: venv, done: done) }
                else { done(false) }
            }
        }
        do { try p.run() } catch { done(false) }
    }

    private static let logHandle: FileHandle? = {
        let path = "/tmp/island-comfy-deps.log"
        FileManager.default.createFile(atPath: path, contents: nil)
        return FileHandle(forWritingAtPath: path)
    }()

    private func launch(dir: URL, python: URL, pip: Bool) {
        phase = .launching
        progress = 0.94
        etaText = L("正在启动服务")
        pollTries = 0

        let p = Process()
        p.executableURL = python
        p.arguments = ["main.py", "--port", "8188", "--listen", "127.0.0.1"]
        p.currentDirectoryURL = dir
        p.standardOutput = Self.logHandle
        p.standardError = Self.logHandle
        do { try p.run() } catch {
            phase = .failed("起不来：" + error.localizedDescription)
            return
        }
        server = p
        poll()
    }

    private func poll() {
        pollTries += 1
        Task { @MainActor in
            let up = await Self.serverAlive()
            if up {
                progress = 1
                phase = .done(path: installDir.path)
                etaText = L("已就绪")
                ImageModelStore.shared.refresh(comfy: installDir)
            } else if pollTries < 40 {
                etaText = L("正在启动服务") + "…"
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                poll()
            } else {
                phase = .failed("服务没起来，日志在 /tmp/island-comfy-deps.log")
            }
        }
    }

    // MARK: - 文案小工具（复用 Ollama 安装器那套）

    static func sizeText(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f.string(fromByteCount: bytes)
    }

    static func durationText(_ seconds: Double) -> String {
        let s = Int(max(0, seconds.rounded()))
        if s >= 60 { return "\(s / 60) " + L("分") + " \(s % 60) " + L("秒") }
        return "\(s) " + L("秒")
    }
}

// MARK: - 带进度的下载器（写 .part，下完再改名）

final class ComfyFileDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let progress: (Int64, Int64) -> Void
    private let finish: (Result<URL, Error>) -> Void
    private var session: URLSession?
    private var handle: FileHandle?
    private var part: URL?
    private var finalURL: URL?
    private var moved = false

    init(progress: @escaping (Int64, Int64) -> Void, finish: @escaping (Result<URL, Error>) -> Void) {
        self.progress = progress
        self.finish = finish
    }

    func start(_ url: URL, to dst: URL) {
        try? FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        let part = dst.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: part)
        guard FileManager.default.createFile(atPath: part.path, contents: nil),
              let h = try? FileHandle(forWritingTo: part) else {
            finish(.failure(NSError(domain: "comfy", code: 1, userInfo: [NSLocalizedDescriptionKey: L("下载目录不可写")])))
            return
        }
        self.part = part
        self.finalURL = dst
        self.handle = h

        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 60 * 60 * 8
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        session = s
        s.dataTask(with: req).resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        try? handle?.write(contentsOf: data)
        let got = (try? handle?.offset()) ?? 0
        progress(Int64(got), dataTask.countOfBytesExpectedToReceive)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !moved else { return }
        moved = true
        try? handle?.close()
        if let error {
            finish(.failure(error))
            return
        }
        if let code = (task.response as? HTTPURLResponse)?.statusCode, code >= 400 {
            finish(.failure(NSError(domain: "comfy", code: code,
                                    userInfo: [NSLocalizedDescriptionKey: "HTTP \(code)"])))
            return
        }
        guard let part, let finalURL else {
            finish(.failure(NSError(domain: "comfy", code: 2, userInfo: [NSLocalizedDescriptionKey: "下载中断"])))
            return
        }
        try? FileManager.default.removeItem(at: finalURL)
        do {
            try FileManager.default.moveItem(at: part, to: finalURL)
            finish(.success(finalURL))
        } catch {
            finish(.failure(error))
        }
    }
}
