import Foundation
import AppKit

/// 本机正在跑的 AI 编码代理留下的会话。
///
/// 只读不写：扫各家自己的会话目录，取「哪个项目、什么时候动过」，
/// 点一下就跳回终端或编辑器接着干。不联网、不改别人的会话文件。
/// 覆盖面按「有没有本地会话记录」算，目前认：Claude Code、Codex、DeepSeek Harness、
/// Gemini CLI、Qwen Code、OpenCode、Aider、Cursor CLI、Amp、Crush、Kimi、iFlow、Trae。
struct ExternalSession: Identifiable, Equatable {
    var id: String
    var tool: String        // 显示名
    var projectPath: String
    var updatedAt: Date
    var running: Bool

    var projectName: String {
        let last = (projectPath as NSString).lastPathComponent
        return last.isEmpty ? projectPath : last
    }

    var relTime: String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.unitsStyle = .short
        return f.localizedString(for: updatedAt, relativeTo: Date())
    }
}

enum ExternalSessions {

    static var home: String { NSHomeDirectory() }

    /// 进程名 → 显示名。只看进程名，不读命令行（命令行里可能有密钥）
    private static let processNames: [(match: String, tool: String)] = [
        ("claude", "Claude Code"),
        ("codex", "Codex"),
        ("dsh", "DeepSeek Harness"),
        ("gemini", "Gemini CLI"),
        ("qwen", "Qwen Code"),
        ("opencode", "OpenCode"),
        ("aider", "Aider"),
        ("cursor-agent", "Cursor CLI"),
        ("amp", "Amp"),
        ("crush", "Crush"),
        ("kimi", "Kimi CLI"),
        ("iflow", "iFlow"),
        ("trae", "Trae")
    ]

    /// 按最近活动倒序，最多 limit 条
    static func scan(limit: Int = 8) -> [ExternalSession] {
        var found: [ExternalSession] = []
        found += scanCodex()
        found += scanClaude()
        found += scanHarness()
        found += scanProjectRootLayout(tool: "Gemini CLI", roots: ["\(home)/.gemini/tmp"])
        found += scanProjectRootLayout(tool: "Qwen Code", roots: ["\(home)/.qwen/tmp"])
        found += scanOpenCode()
        found += scanGenericJSON(tool: "Aider", roots: ["\(home)/.aider", "\(home)/.aider.chat.history"])
        found += scanGenericJSON(tool: "Cursor CLI", roots: ["\(home)/.cursor/cli", "\(home)/.cursor/chats"])
        found += scanGenericJSON(tool: "Amp", roots: ["\(home)/.amp"])
        found += scanGenericJSON(tool: "Crush", roots: ["\(home)/.crush", "\(home)/.config/crush"])
        found += scanGenericJSON(tool: "Kimi CLI", roots: ["\(home)/.kimi"])
        found += scanGenericJSON(tool: "iFlow", roots: ["\(home)/.iflow"])
        found += scanGenericJSON(tool: "Trae", roots: ["\(home)/.trae"])

        let running = runningTools()
        for i in found.indices {
            found[i].running = running.contains(found[i].tool)
        }
        // 同一个项目里往往有几十个 session 文件，列表按「工具 + 项目」去重，只留最近一条
        var latest: [String: ExternalSession] = [:]
        for s in found {
            let key = s.tool + "|" + s.projectPath
            if let old = latest[key], old.updatedAt >= s.updatedAt { continue }
            latest[key] = s
        }
        return Array(latest.values.sorted { $0.updatedAt > $1.updatedAt }.prefix(limit))
    }

    // MARK: Codex：~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl，首行 session_meta 带 cwd

    private static func scanCodex() -> [ExternalSession] {
        let root = "\(home)/.codex/sessions"
        var out: [ExternalSession] = []
        for file in recentFiles(root, depth: 6, limit: 40, exts: [".jsonl"]) {
            guard let first = firstLine(file), let meta = json(first),
                  let payload = meta["payload"] as? [String: Any],
                  let cwd = payload["cwd"] as? String,
                  let id = payload["id"] as? String else { continue }
            out.append(ExternalSession(id: "codex-" + id, tool: "Codex",
                                       projectPath: cwd, updatedAt: mtime(file), running: false))
        }
        return out
    }

