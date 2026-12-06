import Foundation

// MARK: - 神经网络引擎（ANE）模型：扫描本机已有模型 → 从国内镜像拉同参数的 CoreML 版

/// 本机已经下载好的一个模型（Ollama / LM Studio / 外置盘里的 gguf）
struct LocalModelInfo: Identifiable, Equatable {
    var id: String            // 唯一键：ollama 用 tag，其余用路径
    var name: String          // 显示名
    var source: String        // Ollama / LM Studio / 外置盘
    var params: String        // "2B" / "7B" / "" 认不出
    var bytes: Int64
    var path: String

    var paramsText: String { params.isEmpty ? L("参数未知") : params }
}

/// 一个已经落在盘上的 CoreML（ANE 可跑）模型
struct ANEModelEntry: Identifiable, Equatable, Codable {
    var id: String { sourceModel }
    var sourceModel: String   // 对应的本机模型，例如 gemma2:2b
    var repo: String          // huggingface 仓库
    var params: String
    var dir: String           // 落盘目录
    var bytes: Int64
    var addedAt: Date
    /// 只有真的解出 mlpackage / mlmodelc 才算能跑
    var ready: Bool
}

/// 一次拉取任务的状态
struct ANEInstallJob: Equatable {
    enum Stage: String {
        case searching, downloading, verifying, failed, done
    }
    var stage: Stage = .searching
    var progress: Double = 0
    var text: String = ""
    var repo: String = ""
}

@MainActor
final class ANEModelStore: ObservableObject {
    static let shared = ANEModelStore()

    @Published private(set) var locals: [LocalModelInfo] = []
    @Published private(set) var entries: [ANEModelEntry] = []
    @Published private(set) var jobs: [String: ANEInstallJob] = [:]
    @Published private(set) var scanning = false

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
        rescan()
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

    func entry(for model: String) -> ANEModelEntry? {
        entries.first { $0.sourceModel == model && $0.ready }
    }

    /// 这个模型有没有「对应参数的苹果格式模型」——没有就不该出现闪电
    func aneAvailable(for model: String) -> Bool {
        entry(for: model) != nil
    }

    func job(for model: String) -> ANEInstallJob? { jobs[model] }

    // MARK: 扫描本机模型

    func rescan() {
        scanning = true
        let list = Self.scanLocalModels()
        locals = list
        scanning = false
    }

    nonisolated static func scanLocalModels() -> [LocalModelInfo] {
        var out: [LocalModelInfo] = []
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser

        // 1) Ollama：本机装法不止一种，尽量都找一遍
        //    （有人把 OLLAMA_MODELS 指到外置盘，那就只有那份 manifests 才是真的）
        var manifestRoots: [URL] = [home.appendingPathComponent(".ollama/models/manifests")]
        if let env = ProcessInfo.processInfo.environment["OLLAMA_MODELS"], !env.isEmpty {
            manifestRoots.append(URL(fileURLWithPath: env).appendingPathComponent("manifests"))
        }
        manifestRoots.append(URL(fileURLWithPath: "/Volumes/macos/manifests"))
        manifestRoots.append(URL(fileURLWithPath: "/Volumes/macos/models/manifests"))
        for manifests in manifestRoots where fm.fileExists(atPath: manifests.path) {
        if let en = fm.enumerator(at: manifests, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let url as URL in en {
                guard url.pathExtension.isEmpty else { continue }
                guard let data = try? Data(contentsOf: url),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let layers = obj["layers"] as? [[String: Any]] else { continue }
                // 文件名就是 tag
                let tag = url.lastPathComponent
                // 真正的模型名在倒数第二级目录
                let name = url.deletingLastPathComponent().lastPathComponent
                let modelID = name.contains(":") ? name : "\(name):\(tag)"
                var bytes: Int64 = 0
                for l in layers {
                    if let size = l["size"] as? Int64 { bytes += size }
                    else if let size = l["size"] as? Int { bytes += Int64(size) }
                }
                out.append(LocalModelInfo(id: modelID, name: modelID, source: "Ollama",
                                          params: paramsToken(in: modelID),
                                          bytes: bytes, path: url.path))
            }
        }

        }

        // 2) LM Studio
        let lmDirs = [home.appendingPathComponent(".lmstudio/models"),
                      home.appendingPathComponent(".cache/lm-studio/models")]
        for dir in lmDirs {
            if let en = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) {
                for case let url as URL in en where url.pathExtension.lowercased() == "gguf" {
                    let name = url.deletingPathExtension().lastPathComponent
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    out.append(LocalModelInfo(id: url.path, name: name, source: "LM Studio",
                                              params: paramsToken(in: name),
                                              bytes: Int64(size), path: url.path))
                }
            }
        }

        // 3) 外置盘里自己存的 gguf（只扫三层，别把整块盘翻一遍）
        for base in ["/Volumes/macos/Models", "/Volumes/macos/GGUF"] {
            guard fm.fileExists(atPath: base) else { continue }
            let keys: [URLResourceKey] = [.fileSizeKey]
            if let en = fm.enumerator(at: URL(fileURLWithPath: base),
                                      includingPropertiesForKeys: keys,
                                      options: [.skipsHiddenFiles]) {
                for case let url as URL in en where url.pathExtension.lowercased() == "gguf" {
                    let depth = url.pathComponents.count - URL(fileURLWithPath: base).pathComponents.count
                    guard depth <= 3 else { continue }
                    let name = url.deletingPathExtension().lastPathComponent
                    let size = (try? url.resourceValues(forKeys: Set(keys)).fileSize) ?? 0
                    out.append(LocalModelInfo(id: url.path, name: name, source: L("外置盘"),
                                              params: paramsToken(in: name),
                                              bytes: Int64(size), path: url.path))
                }
            }
        }

