import Foundation
import AppKit
import Combine

/// 开箱向导里的 Ollama 检测 / 国内镜像下载 / 安装。
/// 检测范围：/Applications、~/Applications、外置盘 /Volumes/<盘>/Applications（以及盘根）。
@MainActor
final class OllamaInstaller: ObservableObject {
    static let shared = OllamaInstaller()

    enum Phase: Equatable {
        case checking
        case found(path: String, where_: String)
        case missing
        case preparing
        case downloading
        case unpacking
        case installing
        case done(path: String)
        case failed(String)
    }

    @Published var phase: Phase = .checking
    @Published var progress: Double = 0          // 0…1，下载/安装共用
    @Published var receivedText = ""
    @Published var etaText = ""                  // 「剩余约 3 分 20 秒」
    @Published var speedText = ""

    /// 国内加速（gh-proxy）优先，官方兜底
    static let mirrors: [(name: String, url: String)] = [
        ("国内加速", "https://gh-proxy.com/https://github.com/ollama/ollama/releases/latest/download/Ollama-darwin.zip"),
        ("官方源", "https://ollama.com/download/Ollama-darwin.zip")
    ]

    private var downloader: OllamaDownloader?
    private var ticker: Timer?
    private var lastBytes: Int64 = 0
    private var lastDate = Date()
    private var smoothSpeed: Double = 0

    // MARK: - 检测