    // MARK: Claude Code：~/.claude/projects/<编码后的目录>/<session>.jsonl，行里带 cwd

    private static func scanClaude() -> [ExternalSession] {
        let root = "\(home)/.claude/projects"
        var out: [ExternalSession] = []
        for file in recentFiles(root, depth: 3, limit: 40, exts: [".jsonl"]) {
            guard let first = firstLine(file), let obj = json(first),
                  let cwd = obj["cwd"] as? String else { continue }
            let name = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
            out.append(ExternalSession(id: "claude-" + name, tool: "Claude Code",
                                       projectPath: cwd, updatedAt: mtime(file), running: false))
        }
        return out
    }

    // MARK: DeepSeek Harness：~/.dsh/sessions/<编码后的目录>/

    private static func scanHarness() -> [ExternalSession] {
        let root = "\(home)/.dsh/sessions"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return [] }
        var out: [ExternalSession] = []
        for name in names where !name.hasPrefix(".") {
            let dir = "\(root)/\(name)"
            let path = decodeDshName(name)
            guard FileManager.default.fileExists(atPath: path) else { continue }
            out.append(ExternalSession(id: "dsh-" + name, tool: "DeepSeek Harness",
                                       projectPath: path, updatedAt: mtime(dir), running: false))
        }
        return out
    }

    /// `--Users-niuniu-Documents-deepseek-harness--` → `/Users/niuniu/Documents/deepseek-harness`
    ///
    /// 目录名把 `/` 换成了 `-`，所以带连字符的真实目录（比如 deepseek-harness）会被切碎。
    /// 这里逐段拼接并用文件系统验证，拼不对就把后面几段并回一个名字再试。
    static func decodeDshName(_ name: String) -> String {
        var s = name
        while s.hasPrefix("-") { s.removeFirst() }
        while s.hasSuffix("-") { s.removeLast() }
        let parts = s.components(separatedBy: "-").filter { !$0.isEmpty }
        var current = "/"
        var i = 0
        let fm = FileManager.default
        while i < parts.count {
            var piece = parts[i]
            while i + 1 < parts.count,
                  !fm.fileExists(atPath: (current as NSString).appendingPathComponent(piece)) {
                i += 1
                piece += "-" + parts[i]
            }
            current = (current as NSString).appendingPathComponent(piece)
            i += 1
        }
        return current
    }

    // MARK: Gemini CLI / Qwen Code：<home>/.gemini/tmp/<hash>/.project_root 里写着真实目录

    private static func scanProjectRootLayout(tool: String, roots: [String]) -> [ExternalSession] {
        var out: [ExternalSession] = []
        for root in roots {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { continue }
            for name in names where !name.hasPrefix(".") {
                let dir = "\(root)/\(name)"
                let marker = "\(dir)/.project_root"
                guard let path = (try? String(contentsOfFile: marker, encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else { continue }
                out.append(ExternalSession(id: "\(tool)-\(name)", tool: tool,
                                           projectPath: path, updatedAt: mtime(dir), running: false))
            }
        }
        return out
    }

    // MARK: OpenCode：~/.local/share/opencode/storage/session/**/*.json，字段 directory

    private static func scanOpenCode() -> [ExternalSession] {
        let root = "\(home)/.local/share/opencode/storage/session"
        var out: [ExternalSession] = []
        for file in recentFiles(root, depth: 4, limit: 40, exts: [".json"]) {
            guard let text = readSome(file), let obj = json(text),
                  let dir = (obj["directory"] as? String) ?? (obj["cwd"] as? String) else { continue }
            let id = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
            out.append(ExternalSession(id: "opencode-" + id, tool: "OpenCode",
                                       projectPath: dir, updatedAt: mtime(file), running: false))
        }
        return out
    }

    // MARK: 通用兜底：目录里任意 json / jsonl，取常见的 cwd 字段

    private static func scanGenericJSON(tool: String, roots: [String]) -> [ExternalSession] {
        var out: [ExternalSession] = []
        for root in roots {
            let files = recentFiles(root, depth: 4, limit: 20, exts: [".json", ".jsonl"])
            for file in files {
                guard let text = readSome(file) else { continue }
                if let path = cwdField(in: text) {
                    let id = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
                    out.append(ExternalSession(id: "\(tool)-\(id)", tool: tool,
                                               projectPath: path, updatedAt: mtime(file), running: false))
                }
            }
        }
        return out
    }

    /// 从文本里找 cwd 类字段（各家字段名不同，按优先级试）
    static func cwdField(in text: String) -> String? {
        let keys = ["\"cwd\"", "\"projectPath\"", "\"project_path\"",
                    "\"workspaceFolder\"", "\"workspace\"", "\"directory\"", "\"root\""]
        for key in keys {
            guard let range = text.range(of: key + ":") ?? text.range(of: key + " :") else { continue }
            let rest = text[range.upperBound...]
            guard let quote = rest.firstIndex(of: "\"") else { continue }
            let after = rest[rest.index(after: quote)...]
            guard let end = after.firstIndex(of: "\"") else { continue }
            let value = String(after[..<end])
            if value.hasPrefix("/") || value.hasPrefix("~") { return value }
        }
        return nil
    }

    // MARK: 进程探测

    private static func runningTools() -> Set<String> {
        guard let list = try? run("/bin/ps", ["-axo", "comm"]) else { return [] }
        var out: Set<String> = []
        let lower = list.lowercased()
        for entry in processNames where lower.contains(entry.match) {
            out.insert(entry.tool)
        }
        return out
    }

    // MARK: 跳转

    /// 在终端打开项目目录（Terminal 接受目录作为参数）
    static func openTerminal(_ path: String) {
        let url = URL(fileURLWithPath: path)
        let term = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([url], withApplicationAt: term,
                                configuration: NSWorkspace.OpenConfiguration())
    }

    /// 有 VS Code 就开 VS Code，没有就在 Finder 里定位
    static func openEditor(_ path: String) {
        let vscode = URL(fileURLWithPath: "/Applications/Visual Studio Code.app")
        if FileManager.default.fileExists(atPath: vscode.path) {
            NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: vscode,
                                    configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
    }

    // MARK: 工具

    private static func recentFiles(_ root: String, depth: Int, limit: Int, exts: [String]) -> [String] {
        let fm = FileManager.default
        var files: [String] = []
        func walk(_ dir: String, _ level: Int) {
            guard level <= depth, files.count < limit * 2 else { return }
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for item in items where !item.hasPrefix(".") {
                let p = "\(dir)/\(item)"
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: p, isDirectory: &isDir) else { continue }
                if isDir.boolValue {
                    walk(p, level + 1)
                } else if exts.contains(where: { item.hasSuffix($0) }) {
                    files.append(p)
                }
            }
        }
        walk(root, 0)
        return Array(files.sorted { mtime($0) > mtime($1) }.prefix(limit))
    }

    private static func mtime(_ path: String) -> Date {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        return (attrs?[.modificationDate] as? Date) ?? .distantPast
    }

    /// 只读首行，按块读到换行就停：session_meta 可能带几万字系统提示，一次读 8KB 会截断
    private static func firstLine(_ path: String, maxBytes: Int = 256 * 1024) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var buffer = Data()
        while buffer.count < maxBytes {
            let chunk = handle.readData(ofLength: 16 * 1024)
            if chunk.isEmpty { break }
            buffer.append(chunk)
            if let newline = buffer.firstIndex(of: 0x0A) {
                return String(data: buffer[..<newline], encoding: .utf8)
            }
        }
        return String(data: buffer, encoding: .utf8)
    }

    /// 整份读（通用兜底用）：超过 1MB 只读前 1MB，够找 cwd 了
    private static func readSome(_ path: String, maxBytes: Int = 1024 * 1024) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let data = handle.readData(ofLength: maxBytes)
        return String(data: data, encoding: .utf8)
    }

    private static func json(_ line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj
    }

    @discardableResult
    private static func run(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
