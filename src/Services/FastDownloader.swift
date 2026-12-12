import Foundation

enum FastDownloadError: LocalizedError {
    case noSource
    case incomplete(Int64, Int64)
    case stalled
    case badPayload

    var errorDescription: String? {
        switch self {
        case .noSource:
            return "所有下载线路都没连上，稍后再试或者去发布页手动下"
        case .incomplete(let got, let all):
            return "下载不完整（收到 \(got) / 共 \(all) 字节）"
        case .stalled:
            return "这条线路一直不动，先停一下，过会儿再试"
        case .badPayload:
            return "下载回来的包校验没通过，可能线路给的包不对"
        }
    }
}

/// 参考 Motrix / aria2 的做法：先把原始地址和几个国内镜像并行探一遍，
/// 能分段的线路各领几段，把整个文件同时从多条线路拉下来；某段卡住就换线补这一段。
final class ReleaseDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    var onProgress: ((_ received: Int64, _ expected: Int64, _ eta: TimeInterval?) -> Void)?
    var onFinish: ((Result<URL, Error>) -> Void)?
    var onRoute: ((String) -> Void)?

    private struct Segment {
        var start: Int64
        var length: Int64
        var filled: Int64
        var tries: Int
    }

    private static let dbgFD: Int32 = {
        guard ProcessInfo.processInfo.environment["ISLAND_DL_DEBUG"] != nil else { return -1 }
        return Darwin.open("/tmp/island-dl.log", O_WRONLY | O_CREAT | O_TRUNC, 0o644)
    }()

    private static let maxConnections = 4
    private static let chunkFloor: Int64 = 1 << 20
    private static let stallSeconds: TimeInterval = 10
    private static let slowBytesPerSec: Double = 380 * 1024

    private var session: URLSession?
    private var destination: URL?
    private var handle: FileHandle?
    private var total: Int64 = 0
    private var got: Int64 = 0
    private var finished = false
    private var cancelled = false
    private var switching = false
    private let lock = NSLock()

    private var plan: [Segment] = []
    private var active: [Int: Int] = [:]
    private var segURL: [Int: URL] = [:]
    private var remaining = 0

    /// 发布页上写的真实长度，作为唯一可信的总长
    private var expectedTotal: Int64 = 0
    private var candidates: [URL] = []
    private var usable: [URL] = []
    private var sizes: [URL: Int64] = [:]
    private var rangeOK: [URL: Bool] = [:]
    private var attemptIndex = 0
    private var routeLabel = ""

    private var lastTick = Date()
    private var lastTickBytes: Int64 = 0
    private var attemptStart = Date()
    private var lastData = Date()
    private var rate: Double = 0
    private var watchdog: DispatchSourceTimer?
    /// 单连接一路的任务号，只有它能按顺序写文件
    private var singleID: Int?
    /// 并行下完校验不过时，允许退回单线路重下一次
    private var retriedSingle = false
    /// 下完之后的校验（长度 + sha256），返回 false 就重下
    var validator: ((URL) -> Bool)?

    // MARK: - 启动

    func start(_ asset: ReleaseAsset) {
        destination = ReleaseDownloader.uniqueDestination(named: asset.name)
        expectedTotal = max(0, asset.size)
        total = expectedTotal
        got = 0
        finished = false
        cancelled = false
        switching = false
        plan = []
        active = [:]
        segURL = [:]
        sizes = [:]
        rangeOK = [:]
        remaining = 0
        attemptIndex = 0
        rate = 0
        lastTick = Date()
        lastTickBytes = 0
        attemptStart = Date()
        lastData = Date()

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
            usable = [asset.url]
            startAttempt()
        }
    }

    func cancel() {
        cancelled = true
        finish(.failure(CancellationError()))
    }

    // MARK: - 线路

    /// 只给 GitHub 的资源加镜像，别的域名原样走。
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

    /// 探针：真拉一小段（256KB）来测速，光看延迟会被“连得上但不给数据”的镜像骗到。
    private func probe(_ done: @escaping ([(URL, TimeInterval, Double, Int64, Bool)]) -> Void) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 8
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let s = URLSession(configuration: cfg)
        let group = DispatchGroup()
        let q = DispatchQueue(label: "island.update.probe")
        var out: [(URL, TimeInterval, Double, Int64, Bool)] = []
        for url in candidates {
            group.enter()
            var req = URLRequest(url: url)
            req.setValue("bytes=0-262143", forHTTPHeaderField: "Range")
            req.setValue("IslandUpdater/1.7", forHTTPHeaderField: "User-Agent")
            let t0 = Date()
            s.dataTask(with: req) { data, resp, _ in
                defer { group.leave() }
                let cost = Date().timeIntervalSince(t0)
                guard let http = resp as? HTTPURLResponse, http.statusCode == 206 else { return }
                let got = Int64(data?.count ?? 0)
                guard got > 0 else { return }
                // 从 Content-Range: bytes 0-262143/12474153 里拿总长
                var total: Int64 = 0
                if let cr = http.value(forHTTPHeaderField: "Content-Range"),
                   let slash = cr.lastIndex(of: "/") {
                    total = Int64(cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)) ?? 0
                }
                let speed = Double(got) / max(cost, 0.05)
                q.sync { out.append((url, cost, speed, total, true)) }
            }.resume()
        }
        group.notify(queue: .main) { [weak self] in
            s.finishTasksAndInvalidate()
            _ = self
            done(out)
        }
    }

    private func applyProbe(_ results: [(URL, TimeInterval, Double, Int64, Bool)], declaredSize: Int64) {
        guard !results.isEmpty else {
            // 探测全挂：退回原始线路单连，至少还能下
            let url = candidates[0]
            candidates = [url]
            sizes[url] = declaredSize
            rangeOK[url] = false
            usable = [url]
            startAttempt()
            return
        }
        for row in results {
            sizes[row.0] = row.3 > 0 ? row.3 : declaredSize
            rangeOK[row.0] = row.4
        }
        if expectedTotal <= 0 { expectedTotal = declaredSize }
        // 按实测速度排，快的先上
        let sorted = results.sorted { $0.2 > $1.2 }
        candidates = sorted.map { $0.0 }
        // 只有「真给数据、支持分段、长度跟发布页一致」的线路才参与并行，
        // 长度对不上的镜像可能给的是别的版本，混着拉会把文件拼坏。
        let minSpeed = 40.0 * 1024
        var picked = sorted.filter { row in
            guard row.4, row.2 >= minSpeed else { return false }
            return expectedTotal <= 0 || row.3 == expectedTotal
        }.map { $0.0 }
        if picked.isEmpty { picked = [sorted[0].0] }
        usable = Array(picked.prefix(3))
        candidates = usable
        startAttempt()
    }

    private func describe(_ url: URL) -> String {
        let host = url.host ?? ""
        if host.contains("ghfast") { return "ghfast" }
        if host.contains("gh-proxy") { return "gh-proxy" }
        if host.contains("ghproxy") { return "ghproxy" }
        return "GitHub"
    }

    private func startAttempt() {
        guard !cancelled else { return }
        let url = attemptIndex < candidates.count ? candidates[attemptIndex] : (candidates.first ?? URL(string: "https://github.com")!)
        let size = expectedTotal > 0 ? expectedTotal : (sizes[url] ?? total)
        total = size
        let ranged = (rangeOK[url] ?? false) && size > 2 * Self.chunkFloor
        attemptStart = Date()
        if ranged {
            let sources = usable.isEmpty ? [url] : usable
            routeLabel = sources.map { describe($0) }.joined(separator: " + ") + " · \(Self.maxConnections) 线程"
            onRoute?(routeLabel)
            startRanged(size: size, sources: sources)
        } else {
            onRoute?("\(describe(url)) · 单线程")
            startSingle(url: url)
        }
    }

    // MARK: - 分段多线路

    private func makeSession() -> URLSession {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 900
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpMaximumConnectionsPerHost = ReleaseDownloader.maxConnections + 2
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    private func startRanged(size: Int64, sources: [URL]) {
        guard openFile(size: size) else {
            finish(.failure(FastDownloadError.incomplete(0, size)))
            return
        }
        let count = Int(min(Int64(Self.maxConnections), max(1, size / Self.chunkFloor)))
        let step = size / Int64(count)
        plan = (0..<count).map { i in
            let start = Int64(i) * step
            let length = i == count - 1 ? size - start : step
            return Segment(start: start, length: length, filled: 0, tries: 0)
        }
        let s = makeSession()
        session = s
        remaining = count
        for i in 0..<count {
            segURL[i] = sources[i % sources.count]
            spawn(i)
        }
        startWatchdog()
    }

    private func spawn(_ index: Int) {
        guard let s = session, index < plan.count else { return }
        let seg = plan[index]
        let url = segURL[index] ?? candidates[0]
        var req = URLRequest(url: url)
        let end = seg.start + seg.length - 1
        req.setValue("bytes=\(seg.start + seg.filled)-\(end)", forHTTPHeaderField: "Range")
        req.setValue("IslandUpdater/1.6", forHTTPHeaderField: "User-Agent")
        let task = s.dataTask(with: req)
        active[task.taskIdentifier] = index
        task.resume()
    }

    private func startSingle(url: URL) {
        guard openFile(size: 0) else { return }
        let s = makeSession()
        session = s
        var req = URLRequest(url: url)
        req.setValue("IslandUpdater/1.7", forHTTPHeaderField: "User-Agent")
        let task = s.dataTask(with: req)
        singleID = task.taskIdentifier
        task.resume()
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
           active[dataTask.taskIdentifier] != nil, http.statusCode != 206 {
            // 服务器不认 Range，硬写会写坏文件，换下一条线路补这一段
            completionHandler(.cancel)
            retrySegment(id: dataTask.taskIdentifier)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let id = dataTask.taskIdentifier
        lock.lock()
        var offset: UInt64?
        if let index = active[id], index < plan.count {
            offset = UInt64(plan[index].start + plan[index].filled)
            plan[index].filled += Int64(data.count)
        } else if singleID == id, !plan.isEmpty || remaining == 0 {
            offset = UInt64(got)
        }
        if offset != nil { got += Int64(data.count) }
        lock.unlock()

        // 不属于这一轮下载的残余任务，数据直接丢掉，写进去只会把包拼坏
        guard let offset else { return }

        if let h = handle {
            try? h.seek(toOffset: offset)
            try? h.write(contentsOf: data)
        }
        lastData = Date()
        if Self.dbgFD >= 0 {
            let line = "\(Date().timeIntervalSince1970) \(id) \(data.count)\n"
            line.withCString { _ = Darwin.write(Self.dbgFD, $0, strlen($0)) }
        }
        reportProgress()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if cancelled || finished { return }
        let id = task.taskIdentifier
        guard let index = active[id] else {
            // 单线程那一路；其余来历不明的任务直接忽略
            guard singleID == id else { return }
            if let error, (error as NSError).code != NSURLErrorCancelled {
                switchIfPossible()
            } else {
                completeFile()
            }
            return
        }
        active.removeValue(forKey: id)
        if let error, (error as NSError).code != NSURLErrorCancelled {
            retrySegment(id: id, index: index)
            return
        }
        remaining -= 1
        if remaining <= 0 { completeFile() }
    }

    /// 某一段断了：换一条线路把这剩余部分补上
    private func retrySegment(id: Int, index: Int? = nil) {
        lock.lock()
        let idx = index ?? active[id]
        active.removeValue(forKey: id)
        if let idx, idx < plan.count { plan[idx].tries += 1 }
        let tries = idx.map { plan[$0].tries } ?? 3
        lock.unlock()
        guard let idx, idx < plan.count else { return }
        if tries > 3 {
            switchIfPossible()
            return
        }
        let pool = usable.isEmpty ? candidates : usable
        if let current = segURL[idx], let pos = pool.firstIndex(of: current) {
            segURL[idx] = pool[(pos + 1) % pool.count]
        } else {
            segURL[idx] = pool.first ?? candidates[0]
        }
        spawn(idx)
    }

    // MARK: - 收尾 / 换线

    private func completeFile() {
        guard !finished else { return }
        try? handle?.close()
        handle = nil
        guard let destination else { return }
        let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? Int64) ?? 0
        let expect = expectedTotal > 0 ? expectedTotal : total
        if expect > 0, size != expect {
            switchIfPossible()
            return
        }
        // 并行拼出来的包再验一遍内容，不对就退回单线路老老实实下一遍
        if let validator, !validator(destination) {
            if !retriedSingle {
                retriedSingle = true
                restartSingle()
            } else {
                finish(.failure(FastDownloadError.badPayload))
            }
            return
        }
        finish(.success(destination))
    }

    /// 并行拼包校验不过时：清干净，改用第一条线路单连接重下
    private func restartSingle() {
        watchdog?.cancel()
        watchdog = nil
        session?.invalidateAndCancel()
        session = nil
        try? handle?.close()
        handle = nil
        if let destination { try? FileManager.default.removeItem(at: destination) }
        lock.lock()
        got = 0
        plan = []
        active = [:]
        segURL = [:]
        remaining = 0
        singleID = nil
        lock.unlock()
        switching = false
        lastData = Date()
        attemptStart = Date()
        guard let url = candidates.first else {
            finish(.failure(FastDownloadError.noSource))
            return
        }
        routeLabel = "\(describe(url)) · 单线程补下"
        onRoute?(routeLabel)
        startSingle(url: url)
    }

    /// 整体太慢或者卡住：换下一条线路重下
    private func switchIfPossible() {
        lock.lock()
        if finished || cancelled || switching {
            lock.unlock()
            return
        }
        switching = true
        lock.unlock()

        watchdog?.cancel()
        watchdog = nil
        session?.invalidateAndCancel()
        session = nil
        try? handle?.close()
        handle = nil
        if let destination { try? FileManager.default.removeItem(at: destination) }

        attemptIndex += 1
        got = 0
        plan = []
        active = [:]
        segURL = [:]
        remaining = 0
        lastData = Date()
        attemptStart = Date()

        guard attemptIndex < candidates.count else {
            finish(.failure(FastDownloadError.stalled))
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.cancelled else { return }
            self.switching = false
            self.startAttempt()
        }
    }

    /// 最后一条线路卡住时不再整体重来，只把没下完的分段重新挂上，已经下来的部分保留
    private func retryRemaining() {
        lock.lock()
        if finished || cancelled || switching { lock.unlock(); return }
        switching = true
        lock.unlock()
        session?.invalidateAndCancel()
        session = nil
        active = [:]
        let s = makeSession()
        session = s
        var left = 0
        for i in 0..<plan.count where plan[i].filled < plan[i].length {
            plan[i].tries = 0
            left += 1
            spawn(i)
        }
        remaining = left
        DispatchQueue.main.async { [weak self] in self?.switching = false }
        if left == 0 { completeFile() }
    }

    private func startWatchdog() {
        watchdog?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "island.update.watchdog"))
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self, !self.finished, !self.cancelled else { return }
            if Date().timeIntervalSince(self.lastData) > ReleaseDownloader.stallSeconds {
                self.lastData = Date()
                if self.attemptIndex + 1 < self.candidates.count {
                    self.switchIfPossible()
                } else {
                    self.retryRemaining()
                }
                return
            }
            // 明显偏慢时只有在还有别的可用线路时才换线；只剩一条就老老实实下完，
            // 不然会陷入「刚下一会儿就重来」的死循环，平均速度永远上不去
            let elapsed = Date().timeIntervalSince(self.attemptStart)
            if elapsed > 8, self.attemptIndex + 1 < self.candidates.count {
                let avg = Double(self.got) / elapsed
                if avg < ReleaseDownloader.slowBytesPerSec {
                    self.switchIfPossible()
                }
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