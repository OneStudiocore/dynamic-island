import Foundation
import AVFoundation

/// Kokoro-82M 内置朗读。
///
/// 模型和声线放在 `~/Library/Application Support/DynamicIsland/Kokoro`，
/// 用一份自带的 Python 虚拟环境跑 onnxruntime；App 通过常驻子进程的
/// 一行一 JSON 协议说话，合成出来的 wav 用 AVAudioPlayer 播。
/// 没装好 / 装失败时，SpeechService 会自动退回系统嗓音，不会哑掉。
@MainActor
final class KokoroService: NSObject, ObservableObject {

    static let shared = KokoroService()

    enum Phase: String {
        case unknown, installing, downloading, warming, ready, failed
    }

    @Published private(set) var phase: Phase = .unknown
    @Published private(set) var progress: Double = 0
    @Published private(set) var status: String = ""
    @Published private(set) var detail: String = ""
    @Published private(set) var playing = false
    @Published private(set) var lastSeconds: Double = 0

    /// 开箱即用：默认走 Kokoro，装不上再退回系统嗓音
    @Published var enabled: Bool = {
        if UserDefaults.standard.object(forKey: "kokoro.enabled") == nil { return true }
        return UserDefaults.standard.bool(forKey: "kokoro.enabled")
    }() {
        didSet { UserDefaults.standard.set(enabled, forKey: "kokoro.enabled") }
    }

    @Published var voice: String = UserDefaults.standard.string(forKey: "kokoro.voice") ?? "zf_xiaobei" {
        didSet { UserDefaults.standard.set(voice, forKey: "kokoro.voice") }
    }

    /// 语速，1.0 是模型的自然语速
    @Published var speed: Double = {
        let v = UserDefaults.standard.double(forKey: "kokoro.speed")
        return v > 0.3 ? v : 1.0
    }() {
        didSet { UserDefaults.standard.set(speed, forKey: "kokoro.speed") }
    }

    /// 内置的中文声线（Kokoro v1.0 自带的 zh voices）
    static let voices: [(id: String, name: String)] = [
        ("zf_xiaobei", "晓贝 · 女声"),
        ("zf_xiaoni", "晓妮 · 女声"),
        ("zf_xiaoxiao", "晓晓 · 女声"),
        ("zf_xiaoyi", "晓伊 · 女声"),
        ("zm_yunjian", "云健 · 男声"),
        ("zm_yunxi", "云希 · 男声"),
        ("zm_yunxia", "云夏 · 男声"),
        ("zm_yunyang", "云扬 · 男声")
    ]

    var isReady: Bool { phase == .ready }

    var isBusy: Bool {
        switch phase {
        case .installing, .downloading, .warming: return true
        default: return false
        }
    }

    // MARK: 路径

