import Foundation
import AppKit

// MARK: - 配置

struct MCPServerConfig: Codable {
    var command: String
    var args: [String]?
    var env: [String: String]?
    var cwd: String?
}

private struct MCPConfigFile: Codable {
    var mcpServers: [String: MCPServerConfig]
}

struct MCPToolInfo: Identifiable, Equatable {
    let server: String
    let name: String
    let description: String
    /// 入参 JSON Schema 原样存着，展示和喂模型都用它
    let schemaJSON: String

    var id: String { "\(server)/\(name)" }
    var shortDescription: String {
        let d = description.replacingOccurrences(of: "\n", with: " ")
        return d.count > 90 ? String(d.prefix(90)) + "…" : d
    }
}

/// 工具放行策略：宁可多问一次，也不凭「看起来像只读」就放它改系统。
/// 名称先过危险词，再核对明确的只读前缀；不认识的一律进审批卡。
enum MCPToolPolicy {
    private static let dangerous = [
        "write", "edit", "update", "delete", "remove", "create", "mkdir", "move", "copy",
        "shell", "exec", "run", "command", "terminal", "apply", "patch", "commit", "push",
        "send", "post", "upload", "download", "install", "uninstall", "kill", "set",
        "click", "type", "key", "mouse", "shutdown", "restart", "chmod", "chown", "sudo"
    ]
    private static let readOnlyPrefixes = [
        "read", "get", "list", "search", "query", "find", "lookup", "fetch", "view",
        "show", "inspect", "status", "info", "describe", "cat", "ls", "pwd"
    ]

    static func requiresApproval(tool id: String) -> Bool {
        let name = id.split(separator: "/", maxSplits: 1).last.map(String.init) ?? id
        let normalized = name.lowercased().replacingOccurrences(of: "-", with: "_")
        let words = normalized.split(separator: "_").map(String.init)
        if dangerous.contains(where: { word in words.contains(word) || normalized.hasPrefix(word) }) {
            return true
        }
        return !readOnlyPrefixes.contains(where: { prefix in
            normalized == prefix || normalized.hasPrefix(prefix + "_") || normalized.hasPrefix(prefix + "-")
        })
    }
}

enum MCPError: LocalizedError {
    case notRunning
    case spawnFailed(String)
    case timeout(String)
    case rpc(String)
    case badPayload

    var errorDescription: String? {
        switch self {
        case .notRunning: return "服务未启动"
        case .spawnFailed(let s): return "启动失败：\(s)"
        case .timeout(let s): return "调用超时：\(s)"
        case .rpc(let s): return "服务返回错误：\(s)"
        case .badPayload: return "返回内容无法解析"
        }
    }
}

// MARK: - 客户端身份

enum MCPClientIdentity {
    static let name = "DynamicIsland"

    static var version: String { version(from: Bundle.main.infoDictionary) }

