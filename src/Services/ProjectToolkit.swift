import Foundation
import Combine

// 控制台右栏的真实工具面板：Git、端口。
// 全部走真实 shell，不造假数据；拿不到就老老实实说拿不到。

struct GitChange: Identifiable, Hashable {
    let id: String        // 两字符状态 + 路径
    let code: String      // "M "、"? " 这类 porcelain 状态码
    let path: String
    var isNew: Bool { code.trimmingCharacters(in: .whitespaces).first == "?" }
    var isDeleted: Bool { code.first == "D" }
    /// porcelain 第一列非空格 = 已进暂存区（"??" 未跟踪例外）
    var isStaged: Bool {
        guard let first = code.first else { return false }
        return first != " " && first != "?"
    }
    var displayCode: String {
        let c = code.trimmingCharacters(in: .whitespaces)
        switch c {
        case "??": return "新"
        case "M": return "改"
        case "A": return "增"
        case "D": return "删"
        case "R": return "移"
        case "U": return "冲"
        default: return c.isEmpty ? "改" : c
        }
    }
}

struct GitCommitRow: Identifiable, Hashable {
    let id: String
    let short: String
    let subject: String
    let relative: String
}

struct PortRow: Identifiable, Hashable {
    let id: String
    let port: Int
    /// 沙盒/受限环境里 lsof 拿不到 PID 时为空，只能探测「端口有没有人听」
    let pid: Int?
    let process: String
}

final class ProjectToolkit: ObservableObject {
    static let shared = ProjectToolkit()

    // MARK: Git
    @Published var gitIsRepo = false
    @Published var gitBranch = ""
    @Published var gitAhead = 0
    @Published var gitBehind = 0
    @Published var gitChanges: [GitChange] = []
    @Published var gitCommits: [GitCommitRow] = []
    @Published var gitStaged = 0
    @Published var gitBusy = false
    @Published var gitNote = ""

    // MARK: 端口
    @Published var ports: [PortRow] = []
    @Published var portsBusy = false

    private var workspace = ""

    /// 常见开发端口：本地连得上就认为有服务在听
    static let commonPorts: [Int] = [
        3000, 3001, 3306, 4000, 4200, 4321, 5000, 5173, 5174,
        5432, 6006, 6379, 7000, 7860, 8000, 8080, 8081, 8088,
        8188, 8888, 9000, 9090, 9229, 11434, 27017
    ]

    /// 常见开发端口的服务名（拿不到 PID 时至少让人知道这是谁家的服务）
    static func portLabel(_ port: Int) -> String {
        switch port {
        case 3000: return "Node / Next"
        case 3001: return "Node (备用)"
        case 3306: return "MySQL"
        case 4000: return "开发服务器"
        case 4200: return "Angular"
        case 4321: return "Astro"
        case 5000: return "Flask / 服务"
        case 5173, 5174: return "Vite"
        case 5432: return "PostgreSQL"
        case 6006: return "TensorBoard"
        case 6379: return "Redis"
        case 7000: return "服务 / AirPlay"
        case 7860: return "Gradio"
        case 8000: return "Django / 服务"
        case 8080, 8081: return "Web 服务"
        case 8088: return "服务"
        case 8188: return "ComfyUI"
        case 8888: return "Jupyter"
        case 9000: return "PHP-FPM / 服务"
        case 9090: return "Prometheus"
        case 9229: return "Node 调试"
        case 11434: return "Ollama"
        case 27017: return "MongoDB"
        default: return "本地服务"
        }
    }

    nonisolated static func probeCommonPorts() -> [PortRow] {
        var out: [PortRow] = []
        for port in commonPorts where isListening(port) {
            out.append(PortRow(id: "probe-\(port)", port: port, pid: nil, process: Self.portLabel(port)))
        }
        return out
    }

