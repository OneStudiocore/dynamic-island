import Foundation

/// 一个可编码模型的连接参数：本地 Ollama、云端 OpenAI 兼容接口、或自定义 API。
struct CodingModelConfig: Equatable {
    enum Source: String { case local, cloud, custom }

    var source: Source
    var providerName: String
    var baseURL: String
    var apiKey: String
    var model: String
    var providerID: UUID?

    var displayName: String {
        if providerName.isEmpty { return model }
        return "\(providerName) · \(model)"
    }
}

/// 不绑定 Codex 的编码引擎。
///
/// 所有模型都走同一套「一次只回一个 JSON 动作」的协议：
/// list / read / write / replace / run / finish。这样即使模型不会 tool calling，
/// 只要能按 JSON 说话，就能读文件、改文件、跑构建。云端和本地走同一份代码。
@MainActor
final class CodingAgentService: ObservableObject {

    enum Event {
        case status(String)
        case command(String)
        case output(String)
        case file(String, String)
        case message(String)
        case failed(String)
        case finished
    }

    @Published private(set) var running = false

    private var task: Task<Void, Never>?

    private static let maxSteps = 14

    func start(prompt: String,
               workspace: URL,
               config: CodingModelConfig,
               onEvent: @escaping (Event) -> Void) {
        stop()
        running = true
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.run(prompt: prompt, workspace: workspace,
                                   config: config, onEvent: onEvent)
            } catch is CancellationError {
                onEvent(.status("已停止"))
            } catch {
                onEvent(.failed(error.localizedDescription))
            }
            self.running = false
            onEvent(.finished)
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        running = false
    }

    // MARK: - 主循环

    private func run(prompt: String,
                     workspace: URL,
                     config: CodingModelConfig,
                     onEvent: @escaping (Event) -> Void) async throws {
        let tree = Self.treeSummary(workspace)
        let system = Self.systemPrompt(workspace: workspace)
        var messages: [[String: String]] = [
            ["role": "system", "content": system],
            ["role": "user", "content": """
            TASK:
            \(prompt)

            WORKSPACE:
            \(workspace.path)

            CURRENT FILES (partial):
            \(tree)

            Reply with exactly one JSON action now.
            """]
        ]

        onEvent(.status("连接 \(config.model)"))
        var parseFailures = 0

        for step in 0..<Self.maxSteps {
            try Task.checkCancellation()
            if step > 0 { onEvent(.status("思考中")) }

            let raw = try await Self.request(config: config, messages: messages)
            guard let action = Self.parseAction(raw) else {
                parseFailures += 1
                if parseFailures >= 2 {
                    onEvent(.message(raw.trimmingCharacters(in: .whitespacesAndNewlines)))
                    return
                }
                messages.append(["role": "assistant", "content": String(raw.prefix(4000))])
                messages.append(["role": "user", "content": """
                Your reply was not a valid action JSON. Reply with ONE JSON object only, for example:
                {"action":"list","path":"."}
                """])
                continue
            }

            parseFailures = 0
            let name = action.name
            if name == "finish" || name == "done" {
                let summary = (action.json["summary"] as? String)
                    ?? (action.json["message"] as? String)
                    ?? "完成。"
                onEvent(.message(summary))
                return
            }

            onEvent(.status(Self.statusText(for: action)))
            let observation: String
            do {
                observation = try await Self.execute(action: action,
                                                      workspace: workspace,
                                                      onEvent: onEvent)
            } catch {
                observation = "ERROR: \(error.localizedDescription)"
            }

            messages.append(["role": "assistant", "content": String(raw.prefix(6000))])
            messages.append(["role": "user", "content": """
            OBSERVATION:
            \(observation)

            Next action JSON only.
            """])

            // 只留系统提示、原始任务和最近几步，避免本地模型上下文被文件内容撑爆
            if messages.count > 12 {
                messages = Array(messages.prefix(2)) + Array(messages.suffix(8))
            }
        }

        onEvent(.message("已到 \(Self.maxSteps) 步上限，先把控制权交回给你。"))
    }

    // MARK: - 动作执行

    private static func execute(action: Action,
                                workspace: URL,
                                onEvent: @escaping (Event) -> Void) async throws -> String {
        switch action.name {
        case "list", "ls":
            let rel = action.json["path"] as? String ?? "."
            let url = try resolve(rel, in: workspace)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
                return "ERROR: not a directory: \(rel)"
            }
            let text = listTree(url, root: workspace, depth: 3)
            onEvent(.output(text))
            return text

        case "read", "cat":
            let rel = action.json["path"] as? String ?? ""
            let url = try resolve(rel, in: workspace)
            let text = try String(contentsOf: url, encoding: .utf8)
            let start = max(1, action.json["start"] as? Int ?? 1)
            let end = action.json["end"] as? Int ?? Int.max
            let lines = text.components(separatedBy: .newlines)
            let slice = lines.dropFirst(start - 1).prefix(max(1, end - start + 1))
            var out = slice.enumerated().map { "\(start + $0.offset): \($0.element)" }.joined(separator: "\n")
            if out.count > 6000 { out = String(out.prefix(6000)) + "\n…（已截断）" }
            onEvent(.output(out))
            return out.isEmpty ? "(empty file)" : out

        case "write", "create":
            let rel = action.json["path"] as? String ?? ""
            let content = action.json["content"] as? String ?? ""
            let url = try resolve(rel, in: workspace)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
            onEvent(.file(relativePath(url, root: workspace), "写入"))
            return "WROTE \(relativePath(url, root: workspace)) (\(content.count) chars)"

        case "replace", "edit":
            let rel = action.json["path"] as? String ?? ""
            let old = action.json["old"] as? String ?? ""
            let new = action.json["new"] as? String ?? ""
            let url = try resolve(rel, in: workspace)
            var text = try String(contentsOf: url, encoding: .utf8)
            guard !old.isEmpty, text.contains(old) else {
                return "ERROR: old text not found in \(rel). Read the file again and copy the exact text."
            }
            text = text.replacingOccurrences(of: old, with: new)
            try text.write(to: url, atomically: true, encoding: .utf8)
            onEvent(.file(relativePath(url, root: workspace), "修改"))
            return "PATCHED \(relativePath(url, root: workspace))"

        case "run", "shell", "command":
            let command = action.json["command"] as? String ?? ""
            guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return "ERROR: empty command"
            }
            if let reason = blockedCommand(command) {
                onEvent(.failed(reason))
                return "ERROR: \(reason)"
            }
            onEvent(.command(command))
            let result = await Task.detached {
                runProcess(command, in: workspace)
            }.value
            let out = result.output.isEmpty ? "(no output)" : result.output
            onEvent(.output(out))
            return "EXIT \(result.code)\n\(out)"

        default:
            return "ERROR: unknown action '\(action.name)'. Use list/read/write/replace/run/finish."
        }
    }

    // MARK: - 协议

    struct Action {
        let name: String
        let json: [String: Any]
    }

    static func parseAction(_ raw: String) -> Action? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            if let firstNewline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: firstNewline)...])
            }
            if let fence = text.range(of: "```", options: .backwards) {
                text = String(text[..<fence.lowerBound])
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}") else { return nil }
        text = String(text[start...end])
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let name = (object["action"] as? String)
            ?? (object["tool"] as? String)
            ?? (object["name"] as? String)
        guard let name, !name.isEmpty else { return nil }
        return Action(name: name.lowercased(), json: object)
    }

    private static func statusText(for action: Action) -> String {
        switch action.name {
        case "list", "ls": return "查看目录"
        case "read", "cat": return "读取文件"
        case "write", "create": return "写入文件"
        case "replace", "edit": return "修改文件"
        case "run", "shell", "command": return "执行命令"
        default: return "继续"
        }
    }

    private static func systemPrompt(workspace: URL) -> String {
        """
        You are the coding engine inside a macOS island app. You work only inside:
        \(workspace.path)

        You do not have native tool calling. Instead, every reply MUST be exactly one
        JSON object and nothing else. The app executes it and sends you the result.

        Allowed actions:
        {"action":"list","path":"."}
        {"action":"read","path":"relative/file","start":1,"end":200}
        {"action":"write","path":"relative/file","content":"full file content"}
        {"action":"replace","path":"relative/file","old":"exact old text","new":"new text"}
        {"action":"run","command":"shell command"}
        {"action":"finish","summary":"short summary of what changed"}

        Rules:
        - Paths are relative to the workspace. Never use absolute paths or "..".
        - Read a file before editing it. Prefer replace for small edits, write for new files.
        - You may run builds/tests. Commands run in the workspace.
        - Do not run sudo, shutdown, disk formatting, or anything outside the project.
        - Keep going until the task is done, then call finish.
        - Reply in the user's language in the final summary.
        """
    }

    private static func treeSummary(_ workspace: URL) -> String {
        listTree(workspace, root: workspace, depth: 2, limit: 120)
    }

    private static func listTree(_ url: URL, root: URL, depth: Int, limit: Int = 220) -> String {
        let skip: Set<String> = [".git", ".build", "node_modules", "Library", "DerivedData",
                                 ".next", "dist", "build", ".venv", "__pycache__"]
        var lines: [String] = []
        func walk(_ dir: URL, level: Int) {
            guard lines.count < limit, level <= depth else { return }
            let items = (try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles])) ?? []
            for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard lines.count < limit else { break }
                let name = item.lastPathComponent
                if skip.contains(name) { continue }
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                let rel = relativePath(item, root: root)
                lines.append(isDir ? rel + "/" : rel)
                if isDir { walk(item, level: level + 1) }
            }
        }
        walk(url, level: 1)
        if lines.isEmpty { return "(empty directory)" }
        if lines.count >= limit { lines.append("…（列表已截断）") }
        return lines.joined(separator: "\n")
    }

    // MARK: - 路径与命令安全

    private static func resolve(_ rel: String, in workspace: URL) throws -> URL {
        let clean = rel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !clean.hasPrefix("/"), !clean.hasPrefix("~") else {
            throw CodingError.badPath("只能用工作目录内的相对路径")
        }
        let root = workspace.resolvingSymlinksInPath().standardizedFileURL
        let url = URL(fileURLWithPath: clean, relativeTo: root)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard url.path == root.path || url.path.hasPrefix(rootPath) else {
            throw CodingError.badPath("路径跑出工作目录了")
        }
        return url
    }

    private static func relativePath(_ url: URL, root: URL) -> String {
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard path.hasPrefix(base) else { return path }
        var rel = String(path.dropFirst(base.count))
        if rel.hasPrefix("/") { rel.removeFirst() }
        return rel.isEmpty ? "." : rel
    }

    private static func blockedCommand(_ command: String) -> String? {
        let c = " " + command.lowercased() + " "
        let banned = [" sudo ", " shutdown", " reboot", " diskutil ", " mkfs", " launchctl ",
                      " csrutil ", " defaults write ", " rm -rf /", " rm -rf ~", ":(){",
                      " > /dev/", " chmod -r 777 /", " git push --force "]
        for b in banned where c.contains(b) {
            return "为了安全，这条命令被拦下了：\(command)"
        }
        if c.contains("| sh") || c.contains("| bash") || c.contains("| zsh") {
            return "不执行把网络内容直接管道给 shell 的命令"
        }
        if let regex = try? NSRegularExpression(pattern: #"\brm\s+(-[a-z]+\s+)*(/|~|\.\.)"#),
           regex.firstMatch(in: c, range: NSRange(c.startIndex..., in: c)) != nil {
            return "不允许删除工作目录以外的路径"
        }
        return nil
    }

    struct ProcessResult {
        let code: Int32
        let output: String
    }

    nonisolated private static func runProcess(_ command: String, in workspace: URL) -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        process.currentDirectoryURL = workspace
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return ProcessResult(code: -1, output: "启动命令失败：\(error.localizedDescription)")
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        var text = String(data: data, encoding: .utf8) ?? ""
        if text.count > 8000 { text = String(text.prefix(8000)) + "\n…（输出已截断）" }
        return ProcessResult(code: process.terminationStatus, output: text)
    }

    // MARK: - HTTP

    private struct OutMessage: Encodable { let role: String; let content: String }
    private struct Body: Encodable {
        let model: String
        let messages: [OutMessage]
        let temperature: Double
        let max_tokens: Int
        let stream: Bool
    }
    private struct Response: Decodable {
        struct Choice: Decodable { let message: InMessage? }
        let choices: [Choice]
    }
    private struct InMessage: Decodable { let content: String? }

    private static func request(config: CodingModelConfig,
                                messages: [[String: String]]) async throws -> String {
        guard let url = endpoint(config.baseURL) else { throw CodingError.badURL }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        }
        let msgs = messages.map { OutMessage(role: $0["role"] ?? "user", content: $0["content"] ?? "") }
        req.httpBody = try JSONEncoder().encode(
            Body(model: config.model, messages: msgs, temperature: 0.2,
                 max_tokens: 8192, stream: false)
        )

        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard code == 200 else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw CodingError.http(code, String(body.prefix(300)))
        }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data),
              let content = decoded.choices.first?.message?.content,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CodingError.empty
        }
        return content
    }

    private static func endpoint(_ base: String) -> URL? {
        var root = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while root.hasSuffix("/") { root.removeLast() }
        guard !root.isEmpty else { return nil }
        if root.hasSuffix("/chat/completions") { return URL(string: root) }
        return URL(string: root + "/chat/completions")
    }

    enum CodingError: LocalizedError {
        case badURL
        case badPath(String)
        case http(Int, String)
        case empty

        var errorDescription: String? {
            switch self {
            case .badURL: return "API 地址格式不对"
            case .badPath(let text): return text
            case .http(let code, let body):
                return "模型返回 \(code)：\(body.isEmpty ? "检查 API Key 和模型名" : body)"
            case .empty: return "模型没有返回内容"
            }
        }
    }
}