    static func version(from info: [String: Any]?) -> String {
        let short = (info?["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let short, !short.isEmpty { return short }
        let build = (info?["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let build, !build.isEmpty { return build }
        return "unknown"
    }
}

// MARK: - 单个服务连接

/// 一条 MCP stdio 连接：起子进程、走 JSON-RPC 2.0、按行收发。
final class MCPConnection: @unchecked Sendable {

    let name: String
    let config: MCPServerConfig

    private let proc = Process()
    private var stdinHandle: FileHandle?
    private var started = false
    private var nextID = 0
    private var buffer = Data()
    private var pending: [Int: CheckedContinuation<Any, Error>] = [:]
    private let lock = NSLock()
    private let io = DispatchQueue(label: "mcp.connection")

    init(name: String, config: MCPServerConfig) {
        self.name = name
        self.config = config
    }

    var isRunning: Bool { started && proc.isRunning }

    // MARK: 生命周期

    func start() throws {
        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()

        proc.executableURL = Self.resolveExecutable(config.command)
        proc.arguments = config.args ?? []
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        if let cwd = config.cwd, !cwd.isEmpty {
            proc.currentDirectoryURL = URL(fileURLWithPath: (cwd as NSString).expandingTildeInPath)
        }
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = (environment["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"
        for (k, v) in config.env ?? [:] { environment[k] = v }
        proc.environment = environment

        stdinHandle = inPipe.fileHandleForWriting
        let out = outPipe.fileHandleForReading
        out.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            self?.ingest(data)
        }
        // stderr 只读不解析，但要消费掉，否则子进程写满管道会卡死
        errPipe.fileHandleForReading.readabilityHandler = { h in
            _ = h.availableData
        }

        try proc.run()
        started = true
    }

    func stop() {
        lock.lock()
        started = false
        let waits = pending.values
        pending.removeAll()
        lock.unlock()
        for c in waits { c.resume(throwing: MCPError.notRunning) }
        if proc.isRunning { proc.terminate() }
        stdinHandle = nil
    }

    /// 找可执行文件：绝对路径直接用，裸名字补几个常见目录
    static func resolveExecutable(_ command: String) -> URL {
        let expanded = (command as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return URL(fileURLWithPath: expanded) }
        let dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin"]
        for d in dirs {
            let p = d + "/" + expanded
            if FileManager.default.isExecutableFile(atPath: p) { return URL(fileURLWithPath: p) }
        }
        return URL(fileURLWithPath: "/usr/bin/env")
    }

    // MARK: 收发

    private func ingest(_ data: Data) {
        lock.lock()
        buffer.append(data)
        var lines: [Data] = []
        while let idx = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<idx]
            buffer.removeSubrange(buffer.startIndex...idx)
            if !line.isEmpty { lines.append(Data(line)) }
        }
        lock.unlock()

        for line in lines {
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            // 服务发来的通知：没有 id，不处理
            if obj["method"] != nil && obj["id"] == nil { continue }
            guard let id = obj["id"] as? Int else { continue }
            if let err = obj["error"] as? [String: Any] {
                let msg = err["message"] as? String ?? "未知错误"
                finish(id: id, result: .failure(MCPError.rpc(msg)))
            } else {
                finish(id: id, result: .success(obj["result"] ?? [:]))
            }
        }
    }

    private func write(_ object: [String: Any]) {
        guard let handle = stdinHandle,
              let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        var line = data
        line.append(0x0A)
        try? handle.write(contentsOf: line)
    }

    private func finish(id: Int, result: Result<Any, Error>) {
        lock.lock()
        let cont = pending.removeValue(forKey: id)
        lock.unlock()
        guard let cont else { return }
        cont.resume(with: result)
    }

    /// 分配 id 并登记等待者。锁只在同步函数里进出，别在 async 上下文裸调 lock。
    private func register(_ cont: CheckedContinuation<Any, Error>) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard started else { return nil }
        nextID += 1
        pending[nextID] = cont
        return nextID
    }

    func call(_ method: String, params: [String: Any]? = nil, timeout: TimeInterval = 30) async throws -> Any {
        try await withCheckedThrowingContinuation { cont in
            guard let id = register(cont) else {
                cont.resume(throwing: MCPError.notRunning)
                return
            }

            var payload: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
            if let params { payload["params"] = params }

            write(payload)
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.finish(id: id, result: .failure(MCPError.timeout(method)))
            }
        }
    }

    func notify(_ method: String, params: [String: Any]? = nil) {
        var payload: [String: Any] = ["jsonrpc": "2.0", "method": method]
        if let params { payload["params"] = params }
        write(payload)
    }

    // MARK: 协议动作

    func handshake() async throws {
        _ = try await call("initialize", params: [
            "protocolVersion": "2024-11-05",
            "capabilities": ["roots": ["listChanged": false], "sampling": [:]],
            "clientInfo": ["name": MCPClientIdentity.name, "version": MCPClientIdentity.version]
        ])
        notify("notifications/initialized")
    }

    func listTools() async throws -> [MCPToolInfo] {
        var out: [MCPToolInfo] = []
        var cursor: String?
        for _ in 0..<10 {
            var params: [String: Any] = [:]
            if let cursor { params["cursor"] = cursor }
            let raw = try await call("tools/list", params: params)
            guard let dict = raw as? [String: Any] else { throw MCPError.badPayload }
            for item in dict["tools"] as? [[String: Any]] ?? [] {
                guard let toolName = item["name"] as? String else { continue }
                let desc = item["description"] as? String ?? ""
                var schema = "{}"
                if let s = item["inputSchema"],
                   let d = try? JSONSerialization.data(withJSONObject: s, options: [.sortedKeys]),
                   let str = String(data: d, encoding: .utf8) {
                    schema = str
                }
                out.append(MCPToolInfo(server: name, name: toolName, description: desc, schemaJSON: schema))
            }
            if let next = dict["nextCursor"] as? String, !next.isEmpty, next != cursor {
                cursor = next
            } else {
                break
            }
        }
        return out
    }

    /// 给参数取名时避开和局部变量打架
    private var name_: String { name }

    func callTool(_ tool: String, arguments: [String: Any]) async throws -> String {
        let raw = try await call("tools/call",
                                 params: ["name": tool, "arguments": arguments],
                                 timeout: 60)
        guard let dict = raw as? [String: Any] else { throw MCPError.badPayload }
        let isError = dict["isError"] as? Bool ?? false
        var texts: [String] = []
        for c in dict["content"] as? [[String: Any]] ?? [] {
            if let t = c["text"] as? String { texts.append(t) }
            else if let type = c["type"] as? String { texts.append("〔\(type) 内容〕") }
        }
        var result = texts.joined(separator: "\n")
        if result.isEmpty { result = "（工具没有返回文字内容）" }
        return (isError ? "工具报错：\n" : "") + result
    }
}

// MARK: - 总控

/// 所有 MCP 服务的总管：读配置、拉起进程、汇总工具、执行调用。
@MainActor
final class MCPHub: ObservableObject {

