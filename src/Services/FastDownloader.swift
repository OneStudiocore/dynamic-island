import Foundation

enum FastDownloadError: LocalizedError {
    case noSource
    case incomplete(Int64, Int64)

    var errorDescription: String? {
        switch self {
        case .noSource:
            return "所有下载线路都没连上，稍后再试或者去发布页手动下"
        case .incomplete(let got, let all):
            return "下载不完整（收到 \(got) / 共 \(all) 字节）"
        }
    }
}

/// 参考 Motrix / aria2 的思路做更新包下载：
/// 先把原始地址和几个国内可用的镜像一起探测一遍，挑延迟最低的那条，
/// 再把文件切成多段并行拉；某条线路卡住不动就自动换下一条重来。
final class ReleaseDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    var onProgress: ((_ received: Int64, _ expected: Int64, _ eta: TimeInterval?) -> Void)?
    var onFinish: ((Result<URL, Error>) -> Void)?
    /// 告诉界面现在用的是哪条线路、开了几个线程
    var onRoute: ((String) -> Void)?

    private static let connections = 8
    private static let chunkFloor: Int64 = 1 << 20
    private static let stallSeconds: TimeInterval = 12

    private var session: URLSession?
    private var destination: URL?
    private var handle: FileHandle?
    private var total: Int64 = 0
    private var got: Int64 = 0
    private var finished = false
    private var cancelled = false
    private var switching = false
    private let lock = NSLock()

    private var segments: [Int: (start: Int64, length: Int64)] = [:]
    private var written: [Int: Int64] = [:]
    private var remaining = 0

    private var candidates: [URL] = []
    private var sizes: [URL: Int64] = [:]
    private var rangeOK: [URL: Bool] = [:]
    private var attemptIndex = 0

    private var lastTick = Date()
    private var lastTickBytes: Int64 = 0
    private var lastData = Date()
    private var rate: Double = 0
    private var watchdog: DispatchSourceTimer?

    // MARK: - 启动

    func start(_ asset: ReleaseAsset) {
        destination = ReleaseDownloader.uniqueDestination(named: asset.name)
        total = max(0, asset.size)
        got = 0
        finished = false
        cancelled = false
        segments = [:]
        written = [:]
        remaining = 0
        attemptIndex = 0
        lastTick = Date()
        lastTickBytes = 0
        lastData = Date()
        rate = 0

        let fast = UserDefaults.standard.object(forKey: "update.fast") as? Bool ?? true
        candidates = fast ? ReleaseDownloader.routes(asset.url) : [asset.url]

        if candidates.count > 1 {
            probe { [weak self] results in
                guard let self else { return }
                self.applyProbe(results, declaredSize: asset.size)
            }
        } else {
            sizes[asset.url] = asset.size
            rangeOK[asset.url] = asset.size > 0
            startAttempt()
        }
    }

    func cancel() {
        cancelled = true
        finish(.failure(CancellationError()))
    }

    // MARK: - 线路

    /// 只对 GitHub 的资源加镜像，别的域名原样走。
    private static func routes(_ original: URL) -> [URL] {
        let host = original.host ?? ""
        guard host.contains("github") || host.contains("githubusercontent") else { return [original] }
        let abs = original.absoluteString
        var list = [original]
        for prefix in ["https://ghfast.top/", "https://gh-proxy.com/", "https://ghproxy.net/"] {
            if let url = URL(string: prefix + abs) { list.append(url) }
        }
        return list
    }

    private func probe(_ done: @escaping ([(URL, TimeInterval, Int64, Bool)]) -> Void) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 9
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let s = URLSession(configuration: cfg)
        let group = DispatchGroup()
        let q = DispatchQueue(label: "island.update.probe")
        var out: [(URL, TimeInterval, Int64, Bool)] = []
        for url in candidates {
            group.enter()
            var req = URLRequest(url: url)
            req.httpMethod = "HEAD"
            req.setValue("IslandUpdater/1.5", forHTTPHeaderField: "User-Agent")
            let t0 = Date()
            s.dataTask(with: req) { _, resp, _ in
                defer { group.leave() }
                guard let http = resp as? HTTPURLResponse, (200..<400).contains(http.statusCode) else { return }
                let size = http.expectedContentLength > 0 ? http.expectedContentLength : 0
                let ranges = (http.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased().contains("bytes")
                let ms = Date().timeIntervalSince(t0)
                q.sync { out.append((url, ms, size, ranges)) }
            }.resume()
        }
        group.notify(queue: .main) { [weak self] in
            s.finishTasksAndInvalidate()
            _ = self
            done(out)
        }
    }

    private func applyProbe(_ results: [(URL, TimeInterval, Int64, Bool)], declaredSize: Int64) {
        guard !results.isEmpty else {
            // 探测全挂了，退回原始线路单连接，至少还能下
            let url = candidates[0]
            candidates = [url]
            sizes[url] = declaredSize
            rangeOK[url] = false
            startAttempt()
            return
        }
        var sorted = results.sorted { $0.1 < $1.1 }
        for row in sorted {
            sizes[row.0] = row.2 > 0 ? row.2 : declaredSize
            rangeOK[row.0] = row.3
        }
        // 原线路不是慢太多就优先用原线路，没必要绕第三方
        if let idx = sorted.firstIndex(where: { $0.0 == candidates[0] }), idx > 0 {
            let original = sorted[idx]
            if sorted[0].1 > 0, original.1 <= sorted[0].1 * 1.35 {
                sorted.remove(at: idx)
                sorted.insert(original, at: 0)
            }
        }
        candidates = sorted.map { $0.0 }
        startAttempt()
    }

    private func describe(_ url: URL) -> String {
        let host = url.host ?? ""
        if host.contains("ghfast") { return "镜像 · ghfast" }
        if host.contains("gh-proxy") { return "镜像 · gh-proxy" }
        if host.contains("ghproxy") { return "镜像 · ghproxy" }
        return "GitHub 直连"
    }

    private func startAttempt() {
        guard !cancelled else { return }
        guard attemptIndex < candidates.count else {
            finish(.failure(FastDownloadError.noSource))
            return
        }
        let url = candidates[attemptIndex]
        let size = sizes[url] ?? total
        total = size
        let ranged = (rangeOK[url] ?? false) && size > 2 * Self.chunkFloor
        onRoute?(ranged ? "\(describe(url)) · \(Self.connections) 线程" : "\(describe(url)) · 单线程")
        if ranged {
            startRanged(url: url, size: size)
        } else {
            startSingle(url: url)
        }
    }

    // MARK: - 两种下载方式

    private func makeSession() -> URLSession {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 900
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpMaximumConnectionsPerHost = ReleaseDownloader.connections + 2
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    private func startRanged(url: URL, size: Int64) {
        guard openFile(size: size) else {
            finish(.failure(FastDownloadError.incomplete(0, size)))
            return
        }
        let wanted = min(Int64(ReleaseDownloader.connections), max(1, size / Self.chunkFloor))
        let count = Int(max(1, wanted))
        let step = size / Int64(count)
        let s = makeSession()
        session = s
        remaining = count
        for i in 0..<count {
            let start = Int64(i) * step
            let end = i == count - 1 ? size - 1 : start + step - 1
            var req = URLRequest(url: url)
            req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
            req.setValue("IslandUpdater/1.5", forHTTPHeaderField: "User-Agent")
            let task = s.dataTask(with: req)
            segments[task.taskIdentifier] = (start, end - start + 1)
            written[task.taskIdentifier] = 0
            task.resume()
        }
        startWatchdog()
    }

    private func startSingle(url: URL) {
        guard openFile(size: 0) else { return }
        let s = makeSession()
        session = s
        var req = URLRequest(url: url)
        req.setValue("IslandUpdater/1.5", forHTTPHeaderField: "User-Agent")
        s.dataTask(with: req).resume()
        startWatchdog()
    }

    private func openFile(size: Int64) -> Bool {
        guard let destination else { return false }
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        guard let fh = try? FileHandle(forWritingTo: destination) else { return false }
        if size > 0 { try? fh.truncate(atOffset: UInt64(size)) }
        handle = fh
        return true
    }

    // MARK: - 进度

    private func reportProgress() {
        let now = Date()
        let dt = now.timeIntervalSince(lastTick)
        if dt >= 0.35 {
            let db = Double(got - lastTickBytes)
            let instant = db / dt
            rate = rate == 0 ? instant : rate * 0.6 + instant * 0.4
            lastTick = now
            lastTickBytes = got
        }
        var eta: TimeInterval?
        if total > 0, rate > 1024 {
            eta = max(0, Double(total - got) / rate)
        }
        let g = got, t = total, e = eta
        DispatchQueue.main.async { [weak self] in
            self?.onProgress?(g, t, e)
        }
    }

    // MARK: - URLSession

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse,
           segments[dataTask.taskIdentifier] != nil, http.statusCode != 206 {
            // 服务器不认 Range，硬塞整个文件会写坏，直接换线路
            completionHandler(.cancel)
            restartWithNextCandidate(reason: "服务器不支持分段")
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let id = dataTask.taskIdentifier
        var offset: UInt64
        if let seg = segments[id] {
            let cur = written[id] ?? 0
            offset = UInt64(seg.start + cur)
            written[id] = cur + Int64(data.count)
        } else {
            offset = UInt64(got)
        }
        got += Int64(data.count)
        lock.unlock()

        if let h = handle {
            try? h.seek(toOffset: offset)
            try? h.write(contentsOf: data)
        }
        lastData = Date()
        reportProgress()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if cancelled || finished { return }
        let id = task.taskIdentifier
        let isSegment = segments[id] != nil
        if let error, (error as NSError).code != NSURLErrorCancelled {
            restartWithNextCandidate(reason: error.localizedDescription)
            return
        }
        if isSegment {
            remaining -= 1
            if remaining <= 0 { completeFile() }
        } else {
            completeFile()
        }
    }

    // MARK: - 收尾 / 换线

    private func completeFile() {
        guard !finished else { return }
        try? handle?.close()
        handle = nil
        guard let destination else { return }
        let written = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? Int64) ?? 0
        if total > 0, written != total {
            restartWithNextCandidate(reason: "长度对不上")
            return
        }
        finish(.success(destination))
    }

    private func restartWithNextCandidate(reason: String) {
        lock.lock()
        if finished || cancelled || switching {
            lock.unlock()
            return
        }
        switching = true
        lock.unlock()
        _ = reason

        watchdog?.cancel()
        watchdog = nil
        session?.invalidateAndCancel()
        session = nil
        try? handle?.close()
        handle = nil
        if let destination { try? FileManager.default.removeItem(at: destination) }

        attemptIndex += 1
        got = 0
        segments = [:]
        written = [:]
        remaining = 0
        lastData = Date()

        guard attemptIndex < candidates.count else {
            finish(.failure(FastDownloadError.noSource))
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.cancelled else { return }
            self.switching = false
            self.startAttempt()
        }
    }

    private func startWatchdog() {
        watchdog?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "island.update.watchdog"))
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self, !self.finished, !self.cancelled else { return }
            if Date().timeIntervalSince(self.lastData) > ReleaseDownloader.stallSeconds {
                self.lastData = Date()
                self.restartWithNextCandidate(reason: "卡住不动")
            }
        }
        timer.resume()
        watchdog = timer
    }

    private func finish(_ result: Result<URL, Error>) {
        guard !finished else { return }
        finished = true
        watchdog?.cancel()
        watchdog = nil
        session?.invalidateAndCancel()
        session = nil
        try? handle?.close()
        handle = nil
        if case .failure = result, let destination {
            try? FileManager.default.removeItem(at: destination)
        }
        DispatchQueue.main.async { [weak self] in
            self?.onFinish?(result)
        }
    }

    private static func uniqueDestination(named name: String) -> URL {
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        var url = dir.appendingPathComponent(name)
        var i = 2
        while FileManager.default.fileExists(atPath: url.path) {
            let base = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            url = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)")
            i += 1
        }
        return url
    }
}