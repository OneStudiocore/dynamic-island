import Foundation

// MARK: - 神经网络引擎（ANE）模型：从国内镜像挑完整的 CoreML 仓库 → 下载到外置盘 → 岛内点亮闪电

/// 镜像里一个「文件齐全、能装」的 CoreML 仓库
struct ANECatalogItem: Identifiable, Equatable {
    var id: String { repo }
    var repo: String            // 作者/仓库名
    var params: String          // 从名字里认出来的参数量，"2B" / ""
    var bytes: Int64            // 整包大小
    var fileCount: Int
    var downloads: Int
    var isChat: Bool            // 名字看着像对话模型

    var paramsText: String { params.isEmpty ? L("参数未知") : params }

    /// 仓库名太乱，统一归纳成「哪家 / 第几版 / 多大」
    var identity: ANEIdentity { ANEModelStore.identify(repo) }
    var title: String { identity.title }
    var kindText: String { identity.kind }
}

/// 把乱七八糟的仓库名归纳成一句人话：Qwen3 · 0.6B · 嵌入
struct ANEIdentity: Equatable {
    var family: String = ""     // "Qwen3" / "Llama 3.2" / "Whisper"
    var params: String = ""     // "0.6B"
    var kind: String = "对话"    // 对话 / 嵌入 / 语音识别 / 图像生成 / 视觉 / 其他

    var title: String {
        var parts: [String] = []
        if !family.isEmpty { parts.append(family) }
        if !params.isEmpty { parts.append(params) }
        if parts.isEmpty { return L("参数未知") }
        return parts.joined(separator: " · ")
    }
}

/// 一个已经落在盘上的 CoreML（ANE 可跑）模型
struct ANEModelEntry: Identifiable, Equatable, Codable {
    var id: String { repo }
    var sourceModel: String   // 镜像仓库名
    var repo: String          // huggingface 仓库
    var params: String
    var dir: String           // 落盘目录
    var bytes: Int64
    var addedAt: Date
    /// 只有真的解出 mlpackage / mlmodelc 才算能跑
    var ready: Bool

    var paramsText: String { params.isEmpty ? L("参数未知") : params }
}

/// 一次拉取任务的状态
struct ANEInstallJob: Equatable {
    enum Stage: String {
        case fetching, downloading, verifying, failed, cancelled, done
    }
    var stage: Stage = .fetching
    var progress: Double = 0
    var speed: Double = 0      // 字节/秒，实时滚动
    var text: String = ""
    var repo: String = ""
}

@MainActor
final class ANEModelStore: ObservableObject {
    static let shared = ANEModelStore()

    @Published private(set) var catalog: [ANECatalogItem] = []
    @Published private(set) var entries: [ANEModelEntry] = []
    @Published private(set) var jobs: [String: ANEInstallJob] = [:]
    @Published private(set) var catalogScanning = false
    @Published private(set) var catalogText = ""
    @Published private(set) var catalogScannedAt: Date?

    /// 每个仓库的下载任务，留着手柄才能「随时掐掉」
    private var installTasks: [String: Task<Void, Never>] = [:]

    /// 模型一律放外置盘；盘没挂时退回应用数据目录，并在 UI 上如实说明
    static let preferredRoot = "/Volumes/macos/DynamicIsland/ANE"

