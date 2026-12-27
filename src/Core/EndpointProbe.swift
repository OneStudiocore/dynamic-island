import Foundation

/// 本机模型端点健康探测。
///
/// 【借鉴 OpenCode / Claude Computer Use 的可观测性】“模型列表为空/离线”可能来自不同层级：
/// 用户端点配错、Ollama 没启动、8099 兼容壳退出、或 8100 视觉上游未加载。
/// 诊断包分别探测这些端口并记录延迟与简短响应，避免把所有问题都误判成 App 断连。
///
/// 只发 GET 健康请求，不调用模型推理、不发送对话内容；展示 URL 时移除 query/fragment/账号密码。
enum EndpointProbe {

    enum State: String, Codable {
        case reachable
        case degraded
        case unreachable
        case invalidURL

        var label: String {
            switch self {
            case .reachable: return "可达"
            case .degraded: return "端口有响应但健康检查异常"
            case .unreachable: return "无法连接"
            case .invalidURL: return "地址无效"
            }
        }
    }

    struct Status: Codable {
        let name: String
        /// 已移除 query/fragment/账号密码的展示地址。
        let url: String
        let healthPath: String
        let state: State
        let detail: String
        let latencyMS: Int?
    }

    private static let timeout: TimeInterval = 2.5

    /// 移除 URL 中可能带 token 的 query、fragment 与用户密码，仅保留 scheme/host/port/path。
    static func displayURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed) else {
            return AuditSanitizer.redact(String(trimmed.prefix(300)))
        }
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        return components.string ?? AuditSanitizer.redact(String(trimmed.prefix(300)))
    }

    /// 根据 HTTP 状态码和网络错误归类。抽成纯函数便于单测。
    static func classify(httpStatus: Int?, error: Error?) -> State {
        if httpStatus != nil {
            guard let code = httpStatus, (200..<300).contains(code) else { return .degraded }
            return .reachable
        }
        if let error = error as? URLError {
            switch error.code {
            case .badURL, .unsupportedURL:
                return .invalidURL
            default:
                return .unreachable
            }
        }
        return error == nil ? .degraded : .unreachable
    }

    static func probe(name: String, base: String, healthPath: String) async -> Status {
        let safeBase = AppEndpoints.normalizedBase(base)
        let display = displayURL(safeBase)
        guard let url = URL(string: safeBase + healthPath) else {
            return Status(name: name, url: display, healthPath: healthPath,
                          state: .invalidURL, detail: "无法拼接健康检查 URL", latencyMS: nil)
        }

        let start = DispatchTime.now().uptimeNanoseconds
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let elapsed = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            let code = (response as? HTTPURLResponse)?.statusCode
            let state = classify(httpStatus: code, error: nil)
            let body = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let shortBody = AuditSanitizer.redact(String(body.prefix(300)))
            let detail: String
            if let code {
                if state == .reachable {
                    detail = "HTTP \(code)" + (shortBody.isEmpty ? "" : "：\(shortBody)")
                } else {
                    detail = "HTTP \(code)" + (shortBody.isEmpty ? "" : "：\(shortBody)")
                }
            } else {
                detail = "收到非 HTTP 响应"
            }
            return Status(name: name, url: display, healthPath: healthPath,
                          state: state, detail: detail, latencyMS: elapsed)
        } catch {
            let elapsed = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            let state = classify(httpStatus: nil, error: error)
            return Status(name: name, url: display, healthPath: healthPath,
                          state: state,
                          detail: AuditSanitizer.redact(error.localizedDescription),
                          latencyMS: elapsed)
        }
    }

    /// 按当前双槽架构探测：日常 Ollama、视觉 8099 壳、8100 mlx 上游。
    static func probeConfigured(defaults: UserDefaults = .standard) async -> [Status] {
        async let ollama = probe(
            name: "日常对话 Ollama",
            base: AppEndpoints.ollama(base: defaults),
            healthPath: "/api/version"
        )
        async let guiShim = probe(
            name: "视觉操控兼容壳",
            base: AppEndpoints.gui(base: defaults),
            healthPath: "/api/version"
        )
        async let visionUpstream = probe(
            name: "视觉模型上游（默认 8100）",
            base: AppEndpoints.mlxVisionDefault,
            healthPath: "/v1/models"
        )
        return await [ollama, guiShim, visionUpstream]
    }

    static func markdown(_ statuses: [Status]) -> String {
        guard !statuses.isEmpty else { return "" }
        var lines = [
            "## 端点健康探测",
            "",
            "| 服务 | 地址 | 检查路径 | 状态 | 耗时 | 详情 |",
            "| --- | --- | --- | --- | --- | --- |"
        ]
        for s in statuses {
            let ms = s.latencyMS.map { "\($0) ms" } ?? "—"
            let detail = s.detail
                .replacingOccurrences(of: "|", with: "\\|")
                .replacingOccurrences(of: "\n", with: " ")
            lines.append("| \(s.name) | `\(s.url)` | `\(s.healthPath)` | \(s.state.label) | \(ms) | \(detail) |")
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    static func jsonData(_ statuses: [Status]) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        return try? encoder.encode(statuses)
    }
}
