import Foundation
import Combine

/// 从厂商的 OpenAI 兼容端点实时拉模型清单（GET /models），只读不回写。
/// 各家返回结构不完全一样，这里统一收成 [String]。
enum CloudModelCatalog {

    struct Result {
        var models: [String]
        /// 被过滤掉的非对话模型数量（embedding / tts / 图像 之类）
        var hiddenCount: Int
    }

    /// 一次拉取的界面状态，由 IslandModel 持有，设置页与岛内下拉共用同一份
    struct State: Equatable {
        var models: [String] = []
        var hidden = 0
        var loading = false
        var errorText = ""
        var fetchedAt: Date?
    }

    enum Failure: LocalizedError {
        case badURL, noKey, http(Int), empty, network(String)

        var errorDescription: String? {
            switch self {
            case .badURL: return L("接口地址无效")
            case .noKey: return L("还没填 API Key")
            case .http(let c): return "HTTP \(c)"
            case .empty: return L("厂商没有返回模型列表")
            case .network(let m): return m
            }
        }
    }

    private static let nonChat = [
        "embedding", "embed", "moderation", "whisper", "tts", "speech",
        "audio", "image", "dall-e", "dalle", "rerank", "babbage", "davinci",
        "curie", "ada", "vision-preview-embedding"
    ]

    static func fetch(_ p: CloudProvider) async throws -> Result {
        let base = p.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var url = URL(string: base) else { throw Failure.badURL }
        // 有的用户只填到域名，补 /v1
        if url.path.isEmpty || url.path == "/" { url.appendPathComponent("v1") }
        url.appendPathComponent("models")

        let key = p.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw Failure.noKey }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw Failure.network(L("没有网络响应")) }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 { throw Failure.network(L("API Key 被拒绝（401）")) }
            if http.statusCode == 403 { throw Failure.network(L("这个 Key 没有列模型的权限（403）")) }
            if http.statusCode == 404 { throw Failure.network(L("这个地址没有 /models 接口（404）")) }
            throw Failure.http(http.statusCode)
        }

        let ids = parse(data)
        guard !ids.isEmpty else { throw Failure.empty }

        let chat = ids.filter { id in
            let low = id.lowercased()
            return !nonChat.contains { low.contains($0) }
        }
        let kept = chat.isEmpty ? ids : chat
        return Result(models: kept, hiddenCount: ids.count - kept.count)
    }

    /// 兼容 {"data":[{"id"}]} / {"models":[{"name"}]} / ["xxx"]
    private static func parse(_ data: Data) -> [String] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return [] }

        var out: [String] = []
        if let arr = obj as? [String] {
            out = arr
        } else if let dict = obj as? [String: Any] {
            if let arr = dict["data"] as? [[String: Any]] {
                out = arr.compactMap { ($0["id"] as? String) ?? ($0["name"] as? String) }
            } else if let arr = dict["models"] as? [[String: Any]] {
                out = arr.compactMap {
                    // Gemini 原生：models/{publisher}/{name}
                    if let n = $0["name"] as? String {
                        return n.hasPrefix("models/") ? String(n.split(separator: "/").last ?? "") : n
                    }
                    return $0["id"] as? String
                }
            } else if let nested = (dict["data"] as? [String: Any])?["models"] as? [[String: Any]] {
                out = nested.compactMap { ($0["id"] as? String) ?? ($0["name"] as? String) }
            }
        }

        let cleaned = out
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        // 去重 + 稳定排序
        var seen = Set<String>()
        let unique = cleaned.filter { seen.insert($0.lowercased()).inserted }
        return unique.sorted { a, b in
            let al = a.lowercased(), bl = b.lowercased()
            if al.hasPrefix("gpt") != bl.hasPrefix("gpt") { return al.hasPrefix("gpt") }
            return al < bl
        }
    }
}

/// 拉取结果的本机缓存：下次启动先把上次从厂商拿到的真实清单摆出来，再在后台刷新。
/// 只缓存厂商返回过的名字，不存任何预设。
enum CloudModelsCache {
    private static let key = "cloud.models.cache"

    static func load() -> [String: [String]] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let map = try? JSONDecoder().decode([String: [String]].self, from: data)
        else { return [:] }
        return map
    }

    static func store(_ map: [String: [String]]) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    /// 用 host 做缓存键：同一个厂商换 Key 也不用重拉两次
    static func stamp(for baseURL: String) -> String {
        let host = URL(string: baseURL)?.host ?? baseURL
        return host.lowercased()
    }
}
