import Foundation

// MARK: - 内置 Agent 工具

/// 工具风险级。只读工具直接执行；写入 / 命令必须经过用户批准。
enum AgentToolRisk: String, Codable {
    case readOnly
    case write
    case dangerous
    case interactive
}

struct AgentToolInfo: Identifiable {
    /// 喂给模型的全局唯一 id，内置工具统一 `local.` 前缀，和 MCP 的 `服务/工具` 区分。
    let id: String
    let displayName: String
    let description: String
    /// 入参 JSON Schema（字符串原样拼进提示词）。
    let schemaJSON: String
    let risk: AgentToolRisk
}

/// 写操作审批卡需要的摘要；正文单独放 `detail`，避免被单行卡片截断。
struct AgentApprovalPreview {
    let target: String
    let summary: String
    let detail: String?
}

/// 工具执行结果；备份目录供 UI / 审计记录使用。
struct AgentToolResult {
    let text: String
    var backupDir: URL?
}

/// `local.ask_user` 的解析结果。
struct AgentQuestionRequest: Identifiable {
    let id = UUID()
    let question: String
    let options: [String]
    var title: String = "AI 想先问你"
}

/// 灵动岛自带的本机工具。
///
/// 安全边界：
/// - 只读工具只能看用户目录和外置盘，密钥 / 钥匙串 / 凭证默认拦掉；
/// - 写文件和 shell 必须由用户在审批卡点同意，执行时再次校验路径；
/// - 文件内容会作为工具结果回灌给当前模型服务商，云端模型时即离开本机；
/// - 文件 IO 放到 detached task，避免卡主线程。
enum AgentToolCenter {

    static let idPrefix = "local."
    static let askToolID = "local.ask_user"

    /// 内置工具总开关。工具说明仅在已配置云端或本地对话模型时注入。
    static var isEnabled: Bool {
        let stored = UserDefaults.standard.object(forKey: "agent.builtinTools") as? Bool
        return stored ?? true
    }

