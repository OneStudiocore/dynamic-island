import Foundation

/// 审计落盘前的敏感信息脱敏。
///
/// 【借鉴 Claude Computer Use 的审批/审计安全边界】Agent 工具参数、错误回传和命令文本里
/// 可能混入 API Key、Token、Cookie、URL 内嵌密码；审计文件是本地排障材料，但不应把密钥
/// 明文复制到月度 JSONL、诊断包或用户后续导出的问题报告中。
///
/// 这里只做保守的模式替换，不尝试理解业务 JSON Schema；宁可把疑似密钥统一打成 `***`，
/// 也不保留可直接复用的凭据。
enum AuditSanitizer {
    /// 一条脱敏规则：正则 + 替换模板。模板使用 `$1` 等 NSRegularExpression 捕获组。
    private struct Rule {
        let pattern: String
        let template: String
        let options: NSRegularExpression.Options
    }

    private static let rules: [Rule] = [
        // JSON 字符串值：{"apiKey":"sk-..."} / "Authorization": "Bearer ..."
        Rule(
            pattern: #""([^"]*(?:api[_-]?key|access[_-]?token|refresh[_-]?token|auth[_-]?token|secret|password|passwd|authorization|cookie|encryption[_-]?key)[^"]*)"\s*:\s*"(?:\\.|[^"\\])*""#,
            template: #""$1":"***""#,
            options: [.caseInsensitive]
        ),
        // JSON 数字/布尔值形式的敏感字段（少见，但不能因没有引号而漏过）。
        Rule(
            pattern: #""([^"]*(?:api[_-]?key|access[_-]?token|refresh[_-]?token|auth[_-]?token|secret|password|passwd|authorization|cookie|encryption[_-]?key)[^"]*)"\s*:\s*[^,}\s]+"#,
            template: #""$1":"***""#,
            options: [.caseInsensitive]
        ),
        // shell / .env 风格：API_KEY=sk-...、TOKEN=abc123。
        Rule(
            pattern: #"\b([A-Za-z0-9_]*(?:api[_-]?key|access[_-]?token|refresh[_-]?token|auth[_-]?token|token|secret|password|passwd|authorization|cookie)[A-Za-z0-9_]*)\s*=\s*([^\s"']+)"#,
            template: "$1=***",
            options: [.caseInsensitive]
        ),
        // HTTP 认证头或日志中的 Bearer 凭据。
        Rule(
            pattern: #"(?i)Bearer\s+[A-Za-z0-9._~+/=-]+"#,
            template: "Bearer ***",
            options: []
        ),
        // URL 内嵌账号密码：https://user:password@host/path。
        Rule(
            pattern: #"([a-z][a-z0-9+\-.]*://)[^:/@\s/?#]+:[^@/\s?#]+@"#,
            template: "$1***:***@",
            options: [.caseInsensitive]
        ),
    ]

    /// 返回可安全写入审计/诊断包的文本。`nil` 归一为空字符串。
    static func redact(_ text: String?) -> String {
        guard var output = text, !output.isEmpty else { return text ?? "" }
        for rule in rules {
            guard let regex = try? NSRegularExpression(
                pattern: rule.pattern,
                options: rule.options
            ) else { continue }
            let mutable = NSMutableString(string: output)
            regex.replaceMatches(
                in: mutable,
                options: [],
                range: NSRange(location: 0, length: mutable.length),
                withTemplate: rule.template
            )
            output = mutable as String
        }
        return output
    }
}
