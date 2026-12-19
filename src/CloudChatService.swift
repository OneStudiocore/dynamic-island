import Foundation

// MARK: - 云端服务商数据模型

/// 一个可配置的云端 AI 服务商（全部走 OpenAI 兼容协议）
struct CloudProvider: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    /// OpenAI 兼容根地址，如 https://api.openai.com/v1
    var baseURL: String
    var apiKey: String
    /// 当前使用的模型名
    var model: String
    var enabled: Bool
    /// 来源预设 id，自定义为 nil
    var presetId: String?

    init(id: UUID = UUID(),
         name: String,
         baseURL: String,
         apiKey: String = "",
         model: String = "",
         enabled: Bool = true,
         presetId: String? = nil) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.enabled = enabled
        self.presetId = presetId
    }
}

/// 市面上主流厂商的一键添加模板（均提供 OpenAI 兼容端点）
struct CloudPreset: Identifiable {
    let id: String
    let name: String
    let baseURL: String
    let keyHint: String
    /// 该厂商申请 API Key 的控制台地址（卡片底部一键跳转）
    let keyURL: String
    /// 真实品牌 logo 文件名（Resources/logos 内，不含扩展名）
    let logoFile: String
    /// 公司品牌兜底图标（logo 加载失败时用）
    let brandIcon: String
    /// 模型能力图标
    let modelIcon: String
}

enum CloudPresets {
    static let all: [CloudPreset] = [
        .init(id: "openai", name: "OpenAI",
              baseURL: "https://api.openai.com/v1",
              keyHint: "sk-...",
              keyURL: "https://platform.openai.com/api-keys",
              logoFile: "openai", brandIcon: "sparkles", modelIcon: "brain"),
        .init(id: "deepseek", name: "DeepSeek 深度求索",
              baseURL: "https://api.deepseek.com/v1",
              keyHint: "sk-...",
              keyURL: "https://platform.deepseek.com/api_keys",
              logoFile: "deepseek", brandIcon: "magnifyingglass.circle", modelIcon: "bolt.fill"),
        .init(id: "gemini", name: "Google Gemini",
              baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
              keyHint: "AIza...",
              keyURL: "https://aistudio.google.com/app/apikey",
              logoFile: "gemini", brandIcon: "wand.and.stars", modelIcon: "camera.metering.matrix"),
        .init(id: "ark", name: "字节跳动",
              baseURL: "https://ark.cn-beijing.volces.com/api/v3",
              keyHint: "接入点 API Key",
              keyURL: "https://console.volcengine.com/ark/region:ark+cn-beijing/apiKey",
              logoFile: "doubao", brandIcon: "flame.fill", modelIcon: "capsule.portrait"),
        .init(id: "dashscope", name: "通义千问",
              baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
              keyHint: "sk-...",
              keyURL: "https://bailian.console.aliyun.com/?apiKey=1#/api-key",
              logoFile: "qwen", brandIcon: "text.bubble.fill", modelIcon: "quote.bubble"),
        .init(id: "zhipu", name: "智谱 GLM",
              baseURL: "https://open.bigmodel.cn/api/paas/v4",
              keyHint: "...",
              keyURL: "https://bigmodel.cn/usercenter/apikeys",
              logoFile: "zhipu", brandIcon: "grid.circle.fill", modelIcon: "function"),
        .init(id: "moonshot", name: "Kimi 月之暗面",
              baseURL: "https://api.moonshot.cn/v1",
              keyHint: "sk-...",
              keyURL: "https://platform.moonshot.cn/console/api-keys",
              logoFile: "kimi", brandIcon: "moon.stars.fill", modelIcon: "message.fill"),
        .init(id: "openrouter", name: "OpenRouter",
              baseURL: "https://openrouter.ai/api/v1",
              keyHint: "sk-or-...",
              keyURL: "https://openrouter.ai/keys",
              logoFile: "openrouter", brandIcon: "arrow.triangle.swap", modelIcon: "network"),
        .init(id: "xai", name: "xAI Grok",
              baseURL: "https://api.x.ai/v1",
              keyHint: "xai-...",
              keyURL: "https://console.x.ai/",
              logoFile: "xai", brandIcon: "xmark.circle.fill", modelIcon: "bolt.horizontal.fill"),
        .init(id: "mistral", name: "Mistral AI",
              baseURL: "https://api.mistral.ai/v1",
              keyHint: "...",
              keyURL: "https://console.mistral.ai/api-keys",
              logoFile: "mistral", brandIcon: "wind", modelIcon: "cloud.fill"),
        .init(id: "siliconflow", name: "硅基流动",
              baseURL: "https://api.siliconflow.cn/v1",
              keyHint: "sk-...",
              keyURL: "https://cloud.siliconflow.cn/account/ak",
              logoFile: "siliconflow", brandIcon: "square.stack.3d.up.fill", modelIcon: "drop.fill"),
        .init(id: "lingyi", name: "零一万物",
              baseURL: "https://api.lingyiwanwu.com/v1",
              keyHint: "...",
              keyURL: "https://platform.lingyiwanwu.com/apikeys",
              logoFile: "zeroone", brandIcon: "number.circle.fill", modelIcon: "globe"),
        .init(id: "perplexity", name: "Perplexity",
              baseURL: "https://api.perplexity.ai",
              keyHint: "pplx-...",
              keyURL: "https://www.perplexity.ai/settings/api",
              logoFile: "perplexity", brandIcon: "questionmark.circle.fill", modelIcon: "magnifyingglass")
    ]
}