    static let tools: [AgentToolInfo] = [
        AgentToolInfo(
            id: "local.list_files",
            displayName: "列出文件夹内容",
            description: "列出 Mac 上某个文件夹里的文件和子文件夹。path 支持 ~，不传时列用户主目录。",
            schemaJSON: #"""
            {"type":"object","properties":{"path":{"type":"string","description":"文件夹路径，例如 ~/Downloads；留空表示主目录"},"include_hidden":{"type":"boolean","description":"是否包含以 . 开头的隐藏文件，默认 false"}},"required":[]}
            """#,
            risk: .readOnly
        ),
        AgentToolInfo(
            id: "local.read_file",
            displayName: "读取文本文件",
            description: "读取一个文本文件的内容（代码、txt、json、md、csv 等）。不能读二进制、密钥或系统资源库；单次最多约 1.2 万字符。",
            schemaJSON: #"""
            {"type":"object","properties":{"path":{"type":"string","description":"文件绝对路径，或用 ~ 开头的路径"}},"required":["path"]}
            """#,
            risk: .readOnly
        ),
        AgentToolInfo(
            id: "local.system_info",
            displayName: "查看电脑状态",
            description: "查看这台 Mac 的系统版本、芯片型号、内存、磁盘剩余空间和开机时长。不需要参数。",
            schemaJSON: #"{"type":"object","properties":{}}"#,
            risk: .readOnly
        ),
        AgentToolInfo(
            id: "local.write_file",
            displayName: "写入文本文件",
            description: "创建或覆盖一个 UTF-8 文本文件。调用后不会立刻执行，系统会先弹出审批，用户能看到完整内容并决定是否同意。",
            schemaJSON: #"""
            {"type":"object","properties":{"path":{"type":"string","description":"要写入的文件路径，支持 ~"},"content":{"type":"string","description":"完整文件内容"},"append":{"type":"boolean","description":"是否追加到文件末尾；默认 false，即覆盖"}},"required":["path","content"]}
            """#,
            risk: .write
        ),
        AgentToolInfo(
            id: "local.move_file",
            displayName: "移动或重命名文件",
            description: "把一个文件或文件夹移动到新路径，也可用于改名。默认不覆盖已有目标；执行前会按备份策略保留原文件。",
            schemaJSON: #"""
            {"type":"object","properties":{"source":{"type":"string","description":"当前完整路径，支持 ~"},"destination":{"type":"string","description":"目标完整路径，支持 ~"},"overwrite":{"type":"boolean","description":"目标已存在时是否覆盖，默认 false"}},"required":["source","destination"]}
            """#,
            risk: .write
        ),
        AgentToolInfo(
            id: "local.batch_rename",
            displayName: "批量改名",
            description: "在同一个文件夹内按明确的新旧文件名列表批量改名。只能改该目录内的名字，不能用路径跨目录移动。",
            schemaJSON: #"""
            {"type":"object","properties":{"directory":{"type":"string","description":"所在文件夹，支持 ~"},"operations":{"type":"array","description":"改名列表","items":{"type":"object","properties":{"from":{"type":"string","description":"旧文件名，不含目录"},"to":{"type":"string","description":"新文件名，不含目录"}},"required":["from","to"]}},"overwrite":{"type":"boolean","description":"是否允许覆盖已存在文件，默认 false"}},"required":["directory","operations"]}
            """#,
            risk: .write
        ),
        AgentToolInfo(
            id: "local.delete_file",
            displayName: "删除文件",
            description: "删除文件或文件夹。实际会移入系统废纸篓，并在未确认系统级备份时额外复制一份到 Agent 备份目录；必须经过批准。",
            schemaJSON: #"""
            {"type":"object","properties":{"path":{"type":"string","description":"要删除的文件或文件夹路径，支持 ~"}},"required":["path"]}
            """#,
            risk: .dangerous
        ),
        AgentToolInfo(
            id: "local.run_shell",
            displayName: "运行终端命令",
            description: "在 zsh 中运行一条命令。必须经过用户批准；命令最多运行 120 秒，输出最多约 8000 字符。",
            schemaJSON: #"""
            {"type":"object","properties":{"command":{"type":"string","description":"要执行的 shell 命令"},"working_directory":{"type":"string","description":"可选工作目录，默认用户主目录"}},"required":["command"]}
            """#,
            risk: .dangerous
        ),
        AgentToolInfo(
            id: askToolID,
            displayName: "向用户确认",
            description: "缺少关键信息、有多个方案、或需要用户做决定时，主动弹出问题等待回答。不要用它问已经能读到的信息。",
            schemaJSON: #"""
            {"type":"object","properties":{"question":{"type":"string","description":"用一句清楚的中文说明需要用户决定什么"},"options":{"type":"array","items":{"type":"string"},"description":"可选的快捷回答，最多 4 个；没有可以留空数组"}},"required":["question"]}
            """#,
            risk: .interactive
        )
    ]

    static func isBuiltin(_ id: String) -> Bool {
        id.hasPrefix(idPrefix)
    }

    static func displayName(for id: String) -> String? {
        tools.first { $0.id == id }?.displayName
    }

    /// 写 / 命令需要审批；提问由 UI 挂起处理；未登记的 `local.*` 工具也按高风险处理。
    static func requiresApproval(_ id: String) -> Bool {
        guard let tool = tools.first(where: { $0.id == id }) else { return true }
        return tool.risk == .write || tool.risk == .dangerous
    }

    static func isInteractive(_ id: String) -> Bool {
        id == askToolID
    }

    /// 本会话授权档位按操作类别记忆，而不是按具体路径，避免每换一个文件都要点一次。
    static func category(for id: String) -> String {
        switch id {
        case "local.write_file": return "file.write"
        case "local.move_file", "local.batch_rename": return "file.organize"
        case "local.delete_file": return "file.delete"
        case "local.run_shell": return "shell"
        case askToolID: return "interactive"
        default:
            if requiresApproval(id) { return "unknown.dangerous" }
            return "read"
        }
    }

    /// 喂给模型的工具说明，沿用现有 ```tool JSON 协议，云端和本地模型都能解析。
    static func promptBlock(limit: Int = 10) -> String? {
        guard isEnabled, !tools.isEmpty else { return nil }
        let list = tools.prefix(limit).map { tool in
            "- \(tool.id)：\(tool.description)\n  参数 schema：\(tool.schemaJSON)"
        }.joined(separator: "\n")

        return #"""
        你可以直接在这台 Mac 上完成任务。需要调用工具时，在回答最后单独输出一个代码块，格式严格如下：

        ```tool
        {"tool": "local.list_files", "args": {"path": "~/Downloads"}}
        ```

        规则：
        1. 一次只调用一个工具，参数必须是合法 JSON；不确定路径就先用 list_files 看目录。
        2. 拿到【工具返回】后再继续回答；能直接回答的问题不要调工具。
        3. 工具返回的文件名、数字、路径要原样引用，不要编造没读到的内容。
        4. write_file、move_file、batch_rename、delete_file 和 run_shell 会先弹出人工批准；在拿到成功结果前，不要声称已经写入、移动、删除或执行。
        5. 删除、移动、批量改名前必须先用 list_files / read_file 核对路径；批量操作要给出明确文件列表，不能用猜的通配符。
        6. 缺少关键路径、方案选择或用户授权时，调用 local.ask_user 主动提问，不要猜重要决定。
        7. 不要尝试读取或写入密钥、凭证、钥匙串；即使用户要求，也应说明风险并让用户手动处理。

        可用内置工具：
        """# + "\n" + list
    }

    // MARK: - 执行入口

    static func call(tool id: String,
                     argumentsJSON: String,
                     approved: Bool = false,
                     snapshotBeforeMutation: Bool = true) async throws -> AgentToolResult {
        try await Task.detached(priority: .userInitiated) {
            let args = parseArguments(argumentsJSON)
            if requiresApproval(id) && !approved {
                throw AgentToolError.approvalRequired
            }
            return try run(id: id, args: args, snapshot: snapshotBeforeMutation)
        }.value
    }

    /// 生成审批卡摘要；不执行写入 / 命令。参数或路径不合法时直接抛错，不必打扰用户。
    static func approvalPreview(id: String, argumentsJSON: String) throws -> AgentApprovalPreview? {
        let args = parseArguments(argumentsJSON)
        switch id {
        case "local.write_file":
            guard let path = args["path"] as? String, !path.isEmpty else {
                throw AgentToolError.missingArgument("path")
            }
            guard let content = args["content"] as? String else {
                throw AgentToolError.missingArgument("content")
            }
            let append = args["append"] as? Bool ?? false
            let url = try validateWritePath(path)
            let exists = FileManager.default.fileExists(atPath: url.path)
            let action = append ? "追加到文件" : (exists ? "覆盖文件" : "新建文件")
            let summary = "\(action)：\(url.path)（\(content.utf8.count) 字节，\(content.split(separator: "\n").count) 行）"
            return AgentApprovalPreview(target: url.path, summary: summary, detail: content)
        case "local.move_file":
            guard let source = args["source"] as? String, !source.isEmpty else {
                throw AgentToolError.missingArgument("source")
            }
            guard let destination = args["destination"] as? String, !destination.isEmpty else {
                throw AgentToolError.missingArgument("destination")
            }
            let src = try resolveExistingPath(source)
            let dst = try validateWritePath(destination)
            let overwrite = args["overwrite"] as? Bool ?? false
            if FileManager.default.fileExists(atPath: dst.path) && !overwrite {
                throw AgentToolError.destinationExists(dst.path)
            }
            return AgentApprovalPreview(
                target: "\(src.path) → \(dst.path)",
                summary: "移动 / 重命名：\(src.lastPathComponent) → \(dst.lastPathComponent)",
                detail: "\(src.path)\n→ \(dst.path)\(overwrite ? "\n目标已存在，将先备份再覆盖。" : "")")
        case "local.batch_rename":
            guard let directory = args["directory"] as? String, !directory.isEmpty else {
                throw AgentToolError.missingArgument("directory")
            }
            let dir = try resolveReadPath(directory, mustBeDirectory: true)
            let rawOps = args["operations"] as? [[String: Any]] ?? []
            let pairs = try parseRenamePairs(rawOps, in: dir)
            let overwrite = args["overwrite"] as? Bool ?? false
            try validateRenamePairs(pairs, overwrite: overwrite)
            var lines = ["目录：\(dir.path)"]
            for p in pairs {
                lines.append("\(p.from.lastPathComponent) → \(p.to.lastPathComponent)")
                if FileManager.default.fileExists(atPath: p.to.path) && !overwrite {
                    throw AgentToolError.destinationExists(p.to.path)
                }
            }
            return AgentApprovalPreview(target: dir.path,
                                        summary: "批量改名 \(pairs.count) 项",
                                        detail: lines.joined(separator: "\n"))
        case "local.delete_file":
            guard let path = args["path"] as? String, !path.isEmpty else {
                throw AgentToolError.missingArgument("path")
            }
            let url = try resolveExistingPath(path)
            let size = (try? AgentBackup.totalSize(of: [url])) ?? 0
            return AgentApprovalPreview(
                target: url.path,
                summary: "移入废纸篓：\(url.lastPathComponent)（\(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))）",
                detail: url.path)
        case "local.run_shell":
            guard let command = args["command"] as? String,
                  !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AgentToolError.missingArgument("command")
            }
            let cwd = (args["working_directory"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let target = cwd?.isEmpty == false ? cwd! : NSHomeDirectory()
            // 命令本身已经在审批动作行里，detail 留空避免卡片重复两遍。
            return AgentApprovalPreview(target: command,
                                        summary: "在 \(target) 运行命令",
                                        detail: nil)
        default:
            return nil
        }
    }

    static func questionRequest(argumentsJSON: String) throws -> AgentQuestionRequest {
        let args = parseArguments(argumentsJSON)
        guard let question = args["question"] as? String,
              !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AgentToolError.missingArgument("question")
        }
        let rawOptions = args["options"] as? [String] ?? []
        let options = Array(rawOptions
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(4))
        return AgentQuestionRequest(question: question, options: options)
    }

    private static func parseArguments(_ json: String) -> [String: Any] {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "{}",
              let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return obj
    }

    private struct RenamePair {
        let from: URL
        let to: URL
    }

    private static func parseRenamePairs(_ rawOps: [[String: Any]], in directory: URL) throws -> [RenamePair] {
        guard !rawOps.isEmpty else { throw AgentToolError.missingArgument("operations") }
        return try rawOps.map { op in
            guard let fromName = op["from"] as? String, !fromName.isEmpty,
                  let toName = op["to"] as? String, !toName.isEmpty else {
                throw AgentToolError.invalidRenamePair
            }
            for name in [fromName, toName] {
                if name.contains("/") || name == "." || name == ".." {
                    throw AgentToolError.invalidRenameName(name)
                }
            }
            return RenamePair(from: directory.appendingPathComponent(fromName),
                              to: directory.appendingPathComponent(toName))
        }
    }

    /// 校验批量改名。目标恰好是本批另一个源文件时（例如互换名字）不算外部覆盖冲突，
    /// 执行阶段会先把所有源文件移到临时名，避免 a→b、b→a 互相撞掉。
    private static func validateRenamePairs(_ pairs: [RenamePair], overwrite: Bool) throws {
        let fm = FileManager.default
        var destinations = Set<String>()
        var sources = Set<String>()
        let sourcePaths = Set(pairs.map { $0.from.path })

        for p in pairs {
            guard p.from.path != p.to.path else { throw AgentToolError.samePath }
            if sources.contains(p.from.path) {
                throw AgentToolError.duplicateSource(p.from.lastPathComponent)
            }
            sources.insert(p.from.path)

            if destinations.contains(p.to.path) {
                throw AgentToolError.duplicateDestination(p.to.lastPathComponent)
            }
            destinations.insert(p.to.path)

            guard fm.fileExists(atPath: p.from.path) else {
                throw AgentToolError.notFound(p.from.path)
            }
            if fm.fileExists(atPath: p.to.path),
               !overwrite,
               !sourcePaths.contains(p.to.path) {
                throw AgentToolError.destinationExists(p.to.path)
            }
        }
    }

    private static func run(id: String, args: [String: Any], snapshot: Bool) throws -> AgentToolResult {
        switch id {
        case "local.list_files":
            return AgentToolResult(text: try listFiles(path: args["path"] as? String,
                                                       includeHidden: args["include_hidden"] as? Bool ?? false))
        case "local.read_file":
            guard let path = args["path"] as? String, !path.isEmpty else {
                throw AgentToolError.missingArgument("path")
            }
            return AgentToolResult(text: try readFile(path: path))
        case "local.system_info":
            return AgentToolResult(text: systemInfo())
        case "local.write_file":
            guard let path = args["path"] as? String, !path.isEmpty else {
                throw AgentToolError.missingArgument("path")
            }
            guard let content = args["content"] as? String else {
                throw AgentToolError.missingArgument("content")
            }
            return try writeFile(path: path, content: content,
                                 append: args["append"] as? Bool ?? false,
                                 snapshot: snapshot)
        case "local.move_file":
            guard let source = args["source"] as? String, !source.isEmpty else {
                throw AgentToolError.missingArgument("source")
            }
            guard let destination = args["destination"] as? String, !destination.isEmpty else {
                throw AgentToolError.missingArgument("destination")
            }
            return try moveFile(source: source, destination: destination,
                                overwrite: args["overwrite"] as? Bool ?? false,
                                snapshot: snapshot)
        case "local.batch_rename":
            guard let directory = args["directory"] as? String, !directory.isEmpty else {
                throw AgentToolError.missingArgument("directory")
            }
            let rawOps = args["operations"] as? [[String: Any]] ?? []
            return try batchRename(directory: directory, operations: rawOps,
                                    overwrite: args["overwrite"] as? Bool ?? false,
                                    snapshot: snapshot)
        case "local.delete_file":
            guard let path = args["path"] as? String, !path.isEmpty else {
                throw AgentToolError.missingArgument("path")
            }
            return try deleteFile(path: path, snapshot: snapshot)
        case "local.run_shell":
            guard let command = args["command"] as? String, !command.isEmpty else {
                throw AgentToolError.missingArgument("command")
            }
            return AgentToolResult(text: try runShell(command: command,
                                                     workingDirectory: args["working_directory"] as? String))
        case askToolID:
            throw AgentToolError.interactiveHandledByUI
        default:
            throw AgentToolError.unknownTool(id)
        }
    }

    // MARK: - 路径安全

    private static func canonicalAllowedPath(_ raw: String) throws -> URL {
        let expanded = (raw as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        let resolved = url.resolvingSymlinksInPath()

        let allowedRoots = ["/Users", "/Volumes"]
        let canonical = resolved.path
        guard allowedRoots.contains(where: { canonical == $0 || canonical.hasPrefix($0 + "/") }) else {
            throw AgentToolError.pathDenied("只能访问用户目录或外置盘：\(url.path)")
        }

        let lower = canonical.lowercased()
        let blockedFragments = [
            "/library/keychains/", "/library/cookies/", "/.ssh/", "/.gnupg/",
            "/.aws/credentials", "/.netrc", "/.trash/"
        ]
        let blockedSuffixes = [".p12", ".key", ".keychain-db"]
        let blockedFilePrefixes = [".env", "id_rsa", "id_ed25519", "id_ecdsa"]
        let lastComponent = resolved.lastPathComponent.lowercased()

        if blockedFragments.contains(where: { lower.contains($0) })
            || blockedSuffixes.contains(where: { lower.hasSuffix($0) })
            || blockedFilePrefixes.contains(where: { lastComponent.hasPrefix($0) }) {
            throw AgentToolError.pathDenied("这是密钥、凭证或系统资源目录，已阻止访问：\(url.lastPathComponent)")
        }
        return resolved
    }

    private static func resolveReadPath(_ raw: String, mustBeDirectory: Bool) throws -> URL {
        let resolved = try canonicalAllowedPath(raw)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir) else {
            throw AgentToolError.notFound(resolved.path)
        }
        if mustBeDirectory && !isDir.boolValue { throw AgentToolError.notADirectory(resolved.path) }
        if !mustBeDirectory && isDir.boolValue { throw AgentToolError.isADirectory(resolved.path) }
        return resolved
    }

    /// 删除 / 移动的源既可以是文件，也可以是文件夹。
    private static func resolveExistingPath(_ raw: String) throws -> URL {
        let resolved = try canonicalAllowedPath(raw)
        guard FileManager.default.fileExists(atPath: resolved.path) else {
            throw AgentToolError.notFound(resolved.path)
        }
        return resolved
    }

    private static func validateWritePath(_ raw: String) throws -> URL {
        let url = try canonicalAllowedPath(raw)
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        if exists, isDir.boolValue { throw AgentToolError.isADirectory(url.path) }

        let parent = url.deletingLastPathComponent()
        var parentIsDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &parentIsDir),
              parentIsDir.boolValue else {
            throw AgentToolError.parentMissing(parent.path)
        }
        return url
    }

    // MARK: - 列目录

    private static func listFiles(path raw: String?, includeHidden: Bool) throws -> String {
        let requested = (raw?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? raw! : NSHomeDirectory()
        let dir = try resolveReadPath(requested, mustBeDirectory: true)

        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey,
                                      .contentModificationDateKey, .isHiddenKey]
        let urls = try FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: keys,
            options: [.skipsSubdirectoryDescendants])

        var entries: [[String: Any]] = []
        for url in urls {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if !includeHidden, values?.isHidden == true { continue }
            entries.append([
                "name": url.lastPathComponent,
                "type": (values?.isDirectory ?? false) ? "dir" : "file",
                "size": values?.fileSize ?? 0,
                "modified": values?.contentModificationDate?.ISO8601Format() ?? ""
            ])
        }
        entries.sort { a, b in
            let da = a["type"] as? String == "dir"
            let db = b["type"] as? String == "dir"
            if da != db { return da }
            return (a["name"] as? String ?? "") < (b["name"] as? String ?? "")
        }

        let limit = 200
        let truncated = entries.count > limit
        let payload: [String: Any] = [
            "path": dir.path,
            "count": min(entries.count, limit),
            "truncated": truncated,
            "entries": Array(entries.prefix(limit))
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted])
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    // MARK: - 读文件

    private static func readFile(path raw: String) throws -> String {
        let fileURL = try resolveReadPath(raw, mustBeDirectory: false)
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        let maxBytes = 200_000
        guard size <= maxBytes else { throw AgentToolError.tooLarge(size) }

        let data = try Data(contentsOf: fileURL)
        if data.prefix(8192).contains(0x00) { throw AgentToolError.binaryFile }
        guard var text = String(data: data, encoding: .utf8) else { throw AgentToolError.notText }

        let maxChars = 12_000
        var truncated = false
        if text.count > maxChars {
            text = String(text.prefix(maxChars))
            truncated = true
        }
        return """
        文件：\(fileURL.path)（\(size) 字节\(truncated ? "，内容较长已截断" : "")）
        ---
        \(text)
        """
    }

    // MARK: - 写文件（审批后）

    private static func writeFile(path raw: String,
                                  content: String,
                                  append: Bool,
                                  snapshot: Bool) throws -> AgentToolResult {
        let url = try validateWritePath(raw)
        let data = Data(content.utf8)
        guard data.count <= 1_000_000 else { throw AgentToolError.contentTooLarge(data.count) }

        var backupDir: URL?
        if snapshot, FileManager.default.fileExists(atPath: url.path) {
            backupDir = try AgentBackup.snapshot(operation: append ? "追加写入" : "覆盖写入",
                                                 sources: [url])
        }

        if append, FileManager.default.fileExists(atPath: url.path) {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } else {
            try data.write(to: url, options: .atomic)
        }
        let backupNote = backupDir.map { " 原文件已备份到 \($0.path)。" } ?? ""
        return AgentToolResult(text: "已\(append ? "追加到" : "写入") \(url.path)，共 \(data.count) 字节。\(backupNote)",
                               backupDir: backupDir)
    }

    private static func moveFile(source rawSource: String,
                                 destination rawDestination: String,
                                 overwrite: Bool,
                                 snapshot: Bool) throws -> AgentToolResult {
        let src = try resolveExistingPath(rawSource)
        let dst = try validateWritePath(rawDestination)
        guard src.path != dst.path else { throw AgentToolError.samePath }

        let fm = FileManager.default
        let destinationExisted = fm.fileExists(atPath: dst.path)
        if destinationExisted && !overwrite {
            throw AgentToolError.destinationExists(dst.path)
        }

        var backupSources = [src]
        if destinationExisted { backupSources.append(dst) }
        let backupDir = snapshot
            ? try AgentBackup.snapshot(operation: "移动 / 改名", sources: backupSources)
            : nil

        if destinationExisted {
            try fm.removeItem(at: dst)
        }
        try fm.moveItem(at: src, to: dst)
        let backupNote = backupDir.map { " 改动前文件已备份到 \($0.path)。" } ?? ""
        return AgentToolResult(text: "已移动：\(src.path) → \(dst.path)。\(backupNote)",
                               backupDir: backupDir)
    }

    private static func batchRename(directory rawDirectory: String,
                                    operations rawOps: [[String: Any]],
                                    overwrite: Bool,
                                    snapshot: Bool) throws -> AgentToolResult {
        let dir = try resolveReadPath(rawDirectory, mustBeDirectory: true)
        let pairs = try parseRenamePairs(rawOps, in: dir)
        try validateRenamePairs(pairs, overwrite: overwrite)

        let fm = FileManager.default
        let sourcePaths = Set(pairs.map { $0.from.path })

        var backupSources: [URL] = []
        for p in pairs {
            backupSources.append(p.from)
            if fm.fileExists(atPath: p.to.path) { backupSources.append(p.to) }
        }
        let backupDir = snapshot
            ? try AgentBackup.snapshot(operation: "批量改名", sources: backupSources)
            : nil

        // 先清掉“不是本批源文件”的外部覆盖目标；本批源文件统一进入临时名，支持互换/链式改名。
        for p in pairs where fm.fileExists(atPath: p.to.path) && !sourcePaths.contains(p.to.path) {
            try fm.removeItem(at: p.to)
        }

        var staged: [(temp: URL, destination: URL, original: URL)] = []
        do {
            for p in pairs {
                let temp = dir.appendingPathComponent(".~di-rename-\(UUID().uuidString)")
                try fm.moveItem(at: p.from, to: temp)
                staged.append((temp, p.to, p.from))
            }
        } catch {
            // 暂存阶段失败时，尽量把已经移到临时名的项目放回原路径。
            for item in staged.reversed() where !fm.fileExists(atPath: item.original.path) {
                try? fm.moveItem(at: item.temp, to: item.original)
            }
            throw error
        }

        var done: [String] = []
        do {
            for item in staged {
                if fm.fileExists(atPath: item.destination.path) {
                    if overwrite {
                        try fm.removeItem(at: item.destination)
                    } else {
                        throw AgentToolError.destinationExists(item.destination.path)
                    }
                }
                try fm.moveItem(at: item.temp, to: item.destination)
                done.append("\(item.original.lastPathComponent) → \(item.destination.lastPathComponent)")
            }
        } catch {
            // 提交阶段失败时，剩余临时文件尽量恢复原名；已提交的项保持新名，备份仍可用于回滚。
            for item in staged where fm.fileExists(atPath: item.temp.path) {
                if !fm.fileExists(atPath: item.original.path) {
                    try? fm.moveItem(at: item.temp, to: item.original)
                }
            }
            throw error
        }

        let backupNote = backupDir.map { "\n改动前文件已备份到 \($0.path)。" } ?? ""
        return AgentToolResult(text: "已完成 \(done.count) 项改名：\n\(done.joined(separator: "\n"))\(backupNote)",
                               backupDir: backupDir)
    }

    private static func deleteFile(path raw: String, snapshot: Bool) throws -> AgentToolResult {
        let url = try resolveExistingPath(raw)
        let backupDir = snapshot
            ? try AgentBackup.snapshot(operation: "删除前备份", sources: [url])
            : nil
        // 即使已有系统级备份，也优先送进废纸篓，避免模型一次误调直接永久删除。
        try AgentBackup.moveToTrash(url)
        let backupNote = backupDir.map { " 删除前副本在 \($0.path)。" } ?? ""
        return AgentToolResult(text: "已将 \(url.path) 移入废纸篓，可从废纸篓恢复。\(backupNote)",
                               backupDir: backupDir)
    }

    // MARK: - Shell（审批后，带超时和输出上限）

    private static func runShell(command: String, workingDirectory rawCWD: String?) throws -> String {
        let cwd: URL
        if let rawCWD, !rawCWD.trimmingCharacters(in: .whitespaces).isEmpty {
            cwd = try resolveReadPath(rawCWD, mustBeDirectory: true)
        } else {
            cwd = URL(fileURLWithPath: NSHomeDirectory())
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", command]
        process.currentDirectoryURL = cwd

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let lock = NSLock()
        var output = Data()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            lock.lock()
            output.append(chunk)
            lock.unlock()
        }

        try process.run()
        let deadline = Date().addingTimeInterval(120)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }

        var timedOut = false
        if process.isRunning {
            timedOut = true
            process.terminate()
            Thread.sleep(forTimeInterval: 1)
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        process.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil

        lock.lock()
        let text = String(data: output, encoding: .utf8) ?? ""
        lock.unlock()

        let maxChars = 8_000
        let clipped = text.count > maxChars
            ? String(text.prefix(maxChars)) + "\n…（输出过长，已截断）"
            : text
        let status = process.terminationStatus

        if timedOut {
            return "命令运行超过 120 秒，已终止。\n\(clipped)"
        }
        if status == 0 {
            return clipped.isEmpty ? "命令执行成功，没有输出。" : clipped
        }
        return "命令退出码 \(status)。\n\(clipped)"
    }

    // MARK: - 系统状态

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    private static func systemInfo() -> String {
        let proc = ProcessInfo.processInfo
        let disk = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
        let payload: [String: Any] = [
            "macos": proc.operatingSystemVersionString,
            "model": sysctlString("hw.model") ?? "",
            "cpu": sysctlString("machdep.cpu.brand_string") ?? "",
            "memory_bytes": Int(proc.physicalMemory),
            "disk_total_bytes": (disk?[.systemSize] as? NSNumber)?.int64Value ?? 0,
            "disk_free_bytes": (disk?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0,
            "uptime_seconds": Int(proc.systemUptime),
            "host": proc.hostName
        ]
        let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted])
        return String(data: data ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
    }
}

enum AgentToolError: LocalizedError {
    case missingArgument(String)
    case unknownTool(String)
    case pathDenied(String)
    case notFound(String)
    case notADirectory(String)
    case isADirectory(String)
    case parentMissing(String)
    case destinationExists(String)
    case samePath
    case duplicateDestination(String)
    case duplicateSource(String)
    case invalidRenamePair
    case invalidRenameName(String)
    case tooLarge(Int)
    case contentTooLarge(Int)
    case binaryFile
    case notText
    case approvalRequired
    case interactiveHandledByUI

    var errorDescription: String? {
        switch self {
        case .missingArgument(let name): return "缺少参数：\(name)"
        case .unknownTool(let id): return "没有这个内置工具：\(id)"
        case .pathDenied(let p): return p
        case .notFound(let p): return "路径不存在：\(p)"
        case .notADirectory(let p): return "不是文件夹：\(p)"
        case .isADirectory(let p): return "这是文件夹而不是文件：\(p)"
        case .parentMissing(let p): return "父文件夹不存在：\(p)"
        case .destinationExists(let p): return "目标已存在且未允许覆盖：\(p)"
        case .samePath: return "源路径和目标路径相同"
        case .duplicateDestination(let name): return "批量改名里有重复的新文件名：\(name)"
        case .duplicateSource(let name): return "批量改名里同一个旧文件出现了多次：\(name)"
        case .invalidRenamePair: return "改名项必须包含 from 和 to"
        case .invalidRenameName(let n): return "批量改名只能改同一目录内的文件名，不能包含路径分隔符：\(n)"
        case .tooLarge(let n): return "文件太大（\(n) 字节），只读工具上限 200KB"
        case .contentTooLarge(let n): return "写入内容太大（\(n) 字节），上限 1MB"
        case .binaryFile: return "看起来是二进制文件，不能按文本读取"
        case .notText: return "无法按 UTF-8 文本解码这个文件"
        case .approvalRequired: return "这个操作需要用户批准后才能执行"
        case .interactiveHandledByUI: return "提问工具由界面回答链路处理"
        }
    }
}