    private var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("DynamicIsland/Kokoro", isDirectory: true)
    }

    private var modelURL: URL { root.appendingPathComponent("kokoro-v1.0.onnx") }
    private var voicesURL: URL { root.appendingPathComponent("voices-v1.0.bin") }
    private var pythonURL: URL { root.appendingPathComponent("venv/bin/python") }
    private var workerURL: URL { root.appendingPathComponent("tts_worker.py") }

    private var worker: Process?
    private var workerIn: FileHandle?
    private var workerOut: FileHandle?
    private var buffer = Data()
    private var waiters: [(URL?, String?) -> Void] = []
    private var player: AVAudioPlayer?

    // MARK: 生命周期

    /// 打开设置页时调一次：文件齐了就直接热起来，缺什么补什么
    func prepareIfNeeded() {
        guard phase == .unknown || phase == .failed else { return }
        guard enabled else { return }
        if FileManager.default.fileExists(atPath: modelURL.path),
           FileManager.default.fileExists(atPath: voicesURL.path),
           FileManager.default.fileExists(atPath: pythonURL.path) {
            installWorker()          // 已经装过，直接拉起来
        } else {
            status = "还没内置 Kokoro，点右边安装"
        }
    }

    /// 一键内置：建虚拟环境 → 装依赖 → 拉模型 → 起 worker
    func install() {
        guard !isBusy else { return }
        phase = .installing
        progress = 0
        detail = ""
        status = "正在准备运行环境…"

        Task {
            do {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try syncWorkerScript()
                if !FileManager.default.fileExists(atPath: pythonURL.path) {
                    try await makeVenv()
                }
                if !FileManager.default.fileExists(atPath: modelURL.path) {
                    phase = .downloading
                    status = "正在下载 Kokoro-82M（约 310 MB）…"
                    try await download(Self.modelRemote, to: modelURL, label: 0.0...0.9)
                }
                if !FileManager.default.fileExists(atPath: voicesURL.path) {
                    phase = .downloading
                    status = "正在下载声线包（约 27 MB）…"
                    try await download(Self.voicesRemote, to: voicesURL, label: 0.9...1.0)
                }
                installWorker()
            } catch {
                phase = .failed
                status = "内置失败"
                detail = Self.short(error.localizedDescription)
            }
        }
    }

    private static let modelRemote = URL(string: "https://hf-mirror.com/fastrtc/kokoro-onnx/resolve/main/kokoro-v1.0.onnx")!
    private static let voicesRemote = URL(string: "https://hf-mirror.com/fastrtc/kokoro-onnx/resolve/main/voices-v1.0.bin")!

    private func syncWorkerScript() throws {
        // 优先用 App 包里的脚本，打包缺失时退回仓库里那份
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("tts_worker.py")
        if let bundled, FileManager.default.fileExists(atPath: bundled.path) {
            if !FileManager.default.fileExists(atPath: workerURL.path) {
                try FileManager.default.copyItem(at: bundled, to: workerURL)
            }
        }
    }

    private func systemPython() -> String? {
        let candidates = ["/usr/local/bin/python3", "/opt/homebrew/bin/python3", "/usr/bin/python3"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func makeVenv() async throws {
        guard let py = systemPython() else { throw NSError(domain: "kokoro", code: 1, userInfo: [NSLocalizedDescriptionKey: "这台 Mac 没找到 python3"]) }
        status = "正在建运行环境…"
        try await run(py, ["-m", "venv", root.appendingPathComponent("venv").path])
        status = "正在装依赖（onnxruntime / soundfile / misaki）…"
        try await run(pythonURL.path, [
            "-m", "pip", "install", "-q",
            "-i", "https://pypi.tuna.tsinghua.edu.cn/simple",
            "kokoro-onnx", "soundfile", "misaki[zh]"
        ])
    }

    private func run(_ launch: String, _ args: [String]) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: launch)
            p.arguments = args
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            p.terminationHandler = { proc in
                if proc.terminationStatus == 0 {
                    cont.resume()
                } else {
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    let tail = String(data: data, encoding: .utf8)?.split(separator: "\n").suffix(2).joined(separator: " ") ?? ""
                    cont.resume(throwing: NSError(domain: "kokoro", code: Int(proc.terminationStatus),
                                                  userInfo: [NSLocalizedDescriptionKey: tail]))
                }
            }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
    }

    // MARK: 下载（带进度）

    private func download(_ url: URL, to dest: URL, label: ClosedRange<Double>) async throws {
        let tmp = try await Downloader.shared.fetch(url) { [weak self] ratio in
            Task { @MainActor in
                guard let self else { return }
                self.progress = label.lowerBound + (label.upperBound - label.lowerBound) * ratio
            }
        }
        if FileManager.default.fileExists(atPath: dest.path) {
            try? FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.moveItem(at: tmp, to: dest)
    }

    // MARK: worker

    private func installWorker() {
        phase = .warming
        status = "正在加载 Kokoro…"
        let p = Process()
        p.executableURL = pythonURL
        p.arguments = [workerURL.path]
        p.currentDirectoryURL = root
        let input = Pipe()
        let output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            Task { @MainActor in self?.consume(chunk) }
        }
        p.terminationHandler = { [weak self] proc in
            Task { @MainActor in
                guard let self, self.worker === p else { return }
                self.worker = nil
                if self.phase != .failed {
                    self.phase = .failed
                    self.status = "Kokoro 进程退出了"
                    self.detail = "退出码 \(proc.terminationStatus)"
                }
            }
        }
        do {
            try p.run()
            worker = p
            workerIn = input.fileHandleForWriting
            workerOut = output.fileHandleForReading
            // 模型加载要几秒，超时才算失败
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                guard let self else { return }
                if self.phase == .warming {
                    self.phase = .failed
                    self.status = "Kokoro 加载超时"
                    self.detail = "模型没能在 45 秒内就绪"
                }
            }
        } catch {
            phase = .failed
            status = "Kokoro 启动失败"
            detail = Self.short(error.localizedDescription)
        }
    }

    private func consume(_ chunk: Data) {
        buffer.append(chunk)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer.prefix(upTo: nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            let line = String(data: Data(lineData), encoding: .utf8) ?? ""
            handleWorkerLine(line)
        }
    }

    private func handleWorkerLine(_ line: String) {
        if line.contains("KOKORO_READY") {
            phase = .ready
            progress = 1
            status = "Kokoro-82M · 已就绪"
            detail = "本机推理，不出网"
            return
        }
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let waiter = waiters.isEmpty ? nil : waiters.removeFirst()
        if let path = obj["path"] as? String {
            lastSeconds = obj["seconds"] as? Double ?? 0
            waiter?(URL(fileURLWithPath: path), nil)
        } else {
            waiter?(nil, (obj["error"] as? String) ?? "合成失败")
        }
    }


    // MARK: - 实时朗读（边生成边合成边播）

    /// 只合成、不播：返回 wav 路径，给流式朗读做流水线用。
    /// worker 是串行处理请求的，这里把请求发出去排队就行，
    /// 返回顺序天然和发送顺序一致。
    func synthesizeForStream(_ raw: String) async -> URL? {
        guard phase == .ready, let input = workerIn else { return nil }
        let trimmed = SpeechService.plain(raw)
        guard !trimmed.isEmpty else { return nil }
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("kstr-\(UUID().uuidString.prefix(8)).wav")
        let payload: [String: Any] = ["text": trimmed, "out": out.path, "voice": voice, "speed": speed]
        guard let json = try? JSONSerialization.data(withJSONObject: payload),
              var line = String(data: json, encoding: .utf8) else { return nil }
        line += "\n"
        let url: URL? = await withCheckedContinuation { cont in
            waiters.append { url, _ in cont.resume(returning: url) }
            input.write(Data(line.utf8))
        }
        return url
    }

    /// 播完一段再返回，流式朗读靠这个串起来
    func playForStream(_ url: URL) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            do {
                let p = try AVAudioPlayer(contentsOf: url)
                p.delegate = self
                p.prepareToPlay()
                p.play()
                player = p
                playing = true
                playWaiters.append { cont.resume() }
            } catch {
                cont.resume()
            }
        }
    }

    /// 打断实时朗读并清理
    func stopStreamPlayback() {
        player?.stop()
        player = nil
        playing = false
        let pending = playWaiters
        playWaiters.removeAll()
        pending.forEach { $0() }
    }

    // MARK: 说话

    /// 返回 false 表示 Kokoro 这边用不了，调用方该退回系统嗓音
    @discardableResult
    func speak(_ text: String, completion: (() -> Void)? = nil) -> Bool {
        guard phase == .ready, let input = workerIn else { return false }
        let trimmed = SpeechService.plain(text)
        guard !trimmed.isEmpty else { return true }

        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("kokoro-\(UUID().uuidString.prefix(8)).wav")
        let payload: [String: Any] = ["text": trimmed, "out": out.path, "voice": voice, "speed": speed]
        guard let json = try? JSONSerialization.data(withJSONObject: payload),
              var line = String(data: json, encoding: .utf8) else { return false }
        line += "\n"

        stop()
        playing = true
        waiters.append { [weak self] url, error in
            guard let self else { return }
            if let url {
                self.play(url, completion: completion)
            } else {
                self.playing = false
                self.detail = Self.short(error ?? "合成失败")
                completion?()
            }
        }
        input.write(Data(line.utf8))
        return true
    }

    private func play(_ url: URL, completion: (() -> Void)?) {
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            p.prepareToPlay()
            p.play()
            player = p
            playing = true
            self.onFinish = completion
        } catch {
            playing = false
            detail = Self.short(error.localizedDescription)
            completion?()
        }
    }

    private var onFinish: (() -> Void)?
    private var playWaiters: [() -> Void] = []

    func stop() {
        player?.stop()
        player = nil
        playing = false
        onFinish?()
        onFinish = nil
        let pending = playWaiters
        playWaiters.removeAll()
        pending.forEach { $0() }
    }

    nonisolated private static func short(_ s: String) -> String {
        let one = s.replacingOccurrences(of: "\n", with: " ")
        return one.count > 120 ? String(one.prefix(120)) + "…" : one
    }
}

