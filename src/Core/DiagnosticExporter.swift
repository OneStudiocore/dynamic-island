import Foundation

/// 一键诊断包导出。
///
/// 【借鉴 Claude Computer Use / OpenCode】排障信息要能被用户一键打包给开发者，
/// 但诊断包可能外发，因此：
/// - 偏好设置只导出**白名单键**（端点、模型名、界面缩放等非密钥项），
///   不做“整份 UserDefaults 打包”，避免把 API Key / 令牌 / 密码带出去；
/// - 审计与防循环日志只取尾部有限行，避免诊断包过大或夹带过长参数；
/// - 导出器本身只写本地文件；端点探测由 `EndpointProbe` 在调用前显式完成，且只请求本机健康路径。
///
/// 纯 Foundation、不依赖 AppKit：落盘目录由调用方指定（默认桌面），
/// “在 Finder 中显示”这类 UI 动作留给 App 层。
enum DiagnosticExporter {

    /// 允许进入诊断包的偏好键。端点与模型名用于判断双槽配置；
    /// 密钥类键（含 key/token/secret/password 或不在表内）一律不导出。
    static let allowedDefaultKeys: Set<String> = [
        "llamaEndpoint", "llamaModel",
        "guiEndpoint", "guiModel",
        "imggen.endpoint",
        "ui.panelScale",
    ]

    /// 每个日志文件最多保留的行数。
    static let maxLogLines = 500
    /// 尾部读取的最大字节数（约 512KB），避免整文件读入内存。
    static let tailReadBytes = 512 * 1024

    struct LogFile {
        let name: String
        let url: URL
    }

    // MARK: - 纯逻辑（可单测）

    /// 从偏好字典中按白名单提取可导出项，按键排序；值统一转成短字符串。
    static func safeDefaults(from raw: [String: Any]) -> [(key: String, value: String)] {
        raw.keys
            .filter { allowedDefaultKeys.contains($0) }
            .sorted()
            .map { key in
                let value = raw[key]
                let text: String
                switch value {
                case let s as String: text = s
                case let n as NSNumber: text = n.stringValue
                case .none: text = ""
                default: text = String(describing: value)
                }
                return (key, String(text.prefix(500)))
            }
    }

    /// 取多行文本的最后 maxLines 行。
    static func tailLines(_ text: String, maxLines: Int = maxLogLines) -> String {
        guard maxLines > 0 else { return "" }
        var lines = text.components(separatedBy: "\n")
        // 末尾换行产生的空元素去掉，避免多算一行。
        if lines.last?.isEmpty == true { lines.removeLast() }
        guard lines.count > maxLines else {
            return lines.joined(separator: "\n")
        }
        return lines.suffix(maxLines).joined(separator: "\n")
    }

    static func markdown(version: String,
                         osVersion: String,
                         date: Date,
                         reportText: String,
                         defaults: [(key: String, value: String)],
                         logNotes: [String],
                         healthMarkdown: String = "") -> String {
        let stamp = ISO8601DateFormatter().string(from: date)
        let defaultsBlock = defaults.isEmpty
            ? "（无白名单内配置）"
            : defaults.map { "- \($0.key) = \($0.value)" }.joined(separator: "\n")
        let notesBlock = logNotes.isEmpty ? "" : "\n## 附带日志\n" + logNotes.map { "- \($0)" }.joined(separator: "\n") + "\n"
        let healthBlock = healthMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ""
            : "\n" + healthMarkdown.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        return """
        # 灵动岛诊断信息

        - 导出时间：\(stamp)
        - App 版本：\(version)
        - 系统：macOS \(osVersion)

        ## 体检结果

        \(reportText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "（未运行体检）" : reportText)
        \(healthBlock)
        ## 关键配置（仅白名单，不含密钥）

        \(defaultsBlock)
        \(notesBlock)
        说明：本诊断包由灵动岛本地生成，仅包含上述体检文本、非敏感端点/模型配置与最近 \(maxLogLines) 行本地审计日志。
        """
    }