    func check() {
        if CommandLine.arguments.contains("--ollama-missing") {
            phase = .missing
            return
        }
        phase = .checking
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            if let hit = Self.locate() {
                self.phase = .found(path: hit.path, where_: hit.place)
            } else {
                self.phase = .missing
            }
        }
    }

    struct Hit { var path: String; var place: String }

    static func locate() -> Hit? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path

        let candidates: [(String, String)] = [
            ("/Applications/Ollama.app", L("应用程序")),
            ("\(home)/Applications/Ollama.app", L("个人应用程序")),
            ("/Applications/Ollama.app/Contents/MacOS/Ollama", L("应用程序"))
        ]
        for (p, place) in candidates where fm.fileExists(atPath: p) {
            return Hit(path: p, place: place)
        }

        // 外置盘：/Volumes/*/Applications/Ollama.app 与 /Volumes/*/Ollama.app
        if let vols = try? fm.contentsOfDirectory(atPath: "/Volumes") {
            for v in vols where !v.hasPrefix(".") {
                let a = "/Volumes/\(v)/Applications/Ollama.app"
                let b = "/Volumes/\(v)/Ollama.app"
                if fm.fileExists(atPath: a) { return Hit(path: a, place: L("外置盘") + " " + v) }
                if fm.fileExists(atPath: b) { return Hit(path: b, place: L("外置盘") + " " + v) }
            }
        }
        return nil
    }

    // MARK: - 下载

    func startDownload(mirrorIndex: Int = 0) {
        if case .missing = phase {
            // 继续
        } else if case .failed = phase {
            // 重试也允许
        } else {
            return
        }
        let urlString = Self.mirrors[min(mirrorIndex, Self.mirrors.count - 1)].url
        guard let url = URL(string: urlString) else { phase = .failed(L("下载地址无效")); return }

        phase = .preparing
        progress = 0
        receivedText = ""
        etaText = L("正在准备…")
        speedText = ""

        let dl = OllamaDownloader(
            progress: { [weak self] got, total in
                Task { @MainActor in self?.updateDownload(got: got, total: total) }
            },
            finish: { [weak self] result in
                Task { @MainActor in self?.downloadFinished(result, mirrorIndex: mirrorIndex) }
            }
        )
        downloader = dl
        phase = .downloading
        dl.start(url)
    }

    private func updateDownload(got: Int64, total: Int64) {
        guard case .downloading = phase else { return }
        if total > 0 { progress = min(0.999, Double(got) / Double(total)) }
        receivedText = Self.sizeText(got) + (total > 0 ? " / " + Self.sizeText(total) : "")
        let now = Date()
        let dt = now.timeIntervalSince(lastDate)
        if dt > 0.4 {
            let db = Double(got - lastBytes)
            let inst = db / dt
            smoothSpeed = smoothSpeed == 0 ? inst : smoothSpeed * 0.7 + inst * 0.3
            lastBytes = got
            lastDate = now
            speedText = Self.sizeText(Int64(max(0, smoothSpeed))) + "/s"
            if total > 0, smoothSpeed > 50000 {
                let left = Double(total - got) / smoothSpeed
                etaText = L("剩余约") + " " + Self.durationText(left)
            } else {
                etaText = L("正在计算剩余时间…")
            }
        }
    }

    private func downloadFinished(_ result: Result<URL, Error>, mirrorIndex: Int) {
        switch result {
        case .success(let zip):
            progress = 1
            etaText = L("下载完成")
            unpack(zip: zip)
        case .failure(let err):
            // 国内镜像失败自动换官方源重试一次
            if mirrorIndex + 1 < Self.mirrors.count {
                phase = .missing
                startDownload(mirrorIndex: mirrorIndex + 1)
            } else {
                phase = .failed(err.localizedDescription)
            }
        }
    }

    // MARK: - 解压 + 安装

    private func unpack(zip: URL) {
        phase = .unpacking
        progress = 0
        etaText = L("正在解压…")
        speedText = ""

        let work = Self.scratchBase()
            .appendingPathComponent("ollama-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-x", "-k", zip.path, work.path]
            do { try p.run() } catch {
                Task { @MainActor in self?.phase = .failed(error.localizedDescription) }
                return
            }
            p.waitUntilExit()

            let app = work.appendingPathComponent("Ollama.app")
            guard FileManager.default.fileExists(atPath: app.path) else {
                Task { @MainActor in self?.phase = .failed(L("压缩包里没找到 Ollama.app")) }
                return
            }
            Task { @MainActor in self?.install(from: app) }
        }
    }

    /// 临时目录优先放外置盘，别占 Mac mini 的系统盘
    nonisolated static func scratchBase() -> URL {
        if let v = preferredVolume(), FileManager.default.isWritableFile(atPath: v) {
            let t = URL(fileURLWithPath: v).appendingPathComponent("tmp")
            try? FileManager.default.createDirectory(at: t, withIntermediateDirectories: true)
            if FileManager.default.isWritableFile(atPath: t.path) { return t }
        }
        return FileManager.default.temporaryDirectory
    }

    /// 安装目标：有外置盘的 Applications 就装外置盘，没有才落 /Applications
    nonisolated static func installBase() -> URL {
        if let v = preferredVolume() { return URL(fileURLWithPath: v + "/Applications") }
        for v in volumes() {
            let apps = v + "/Applications"
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: apps, isDirectory: &isDir), isDir.boolValue,
               FileManager.default.isWritableFile(atPath: apps) {
                return URL(fileURLWithPath: apps)
            }
        }
        return URL(fileURLWithPath: "/Applications")
    }

    nonisolated private static func volumes() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? []
        return names.filter { !$0.hasPrefix(".") }.map { "/Volumes/" + $0 }
    }

    /// 优先挑已经有 Ollama 的那块盘；都没有就挑剩余空间最大的盘
    nonisolated private static func preferredVolume() -> String? {
        var best: (String, Int64)?
        for v in volumes() where FileManager.default.isWritableFile(atPath: v) {
            if FileManager.default.fileExists(atPath: v + "/Applications/Ollama.app")
                || FileManager.default.fileExists(atPath: v + "/Ollama.app") {
                return v
            }
            if let free = freeBytes(v), free > (best?.1 ?? -1) { best = (v, free) }
        }
        return best?.0
    }

    nonisolated private static func freeBytes(_ path: String) -> Int64? {
        let url = URL(fileURLWithPath: path)
        let vals = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return vals?.volumeAvailableCapacityForImportantUsage
    }

    private func install(from src: URL) {
        phase = .installing
        progress = 0
        etaText = L("正在计算剩余时间…")

        let base = Self.installBase()
        let dst = base.appendingPathComponent("Ollama.app")
        let staging = base.appendingPathComponent(".Ollama.app.installing")

        try? FileManager.default.removeItem(at: staging)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = [src.path, staging.path]
            do { try p.run() } catch {
                Task { @MainActor in self?.phase = .failed(error.localizedDescription) }
                return
            }

            // 边复制边量目标体积，进度与剩余时间都是真数据
            let total = Self.directoryBytes(src)
            var last: Int64 = 0
            var lastT = Date()
            var speed: Double = 0

            while p.isRunning {
                Thread.sleep(forTimeInterval: 0.25)
                let now = Self.directoryBytes(staging)
                let t = Date()
                let dt = t.timeIntervalSince(lastT)
                if dt > 0.2, now > last {
                    let inst = Double(now - last) / dt
                    speed = speed == 0 ? inst : speed * 0.7 + inst * 0.3
                    last = now; lastT = t
                }
                let frac = total > 0 ? min(0.99, Double(now) / Double(total)) : 0
                let eta: Double = (speed > 50_000 && total > 0) ? Double(total - now) / speed : -1.0
                // 先把要显示的值算成局部常量，再跨线程交给主线程，避免捕获可变变量
                let shownSpeed = speed
                Task { @MainActor in
                    self?.progress = frac
                    self?.receivedText = Self.sizeText(now) + " / " + Self.sizeText(total)
                    if eta > 0 {
                        self?.etaText = L("剩余约") + " " + Self.durationText(eta)
                        self?.speedText = Self.sizeText(Int64(shownSpeed)) + "/s"
                    }
                }
            }
            p.waitUntilExit()

            guard p.terminationStatus == 0 else {
                Task { @MainActor in self?.phase = .failed(L("安装失败，请检查应用程序文件夹权限")) }
                return
            }
            do {
                if FileManager.default.fileExists(atPath: dst.path) {
                    try FileManager.default.removeItem(at: dst)
                }
                try FileManager.default.moveItem(at: staging, to: dst)
            } catch {
                Task { @MainActor in self?.phase = .failed(error.localizedDescription) }
                return
            }
            Task { @MainActor in
                self?.progress = 1
                self?.phase = .done(path: dst.path)
            }
        }
    }

    nonisolated static func directoryBytes(_ url: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: url,
                                                     includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                                     options: [], errorHandler: nil) else { return 0 }
        var sum: Int64 = 0
        for case let f as URL in e {
            if let v = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               v.isRegularFile == true, let n = v.fileSize {
                sum += Int64(n)
            }
        }
        return sum
    }

    // MARK: - 文案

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