extension KokoroService: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.player = nil
            self.playing = false
            let pending = self.playWaiters
            self.playWaiters.removeAll()
            pending.forEach { $0() }
            self.onFinish?()
            self.onFinish = nil
        }
    }
}

/// 一段带进度的下载；Kokoro 的两份模型都走这里
private final class Downloader: NSObject, URLSessionDownloadDelegate {

    static let shared = Downloader()

    private var handlers: [Int: (Double) -> Void] = [:]
    private var completions: [Int: (Result<URL, Error>) -> Void] = [:]
    private lazy var session: URLSession = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)

    func fetch(_ url: URL, progress: @escaping (Double) -> Void) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            let task = session.downloadTask(with: url)
            handlers[task.taskIdentifier] = progress
            completions[task.taskIdentifier] = { result in
                switch result {
                case .success(let u): cont.resume(returning: u)
                case .failure(let e): cont.resume(throwing: e)
                }
            }
            task.resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let ratio = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        handlers[downloadTask.taskIdentifier]?(min(max(ratio, 0), 1))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let keep = FileManager.default.temporaryDirectory
            .appendingPathComponent("kd-\(UUID().uuidString.prefix(8))")
        do {
            try FileManager.default.moveItem(at: location, to: keep)
            completions[downloadTask.taskIdentifier]?(.success(keep))
        } catch {
            completions[downloadTask.taskIdentifier]?(.failure(error))
        }
        handlers[downloadTask.taskIdentifier] = nil
        completions[downloadTask.taskIdentifier] = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        completions[task.taskIdentifier]?(.failure(error))
        handlers[task.taskIdentifier] = nil
        completions[task.taskIdentifier] = nil
    }
}