    var root: URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: "/Volumes/macos") {
            return URL(fileURLWithPath: Self.preferredRoot, isDirectory: true)
        }
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("DynamicIsland/ANE", isDirectory: true)
    }

    var rootIsExternal: Bool { root.path.hasPrefix("/Volumes/") }

    private var dataURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                           in: .userDomainMask).first!
        return base.appendingPathComponent("DynamicIsland/ane-models.json")
    }

    private let mirror = URL(string: "https://hf-mirror.com")!

    init() {
        load()
    }

    // MARK: 记录

    func load() {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: dataURL),
              let list = try? dec.decode([ANEModelEntry].self, from: data) else { return }
        entries = list.map { e in
            var e = e
            e.ready = Self.hasRunnablePackage(at: e.dir)
            return e
        }
    }

    private func save() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(entries) {
            try? FileManager.default.createDirectory(at: dataURL.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? data.write(to: dataURL)
        }
    }

    static func hasRunnablePackage(at dir: String) -> Bool {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: dir) else { return false }
        return items.contains { $0.hasSuffix(".mlpackage") || $0.hasSuffix(".mlmodelc") }
    }

    // MARK: 对外查询

    /// 当前选的本地模型能不能改走 ANE：盘上得有一个参数量对得上的 ready 包
    func entry(for model: String) -> ANEModelEntry? {
        let want = Self.paramsToken(in: model)
        guard !want.isEmpty else { return nil }
        return entries.first { $0.ready && $0.params == want }
    }

    /// 这个模型有没有「对应参数的苹果格式模型」——没有就不该出现闪电
    func aneAvailable(for model: String) -> Bool {
        entry(for: model) != nil
    }

    /// 某个仓库是不是已经装过
    func entry(forRepo repo: String) -> ANEModelEntry? {
        entries.first { $0.repo == repo }
    }

    func job(for model: String) -> ANEInstallJob? { jobs[model] }

    // MARK: 扫描镜像

    /// 一次搜多个关键词，再逐个核对文件是否齐全（有缺文件的一律不列）
    func scanCatalog(force: Bool = false) {
        if catalogScanning { return }
        if !force, !catalog.isEmpty, let t = catalogScannedAt, Date().timeIntervalSince(t) < 600 {
            return
        }
        catalogScanning = true
        catalogText = L("正在搜索镜像里的 CoreML 仓库…")
        Task { await runCatalogScan() }
    }

    private func runCatalogScan() async {
        defer { catalogScanning = false }

        let queries = ["coreml", "coreml-llm", "mlpackage", "neural-engine", "ane"]
        var ids: [String] = []
        var seen = Set<String>()
        for q in queries {
            guard var comps = URLComponents(url: mirror.appendingPathComponent("api/models"),
                                            resolvingAgainstBaseURL: false) else { continue }
            comps.queryItems = [URLQueryItem(name: "search", value: q),
                                URLQueryItem(name: "limit", value: "100"),
                                URLQueryItem(name: "sort", value: "downloads"),
                                URLQueryItem(name: "direction", value: "-1")]
            guard let url = comps.url,
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { continue }
            for item in list {
                guard let id = item["id"] as? String else { continue }
                if id.lowercased().contains("dataset") { continue }
                if seen.insert(id).inserted { ids.append(id) }
            }
        }

        // 只核对前 160 个，够列一大页了，别让用户干等
        let probe = Array(ids.prefix(240))
        catalogText = L("正在核对文件完整性") + " 0/\(probe.count)…"

        var found: [ANECatalogItem] = []
        var finished = 0
        let width = 6
        var index = 0
        let mirrorURL = mirror
        await withTaskGroup(of: ANECatalogItem?.self) { group in
            func addNext() {
                guard index < probe.count else { return }
                let repo = probe[index]
                index += 1
                group.addTask { await Self.probeRepo(repo, mirror: mirrorURL) }
            }
            for _ in 0..<width { addNext() }
            for await result in group {
                finished += 1
                if let item = result { found.append(item) }
                let text = L("正在核对文件完整性") + " \(finished)/\(probe.count)…"
                await MainActor.run { self.catalogText = text }
                addNext()
            }
        }

        found.sort {
            if $0.isChat != $1.isChat { return $0.isChat }
            if $0.downloads != $1.downloads { return $0.downloads > $1.downloads }
            return $0.repo.localizedStandardCompare($1.repo) == .orderedAscending
        }
        catalog = found
        catalogScannedAt = Date()
        catalogText = found.isEmpty
            ? L("镜像里没找到文件齐全的 CoreML 包")
            : L("找到") + " \(found.count) " + L("个可下载的 CoreML 包")
    }

    /// 单个仓库核对：必须有 .mlpackage/.mlmodelc，且每个文件 size 都拿得到（清单不残缺）
    nonisolated static func probeRepo(_ repo: String, mirror: URL) async -> ANECatalogItem? {
        guard var c = URLComponents(url: mirror.appendingPathComponent("api/models/\(repo)"),
                                    resolvingAgainstBaseURL: false) else { return nil }
        c.queryItems = [URLQueryItem(name: "blobs", value: "true")]
        guard let url = c.url,
              let obj = await Self.fetchJSON(url),
              let siblings = obj["siblings"] as? [[String: Any]] else { return nil }

        var total: Int64 = 0
        var count = 0
        var hasPackage = false
        for s in siblings {
            guard let p = s["rfilename"] as? String else { continue }
            if p.hasSuffix(".gitattributes") || p.hasSuffix(".md") { continue }
            let size = (s["size"] as? Int64) ?? Int64((s["size"] as? Int) ?? 0)
            // 少一个 size 就说明清单不全，装下来大概率缺文件
            guard size > 0 else { return nil }
            total += size
            count += 1
            let low = p.lowercased()
            if low.contains(".mlpackage") || low.contains(".mlmodelc") { hasPackage = true }
        }
        guard hasPackage, count > 0, total > 0 else { return nil }

        let low = repo.lowercased()
        let chatWords = ["llm", "chat", "instruct", "qwen", "llama", "gemma", "phi",
                         "mistral", "smol", "gpt", "deepseek", "minicpm"]
        let isChat = chatWords.contains { low.contains($0) }
        let downloads = (obj["downloads"] as? Int) ?? 0
        return ANECatalogItem(repo: repo, params: paramsToken(in: repo), bytes: total,
                              fileCount: count, downloads: downloads, isChat: isChat)
    }

    /// 镜像偶尔会抽风，抓一次失败就再试一次
    nonisolated static func fetchJSON(_ url: URL, retries: Int = 1) async -> [String: Any]? {
        var attempt = 0
        while true {
            var req = URLRequest(url: url)
            req.timeoutInterval = 25
            req.setValue("DynamicIsland/ANE", forHTTPHeaderField: "User-Agent")
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return obj
            }
            if attempt >= retries { return nil }
            attempt += 1
        }
    }

    /// 从名字里认参数量：qwen2.5:0.5b / gemma2:2b / llama-3.2-3B-Instruct
    nonisolated static func paramsToken(in name: String) -> String {
        let lower = name.lowercased()
        let pattern = #"(\d+(?:\.\d+)?)\s*b"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return "" }
        let ns = lower as NSString
        let matches = re.matches(in: lower, range: NSRange(location: 0, length: ns.length))
        // 取最后一个匹配：名字里前面常有版本号（如 llama3.2-3b）
        guard let m = matches.last, m.numberOfRanges > 1 else { return "" }
        let num = ns.substring(with: m.range(at: 1))
        return num.uppercased() + "B"
    }

    /// 仓库名归纳：认家族、认版本号、认参数量、认用途
    nonisolated static func identify(_ name: String) -> ANEIdentity {
        let low = name.lowercased()
        let families: [(keys: [String], label: String)] = [
            (["qwen"], "Qwen"),
            (["tinyllama", "llama"], "Llama"),
            (["paligemma", "gemma"], "Gemma"),
            (["phi"], "Phi"),
            (["mixtral"], "Mixtral"),
            (["mistral"], "Mistral"),
            (["smollm", "smol"], "SmolLM"),
            (["deepseek"], "DeepSeek"),
            (["gpt-oss", "gpt"], "GPT"),
            (["minicpm"], "MiniCPM"),
            (["olmo"], "OLMo"),
            (["falcon"], "Falcon"),
            (["internvl"], "InternVL"),
            (["moondream"], "Moondream"),
            (["glm"], "GLM"),
            (["whisper"], "Whisper"),
            (["stable-diffusion", "sdxl", "diffusion"], "Stable Diffusion"),
            (["omniasr", "asr"], "ASR"),
        ]

        var family = ""
        // 品牌名和版本号之间要不要空格：Llama 3.2 / Gemma 4 有，Qwen3 / MiniCPM 没有
        let spaced = ["Llama", "Gemma", "Phi", "OLMo", "Falcon", "GLM", "Mistral", "Whisper"]
        for f in families {
            guard let key = f.keys.first(where: { low.contains($0) }) else { continue }
            let ver = versionAfter(key, in: low)
            let sep = (!ver.isEmpty && spaced.contains(f.label)) ? " " : ""
            family = f.label + sep + ver
            break
        }
        if family.isEmpty {
            // 认不出来就用仓库名里去掉平台后缀的部分顶上，别显示成一串路径
            var tail = low.split(separator: "/").last.map(String.init) ?? low
            for junk in ["-coreml", "_coreml", "-mlpackage", "-mlmodelc", "coreml", "ane", "mlpackage"] {
                tail = tail.replacingOccurrences(of: junk, with: " ")
            }
            tail = tail.replacingOccurrences(of: "-", with: " ")
                              .replacingOccurrences(of: "_", with: " ")
                              .trimmingCharacters(in: .whitespaces)
            family = tail.split(separator: " ").joined(separator: " ")
        }

        let kind: String
        if low.contains("embed") { kind = "嵌入" }
        else if low.contains("whisper") || low.contains("asr") { kind = "语音识别" }
        else if low.contains("diffusion") || low.contains("sdxl") || low.contains("stable-diffusion") { kind = "图像生成" }
        else if low.contains("tts") || low.contains("chatterbox") || low.contains("kokoro")
                || low.contains("voice") || low.contains("speech") { kind = "语音合成" }
        else if low.contains("vlm") || low.contains("paligemma") || low.contains("internvl")
                || low.contains("moondream") || low.contains("vision") { kind = "视觉" }
        else if low.contains("llm") || low.contains("chat") || low.contains("instruct")
                || low.contains("qwen") || low.contains("llama") || low.contains("gemma")
                || low.contains("phi") || low.contains("mistral") || low.contains("smol")
                || low.contains("gpt") || low.contains("deepseek") || low.contains("minicpm") { kind = "对话" }
        else { kind = "其他" }

        return ANEIdentity(family: family, params: paramsToken(in: low), kind: kind)
    }

    /// 家族关键词后面紧跟的版本号：qwen3 → 3、llama-3.2 → 3.2、gemma-4 → 4
    nonisolated static func versionAfter(_ key: String, in low: String) -> String {
        guard let r = low.range(of: key) else { return "" }
        var rest = low[r.upperBound...].drop(while: { $0 == "-" || $0 == "_" || $0 == "." || $0 == " " })
        if rest.first == "v" { rest = rest.dropFirst() }
        let digits = rest.prefix(while: { $0.isNumber || $0 == "." })
        let trimmed = digits.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        // 版本号不会太长，超过 3 位的当作别的数字（比如参数量）忽略
        return trimmed.count <= 3 && !trimmed.isEmpty ? trimmed : ""
    }

    // MARK: 安装（从镜像整仓拉下来）

    func install(_ item: ANECatalogItem) {
        let key = item.repo
        if jobs[key]?.stage == .downloading || jobs[key]?.stage == .fetching { return }
        jobs[key] = ANEInstallJob(stage: .fetching, progress: 0,
                                  text: L("正在读取仓库文件清单…"), repo: key)
        installTasks[key] = Task { [weak self] in
            await self?.runInstall(item)
            await MainActor.run { self?.installTasks[key] = nil }
        }
    }

    /// 用户在界面上点叉：立刻停止下载，并把半截文件清掉
    func cancelInstall(_ repo: String) {
        guard let job = jobs[repo], job.stage == .fetching
                || job.stage == .downloading || job.stage == .verifying else { return }
        installTasks[repo]?.cancel()
        installTasks[repo] = nil
        let dir = root.appendingPathComponent(sanitize(repo), isDirectory: true)
        Task {
            // 等下载任务真的松开文件，再删目录
            try? await Task.sleep(nanoseconds: 600_000_000)
            try? FileManager.default.removeItem(at: dir)
        }
        jobs[repo] = ANEInstallJob(stage: .cancelled, progress: 0,
                                   text: L("已取消，半截文件已清掉"), repo: repo)
    }

    func isInstalling(_ repo: String) -> Bool {
        guard let stage = jobs[repo]?.stage else { return false }
        return stage == .fetching || stage == .downloading || stage == .verifying
    }

    private func runInstall(_ item: ANECatalogItem) async {
        let key = item.repo
        do {
            try Task.checkCancellation()
            jobs[key]?.stage = .downloading
            let dir = root.appendingPathComponent(sanitize(item.repo), isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let sampler = ANESpeedSampler()
            let bytes = try await download(repo: item.repo, into: dir) { [weak self] frac, received, file in
                let now = sampler.mark(received)
                Task { @MainActor in
                    self?.jobs[key]?.progress = frac
                    if now > 0 { self?.jobs[key]?.speed = now }
                    self?.jobs[key]?.text = L("正在下载") + " " + file
                }
            }

            jobs[key]?.stage = .verifying
            let ready = Self.hasRunnablePackage(at: dir.path)
            let entry = ANEModelEntry(sourceModel: item.repo, repo: item.repo, params: item.params,
                                      dir: dir.path, bytes: bytes, addedAt: Date(), ready: ready)
            entries.removeAll { $0.repo == item.repo }
            entries.append(entry)
            save()
            jobs[key] = ANEInstallJob(stage: ready ? .done : .failed, progress: 1,
                                      text: ready ? L("已就绪，可在 AI 面板点闪电使用")
                                                  : L("下载完成但没找到 .mlpackage，不能跑"),
                                      repo: key)
        } catch is CancellationError {
            // 用户点了叉，状态上面已经写好了，这里只把半截目录清掉
            let dir = root.appendingPathComponent(sanitize(key), isDirectory: true)
            try? FileManager.default.removeItem(at: dir)
        } catch {
            if Task.isCancelled { return }
            jobs[key] = ANEInstallJob(stage: .failed, progress: 0,
                                      text: (error as? LocalizedError)?.errorDescription
                                            ?? error.localizedDescription,
                                      repo: key)
        }
    }

    /// 单文件下载：边下边报 0…1，支持中途取消
    private final class DownloadBox: @unchecked Sendable {
        var task: URLSessionDownloadTask?
    }

    nonisolated static func fetchFile(url: URL,
                                      to dest: URL,
                                      onFraction: @escaping (Double) -> Void) async throws {
        var req = URLRequest(url: url)
        req.timeoutInterval = 120
        req.setValue("DynamicIsland/ANE", forHTTPHeaderField: "User-Agent")
        let box = DownloadBox()
        let monitor = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                if Task.isCancelled { break }
                let f = box.task?.progress.fractionCompleted ?? 0
                if f > 0 { onFraction(f) }
            }
        }
        defer { monitor.cancel() }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let task = URLSession.shared.downloadTask(with: req) { tmp, resp, err in
                    if let err { cont.resume(throwing: err); return }
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    guard code == 200, let tmp else {
                        cont.resume(throwing: ANEError.message(L("下载失败")))
                        return
                    }
                    do {
                        if FileManager.default.fileExists(atPath: dest.path) {
                            try? FileManager.default.removeItem(at: dest)
                        }
                        try FileManager.default.moveItem(at: tmp, to: dest)
                        cont.resume()
                    } catch {
                        cont.resume(throwing: error)
                    }
                }
                box.task = task
                task.resume()
            }
        } onCancel: {
            box.task?.cancel()
        }
        onFraction(1)
    }

    /// 下载整个仓库到目录，回调 0…1 的进度
    /// 真正的 IO 在 ANERepoDownloader 里跑（非主线程），这里只负责转发
    private func download(repo: String,
                          into dir: URL,
                          progress: @escaping (Double, Int64, String) -> Void) async throws -> Int64 {
        try await ANERepoDownloader.download(repo: repo, mirror: mirror, into: dir, progress: progress)
    }

    func remove(_ entry: ANEModelEntry) {
        try? FileManager.default.removeItem(atPath: entry.dir)
        entries.removeAll { $0.id == entry.id }
        jobs[entry.repo] = nil
        save()
    }

    private func sanitize(_ name: String) -> String {
        name.replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: " ", with: "-")
    }
}

