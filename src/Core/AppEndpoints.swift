import Foundation

/// 本机各 AI 服务的默认地址与 UserDefaults 键。
///
/// 只收敛“功能性默认值”：真正发起请求时的兜底 base URL。
/// 设置页占位符、帮助页/本地化文案里的示例地址属于展示内容，不在此强制替换，
/// 以免牵动多语言字符串；用户自定义值仍以 UserDefaults 为准。
enum AppEndpoints {
    static let loopbackHost = "127.0.0.1"

    static func baseURL(port: Int) -> String {
        "http://\(loopbackHost):\(port)"
    }

    // MARK: - 端口（各上游服务的事实默认端口）

    /// Ollama 本地模型服务。
    static let ollamaPort = 11434
    /// ComfyUI 出图服务。
    static let comfyUIPort = 8188
    /// 自训视觉模型的 Ollama 兼容壳（proxy_ollama.py → mlx_vlm）。
    static let guiShimPort = 8099
    /// mlx_vlm 原生 OpenAI 兼容服务。
    static let mlxVisionPort = 8100

    static let ollamaDefault = baseURL(port: ollamaPort)
    static let comfyUIDefault = baseURL(port: comfyUIPort)
    static let guiShimDefault = baseURL(port: guiShimPort)
    static let mlxVisionDefault = baseURL(port: mlxVisionPort)

    // MARK: - UserDefaults 键（与历史版本保持一致，禁止改名，否则丢用户配置）

    enum DefaultsKey {
        static let ollamaEndpoint = "llamaEndpoint"
        static let imageEndpoint = "imggen.endpoint"
        static let guiEndpoint = "guiEndpoint"
        static let guiModel = "guiModel"
        static let ollamaModel = "llamaModel"
    }

    /// 读取 Ollama base URL：用户配置优先，否则用本机默认。
    /// 不做尾部斜杠裁剪——需要裁剪的调用方（如拼 `/api/...`）自行规范化，
    /// 避免在这里改变其他调用点依赖的原始字符串。
    static func ollama(base: UserDefaults = .standard) -> String {
        base.string(forKey: DefaultsKey.ollamaEndpoint) ?? ollamaDefault
    }

    /// 读取 ComfyUI base URL：用户配置优先，否则用本机默认。
    static func comfyUI(base: UserDefaults = .standard) -> String {
        base.string(forKey: DefaultsKey.imageEndpoint) ?? comfyUIDefault
    }

    /// 读取视觉 Agent 使用的 Ollama 兼容壳 base URL（通常指向 8099）。
    /// 注意：这是独立槽位，不能回退成日常 Ollama，否则会出现视觉能力抢占对话端点的回归。
    static func gui(base: UserDefaults = .standard) -> String {
        base.string(forKey: DefaultsKey.guiEndpoint) ?? guiShimDefault
    }

    /// 去掉末尾 `/`，便于统一拼接 `/api/...`、`/v1/...`。
    static func normalizedBase(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }
}