    nonisolated static func isListening(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var tv = timeval(tv_sec: 0, tv_usec: 120_000)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port)).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return r == 0
    }

    private init() {}

    // MARK: 刷新

    func refresh(workspace path: String) {
        guard !path.isEmpty else { return }
        let changed = workspace != path
        workspace = path
        if changed { gitNote = "" }
        refreshGit()
        refreshPorts()
    }

    // MARK: Git

    func refreshGit() {
        guard !workspace.isEmpty else { return }
        let dir = workspace
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let inside = Self.shell("git rev-parse --is-inside-work-tree 2>/dev/null", in: dir)
                .out.trimmingCharacters(in: .whitespacesAndNewlines)
            let isRepo = inside == "true"

            var branch = ""
            var ahead = 0
            var behind = 0
            var changes: [GitChange] = []
            var commits: [GitCommitRow] = []

            if isRepo {
                let head = Self.shell("git status --porcelain=v1 -b 2>/dev/null", in: dir).out
                for line in head.split(separator: "\n", omittingEmptySubsequences: false) {
                    let text = String(line)
                    if text.hasPrefix("## ") {
                        // ## main...origin/main [ahead 1, behind 2]
                        var name = text.dropFirst(3)
                        if let dots = name.range(of: "...") { name = name[..<dots.lowerBound] }
                        branch = name.trimmingCharacters(in: .whitespaces)
                        if branch.hasPrefix("HEAD (no branch)") { branch = "detached" }
                        if let bracket = text.range(of: "[", options: .backwards) {
                            let tail = text[bracket.lowerBound...]
                            for part in tail.replacingOccurrences(of: "[", with: "")
                                .replacingOccurrences(of: "]", with: "")
                                .split(separator: ",") {
                                let p = part.trimmingCharacters(in: .whitespaces)
                                if p.hasPrefix("ahead ") { ahead = Int(p.dropFirst(6)) ?? 0 }
                                if p.hasPrefix("behind ") { behind = Int(p.dropFirst(7)) ?? 0 }
                                if p.hasPrefix("gone") { behind = 0 }
                            }
                        }
                    } else if text.count > 3 {
                        let code = String(text.prefix(2))
                        let path = String(text.dropFirst(3))
                        changes.append(GitChange(id: code + path, code: code, path: path))
                    }
                }
                if branch.isEmpty {
                    branch = Self.shell("git rev-parse --abbrev-ref HEAD 2>/dev/null", in: dir)
                        .out.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let log = Self.shell("git log -n 6 --date=relative --pretty=format:%h%x09%ar%x09%s 2>/dev/null", in: dir).out
                for line in log.split(separator: "\n") {
                    let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
                    guard parts.count == 3 else { continue }
                    let sha = String(parts[0])
                    commits.append(GitCommitRow(id: sha, short: sha,
                                                subject: String(parts[2]),
                                                relative: String(parts[1])))
                }
            }

            DispatchQueue.main.async {
                self.gitIsRepo = isRepo
                self.gitBranch = branch
                self.gitAhead = ahead
                self.gitBehind = behind
                self.gitChanges = changes
                self.gitCommits = commits
                self.gitStaged = changes.filter {
                    $0.code.first != " " && $0.code.first != "?" && !$0.code.hasPrefix("??")
                }.count
            }
        }
    }

    func initRepo() {
        gitAction("git init 2>&1 && git rev-parse --is-inside-work-tree") { code, out in
            code == 0 ? "已初始化 git 仓库" : "初始化失败：\(Self.firstLine(out))"
        }
    }

    func stageAll() {
        gitAction("git add -A") { code, out in
            code == 0 ? "已暂存全部改动" : "暂存失败：\(out)"
        }
    }

    func commitAll(_ message: String) {
        let msg = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = msg.isEmpty ? "update" : msg
        gitAction("git add -A && git commit -m \(Self.quote(text))") { code, out in
            code == 0 ? "已提交：\(text)" : "提交失败：\(Self.firstLine(out))"
        }
    }

    func push() {
        gitAction("git push 2>&1") { code, out in
            code == 0 ? "已推送" : "推送失败：\(Self.firstLine(out))"
        }
    }

    func pull() {
        gitAction("git pull --ff-only 2>&1") { code, out in
            code == 0 ? "已拉取" : "拉取失败：\(Self.firstLine(out))"
        }
    }

    private func gitAction(_ script: String, note: @escaping (Int32, String) -> String) {
        guard !workspace.isEmpty else { return }
        let dir = workspace
        gitBusy = true
        gitNote = ""
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let (code, out) = Self.shell(script, in: dir, timeout: 60)
            DispatchQueue.main.async {
                self.gitBusy = false
                self.gitNote = note(code, out)
                self.refreshGit()
            }
        }
    }

    // MARK: 端口

    func refreshPorts() {
        portsBusy = true
        let dir = workspace.isEmpty ? "/tmp" : workspace
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let raw = Self.shell(
                "/usr/sbin/lsof -nP -iTCP -sTCP:LISTEN 2>/dev/null",
                in: dir,
                timeout: 12
            ).out
            var rows: [PortRow] = []
            var seen = Set<String>()
            for line in raw.split(separator: "\n") {
                let text = String(line)
                // 行尾形如：TCP *:49159 (LISTEN) / TCP 127.0.0.1:8080 (LISTEN)
                guard let r = text.range(of: #":(\d{1,5})\s+\(LISTEN\)"#, options: .regularExpression)
                else { continue }
                let digitPart = text[r].dropFirst().prefix { $0.isNumber }
                guard let port = Int(digitPart) else { continue }
                let parts = text.split(separator: " ", omittingEmptySubsequences: true)
                guard parts.count >= 2, let pid = Int(parts[1]) else { continue }
                let process = String(parts[0])
                let key = "\(pid)-\(port)"
                guard !seen.contains(key) else { continue }
                seen.insert(key)
                rows.append(PortRow(id: key, port: port, pid: pid, process: process))
            }
            if rows.isEmpty {
                // lsof 在受限进程里可能拿不到内核端口表，兜底直接探常见端口
                rows = Self.probeCommonPorts()
            }
            rows.sort { $0.port < $1.port }
            DispatchQueue.main.async {
                self.portsBusy = false
                self.ports = rows
            }
        }
    }

    func killPort(_ row: PortRow) {
        guard let pid = row.pid else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            _ = Self.shell("kill \(pid) 2>/dev/null", in: "/tmp", timeout: 6)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                self?.refreshPorts()
            }
        }
    }

    // MARK: shell

    static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func firstLine(_ s: String) -> String {
        let line = s.split(separator: "\n").first(where: { !$0.isEmpty }) ?? ""
        return String(line.prefix(120))
    }

    nonisolated static func shell(_ script: String, in dir: String, timeout: Double = 15) -> (code: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.currentDirectoryURL = URL(fileURLWithPath: dir.isEmpty ? NSHomeDirectory() : dir)
        var env = ProcessInfo.processInfo.environment
        env["LANG"] = "en_US.UTF-8"
        env["GIT_PAGER"] = "cat"
        // App 由 launchd 拉起时 PATH 可能不含 /usr/sbin（lsof 就在那里），补一段系统路径兜底
        let basePath = env["PATH"] ?? ""
        env["PATH"] = basePath + ":/usr/bin:/bin:/usr/sbin:/sbin"
        p.environment = env
        // 关键：lsof 这类程序在「stdout 是 pipe」时会把内容吞掉，所以统一走临时文件收结果
        let logURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("island-shell-\(UUID().uuidString).log")
        p.arguments = ["-lc", "{ \(script)\n} > \(logURL.path) 2>&1"]
        do { try p.run() } catch { return (-1, "") }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        p.waitUntilExit()
        killer.cancel()
        let out = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        try? FileManager.default.removeItem(at: logURL)
        return (p.terminationStatus, out)
    }
}