enum ANEError: LocalizedError {
    case message(String)
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case .message(let s): return s
        case .unsupported(let s): return s
        }
    }
}


/// 仓库下载器：整段跑在非主线程，多个文件并发，按字节回报总进度
enum ANERepoDownloader {
    struct FileRef { let path: String; let size: Int64 }

    static func download(repo: String,
                         mirror: URL,
                         into dir: URL,
                         progress: @escaping (Double, Int64, String) -> Void) async throws -> Int64 {
        var comps = URLComponents(url: mirror.appendingPathComponent("api/models/\(repo)"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "blobs", value: "true")]
        let (data, _) = try await URLSession.shared.data(from: comps.url!)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let siblings = obj["siblings"] as? [[String: Any]] else {
            throw ANEError.message(L("拿不到仓库文件清单"))
        }
        // 大文件先下，小文件靠并发补，别让一串短请求把速度拖到几 KB
        let files: [FileRef] = siblings.compactMap { s in
            guard let p = s["rfilename"] as? String else { return nil }
            let size = (s["size"] as? Int64) ?? Int64((s["size"] as? Int) ?? 0)
            return FileRef(path: p, size: size)
        }.filter { !$0.path.hasSuffix(".md") && !$0.path.hasSuffix(".gitattributes") }
            .sorted { $0.size > $1.size }

        let total = max(1, files.reduce(Int64(0)) { $0 + $1.size })
        let meter = ANEMeter(total: total, onUpdate: progress)

        try await withThrowingTaskGroup(of: Void.self) { group in
            var next = 0
            let width = 6
            let mirrorBase = mirror

            func addOne() {
                guard next < files.count else { return }
                let idx = next
                let f = files[next]
                next += 1
                group.addTask {
                    try Task.checkCancellation()
                    let dest = dir.appendingPathComponent(f.path)
                    try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(),
                                                            withIntermediateDirectories: true)
                    let url = mirrorBase.appendingPathComponent("\(repo)/resolve/main/\(f.path)")
                    try await ANEFileFetch.download(url, to: dest) { frac in
                        meter.set(index: idx, fraction: frac, size: f.size, path: f.path)
                    }
                    meter.done(index: idx, size: f.size, path: f.path)
                    // CoreML 仓库常把 .mlpackage 打成 zip，落地就解，省得用户自己解压
                    if dest.pathExtension.lowercased() == "zip" {
                        let p = Process()
                        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
                        p.arguments = ["-oq", dest.path, "-d", dir.path]
                        try? p.run()
                        p.waitUntilExit()
                        if p.terminationStatus == 0 {
                            try? FileManager.default.removeItem(at: dest)
                        }
                    }
                }
            }

            for _ in 0..<width { addOne() }
            while try await group.next() != nil {
                addOne()
            }
        }
        let done = meter.completedBytes()
        progress(1, done, "")
        return done
    }
}

