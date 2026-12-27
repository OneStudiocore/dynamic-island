import Foundation
import AppKit
import SwiftUI
import AVFoundation

/// 本机视频生成客户端：把 prompt 交给外置盘上的 MLX 推理进程，沿采样过程回报真实进度，
/// 成片落在外置盘，回来给灵动岛播。
///
/// 两个后端：
/// - `ltx`  → LTX-2 int4（质量最好，慢）
/// - `fast` → FastMetal 5B（草稿快，质量中上）
///
/// 有一条硬约束：这个进程一旦把统一内存吃穿就会开始 swap，Mac 会卡。
/// 所以这里每秒读一次系统的 swap 用量，涨过阈值立刻掐掉进程并报错，绝不放任它拖死机器。
final class VideoGenService {
    static let shared = VideoGenService()

    /// 运行时根目录：优先用户在设置里指定的目录，其次外置盘 DynamicIsland/VideoGen，
    /// 外置盘未挂载时由 `AppLocations` 退回应用支持目录，避免落到不存在的 /Volumes 路径。
    var root: String {
        if let custom = UserDefaults.standard.string(forKey: "videogen.root"),
           !custom.trimmingCharacters(in: .whitespaces).isEmpty {
            return custom
        }
        // 视频体积大，按既有策略不回退内置盘；外置卷不在时保留外置占位路径，由上层报错引导。
        return AppLocations.externalDirectoryOrPreferred("VideoGen").path
    }

    /// 一次生成的参数。默认 704×384 / 49 帧 / 24fps ≈ 2 秒，24G 机器上跑得动。
    struct Job {
        var prompt: String
        var width: Int = 704
        var height: Int = 384
        var frames: Int = 49
        var fps: Int = 24
        var backend: IslandModel.VideoBackend = .ltx
        var seed: Int = Int.random(in: 0...Int(Int32.max))
    }

    enum GenError: LocalizedError {
        case runtimeMissing
        case busy
        case memoryGuard(usedMB: Int)
        case failed(String)
        case emptyResult
        case cancelled

        var errorDescription: String? {
            switch self {
            case .runtimeMissing:
                return "外置盘上的视频运行时不在（VideoGen 目录找不到）"
            case .busy:
                return "已经有一条在生成了"
            case .memoryGuard(let mb):
                return "内存快满了（swap 已用 \(mb)MB），已经自动停掉，免得卡死"
            case .failed(let m):
                return m.isEmpty ? "生成失败" : m
            case .emptyResult:
                return "跑完了但没看到成片"
            case .cancelled:
                return "已停止生成"
            }
        }
    }

    private var process: Process?
    private var cancelled = false

    // MARK: - 探活

    var isRuntimeInstalled: Bool {
        FileManager.default.fileExists(atPath: root + "/venv/bin/ltx-2-mlx")
    }

    /// 装到哪一步了：模型权重在不在、有多大
    func installedSizeGB() -> Double {
        let path = root + "/models"
        guard let en = FileManager.default.enumerator(atPath: path) else { return 0 }
        var total: Int64 = 0
        for case let f as String in en {
            let full = path + "/" + f
            if let at = try? FileManager.default.attributesOfItem(atPath: full),
               let n = at[.size] as? Int64 { total += n }
        }
        return Double(total) / 1_073_741_824
    }

    // MARK: - 生成

