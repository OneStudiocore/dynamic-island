import Foundation
import Combine

/// 用 Ollama 的 /api/pull 真下载模型：进度、速度、剩余时间都来自流式返回的 total/completed。
/// 单例，向导关掉之后后台继续跑。
@MainActor
final class ModelPullService: ObservableObject {
    static let shared = ModelPullService()

    @Published var model = ""
    @Published var statusText = ""
    @Published var progress: Double = 0
    @Published var etaText = ""
    @Published var speedText = ""
    @Published var bytesText = ""
    @Published var isRunning = false
    @Published var finished = false
    @Published var errorText = ""

    private var task: Task<Void, Never>?
    private var lastCompleted: Int64 = 0
    private var lastDate = Date()
    private var smoothSpeed: Double = 0

    /// 向导里列出来的「可以现在下」的模型
    struct CatalogModel: Hashable, Identifiable {
        let name: String
        let size: String
        let note: String
        /// 能勉强启动的统一内存下限（GB）；低于它基本跑不动
        let minimumMemoryGB: Int
        /// 舒适运行（不频繁 swap）的建议内存（GB）
        let recommendedMemoryGB: Int
        /// 参数量级（B），用于在同档里挑更大的推荐模型
        let rank: Int

        var id: String { name }
    }

    static let catalog: [CatalogModel] = [
        .init(name: "qwen3:8b", size: "约 5.2 GB", note: "中文最稳，通用全能",
              minimumMemoryGB: 8, recommendedMemoryGB: 16, rank: 8),
        .init(name: "gemma3:4b", size: "约 3.3 GB", note: "轻快、省内存",
              minimumMemoryGB: 8, recommendedMemoryGB: 8, rank: 4),
        .init(name: "deepseek-r1:8b", size: "约 5.0 GB", note: "推理更强",
              minimumMemoryGB: 8, recommendedMemoryGB: 16, rank: 8),
        .init(name: "gemma3:12b", size: "约 8.1 GB", note: "更聪明，适合大内存",
              minimumMemoryGB: 16, recommendedMemoryGB: 24, rank: 12)
    ]

    private var endpoint: String {
        let raw = UserDefaults.standard.string(forKey: "llamaEndpoint") ?? AppEndpoints.ollamaDefault
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasSuffix("/") { s.removeLast() }
        return s
    }

    func pull(_ name: String) {
        guard !isRunning else { return }
        model = name
        statusText = L("正在联系 Ollama…")
        progress = 0
        etaText = L("正在计算剩余时间…")
        speedText = ""
        bytesText = ""
        finished = false
        errorText = ""
        isRunning = true
        lastCompleted = 0
        lastDate = Date()
        smoothSpeed = 0

        guard let url = URL(string: endpoint + "/api/pull") else {
            fail(L("接口地址无效"))
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let sessionCfg = URLSessionConfiguration.default
        sessionCfg.timeoutIntervalForRequest = 30
        sessionCfg.timeoutIntervalForResource = 3600 * 6
        let session = URLSession(configuration: sessionCfg)
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["model": name, "stream": true])

        task = Task { [weak self] in
            do {
                let (bytes, resp) = try await session.bytes(for: req)
                guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
                    await MainActor.run { self?.fail(L("Ollama 没有接受这个下载请求")) }
                    return
                }
                for try await line in bytes.lines {
                    if Task.isCancelled { return }
                    guard let data = line.data(using: .utf8),
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                    await MainActor.run { self?.handle(obj) }
                }
                await MainActor.run { self?.completeIfNeeded() }
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled { return }
                await MainActor.run { self?.fail(error.localizedDescription) }
            }
        }
    }

    private func handle(_ obj: [String: Any]) {
        let status = obj["status"] as? String ?? ""
        if status == "success" {
            statusText = L("完成")
            progress = 1
            etaText = ""
            speedText = ""
            bytesText = ""
            finished = true
            isRunning = false
            // 让 100% 停两秒再收起进度条
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await MainActor.run { if self?.finished == true { self?.clear() } }
            }
            return
        }
        if let err = obj["error"] as? String {
            fail(err)
            return
        }

        // 状态文案：pulling manifest / verifying sha256 / downloading …
        switch status {
        case "pulling manifest": statusText = L("读取模型清单…")
        case "verifying sha256 digest": statusText = L("校验文件…")
        case "writing manifest": statusText = L("写入清单…")
        case "removing any unused layers": statusText = L("清理旧文件…")
        default:
            statusText = L("正在下载")
        }

        let total = (obj["total"] as? NSNumber)?.int64Value ?? 0
        let completed = (obj["completed"] as? NSNumber)?.int64Value ?? 0
        guard total > 0 else { return }

        progress = min(0.999, Double(completed) / Double(total))
        bytesText = OllamaInstaller.sizeText(completed) + " / " + OllamaInstaller.sizeText(total)

        let now = Date()
        let dt = now.timeIntervalSince(lastDate)
        if dt > 0.4, completed > lastCompleted {
            let inst = Double(completed - lastCompleted) / dt
            smoothSpeed = smoothSpeed == 0 ? inst : smoothSpeed * 0.75 + inst * 0.25
            lastCompleted = completed
            lastDate = now
            speedText = OllamaInstaller.sizeText(Int64(max(0, smoothSpeed))) + "/s"
            if smoothSpeed > 100_000 {
                etaText = L("剩余约") + " " + OllamaInstaller.durationText(Double(total - completed) / smoothSpeed)
            } else {
                etaText = L("正在计算剩余时间…")
            }
        }
    }

    private func completeIfNeeded() {
        guard isRunning else { return }
        isRunning = false
        if progress >= 0.999 { finished = true; progress = 1 }
    }

    private func fail(_ why: String) {
        isRunning = false
        errorText = why
        statusText = L("下载失败")
        etaText = ""
        speedText = ""
    }

    /// 用户中途取消：断开流式请求，Ollama 会保留已下好的分片
    func cancel() {
        guard isRunning else { return }
        task?.cancel()
        task = nil
        isRunning = false
        finished = false
        statusText = ""
        etaText = ""
        speedText = ""
        bytesText = ""
        errorText = ""
        model = ""
        progress = 0
    }

    func clear() {
        model = ""
        statusText = ""
        progress = 0
        etaText = ""
        speedText = ""
        bytesText = ""
        finished = false
        errorText = ""
    }
}