/// 进度计量：并发下载时把每个文件的已收字节汇总成一个总百分比（不做 IO，纯计数）
final class ANEMeter: @unchecked Sendable {
    private let total: Int64
    private let onUpdate: (Double, Int64, String) -> Void
    private let lock = NSLock()
    private var fractions: [Int: Double] = [:]
    private var sizes: [Int: Int64] = [:]
    private var lastEmit: CFAbsoluteTime = 0
    private var lastPath: String = ""

    init(total: Int64, onUpdate: @escaping (Double, Int64, String) -> Void) {
        self.total = total
        self.onUpdate = onUpdate
    }

    func set(index: Int, fraction: Double, size: Int64, path: String) {
        lock.lock()
        sizes[index] = size
        fractions[index] = max(0, min(1, fraction))
        let sum = fractions.reduce(0.0) { $0 + $1.value * Double(sizes[$1.key] ?? 0) }
        let frac = min(0.99, max(0, sum / Double(total)))
        let now = CFAbsoluteTimeGetCurrent()
        // 每块数据都回调会把主线程刷爆，限到每 120ms 一次
        let shouldEmit = now - lastEmit > 0.2
        if shouldEmit { lastEmit = now; lastPath = path }
        let bytes = Int64(max(0, min(sum, Double(total))))
        lock.unlock()
        if shouldEmit { onUpdate(frac, bytes, lastPath) }
    }