// MARK: - OpenAI 兼容客户端

enum CloudChatService {
    enum CloudError: LocalizedError {
        case badURL
        case badStatus(Int)
        case noKey

        var errorDescription: String? {
            switch self {
            case .badURL: return "接口地址格式不对"
            case .badStatus(let code): return "云端返回 \(code)，检查 Key 和模型名"
            case .noKey: return "还没填 API Key"
            }
        }
    }

    private struct ModelsResponse: Decodable {
        struct Item: Decodable { let id: String }
        let data: [Item]
    }

    private struct ChunkResponse: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable { let content: String? }
            let delta: Delta?
        }
        struct Usage: Decodable {
            let prompt_tokens: Int?
            let completion_tokens: Int?
        }
        let choices: [Choice]
        let usage: Usage?
    }

    private struct ImageURL: Encodable { let url: String }
    private struct Part: Encodable {
        let type: String
        var text: String?
        var image_url: ImageURL?
    }

    private struct Msg: Encodable {
        let role: String
        let content: String
        let images: [String]

        enum CodingKeys: String, CodingKey { case role, content }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(role, forKey: .role)
            if images.isEmpty {
                try c.encode(content, forKey: .content)
            } else {
                var parts: [Part] = []
                if !content.isEmpty { parts.append(Part(type: "text", text: content)) }
                for image in images {
                    parts.append(Part(type: "image_url", image_url: ImageURL(url: image)))
                }
                try c.encode(parts, forKey: .content)
            }
        }
    }

    private struct StreamOptions: Encodable {
        let include_usage: Bool
    }

    private struct Body: Encodable {
        let model: String
        let messages: [Msg]
        let stream: Bool
        let temperature: Double
        var max_tokens: Int?
        var stream_options: StreamOptions?
    }

    private struct FullResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message?
        }
        let choices: [Choice]
    }

    private static func root(_ base: String) -> String {
        base.hasSuffix("/") ? String(base.dropLast()) : base
    }

    /// 拉取该账号下可用的模型 id
    static func models(provider: CloudProvider) async throws -> [String] {
        guard !provider.apiKey.isEmpty else { throw CloudError.noKey }
        guard let url = URL(string: root(provider.baseURL) + "/models") else {
            throw CloudError.badURL
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.setValue("Bearer \(provider.apiKey)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw CloudError.badStatus((resp as? HTTPURLResponse)?.statusCode ?? -1)
        }
        let decoded = try JSONDecoder().decode(ModelsResponse.self, from: data)
        return decoded.data.map(\.id).sorted()
    }

    /// 流式对话：OpenAI 兼容 SSE，data: {json} / data: [DONE]
    static func chat(
        provider: CloudProvider,
        messages: [ChatMessage],
        temperature: Double,
        onDelta: @escaping @MainActor (String) -> Void,
        onMetrics: (@MainActor (Int, Int) -> Void)? = nil
    ) async throws {
        guard !provider.apiKey.isEmpty else { throw CloudError.noKey }
        guard let url = URL(string: root(provider.baseURL) + "/chat/completions") else {
            throw CloudError.badURL
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(provider.apiKey)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 120
        req.httpBody = try JSONEncoder().encode(
            Body(model: provider.model,
                 messages: messages.map { Msg(role: $0.role, content: $0.text, images: $0.images) },
                 stream: true,
                 temperature: temperature,
                 max_tokens: nil,
                 stream_options: StreamOptions(include_usage: true))
        )

        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw CloudError.badStatus((resp as? HTTPURLResponse)?.statusCode ?? -1)
        }

        for try await line in bytes.lines {
            switch SSE.parse(line) {
            case .done:
                return
            case .ignore:
                continue
            case .json(let payload):
                if let content = SSE.delta(inJSON: payload) {
                    await onDelta(content)
                }
                // 末块携带 usage：回报真实输入/输出 token（输入用于上下文环）
                if let data = payload.data(using: .utf8),
                   let chunk = try? JSONDecoder().decode(ChunkResponse.self, from: data),
                   let usage = chunk.usage, let prompt = usage.prompt_tokens {
                    await onMetrics?(prompt, usage.completion_tokens ?? 0)
                }
            }
        }
    }

    /// 一次性拿完整回复（生成追问这类短请求走这里，不走流式）
    static func complete(
        provider: CloudProvider,
        messages: [ChatMessage],
        temperature: Double = 0.4,
        maxTokens: Int = 160
    ) async throws -> String {
        guard !provider.apiKey.isEmpty else { throw CloudError.noKey }
        guard let url = URL(string: root(provider.baseURL) + "/chat/completions") else {
            throw CloudError.badURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(provider.apiKey)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 30
        req.httpBody = try JSONEncoder().encode(
            Body(model: provider.model,
                 messages: messages.map { Msg(role: $0.role, content: $0.text, images: $0.images) },
                 stream: false,
                 temperature: temperature,
                 max_tokens: maxTokens)
        )

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw CloudError.badStatus((resp as? HTTPURLResponse)?.statusCode ?? -1)
        }
        guard let full = try? JSONDecoder().decode(FullResponse.self, from: data),
              let text = full.choices.first?.message?.content else { return "" }
        return text
    }
}