    /// 起一条生成，`onProgress` 给 0…1（主线程回调），返回成片 mp4 的本地路径。
    func generate(_ job: Job,
                  onProgress: @escaping (Double) -> Void) async throws -> URL {
        guard isRuntimeInstalled else { throw GenError.runtimeMissing }
        if process != nil { throw GenError.busy }
        cancelled = false

        let outDir = root + "/out"
        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        let stamp = Int(Date().timeIntervalSince1970)
        let outURL = URL(fileURLWithPath: String(format: "%@/vid_%d_%d.mp4", outDir, stamp, job.seed % 1000))

        // 出片要在后台跑三五分钟，期间人不会一直动鼠标。不挡住 App Nap 的话，
        // 整个进程会被系统降速/暂停，子进程就卡在第一步不动（实测卡死 10 分钟）。
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled, .suddenTerminationDisabled],
            reason: "本机视频生成")
        defer { ProcessInfo.processInfo.endActivity(activity) }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: root + "/venv/bin/ltx-2-mlx")
        p.currentDirectoryURL = URL(fileURLWithPath: root)
        p.qualityOfService = .userInitiated
        p.standardInput = FileHandle.nullDevice

        // 草稿档按当前画幅减半出片，比例不变，省一半算力和内存
        var w = job.width
        var h = job.height
        if job.backend == .fast {
            w = max(256, (w / 2 / 64) * 64)
            h = max(256, (h / 2 / 64) * 64)
        }
        let frames = job.frames

        let args = ["generate",
                    "--model", root + "/models/ltx-2.3-mlx-q4",
                    "--gemma", root + "/models/gemma-3-12b-it-4bit",
                    "--prompt", job.prompt,
                    "--width", "\(w)",
                    "--height", "\(h)",
                    "--frames", "\(frames)",
                    "--frame-rate", "\(job.fps)",
                    "--seed", "\(job.seed)",
                    "--low-ram",
                    "--distilled",
                    "--no-audio",
                    "-o", outURL.path]
        p.arguments = args

        // 让子进程用同一套外置盘缓存，别往内置盘写 HuggingFace 的东西；
        // LTX2_* 是实测能压住峰值内存的一组开关，缺了会在 24G 机器上换页卡死。
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = root + "/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
        env["HF_HOME"] = root + "/models"
        env["HF_HUB_CACHE"] = root + "/models"
        env["TMPDIR"] = root + "/tmp"
        env["LTX2_VAE_DECODE_BUDGET_GB"] = "3"
        env["LTX2_COMPUTE_DTYPE"] = "float16"
        env["LTX2_GEMMA_EVAL_EVERY"] = "1"
        env["LTX2_DIT_EVAL_EVERY"] = "4"
        try? FileManager.default.createDirectory(atPath: root + "/tmp", withIntermediateDirectories: true)
        p.environment = env

        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe

        let baselineSwap = Self.swapUsedMB()
        let logURL = URL(fileURLWithPath: root + "/logs/app-\(stamp).log")
        let output = ProcessOutput(logURL: logURL)

        pipe.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            guard !data.isEmpty, let s = String(data: data, encoding: .utf8) else { return }
            if let progress = output.ingest(s) {
                DispatchQueue.main.async { onProgress(progress) }
            }
        }

        do {
            try p.run()
        } catch {
            process = nil
            pipe.fileHandleForReading.readabilityHandler = nil
            throw GenError.failed("视频进程启动失败：\(error.localizedDescription)")
        }
        process = p
        DispatchQueue.main.async { onProgress(0.02) }

        // 边等边盯内存：正常一条会吃掉 2–3G swap，不能一刀切；
        // 真正危险的是系统被换页换到没气了，所以看的是「还剩多少可用内存」。
        var starved = 0
        while p.isRunning {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            if cancelled {
                p.terminate()
                break
            }
            let used = Self.swapUsedMB()
            let free = Self.freeMemoryPercent()
            if free >= 0 && free < 6 { starved += 1 } else { starved = 0 }
            // 连续两次都在 6% 以下，或者 swap 一口气涨过 4G，就掐掉
            if starved >= 2 || used - baselineSwap > 4000 {
                p.terminate()
                process = nil
                pipe.fileHandleForReading.readabilityHandler = nil
                throw GenError.memoryGuard(usedMB: used)
            }
        }
        p.waitUntilExit()
        process = nil
        pipe.fileHandleForReading.readabilityHandler = nil

        if cancelled {
            try? FileManager.default.removeItem(at: outURL)
            throw GenError.cancelled
        }
        guard p.terminationStatus == 0 else {
            throw GenError.failed(Self.friendlyFailure(exitCode: p.terminationStatus,
                                                       tail: output.recentTail))
        }
        guard FileManager.default.fileExists(atPath: outURL.path) else {
            throw GenError.emptyResult
        }
        DispatchQueue.main.async { onProgress(1) }
        return outURL
    }

    func stop() {
        cancelled = true
        process?.terminate()
    }

    // MARK: - 内存读数

    /// 系统 swap 已用量（MB）。用 vm.swapusage，最直接。
    static func swapUsedMB() -> Int {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/sysctl")
        p.arguments = ["-n", "vm.swapusage"]
        let pipe = Pipe()
        p.standardOutput = pipe
        try? p.run()
        p.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        // "total = 2048.00M  used = 512.00M  free = 1536.00M (encrypted)"
        guard let r = out.range(of: #"used = ([\d.]+)M"#, options: .regularExpression) else { return 0 }
        let num = out[r].replacingOccurrences(of: "used = ", with: "").replacingOccurrences(of: "M", with: "")
        return Int(Double(num) ?? 0)
    }

    /// 系统还剩多少内存（百分比，0–100）。拿系统的 memory_pressure 读数，
    /// 比 swap 用量更能说明「现在是不是快被换页换死」。读不到返回 -1。
    static func freeMemoryPercent() -> Int {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/memory_pressure")
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard let r = out.range(of: #"free percentage:\s*(\d+)"#, options: .regularExpression) else { return -1 }
        let digits = out[r].filter { $0.isNumber }
        return Int(digits) ?? -1
    }

    /// 失败时给用户看的那句话：从输出尾巴里挑最后一条像错误的
    private static func lastMeaningfulLine(_ text: String) -> String {
        let lines = text
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.contains("%|") }
        let errs = lines.filter {
            $0.localizedCaseInsensitiveContains("error") || $0.localizedCaseInsensitiveContains("traceback")
        }
        return (errs.last ?? lines.last ?? "").suffix(180).description
    }

    /// 把子进程的英文报错归类成中文原因和可操作建议；识别不了时保留最后一条原始关键行，方便排查。
    static func friendlyFailure(exitCode: Int32, tail: String) -> String {
        let lower = tail.lowercased()
        let raw = lastMeaningfulLine(tail)
        let hint: String
        if lower.contains("out of memory") || lower.contains("oom")
            || lower.contains("cannot allocate memory") || lower.contains("failed to allocate") {
            hint = "统一内存不够，生成被系统拦下了。关掉其他占内存的 App，或把分辨率、帧数调低后再试。"
        } else if lower.contains("modulenotfounderror") || lower.contains("importerror")
                    || lower.contains("no module named") {
            hint = "视频运行环境缺依赖或已损坏，需要重新安装运行时（venv）。"
        } else if lower.contains("permission denied") {
            hint = "没有执行或写入权限。检查外置盘是否已挂载，并允许 App 访问该磁盘。"
        } else if lower.contains("repository not found") || lower.contains("entry not found")
                    || (lower.contains("no such file")
                        && (lower.contains("model") || lower.contains(".safetensors") || lower.contains(".gguf")))
                    || (lower.contains("does not exist") && lower.contains("model")) {
            hint = "模型文件缺失或没下完整。到视频模型设置里核对外置盘上的模型目录，必要时重新下载。"
        } else if lower.contains("timed out") || lower.contains("connection")
                    || lower.contains("huggingface") || lower.contains("network is unreachable") {
            hint = "下载模型或依赖时网络连接失败。检查网络或代理后重试，已下载的权重不会丢失。"
        } else {
            hint = "生成进程异常退出（退出码 \(exitCode)）。"
        }
        guard !raw.isEmpty else { return hint }
        return hint + "\n" + raw
    }

    /// 子进程进度输出解析。readabilityHandler 在后台队列回调，
    /// tail / 分段状态都在锁内读写，避免并发捕获可变变量。
    private final class ProcessOutput: @unchecked Sendable {
        private let lock = NSLock()
        private var tail = ""
        // LTX-2 是两段采样：先半分辨率去噪，再放大精修。两段的 "4/8" 都会从 0 重数，
        // 所以得自己分段，否则进度条会往回跳。
        private var stage = 0
        private var pushed = 0.0
        private let logHandle: FileHandle?

        init(logURL: URL) {
            try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: logURL.path) {
                FileManager.default.createFile(atPath: logURL.path, contents: nil)
            }
            logHandle = try? FileHandle(forWritingTo: logURL)
        }

        deinit { try? logHandle?.close() }

        func ingest(_ chunk: String) -> Double? {
            lock.lock()
            defer { lock.unlock() }
            tail = String((tail + chunk).suffix(4000))
            if let data = chunk.data(using: .utf8) {
                try? logHandle?.write(contentsOf: data)
            }

            var cursor = chunk.startIndex
            var advanced: Double?
            while let m = chunk.range(of: #"(\d+)/(\d+)"#, options: .regularExpression,
                                      range: cursor..<chunk.endIndex) {
                cursor = m.upperBound
                let parts = String(chunk[m]).split(separator: "/")
                guard parts.count == 2,
                      let a = Double(parts[0]), let b = Double(parts[1]), b > 1 else { continue }
                let f = min(1, max(0, a / b))
                if f < 0.2, pushed > 0.35 { stage = min(stage + 1, 2) }   // 新一段又从头数
                let base = stage == 0 ? 0.0 : (stage == 1 ? 0.5 : 0.82)
                let span = stage == 0 ? 0.5 : (stage == 1 ? 0.32 : 0.08)
                let overall = min(0.9, max(pushed, base + f * span))
                if overall - pushed > 0.002 {
                    pushed = overall
                    advanced = overall
                }
            }
            return advanced
        }

        var recentTail: String {
            lock.lock()
            defer { lock.unlock() }
            return tail
        }
    }
}

