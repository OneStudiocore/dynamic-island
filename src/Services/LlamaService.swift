import Foundation

/// 连接本机 llama 后端（默认 Ollama）的极简客户端
enum LlamaService {
    /// 统一的上下文长度。num_ctx 属于 Ollama 的模型实例配置，同一模型若在请求间
    /// 来回切换（例如聊天 4096、短判定 1024），每次都要整模型重载，实测单轮多花约 0.8s。
    /// 小模型多留上下文几乎不占内存，因此所有内部调用统一到这个值，保持实例常驻。
    static let unifiedNumCtx = 4096

    struct OllamaTags: Decodable {
        struct Model: Decodable { let name: String }
        let models: [Model]
    }

    struct OllamaShow: Decodable {
        let capabilities: [String]?
    }

    /// 这个模型到底带不带视觉：看 /api/show 的 capabilities 里有没有 vision
    /// （同一个 gemma 系列有的 tag 带了 mmproj、有的没带，名字上看不出来）
    static func capabilities(baseURL: URL, model: String) async throws -> [String] {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/show"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 6
        req.httpBody = try JSONEncoder().encode(["model": model])
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return [] }
        return (try? JSONDecoder().decode(OllamaShow.self, from: data))?.capabilities ?? []
    }

    /// 任意 JSON 值：原生 tool_calls 的 arguments 可能是对象，也可能是 JSON 字符串。
    enum JSONValue: Codable {
        case string(String)
        case number(Double)
        case bool(Bool)
        case object([String: JSONValue])
        case array([JSONValue])
        case null

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() { self = .null }
            else if let v = try? c.decode(Bool.self) { self = .bool(v) }
            else if let v = try? c.decode(Double.self) { self = .number(v) }
            else if let v = try? c.decode(String.self) { self = .string(v) }
            else if let v = try? c.decode([String: JSONValue].self) { self = .object(v) }
            else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
            else { self = .null }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .string(let v): try c.encode(v)
            case .number(let v): try c.encode(v)
            case .bool(let v): try c.encode(v)
            case .object(let v): try c.encode(v)
            case .array(let v): try c.encode(v)
            case .null: try c.encodeNil()
            }
        }

        var jsonString: String {
            switch self {
            case .string(let raw):
                // 有些后端把参数对象序列化成字符串再塞一层。
                if let data = raw.data(using: .utf8),
                   (try? JSONSerialization.jsonObject(with: data)) != nil {
                    return raw
                }
                let data = try? JSONEncoder().encode(self)
                return String(data: data ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
            default:
                let data = try? JSONEncoder().encode(self)
                return String(data: data ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
            }
        }
    }

    struct ToolCall: Decodable {
        struct Function: Decodable {
            let name: String?
            let arguments: JSONValue?
        }
        let function: Function?

        var toolName: String { function?.name ?? "" }
        var argumentsJSON: String { function?.arguments?.jsonString ?? "{}" }
    }

    struct ToolDefinition: Encodable {
        struct Function: Encodable {
            let name: String
            let description: String
            let parameters: JSONValue
        }
        let type: String = "function"
        let function: Function
    }

    struct Chunk: Decodable {
        struct Message: Decodable {
            let content: String?
            let thinking: String?
            let toolCalls: [ToolCall]?

            enum CodingKeys: String, CodingKey {
                case content, thinking
                case toolCalls = "tool_calls"
            }
        }
        let message: Message?
        let done: Bool?
        /// Ollama 在最后一帧回报的真实用量，用来校准上下文环
        let prompt_eval_count: Int?
        let eval_count: Int?
    }

    static func baseURL(_ raw: String) -> URL? {
        URL(string: raw.trimmingCharacters(in: .whitespaces))
    }

    /// 列出后端里的模型
    static func models(baseURL: URL) async throws -> [String] {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
        req.timeoutInterval = 4
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw LlamaError.badStatus((resp as? HTTPURLResponse)?.statusCode ?? -1)
        }
        let tags = try JSONDecoder().decode(OllamaTags.self, from: data)
        return tags.models.map(\.name).sorted()
    }

    /// 探活：Ollama 在不在、回一次要多久。失败就返回 ok=false（不抛错）
    static func ping(baseURL: URL, timeout: TimeInterval = 2.5) async -> (ok: Bool, ms: Int) {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/version"))
        req.timeoutInterval = timeout
        let start = Date()
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return (false, 0) }
            return (true, Int(Date().timeIntervalSince(start) * 1000))
        } catch {
            return (false, 0)
        }
    }

    /// 流式对话：每收到一段增量内容回调一次
    static func chat(
        baseURL: URL,
        model: String,
        messages: [ChatMessage],
        numCtx: Int = 4096,
        temperature: Double = 0.6,
        maxTokens: Int? = nil,
        think: Bool? = nil,
        tools: [ToolDefinition]? = nil,
        timeout: TimeInterval = 300,
        onDelta: @escaping @MainActor (String) -> Void,
        onMetrics: (@MainActor (Int, Int) -> Void)? = nil,
        onThinking: @escaping @MainActor (String) -> Void = { _ in }
    ) async throws -> [ToolCall] {
        let req = try makeRequest(baseURL: baseURL, model: model, messages: messages,
                                  numCtx: numCtx, temperature: temperature,
                                  stream: true, maxTokens: maxTokens, apiChat: true,
                                  think: think, tools: tools, timeout: timeout)

        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw LlamaError.badStatus((resp as? HTTPURLResponse)?.statusCode ?? -1)
        }

        var toolCalls: [ToolCall] = []
        for try await line in bytes.lines {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, text.hasPrefix("{") else { continue }
            guard let data = text.data(using: .utf8),
                  let chunk = try? JSONDecoder().decode(Chunk.self, from: data) else { continue }
            if let content = chunk.message?.content, !content.isEmpty {
                await onDelta(content)
            }
            if let thought = chunk.message?.thinking, !thought.isEmpty {
                await onThinking(thought)
            }
            if let calls = chunk.message?.toolCalls, !calls.isEmpty {
                toolCalls.append(contentsOf: calls)
            }
            if let p = chunk.prompt_eval_count, let e = chunk.eval_count, let onMetrics {
                await onMetrics(p, e)
            }
            if chunk.done == true { break }
        }
        return toolCalls
    }

    /// 一次性拿完整回复（用于生成追问这种「短、非流式」的请求）
    static func complete(
        baseURL: URL,
        model: String,
        messages: [ChatMessage],
        numCtx: Int = LlamaService.unifiedNumCtx,
        temperature: Double = 0.4,
        maxTokens: Int = 200,
        timeout: TimeInterval = 120
    ) async throws -> String {
        let req = try makeRequest(baseURL: baseURL, model: model, messages: messages,
                                  numCtx: numCtx, temperature: temperature,
                                  stream: false, maxTokens: maxTokens, apiChat: true,
                                  think: false, tools: nil, timeout: timeout)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw LlamaError.badStatus((resp as? HTTPURLResponse)?.statusCode ?? -1)
        }
        struct Full: Decodable { let message: Chunk.Message? }
        guard let full = try? JSONDecoder().decode(Full.self, from: data) else { return "" }
        if let text = full.message?.content, !text.isEmpty { return text }
        // 有些模型即便关了思考仍把短句塞进 thinking，挑其中的问句兜底
        let thought = full.message?.thinking ?? ""
        let lines = thought.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.contains("？") || $0.contains("?") }
        return lines.suffix(3).joined(separator: "\n")
    }

    private struct MsgBody: Encodable {
        let role: String
        let content: String
        let images: [String]?

        enum CodingKeys: String, CodingKey { case role, content, images }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(role, forKey: .role)
            try c.encode(content, forKey: .content)
            if let images, !images.isEmpty { try c.encode(images, forKey: .images) }
        }
    }

    private struct Options: Encodable {
        let num_ctx: Int
        let temperature: Double
        let num_predict: Int?
    }

    private struct Body: Encodable {
        let model: String
        let messages: [MsgBody]
        let stream: Bool
        let options: Options
        /// 追问这种一句话任务关掉思考链，否则 content 会被 reasoning 挤空
        var think: Bool?
        /// 让模型留驻内存，免得每条追问都要重新加载十几秒
        var keep_alive: String = "30m"
        var tools: [ToolDefinition]?
    }

    private static func makeRequest(baseURL: URL, model: String, messages: [ChatMessage],
                                    numCtx: Int, temperature: Double,
                                    stream: Bool, maxTokens: Int?, apiChat: Bool,
                                    think: Bool? = nil,
                                    tools: [ToolDefinition]? = nil,
                                    timeout: TimeInterval = 120) throws -> URLRequest {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/chat"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = timeout
        let body = try JSONEncoder().encode(
            Body(model: model,
                 messages: messages.map {
                     MsgBody(role: $0.role,
                             content: $0.text,
                             images: $0.images.isEmpty ? nil : $0.images.map(ChatImage.stripPrefix))
                 },
                 stream: stream,
                 options: Options(num_ctx: numCtx, temperature: temperature, num_predict: maxTokens),
                 think: think,
                 tools: tools)
        )
        req.httpBody = body
        return req
    }
}

enum LlamaError: LocalizedError {
    case badStatus(Int)
    case visionUnsupported(String)

    var errorDescription: String? {
        switch self {
        case .badStatus(let code):
            return "后端返回 \(code)"
        case .visionUnsupported(let model):
            return "\(model) 不支持图片输入，这次截图没有发送；请换用带 vision 的模型"
        }
    }
}