    // MARK: - 落盘

    /// 默认附带的日志：Agent 操作审计（当月）与 GUI 防循环拦截记录。
    static func standardLogFiles(fileManager: FileManager = .default,
                                date: Date = Date()) -> [LogFile] {
        var files: [LogFile] = []

        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents")
        let month = DateFormatter()
        month.dateFormat = "yyyy-MM"
        month.locale = Locale(identifier: "zh_CN")
        let audit = docs
            .appendingPathComponent("灵动岛/Agent操作记录", isDirectory: true)
            .appendingPathComponent("agent-\(month.string(from: date)).jsonl")
        if fileManager.fileExists(atPath: audit.path) {
            files.append(LogFile(name: "agent-audit-tail.jsonl", url: audit))
        }

        let loop = AppLocations.supportDirectory("AgentAudit")
            .appendingPathComponent("gui-loop-guard.jsonl")
        if fileManager.fileExists(atPath: loop.path) {
            files.append(LogFile(name: "gui-loop-guard-tail.jsonl", url: loop))
        }
        return files
    }

    /// 在指定目录生成一个带时间戳的诊断文件夹，返回其 URL。
    /// - Parameters:
    ///   - destinationDirectory: 父目录（通常是桌面）；nil 时退到文稿目录。
    static func writeBundle(version: String,
                            reportText: String,
                            destinationDirectory: URL? = nil,
                            defaultsRaw: [String: Any]? = nil,
                            logs: [LogFile]? = nil,
                            health: [EndpointProbe.Status]? = nil,
                            fileManager: FileManager = .default,
                            date: Date = Date()) throws -> URL {
        let parent = destinationDirectory
            ?? fileManager.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())

        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        stamp.locale = Locale(identifier: "zh_CN")
        let dir = parent.appendingPathComponent("灵动岛诊断-\(stamp.string(from: date))",
                                                isDirectory: true)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)

        let rawDefaults = defaultsRaw
            ?? (UserDefaults.standard.dictionaryRepresentation())
        let safe = safeDefaults(from: rawDefaults)
        let logFiles = logs ?? standardLogFiles(fileManager: fileManager, date: date)

        var notes: [String] = []
        for item in logFiles {
            guard let tail = readTail(of: item.url, fileManager: fileManager) else { continue }
            let outURL = dir.appendingPathComponent(item.name)
            try tail.write(to: outURL, atomically: true, encoding: .utf8)
            notes.append("\(item.name)：最近 \(maxLogLines) 行")
        }

        var healthMarkdown = ""
        if let health, !health.isEmpty {
            healthMarkdown = EndpointProbe.markdown(health)
            if let json = EndpointProbe.jsonData(health) {
                try json.write(to: dir.appendingPathComponent("endpoint-health.json"),
                               options: .atomic)
            }
        }

        let md = markdown(version: version,
                         osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                         date: date,
                         reportText: reportText,
                         defaults: safe,
                         logNotes: notes,
                         healthMarkdown: healthMarkdown)
        try md.write(to: dir.appendingPathComponent("诊断信息.md"),
                     atomically: true, encoding: .utf8)
        return dir
    }

    /// 读取文件尾部并裁剪到最大行数；读取失败返回 nil。
    static func readTail(of url: URL,
                         maxLines: Int = maxLogLines,
                         fileManager: FileManager = .default) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()) ?? 0
        let offset = fileSize > UInt64(tailReadBytes) ? fileSize - UInt64(tailReadBytes) : 0
        try? handle.seek(toOffset: offset)
        let data = (try? handle.readToEnd()) ?? Data()
        guard var text = String(data: data, encoding: .utf8) else { return nil }
        if offset > 0 {
            // 从多字节字符/半行中间开始时，丢掉第一行残片。
            if let firstNewline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: firstNewline)...])
            }
        }
        return tailLines(text, maxLines: maxLines)
    }
}
