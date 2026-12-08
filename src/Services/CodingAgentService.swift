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
    /// 云端厂商预设 id（deepseek / moonshot / ...），本地和自定义为 nil
    var presetId: String? = nil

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
        case thought(String)
        case thoughtDelta(String)
        case thoughtDone
        case say(String)
        case sayDelta(String)
        /// 正在流式写入的文件：path + 目前已到达的代码。
        case codeDraft(String, String)
        case plan([String])
        case step(Int, String)      // 1-based 计划序号；0 表示让界面顺延到下一个未完成项
        case command(String)
        case output(String)
        case file(String, String, String?, String)   // path, 动作, 改前, 改后
        case message(String)
        case messageDelta(String)
        case failed(String)
        case finished
    }

    @Published private(set) var running = false

    private var task: Task<Void, Never>?

    private static let maxSteps = 40

    func start(prompt: String,
               workspace: URL,
               config: CodingModelConfig,
               temperature: Double = 0.2,
               onContext: @escaping (Double) -> Void = { _ in },
               onEvent: @escaping (Event) -> Void) {
        stop()
        running = true
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.run(prompt: prompt, workspace: workspace,
                                   config: config, temperature: temperature,
                                   onContext: onContext, onEvent: onEvent)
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
                     temperature: Double,
                     onContext: @escaping (Double) -> Void,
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
        let startedAt = Date()
        var lastRaw = ""
        var lastKey = ""
        var sameKeyCount = 0
        var written: [String: String] = [:]

        for step in 0..<Self.maxSteps {
            try Task.checkCancellation()
            if Date().timeIntervalSince(startedAt) > 300 {
                onEvent(.message("这一轮超过 300 秒，我先停下来把控制权交回给你。"))
                return
            }
            if step > 0 { onEvent(.status("思考中")) }

            // 上下文环要的是「这一轮实际喂给模型多少」，不是界面上显示了几行字
            onContext(Self.promptTokens(messages))

            let reply: ModelReply
            do {
                reply = try await Self.requestStreaming(config: config, messages: messages, temperature: temperature, onEvent: onEvent)
            } catch CodingError.empty {
                // 有些第三方兼容接口声称支持 SSE 但不发 delta；退回整段请求。
                reply = try await Self.request(config: config, messages: messages, temperature: temperature)
            }
            let raw = reply.content
            if raw.trimmingCharacters(in: .whitespacesAndNewlines) == lastRaw {
                onEvent(.message("模型开始重复上一条动作，我已停止这一轮，避免空转。"))
                return
            }
            lastRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !reply.reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                onEvent(.thought(reply.reasoning))
            }
            guard let action = Self.parseAction(raw) else {
                try? raw.write(toFile: "/tmp/coding-last-raw.txt", atomically: true, encoding: .utf8)
                parseFailures += 1
                if parseFailures >= 2 {
                    onEvent(.message("模型返回的格式无法解析，任务已停止。原始响应已保存到 /tmp/coding-last-raw.txt。"))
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
            if reply.reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let thought = action.json["thought"] as? String,
               !thought.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                onEvent(.thought(thought))
            }
            let name = action.name
            let actionPath = action.json["path"] as? String ?? ""
            let key = "\(name)|\(actionPath)"
            if key == lastKey { sameKeyCount += 1 } else { sameKeyCount = 0; lastKey = key }
            if sameKeyCount >= 2 {
                onEvent(.message("同一个动作重复了 3 次（\(name) \(actionPath)），我先停下来，避免死循环。"))
                return
            }
            if (name == "write" || name == "replace"), !actionPath.isEmpty,
               let content = (action.json["content"] as? String) ?? (action.json["new"] as? String),
               let old = written[actionPath], old == content {
                onEvent(.message("已经写过 \(actionPath)，内容完全相同，本轮直接收尾。"))
                return
            }
            if name != "finish" && name != "done" {
                let spoken = (action.json["say"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let spoken, !spoken.isEmpty {
                    onEvent(.say(String(spoken.prefix(300))))
                } else {
                    let fallback = Self.sayText(for: action)
                    if !fallback.isEmpty { onEvent(.say(fallback)) }
                }
            }
            if let plan = action.json["plan"] as? [String] {
                let titles = plan.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if !titles.isEmpty { onEvent(.plan(titles)) }
            }
            if name == "finish" || name == "done" {
                let summary = (action.json["summary"] as? String)
                    ?? (action.json["message"] as? String)
                    ?? "完成。"
                onEvent(.message(summary))
                return
            }

            let planStep = action.json["step"] as? Int ?? 0
            onEvent(.step(planStep, "running"))
            onEvent(.status(Self.statusText(for: action)))
            if (name == "write" || name == "replace"), !actionPath.isEmpty,
               let content = (action.json["content"] as? String) ?? (action.json["new"] as? String) {
                written[actionPath] = content
            }
            let observation: String
            do {
                observation = try await Self.execute(action: action,
                                                      workspace: workspace,
                                                      onEvent: onEvent)
            } catch {
                observation = "ERROR: \(error.localizedDescription)"
            }
            onEvent(.step(planStep, observation.hasPrefix("ERROR:") ? "failed" : "done"))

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

    /// 把这一轮要发出去的 messages 全文折算成 token（中文 1.5 字/token，代码 4 字/token）
    private static func promptTokens(_ messages: [[String: String]]) -> Double {
        ContextMeter.tokens(in: messages.map { $0["content"] ?? "" })
    }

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
            let before = try? String(contentsOf: url, encoding: .utf8)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
            onEvent(.file(relativePath(url, root: workspace), "写入", before, content))
            return "WROTE \(relativePath(url, root: workspace)) (\(content.count) chars)"

        case "replace", "edit":
            let rel = action.json["path"] as? String ?? ""
            let old = action.json["old"] as? String ?? ""
            let new = action.json["new"] as? String ?? ""
            let url = try resolve(rel, in: workspace)
            let before = try String(contentsOf: url, encoding: .utf8)
            guard !old.isEmpty, before.contains(old) else {
                return "ERROR: old text not found in \(rel). Read the file again and copy the exact text."
            }
            let after = before.replacingOccurrences(of: old, with: new)
            try after.write(to: url, atomically: true, encoding: .utf8)
            onEvent(.file(relativePath(url, root: workspace), "修改", before, after))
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
        text = repairJSONStrings(text)
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        // Gemma 等小模型常把动作套一层：{"action":{"type":"write", ...}, "plan":[...]}
        var json = object
        var name = (object["action"] as? String)
            ?? (object["tool"] as? String)
            ?? (object["name"] as? String)
        if let nested = object["action"] as? [String: Any] {
            name = (nested["type"] as? String)
                ?? (nested["action"] as? String)
                ?? (nested["name"] as? String)
            for (key, value) in nested where json[key] == nil {
                json[key] = value
            }
        }
        guard let name, !name.isEmpty else { return nil }
        return Action(name: name.lowercased(), json: json)
    }

    /// 小模型经常在 JSON 字符串里直接换行、或写出没转义的引号。
    /// 这里按“字符串结束后的下一个非空白字符”判断闭合：只有 , } ] : 或结尾才算闭合，
    /// 其余引号一律当作内容里的裸引号补上反斜杠。
    static func repairJSONStrings(_ text: String) -> String {
        let chars = Array(text)
        var out = ""
        var inString = false
        var escaped = false
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inString {
                if escaped {
                    // 代码里常见的 Swift 字符串插值会写成 "\(...)"；
                    // 反斜杠后面不是合法 JSON 转义时，补成 "\\(" 再交给 JSON 解析。
                    let validEscapes = "\"\\/bfnrtu"
                    if validEscapes.contains(c) {
                        out.append(c)
                    } else {
                        // 原反斜杠已经写进 out 了，这里只再补一个：
                        // 输入 \(  -> 输出 \\(，JSON 解码后仍是 \(。
                        out.append("\\")
                        out.append(c)
                    }
                    escaped = false
                    i += 1
                    continue
                }
                if c == "\\" {
                    out.append(c)
                    escaped = true
                    i += 1
                    continue
                }
                if c == "\"" {
                    var j = i + 1
                    while j < chars.count, chars[j].isWhitespace { j += 1 }
                    let next: Character? = j < chars.count ? chars[j] : nil
                    if next == nil || next == "," || next == "}" || next == "]" || next == ":" {
                        out.append(c)
                        inString = false
                    } else {
                        out.append("\\\"")
                    }
                    i += 1
                    continue
                }
                switch c {
                case "\n": out.append(contentsOf: "\\n")
                case "\r": out.append(contentsOf: "\\r")
                case "\t": out.append(contentsOf: "\\t")
                default:
                    if let scalar = c.unicodeScalars.first, scalar.value < 0x20 {
                        out.append(contentsOf: String(format: "\\u%04x", scalar.value))
                    } else {
                        out.append(c)
                    }
                }
            } else {
                if c == "\"" {
                    inString = true
                    out.append(c)
                    i += 1
                    continue
                }
                // 小模型偶尔漏掉键名开头的引号：`,plan":[...]`。
                // 在对象分隔符后识别「裸键名 + 引号 + 冒号」，补回开引号。
                if c == "," || c == "{" {
                    var j = i + 1
                    while j < chars.count, chars[j].isWhitespace { j += 1 }
                    var k = j
                    while k < chars.count, chars[k].isLetter || chars[k].isNumber || chars[k] == "_" { k += 1 }
                    if k > j, k < chars.count, chars[k] == "\"" {
                        var m = k + 1
                        while m < chars.count, chars[m].isWhitespace { m += 1 }
                        if m < chars.count, chars[m] == ":" {
                            out.append(c)
                            out.append(contentsOf: chars[(i + 1)..<j])
                            out.append("\"")
                            out.append(contentsOf: chars[j..<k])
                            out.append("\"")
                            i = k + 1
                            continue
                        }
                    }
                }
                out.append(c)
            }
            i += 1
        }
        return out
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

    /// 模型没有给 "say" 时，用动作生成一句给主对话看的正式话术。
    private static func sayText(for action: Action) -> String {
        let path = action.json["path"] as? String ?? ""
        let command = action.json["command"] as? String ?? ""
        switch action.name {
        case "list":
            return "我先看一下项目结构。"
        case "read":
            return path.isEmpty ? "我先读一下相关文件。" : "我先读取 `\(path)`。"
        case "write":
            return path.isEmpty ? "我来创建文件。" : "我来创建 `\(path)`。"
        case "replace":
            return path.isEmpty ? "我来修改文件。" : "我来修改 `\(path)`。"
        case "run":
            let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "我运行一下命令。" : "我运行一下 `\(String(trimmed.prefix(80)))`。"
        default:
            return ""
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

        You may add fields "say", "thought", "plan" and "step" to any action.
        "say" is the text shown in the main conversation: one or two short sentences
        to the user, in the user's language, saying what you are about to do. Do not put
        reasoning, JSON, code, or long explanations in "say"; those belong in "thought".
        "thought" is shown verbatim in the side panel: write your FULL reasoning there,
        not a one-line summary. Explain what you know, what you will do next, and why.
        Put the plan in that thought in plain language. Do not hide or abbreviate it.
        "plan" is an ordered array of 3-6 short execution steps for this task. Send it
        on the first action. "step" is the 1-based index of the plan item this action
        executes. The app marks it done after the action succeeds.
        Example:
        {"action":"read","path":"README.md","step":1,
         "say":"我先读一下 README，确认标题在哪一行。",
         "plan":["读取 README，确认标题行","把标题改成 Hello Island","复核改动"],
         "thought":"先读 README，确认标题在第 1 行。\n计划：1. 读取并确认；2. 只改标题这一行；3. 再读一遍确认没有动到 hello。\n现在执行第 1 步。"}

        When you write or replace a file, the app also shows the real new code in the
        main conversation, so make "content"/"new" the complete code you intend.

        Rules:
        - Paths are relative to the workspace. Never use absolute paths or "..".
        - Read a file before editing it. Prefer replace for small edits, write for new files.
        - You may run builds/tests. Commands run in the workspace.
        - Do not run sudo, shutdown, disk formatting, or anything outside the project.
        - The CURRENT FILES list is context only. NEVER create, rewrite, or "restore"
          a file just because it appears in that list.
        - Do exactly what TASK asks, nothing more. If TASK asks for one file, write
          only that file, then call finish. Do not create sample, demo, or extra files.
        - Never repeat an action you already performed. If the same action would run
          again, call finish instead.
        - A simple one-file task should use at most 2 actions: write, then finish.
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
    private struct InMessage: Decodable {
        let content: String?
        let reasoning: String?
        let reasoning_content: String?
    }

    private struct ModelReply {
        let content: String
        let reasoning: String
    }

    private struct StreamChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
                let reasoning: String?
                let reasoning_content: String?
            }
            let delta: Delta?
            let message: Delta?
        }
        let choices: [Choice]
    }

    /// 真流式：Ollama / OpenAI 兼容接口的 SSE。边收边把思考、正式话术送进界面，
    /// 不再等整段 JSON 回来后再用假打字追赶。
    @MainActor
    private static func requestStreaming(config: CodingModelConfig,
                                        messages: [[String: String]],
                                        temperature: Double,
                                        onEvent: @escaping (Event) -> Void) async throws -> ModelReply {
        guard let url = endpoint(config.baseURL) else { throw CodingError.badURL }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if !config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        }
        let msgs = messages.map { OutMessage(role: $0["role"] ?? "user", content: $0["content"] ?? "") }
        req.httpBody = try JSONEncoder().encode(
            Body(model: config.model, messages: msgs, temperature: temperature,
                 max_tokens: 8192, stream: true)
        )

        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard code == 200 else {
            var body = ""
            for try await line in bytes.lines { body += line; if body.count > 800 { break } }
            throw CodingError.http(code, String(body.prefix(300)))
        }

        var content = ""
        var reasoning = ""
        var streamedSay = ""
        var streamedSummary = ""
        var streamedCode = ""
        var announcedCodePath = false

        func emit(_ field: String, into current: inout String) {
            let full = Self.partialJSONString(field, in: content)
            guard full.count > current.count, full.hasPrefix(current) else { return }
            let delta = String(full.dropFirst(current.count))
            current = full
            if field == "say" { onEvent(.sayDelta(delta)) }
            else { onEvent(.messageDelta(delta)) }
        }

        for try await rawLine in bytes.lines {
            try Task.checkCancellation()
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let chunk = try? JSONDecoder().decode(StreamChunk.self, from: data),
                  let choice = chunk.choices.first else { continue }
            let delta = choice.delta ?? choice.message
            if let r = delta?.reasoning ?? delta?.reasoning_content, !r.isEmpty {
                reasoning += r
                onEvent(.thoughtDelta(r))
            }
            if let c = delta?.content, !c.isEmpty {
                content += c
                emit("say", into: &streamedSay)
                emit("summary", into: &streamedSummary)
                // 写文件的动作里 content 是真正的代码：边到边显示，不等整个 JSON 闭合。
                let path = Self.partialJSONString("path", in: content)
                let code = Self.partialCodeString(in: content)
                // 模型经常不写 say。代码一开始到达就补一句正式话术，
                // 主对话不必等整段 JSON 结束才“啪”地出现。
                if !announcedCodePath, !path.isEmpty, !code.isEmpty,
                   streamedSay.isEmpty {
                    announcedCodePath = true
                    onEvent(.say("我来创建 `\(path)`。"))
                }
                if !path.isEmpty, !code.isEmpty, code.count > streamedCode.count + 8 {
                    streamedCode = code
                    onEvent(.codeDraft(path, code))
                }
            }
        }
        if !reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            onEvent(.thoughtDone)
        }
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CodingError.empty }
        return ModelReply(content: content, reasoning: "")
    }

    /// 从还没闭合的动作 JSON 里尽量取出一个字符串字段，用于边说边显示。
    private static func partialJSONString(_ field: String, in raw: String) -> String {
        guard let key = raw.range(of: "\"\(field)\"") else { return "" }
        let chars = Array(raw)
        var i = raw.distance(from: raw.startIndex, to: key.upperBound)
        func skipSpace() { while i < chars.count, chars[i].isWhitespace { i += 1 } }
        skipSpace()
        guard i < chars.count, chars[i] == ":" else { return "" }
        i += 1; skipSpace()
        guard i < chars.count, chars[i] == "\"" else { return "" }
        i += 1
        var out = ""
        while i < chars.count {
            let c = chars[i]
            if c == "\"" { break }
            if c == "\\", i + 1 < chars.count {
                i += 1
                let e = chars[i]
                switch e {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "r": out.append("\r")
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                default:
                    // 模型把 Swift 的 \( 直接塞进 JSON 时，这里还没经过 repair，
                    // 保留反斜杠，代码卡才不会在流式阶段丢掉插值符号。
                    out.append("\\")
                    out.append(e)
                }
            } else {
                out.append(c)
            }
            i += 1
        }
        return out
    }

    /// 从半截 JSON 里取出 write 动作的 `content`。
    /// 代码里会有大量未转义的引号，所以不能像普通字符串那样遇到第一个引号就停；
    /// 只有引号后面跟着 , } ] 或结尾时，才认为 content 结束。
    private static func partialCodeString(in raw: String) -> String {
        guard let key = raw.range(of: "\"content\"") else { return "" }
        let chars = Array(raw)
        var i = raw.distance(from: raw.startIndex, to: key.upperBound)
        func skipSpace() { while i < chars.count, chars[i].isWhitespace { i += 1 } }
        skipSpace()
        guard i < chars.count, chars[i] == ":" else { return "" }
        i += 1; skipSpace()
        guard i < chars.count, chars[i] == "\"" else { return "" }
        i += 1
        var out = ""
        while i < chars.count {
            let c = chars[i]
            if c == "\\", i + 1 < chars.count {
                i += 1
                let e = chars[i]
                switch e {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "r": out.append("\r")
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                default:
                    // 模型把 Swift 的 \( 直接塞进 JSON 时，这里还没经过 repair，
                    // 保留反斜杠，代码卡才不会在流式阶段丢掉插值符号。
                    out.append("\\")
                    out.append(e)
                }
            } else if c == "\"" {
                var j = i + 1
                while j < chars.count, chars[j].isWhitespace { j += 1 }
                if j >= chars.count || chars[j] == "," || chars[j] == "}" || chars[j] == "]" {
                    break
                }
                out.append(c)
            } else {
                out.append(c)
            }
            i += 1
        }
        return out
    }

    private static func request(config: CodingModelConfig,
                                messages: [[String: String]],
                                temperature: Double) async throws -> ModelReply {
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
            Body(model: config.model, messages: msgs, temperature: temperature,
                 max_tokens: 8192, stream: false)
        )

        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard code == 200 else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw CodingError.http(code, String(body.prefix(300)))
        }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data),
              let message = decoded.choices.first?.message,
              let content = message.content,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CodingError.empty
        }
        let reasoning = message.reasoning ?? message.reasoning_content ?? ""
        return ModelReply(content: content, reasoning: reasoning)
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