// MARK: - 带进度的下载器

final class OllamaDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let progress: (Int64, Int64) -> Void
    private let finish: (Result<URL, Error>) -> Void
    private var session: URLSession?
    private var done = false
    private var dst: URL?
    private var handle: FileHandle?

    init(progress: @escaping (Int64, Int64) -> Void, finish: @escaping (Result<URL, Error>) -> Void) {
        self.progress = progress
        self.finish = finish
    }

    func start(_ url: URL) {
        // 直接写到外置盘，不经过系统临时目录，别占 Mac mini 的盘
        let dir = OllamaInstaller.scratchBase().appendingPathComponent("Ollama-downloads")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dst = dir.appendingPathComponent("Ollama-\(UUID().uuidString).zip")
        guard FileManager.default.createFile(atPath: dst.path, contents: nil),
              let h = try? FileHandle(forWritingTo: dst) else {
            finish(.failure(NSError(domain: "ollama", code: 1,
                                    userInfo: [NSLocalizedDescriptionKey: L("下载目录不可写")])))
            return
        }
        self.dst = dst
        self.handle = h

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 3600
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        session = s
        s.dataTask(with: url).resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !done else { return }
        try? handle?.write(contentsOf: data)
        let got = (try? handle?.offset()) ?? 0
        let expected = dataTask.countOfBytesExpectedToReceive
        progress(Int64(got), expected)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if done { return }
        done = true
        try? handle?.close()
        handle = nil
        if let error {
            if let dst { try? FileManager.default.removeItem(at: dst) }
            finish(.failure(error))
        } else if let dst, FileManager.default.fileExists(atPath: dst.path) {
            finish(.success(dst))
        } else {
            finish(.failure(NSError(domain: "ollama", code: 2,
                                    userInfo: [NSLocalizedDescriptionKey: L("下载失败")])))
        }
        session.finishTasksAndInvalidate()
    }
}