        // 去重（同一 tag 只留一条）+ 按名字排序
        var seen = Set<String>()
        return out
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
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

    // MARK: 安装（从镜像拉 CoreML 版）

    func install(_ local: LocalModelInfo) {
        let key = local.id
        if jobs[key]?.stage == .downloading { return }
        jobs[key] = ANEInstallJob(stage: .searching, progress: 0,
                                  text: L("正在镜像里找同参数的 CoreML 模型…"))
        Task { await runInstall(local) }
    }

    private func runInstall(_ local: LocalModelInfo) async {
        let key = local.id
        do {
            guard !local.params.isEmpty else {
                throw ANEError.message(L("名字里认不出参数量，没法匹配同参数的苹果格式模型"))
            }
            let repo = try await findRepo(for: local)
            jobs[key]?.repo = repo
            jobs[key]?.stage = .downloading

            let dir = root.appendingPathComponent(sanitize(local.name), isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let bytes = try await download(repo: repo, into: dir) { [weak self] frac, file in
                Task { @MainActor in
                    self?.jobs[key]?.progress = frac
                    self?.jobs[key]?.text = L("正在下载") + " " + file
                }
            }

            jobs[key]?.stage = .verifying
            let ready = Self.hasRunnablePackage(at: dir.path)
            let entry = ANEModelEntry(sourceModel: local.id, repo: repo, params: local.params,
                                      dir: dir.path, bytes: bytes, addedAt: Date(), ready: ready)
            entries.removeAll { $0.sourceModel == local.id }
            entries.append(entry)
            save()
            jobs[key] = ANEInstallJob(stage: ready ? .done : .failed, progress: 1,
                                      text: ready ? L("已就绪，可在 AI 面板点闪电使用")
                                                  : L("下载完成但没找到 .mlpackage，不能跑"),
                                      repo: repo)
        } catch {
            jobs[key] = ANEInstallJob(stage: .failed, progress: 0,
                                      text: (error as? LocalizedError)?.errorDescription
                                            ?? error.localizedDescription,
                                      repo: jobs[key]?.repo ?? "")
        }
    }

    /// 在镜像里找：同参数 + CoreML/ANE 关键字
    private func findRepo(for local: LocalModelInfo) async throws -> String {
        let base = local.name
            .replacingOccurrences(of: ":latest", with: "")
            .components(separatedBy: CharacterSet(charactersIn: ":/")).first ?? local.name
        let family = base.components(separatedBy: CharacterSet(charactersIn: "-_.")).first ?? base
        var query = URLComponents(url: mirror.appendingPathComponent("api/models"), resolvingAgainstBaseURL: false)!
        query.queryItems = [URLQueryItem(name: "search", value: family),
                            URLQueryItem(name: "limit", value: "100")]
        let (data, _) = try await URLSession.shared.data(from: query.url!)
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw ANEError.message(L("镜像接口没返回可解析的列表"))
        }
        let paramKey = local.params.lowercased()          // "2b"
        let candidates = list.compactMap { $0["id"] as? String }.filter { id in
            let low = id.lowercased()
            let ane = low.contains("coreml") || low.contains("ane") || low.contains("neural")
            let same = low.contains(paramKey) || low.contains(paramKey.replacingOccurrences(of: "b", with: "B").lowercased())
            let familyHit = low.contains(family.lowercased())
            return ane && same && familyHit
        }
        guard let best = candidates.first else {
            throw ANEError.message(L("镜像里没有 \(local.params) 的 CoreML 版本"))
        }
        return best
    }

    /// 下载整个仓库到目录，回调 0…1 的进度
    private func download(repo: String,
                          into dir: URL,
                          progress: @escaping (Double, String) -> Void) async throws -> Int64 {
        var comps = URLComponents(url: mirror.appendingPathComponent("api/models/\(repo)"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "blobs", value: "true")]
        let (data, _) = try await URLSession.shared.data(from: comps.url!)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let siblings = obj["siblings"] as? [[String: Any]] else {
            throw ANEError.message(L("拿不到仓库文件清单"))
        }
        struct FileRef { let path: String; let size: Int64 }
        let files: [FileRef] = siblings.compactMap { s in
            guard let p = s["rfilename"] as? String else { return nil }
            let size = (s["size"] as? Int64) ?? Int64((s["size"] as? Int) ?? 0)
            return FileRef(path: p, size: size)
        }.filter { !$0.path.hasSuffix(".md") && !$0.path.hasSuffix(".gitattributes") }

        let total = max(1, files.reduce(Int64(0)) { $0 + $1.size })
        var done: Int64 = 0
        for f in files {
            let dest = dir.appendingPathComponent(f.path)
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let url = mirror.appendingPathComponent("\(repo)/resolve/main/\(f.path)")
            let (tmp, resp) = try await URLSession.shared.download(from: url)
            guard (resp as? HTTPURLResponse)?.statusCode ?? 0 == 200 else {
                throw ANEError.message(L("下载失败") + "：" + f.path)
            }
            if FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: tmp, to: dest)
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
            done += f.size
            progress(min(0.99, Double(done) / Double(total)), f.path)
        }
        progress(1, "")
        return done
    }

    func remove(_ entry: ANEModelEntry) {
        try? FileManager.default.removeItem(atPath: entry.dir)
        entries.removeAll { $0.id == entry.id }
        jobs[entry.sourceModel] = nil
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