// MARK: - 岛内播放器

/// 岛内直接播 mp4：AVPlayerLayer 铺满给定的框，静音循环。
/// 用 NSViewRepresentable 而不是 SwiftUI 的 VideoPlayer——后者会带一整套系统控件，太重。
struct IslandVideoView: NSViewRepresentable {
    var path: String

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        let layer = AVPlayerLayer()
        layer.videoGravity = .resizeAspectFill
        layer.frame = v.bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        v.layer?.addSublayer(layer)
        context.coordinator.layer = layer
        context.coordinator.bind(path: path)
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.layer?.frame = nsView.bounds
        // 重新生成视频后 path 可能变化，需要换源而不是继续播旧 item。
        if context.coordinator.currentPath != path {
            context.coordinator.bind(path: path)
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var player: AVPlayer?
        var layer: AVPlayerLayer?
        private(set) var currentPath: String?
        private var endObserver: NSObjectProtocol?

        func bind(path: String) {
            guard path != currentPath else { return }
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
                self.endObserver = nil
            }
            player?.pause()

            let player = AVPlayer(url: URL(fileURLWithPath: path))
            player.isMuted = true
            layer?.player = player
            self.player = player
            currentPath = path

            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: player.currentItem, queue: .main) { [weak player] _ in
                player?.seek(to: .zero)
                player?.play()
            }
            player.play()
        }

        func teardown() {
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
                self.endObserver = nil
            }
            player?.pause()
            layer?.player = nil
            player = nil
            currentPath = nil
        }
    }
}