    func done(index: Int, size: Int64, path: String) {
        lock.lock()
        sizes[index] = size
        fractions[index] = 1
        let sum = fractions.reduce(0.0) { $0 + $1.value * Double(sizes[$1.key] ?? 0) }
        let frac = min(0.99, max(0, sum / Double(total)))
        let bytes = Int64(max(0, min(sum, Double(total))))
        lock.unlock()
        onUpdate(frac, bytes, path)
    }

    func completedBytes() -> Int64 {
        lock.lock(); defer { lock.unlock() }
        let sum = fractions.reduce(0.0) { $0 + $1.value * Double(sizes[$1.key] ?? 0) }
        return Int64(max(0, min(sum, Double(total))))
    }
}

/// 单文件下载：带 delegate 的 download(for:) 拿逐块进度，取消时也能立刻停
final class ANEFileFetch: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var onProgress: (@Sendable (Double) -> Void)?

    static func download(_ url: URL,
                         to dest: URL,
                         onProgress: @escaping @Sendable (Double) -> Void) async throws {
        var req = URLRequest(url: url)
        req.timeoutInterval = 60
        req.setValue("DynamicIsland/ANE", forHTTPHeaderField: "User-Agent")
        let holder = ANEFileFetch()
        holder.onProgress = onProgress
        let (tmp, resp) = try await URLSession.shared.download(for: req, delegate: holder)
        guard (resp as? HTTPURLResponse)?.statusCode ?? 0 == 200 else {
            throw ANEError.message(L("下载失败") + "：" + url.lastPathComponent)
        }
        if FileManager.default.fileExists(atPath: dest.path) {
            try? FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.moveItem(at: tmp, to: dest)
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }
}


/// 下载速度采样：每 0.5 秒算一次瞬时速度，避免数字乱跳
final class ANESpeedSampler: @unchecked Sendable {
    private let lock = NSLock()
    private var lastBytes: Int64 = 0
    private var lastTime: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var smooth: Double = 0

    func mark(_ bytes: Int64) -> Double {
        lock.lock(); defer { lock.unlock() }
        let now = CFAbsoluteTimeGetCurrent()
        let dt = now - lastTime
        guard dt >= 0.5 else { return smooth }
        let delta = max(0, bytes - lastBytes)
        let instant = Double(delta) / dt
        smooth = smooth == 0 ? instant : smooth * 0.6 + instant * 0.4
        lastBytes = bytes
        lastTime = now
        return smooth
    }
}