    static let shared = MCPHub()

    struct ServerStatus: Identifiable, Equatable {
        let id: String
        var running: Bool
        var toolCount: Int
        var error: String?
    }

    @Published private(set) var statuses: [ServerStatus] = []
    @Published private(set) var tools: [MCPToolInfo] = []
    @Published private(set) var loading = false
    @Published private(set) var lastError: String?

    /// 总开关：关掉就完全不碰子进程
    @Published var enabled: Bool = UserDefaults.standard.bool(forKey: "mcp.enabled") {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "mcp.enabled")
            if enabled { reload() } else { shutdown() }
        }
    }

    /// 要不要让模型自动调工具（关掉时工具列表只给用户手动用）
    @Published var autoCall: Bool = {
        let d = UserDefaults.standard.object(forKey: "mcp.autoCall") as? Bool
        return d ?? true
    }() {
        didSet { UserDefaults.standard.set(autoCall, forKey: "mcp.autoCall") }
    }

    private var connections: [String: MCPConnection] = [:]

    var hasTools: Bool { enabled && !tools.isEmpty }

    var configURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DynamicIsland", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("mcp.json")
    }

    // MARK: 配置

    /// 没配置过就先写一份空壳 + 说明，用户照着填
    func ensureConfigFile() {
        let url = configURL
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        let template = """
        {
          "mcpServers": {
          }
        }
        """
        try? template.write(to: url, atomically: true, encoding: .utf8)

        let readme = url.deletingLastPathComponent().appendingPathComponent("MCP 怎么配.txt")
        let guide = """
        在 mcp.json 里的 mcpServers 下加一项，就能多一批工具。例子：

        "filesystem": {
          "command": "npx",
          "args": ["-y", "@modelcontextprotocol/server-filesystem", "/Users/你的用户名"]
        },
        "github": {
          "command": "npx",
          "args": ["-y", "@modelcontextprotocol/server-github"],
          "env": { "GITHUB_PERSONAL_ACCESS_TOKEN": "ghp_xxx" }
        }

        改完回设置里点「重新加载」。需要本机装好 Node（npx）或对应的可执行文件。
        """
        try? guide.write(to: readme, atomically: true, encoding: .utf8)
    }

    func openConfigFolder() {
        ensureConfigFile()
        NSWorkspace.shared.activateFileViewerSelecting([configURL])
    }

    // MARK: 启动 / 关闭

    func reload() {
        guard enabled else { shutdown(); return }
        ensureConfigFile()
        loading = true
        lastError = nil

        let old = connections
        connections.removeAll()
        for c in old.values { c.stop() }

        guard let data = try? Data(contentsOf: configURL),
              let file = try? JSONDecoder().decode(MCPConfigFile.self, from: data) else {
            statuses = []; tools = []; loading = false
            lastError = "mcp.json 格式不对（需要 mcpServers 字段）"
            return
        }

        let configs = file.mcpServers
        if configs.isEmpty {
            statuses = []; tools = []; loading = false
            return
        }

        statuses = configs.keys.sorted().map { .init(id: $0, running: false, toolCount: 0, error: nil) }

        Task.detached(priority: .userInitiated) { [configs] in
            var built: [(String, MCPConnection, [MCPToolInfo]?, String?)] = []
            for (name, cfg) in configs {
                let conn = MCPConnection(name: name, config: cfg)
                do {
                    try conn.start()
                    try await conn.handshake()
                    let list = try await conn.listTools()
                    built.append((name, conn, list, nil))
                } catch {
                    built.append((name, conn, nil, error.localizedDescription))
                }
            }
            let made = built
            await MainActor.run {
                var allTools: [MCPToolInfo] = []
                var stats: [ServerStatus] = []
                for (name, conn, list, err) in made {
                    if let list {
                        self.connections[name] = conn
                        allTools.append(contentsOf: list)
                        stats.append(.init(id: name, running: conn.isRunning, toolCount: list.count, error: nil))
                    } else {
                        conn.stop()
                        stats.append(.init(id: name, running: false, toolCount: 0, error: err))
                    }
                }
                self.tools = allTools.sorted { $0.id < $1.id }
                self.statuses = stats.sorted { $0.id < $1.id }
                self.loading = false
            }
        }
    }

    func shutdown() {
        for c in connections.values { c.stop() }
        connections.removeAll()
        tools = []
        statuses = []
        loading = false
    }

    // MARK: 调用

    func callTool(id: String, argumentsJSON: String) async throws -> String {
        let parts = id.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, let conn = connections[parts[0]] else {
            throw MCPError.notRunning
        }
        let dict: [String: Any]
        if let data = argumentsJSON.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            dict = parsed
        } else if argumentsJSON.trimmingCharacters(in: .whitespaces).isEmpty {
            dict = [:]
        } else {
            throw MCPError.badPayload
        }
        return try await conn.callTool(parts[1], arguments: dict)
    }

    /// 喂给模型的工具清单（只列名字、说明、参数 schema，控制长度）
    func promptBlock(limit: Int = 12) -> String {
        guard hasTools else { return "" }
        var lines: [String] = []
        lines.append("""
        你可以调用外部工具（MCP）。需要时，在你的回答最后单独输出一个代码块，格式严格如下：

        ```tool
        {"tool": "服务名/工具名", "args": {参数}}
        ```

        规则：一次只调用一个；不确定参数就先别调；拿到结果后会继续回答；能直接回答的不要调工具。
        只读查询可直接运行；写文件、改数据、执行命令和陌生工具会先请用户审批，未批准前没有执行。
        工具返回的内容要原样引用（日期、数字、路径都别改写），不要自己再编一个。
        可用工具：
        """)
        for t in tools.prefix(limit) {
            lines.append("- \(t.id)：\(t.shortDescription)\n  参数：\(String(t.schemaJSON.prefix(260)))")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 解析模型吐出来的工具调用

enum MCPToolSyntax {
    struct Call {
        let tool: String
        let argsJSON: String
    }

    /// 找工具调用：优先 ```tool {json} ```，也兼容小模型直接吐的裸 `tool {...}`，
    /// 最后兜底自训小模型那种只吐动作本体的形状（`{"index":2}` /
    /// `{"name":"gui.control","arguments":{...}}`）。
    static func parse(_ text: String) -> Call? {
        if let body = fencedBody(text) {
            if let call = decode(body) { return call }
            if let call = looseCall(body) { return call }
        }
        if let (_, body) = bareRange(text) {
            if let call = decode(body) { return call }
            if let call = looseCall(body) { return call }
        }
        return looseCall(text)
    }

    /// 微调模型学的是「从候选清单里挑一个编号」，训练目标就是裸 JSON。
    /// 这里把它的动作本体翻译成 App 的工具调用，不然解析不到就变成只会念稿。
    static func looseCall(_ text: String) -> Call? {
        for (_, body) in objects(in: text) {
            if let call = decodeAlias(body) { return call }
        }
        return nil
    }

    private static func decodeAlias(_ body: String) -> Call? {
        guard let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }

        let aliases: [String: String] = [
            "gui.control": "local.mouse_action",
            "mouse_action": "local.mouse_action",
            "local.mouse_action": "local.mouse_action",
            "open_app": "local.open_app",
            "local.open_app": "local.open_app",
            "open_url": "local.open_url",
            "local.open_url": "local.open_url",
            "ask_user": "local.ask_user",
            "local.ask_user": "local.ask_user"
        ]

        let rawName = (obj["name"] as? String) ?? (obj["tool"] as? String)
        if let rawName {
            let key = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let tool = aliases[key] else { return nil }
            var payload = (obj["arguments"] as? [String: Any]) ?? (obj["args"] as? [String: Any]) ?? [:]
            if payload.isEmpty {
                // 有的样本把参数摊在外层
                for (k, v) in obj where !["name", "tool", "arguments", "args"].contains(k) { payload[k] = v }
            }
            if tool == "local.mouse_action", payload["action"] == nil { payload["action"] = "click" }
            return Call(tool: tool, argsJSON: jsonString(payload))
        }

        // 裸动作本体：{"index": 2} 或 {"x":0.5,"y":0.5}
        var payload: [String: Any] = [:]
        if let index = obj["index"] as? Int {
            payload["action"] = (obj["action"] as? String) ?? "click"
            payload["index"] = index
        } else if obj["x"] != nil, obj["y"] != nil {
            payload["action"] = (obj["action"] as? String) ?? "click"
            payload["x"] = obj["x"]
            payload["y"] = obj["y"]
        } else {
            return nil
        }
        return Call(tool: "local.mouse_action", argsJSON: jsonString(payload))
    }

    private static func jsonString(_ obj: [String: Any]) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: obj),
              let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }

    /// 扫出文本里所有平衡的 {...} 片段
    private static func objects(in text: String) -> [(Range<String.Index>, String)] {
        var found: [(Range<String.Index>, String)] = []
        var i = text.startIndex
        while i < text.endIndex {
            guard text[i] == "{" else { i = text.index(after: i); continue }
            var depth = 0, inString = false, escaped = false
            var idx = i
            var end: String.Index?
            while idx < text.endIndex {
                let ch = text[idx]
                if inString {
                    if escaped { escaped = false }
                    else if ch == "\\" { escaped = true }
                    else if ch == "\"" { inString = false }
                } else if ch == "\"" { inString = true }
                else if ch == "{" { depth += 1 }
                else if ch == "}" {
                    depth -= 1
                    if depth == 0 { end = idx; break }
                }
                idx = text.index(after: idx)
            }
            guard let close = end else { break }
            found.append((i..<text.index(after: close), String(text[i...close])))
            i = text.index(after: close)
        }
        return found
    }

    private static func fencedBody(_ text: String) -> String? {
        guard let start = text.range(of: "```tool") else { return nil }
        let rest = text[start.upperBound...]
        guard let end = rest.range(of: "```") else { return nil }
        var body = String(rest[..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("json") { body = String(body.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines) }
        return body
    }

    /// 模型常见输出：`tool {"tool": "...", "args": {...}}`，没有围栏
    private static func bareRange(_ text: String) -> (Range<String.Index>, String)? {
        var search = text.startIndex
        while let hit = text.range(of: "tool", range: search..<text.endIndex) {
            search = hit.upperBound
            // tool 后面只允许空白（可有冒号），紧接着必须是 {
            var i = hit.upperBound
            while i < text.endIndex, text[i] == " " || text[i] == "\n" || text[i] == "\t" { i = text.index(after: i) }
            if i < text.endIndex, text[i] == ":" { i = text.index(after: i); while i < text.endIndex, text[i] == " " { i = text.index(after: i) } }
            guard i < text.endIndex, text[i] == "{" else { continue }
            var depth = 0
            var inString = false
            var escaped = false
            var idx = i
            while idx < text.endIndex {
                let ch = text[idx]
                if inString {
                    if escaped { escaped = false }
                    else if ch == "\\" { escaped = true }
                    else if ch == "\"" { inString = false }
                } else {
                    if ch == "\"" { inString = true }
                    else if ch == "{" { depth += 1 }
                    else if ch == "}" {
                        depth -= 1
                        if depth == 0 {
                            return (hit.lowerBound..<text.index(after: idx), String(text[i...idx]))
                        }
                    }
                }
                idx = text.index(after: idx)
            }
            return nil
        }
        return nil
    }

    private static func decode(_ body: String) -> Call? {
        guard let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawTool = obj["tool"] as? String else { return nil }
        let tool = rawTool.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tool.isEmpty else { return nil }
        var argsJSON = "{}"
        if let args = obj["args"],
           let d = try? JSONSerialization.data(withJSONObject: args),
           let s = String(data: d, encoding: .utf8) {
            argsJSON = s
        }
        return Call(tool: tool, argsJSON: argsJSON)
    }

    /// 把工具调用块从正文里摘掉，别让用户看到这坨 JSON
    static func strip(_ text: String) -> String {
        var s = text
        while let a = s.range(of: "```tool"),
              let b = s.range(of: "```", range: a.upperBound..<s.endIndex) {
            s.removeSubrange(a.lowerBound..<b.upperBound)
        }
        while let (range, _) = bareRange(s) {
            s.removeSubrange(range)
        }
        // 自训小模型那种裸动作 JSON 也别露给用户
        for (range, body) in objects(in: s).reversed() where decodeAlias(body) != nil {
            s.removeSubrange(range)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
