import Foundation
import AppKit

// MARK: - 动作清单

enum ControlAction: String, CaseIterable {
    case openApp = "open_app"
    case openURL = "open_url"
    case screenshot
    case volume
    case mute
    case lockScreen = "lock_screen"
    case say
    case shell
    case applescript
    case mcp
    case agentTool = "agent_tool"

    var title: String {
        switch self {
        case .openApp: return "打开应用"
        case .openURL: return "打开网址"
        case .screenshot: return "截屏"
        case .volume: return "调音量"
        case .mute: return "静音"
        case .lockScreen: return "锁屏"
        case .say: return "朗读"
        case .shell: return "运行命令"
        case .applescript: return "跑 AppleScript"
        case .mcp: return "调用 MCP 工具"
        case .agentTool: return "Agent 操作"
        }
    }

    /// 会改动系统状态或执行任意脚本的，一律先攒着等用户点头
    var needsApproval: Bool {
        switch self {
        case .shell, .applescript, .mcp, .agentTool: return true
        default: return false
        }
    }
}

struct ControlStep: Identifiable {
    var id = UUID()
    var action: ControlAction
    var arg: String
    var intent: String
    var output: String?
    var ok: Bool?

    var needsApproval: Bool { action.needsApproval }
}

struct ControlVerdict {
    enum Source: String { case rule = "规则", model = "模型" }
    var isControl: Bool
    var confidence: Double
    var reason: String
    var steps: [ControlStep]
    var source: Source = .rule
}

// MARK: - 判定 + 执行 + 留痕

enum ComputerControl {

    // MARK: 规则判定

    /// 一眼就是「让它干活」的动词
    private static let strongVerbs: [(String, ControlAction?)] = [
        ("打开", .openApp),
        ("启动", .openApp),
        ("关掉", nil),
        ("关闭", nil),
        ("截屏", .screenshot),
        ("截图", .screenshot),
        ("截个屏", .screenshot),
        ("截一张", .screenshot),
        ("拍个屏", .screenshot),
        ("关掉", nil),
        ("关闭", nil),
        ("退出", nil),
        ("锁屏", .lockScreen),
        ("静音", .mute),
        ("调音量", .volume),
        ("音量调到", .volume),
        ("运行命令", .shell),
        ("执行命令", .shell),
        ("用终端", .shell),
        ("朗读", .say),
        ("帮我点", nil),
        ("帮我输入", nil),
        ("操控", nil)
    ]

    /// 出现这些词基本是在问知识，不像下命令
    private static let questionWords = ["为什么", "是什么", "什么意思", "怎么写", "怎么用", "如何", "区别", "原理", "吗？", "吗?"]

    static func ruleJudge(_ text: String) -> ControlVerdict {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else {
            return ControlVerdict(isControl: false, confidence: 0, reason: "空指令", steps: [])
        }
        // 纯知识问句直接放行给模型聊
        if questionWords.contains(where: { t.contains($0) }) {
            return ControlVerdict(isControl: false, confidence: 0.2, reason: "问句形态", steps: [])
        }
        for (verb, action) in strongVerbs where t.contains(verb) {
            var steps: [ControlStep] = []
            if let a = action {
                steps = quickSteps(for: t, action: a, verb: verb)
            }
            if steps.isEmpty, action == nil {
                // 认识动词但拆不出具体动作，交给模型细化
                return ControlVerdict(isControl: true, confidence: 0.55,
                                      reason: "命中动词「\(verb)」但需要细化",
                                      steps: [], source: .rule)
            }
            return ControlVerdict(isControl: true, confidence: 0.85,
                                  reason: "命中动词「\(verb)」", steps: steps, source: .rule)
        }
        return ControlVerdict(isControl: false, confidence: 0.15, reason: "没命中操作动词", steps: [])
    }

    /// 这句话需不需要「先看屏幕再定位」？
    /// 纯「打开某个 App / 打开网址」这种不涉及界面的动作交给对话模型就够，
    /// 不必占用视觉专用模型；一旦要点击、输入、滚动或按界面上的名字找人，就必须上视觉。
    static func needsScreenVision(_ text: String) -> Bool {
        let t = text.lowercased()
        let visualWords = ["点击", "点一下", "点开", "单击", "双击", "右键", "滚动", "滑", "拖", "输入", "填写",
                           "勾选", "选中", "菜单", "按钮", "列表", "截图", "屏幕", "界面", "窗口", "图标",
                           "当前页面", "这个页面", "这里", "那里", "它", "切换", "关掉", "关闭", "地址栏"]
        if visualWords.contains(where: { t.contains($0.lowercased()) }) { return true }
        let verdict = ruleJudge(text)
        guard verdict.isControl else { return true }
        if verdict.steps.isEmpty { return false }
        return verdict.steps.contains { $0.action != .openApp && $0.action != .openURL }
    }

    /// 规则命中时顺手拆出最简单的动作，省一次模型调用
    private static func quickSteps(for text: String, action: ControlAction, verb: String) -> [ControlStep] {
        switch action {
        case .openApp:
            var name = text.replacingOccurrences(of: verb, with: "")
            for junk in ["帮我", "请", "一下", "打开", "启动", "这个应用", "吧", "。", "，"] {
                name = name.replacingOccurrences(of: junk, with: "")
            }
            // 规则快路径只负责启动 App；“Safari 去某网站下载”这类后续动作交给 Agent。
            if let boundary = name.range(of: #"(?:去|进入|访问|打开|搜索|下载|然后|接着)"#,
                                         options: .regularExpression) {
                name = String(name[..<boundary.lowerBound])
            }
            // 「打开 https://... 」当成开网页
            if let range = name.range(of: "http", options: .caseInsensitive),
               name[range.lowerBound...].contains(".") {
                return [ControlStep(action: .openURL, arg: String(name[range.lowerBound...]),
                                    intent: "打开网址 \(name[range.lowerBound...])")]
            }
            name = name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return [] }
            return [ControlStep(action: .openApp, arg: name, intent: "打开应用 \(name)")]
        case .screenshot:
            return [ControlStep(action: .screenshot, arg: "", intent: "截一张整屏")]
        case .lockScreen:
            return [ControlStep(action: .lockScreen, arg: "", intent: "锁屏")]
        case .mute:
            let off = text.contains("取消静音") || text.contains("开声音") || text.contains("取消")
            return [ControlStep(action: .mute, arg: off ? "off" : "on", intent: off ? "恢复声音" : "静音")]
        case .volume:
            let digits = text.filter { $0.isNumber }
            let level = Int(digits.isEmpty ? "50" : String(digits.prefix(3))) ?? 50
            let clamped = max(0, min(100, level))
            return [ControlStep(action: .volume, arg: String(clamped), intent: "音量调到 \(clamped)")]
        case .say:
            let words = text.replacingOccurrences(of: verb, with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "：: ，,。"))
            guard !words.isEmpty else { return [] }
            return [ControlStep(action: .say, arg: words, intent: "朗读「\(words)」")]
        case .shell:
            guard let cmd = extractCommand(text) else { return [] }
            return [ControlStep(action: .shell, arg: cmd, intent: "运行 \(cmd)")]
        case .applescript, .openURL, .mcp, .agentTool:
            return []
        }
    }

    /// 从「用终端运行 ls -la」里抠出命令行；抠不出来就让模型细化
    static func extractCommand(_ text: String) -> String? {
        let common = ["ls", "pwd", "date", "whoami", "df", "du", "ps", "uptime",
                      "sw_vers", "uname", "mdls", "mdfind", "echo", "cat", "head", "tail", "vm_stat"]
        for word in common {
            // 中文句子里命令通常夹在空格之间，按词边界找
            let pattern = "(?<![A-Za-z0-9])\(word)(?:\\s+-[A-Za-z0-9./:]+)*(?:\\s+[A-Za-z0-9./:_-]+)*"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range, in: text) else { continue }
            return String(text[range])
        }
        return nil
    }

    /// 常见可真跑的命令；纯单词且不在名单里的（模型爱编的 "command"）一律不认
    static let knownCommands: Set<String> = ["ls", "pwd", "date", "whoami", "df", "du", "ps", "uptime",
                                             "sw_vers", "uname", "mdls", "mdfind", "echo", "cat", "head",
                                             "tail", "vm_stat", "grep", "sort", "wc", "file", "sips",
                                             "open", "say", "defaults", "pmset", "screencapture", "plutil",
                                             "shasum", "tar", "unzip", "find", "git", "python3", "swift"]

    /// 命令参数必须是真命令行，不能是「运行命令」这种自然语言
    static func looksLikeCommand(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 400 else { return false }
        if t.range(of: "\\p{Han}", options: .regularExpression) != nil { return false }
        guard let first = t.unicodeScalars.first, first.isASCII else { return false }
        let head = t.split(separator: " ").first.map(String.init) ?? t
        if head.hasPrefix("/") || head.hasPrefix("./") { return true }
        if t.contains(" ") { return true }
        return knownCommands.contains(head)
    }

    // MARK: 模型判定

    private static let judgePrompt = """
    你是 macOS 指令分类器。判断用户这句话是不是要求操作这台电脑（打开/关闭应用、开网址、截屏、调音量、静音、锁屏、朗读、运行命令、跑脚本），还是只是普通聊天、知识问答、写东西。

    只输出一行 JSON，不要解释、不要 markdown：
    {"control":true,"confidence":0.9,"reason":"一句话理由","steps":[{"action":"open_app","arg":"Safari","intent":"打开 Safari"}]}

    action 只能是：open_app、open_url、screenshot、volume、mute、lock_screen、say、shell、applescript。
    volume 的 arg 是 0-100 的数字；mute 的 arg 是 on 或 off；screenshot/lock_screen 的 arg 留空字符串。
    shell 的 arg 必须是能直接执行的完整命令行（只用英文、数字、空格和符号），例如 "ls -la" 或 "ps aux"；写不出具体命令就不要给 shell 步骤。applescript 的 arg 是纯 AppleScript 源码。
    不是操作电脑时返回 {"control":false,"confidence":0,"reason":"闲聊","steps":[]}。
    """

    static func modelJudge(_ text: String,
                           baseURL: URL,
                           model: String) async -> ControlVerdict? {
        let messages = [ChatMessage("system", judgePrompt),
                        ChatMessage("user", text)]
        guard let raw = try? await LlamaService.complete(
            baseURL: baseURL, model: model, messages: messages,
            numCtx: LlamaService.unifiedNumCtx, temperature: 0.1, maxTokens: 180, timeout: 8
        ) else { return nil }
        guard let json = extractJSON(raw),
              let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        let control = (obj["control"] as? Bool)
            ?? ((obj["control"] as? String)?.lowercased() == "true")
        let confidence = (obj["confidence"] as? Double) ?? 0.0
        let reason = (obj["reason"] as? String) ?? ""
        var steps: [ControlStep] = []
        if let arr = obj["steps"] as? [[String: Any]] {
            for item in arr {
                guard let name = item["action"] as? String,
                      let action = ControlAction(rawValue: name) else { continue }
                var arg = (item["arg"] as? String) ?? ""
                // 模型常把「运行命令」这种话当参数塞进来，这种一律不认
                if action == .shell, !looksLikeCommand(arg) { continue }
                if action == .applescript, arg.isEmpty { continue }
                if action == .openURL, URL(string: arg)?.scheme == nil { continue }
                if action == .openApp, arg.trimmingCharacters(in: .whitespaces).isEmpty { continue }
                arg = arg.trimmingCharacters(in: .whitespacesAndNewlines)
                steps.append(ControlStep(action: action,
                                         arg: arg,
                                         intent: (item["intent"] as? String) ?? action.title))
            }
        }
        return ControlVerdict(isControl: control,
                              confidence: confidence,
                              reason: reason,
                              steps: steps,
                              source: .model)
    }

    /// 从可能带解释的回复里抠出第一段 JSON 对象
    private static func extractJSON(_ raw: String) -> String? {
        guard let start = raw.firstIndex(of: "{") else { return nil }
        var depth = 0
        var idx = start
        while idx < raw.endIndex {
            let ch = raw[idx]
            if ch == "{" { depth += 1 }
            if ch == "}" {
                depth -= 1
                if depth == 0 { return String(raw[start...idx]) }
            }
            idx = raw.index(after: idx)
        }
        return nil
    }

    // MARK: 用户点头

    static func isApproval(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = ["批准", "同意", "执行吧", "执行", "可以", "确认", "行", "好的", "跑吧", "干吧"]
        return words.contains { t == $0 || t.hasPrefix($0) }
    }

    static func isCancel(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["取消", "算了", "别执行", "不要", "停"].contains { t == $0 || t.hasPrefix($0) }
    }

    // MARK: 应用名清洗 / 查找

    /// 模型常把「照片」说成「照片app」「照片 App」「照片应用」，先统一剥掉
    static func canonicalAppName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        name = name.replacingOccurrences(of: "。", with: "")
        for suffix in ["应用程序", "应用", ".app", "App", "APP", "app"] {
            if name.hasSuffix(suffix) {
                name = String(name.dropLast(suffix.count))
                break
            }
        }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // 系统应用在磁盘上是英文包名，中文说法先翻成英文
        if let alias = appAliases[name] { return alias }
        return name
    }

    /// 常见系统应用的中文 → 英文包名
    static let appAliases: [String: String] = [
        "照片": "Photos", "照片图库": "Photos", "家庭": "Home", "日历": "Calendar",
        "备忘录": "Notes", "提醒事项": "Reminders", "提醒": "Reminders", "邮件": "Mail",
        "地图": "Maps", "音乐": "Music", "播客": "Podcasts", "计算器": "Calculator",
        "时钟": "Clock", "天气": "Weather", "设置": "System Settings", "系统设置": "System Settings",
        "访达": "Finder", "终端": "Terminal", "活动监视器": "Activity Monitor",
        "预览": "Preview", "文本编辑": "TextEdit", "信息": "Messages", "电话": "Phone",
        "图书": "Books", "新闻": "News", "股市": "Stocks", "提示": "Tips",
        "密码": "Passwords", "相机": "Camera", "App Store": "App Store"
    ]

    /// 在常见应用目录里按文件名找（先精确、再包含；大小写不敏感）
    static func findApp(named name: String) -> URL? {
        let fm = FileManager.default
        let dirs = ["/System/Applications", "/Applications",
                    "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        let lowered = name.lowercased()
        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.hasSuffix(".app") {
                if String(item.dropLast(4)).lowercased() == lowered {
                    return URL(fileURLWithPath: dir).appendingPathComponent(item)
                }
            }
            for item in items where item.hasSuffix(".app") {
                let base = String(item.dropLast(4)).lowercased()
                if lowered.count >= 2 && base.contains(lowered) {
                    return URL(fileURLWithPath: dir).appendingPathComponent(item)
                }
            }
        }
        return nil
    }

    // MARK: 执行

    static func execute(_ step: ControlStep, approved: Bool = false) async -> ControlStep {
        var s = step
        if s.needsApproval && !approved { return s }
        let env = ProcessInfo.processInfo.environment

        switch s.action {
        case .openApp:
            let name = canonicalAppName(s.arg)
            guard !name.isEmpty else { return fail(s, "没给应用名") }
            // 先按名字开；名字对不上（比如模型把「照片」写成「照片app」）就
            // 在本机应用目录里按名字/英文别名找一遍真正的 .app，再按路径开。
            let (code, out) = tool("/usr/bin/open", ["-a", name])
            if code == 0 {
                s.ok = true
                s.output = "已打开 \(name)"
            } else if let url = findApp(named: name) {
                let (code2, out2) = tool("/usr/bin/open", [url.path])
                s.ok = code2 == 0
                s.output = code2 == 0 ? "已打开 \(url.deletingPathExtension().lastPathComponent)"
                                      : out2
            } else {
                s.ok = false
                s.output = "没找到「\(name)」这个应用（\(out.trimmingCharacters(in: .whitespacesAndNewlines))）"
            }
        case .openURL:
            guard let url = URL(string: s.arg), url.scheme != nil else { return fail(s, "网址不合法") }
            s.ok = NSWorkspace.shared.open(url)
            s.output = s.ok == true ? "已打开 \(s.arg)" : "系统拒绝打开"
        case .screenshot:
            let dir = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first!
            let path = dir.appendingPathComponent("灵动岛截图_\(stamp()).png")
            let (code, out) = tool("/usr/sbin/screencapture", ["-x", path.path])
            s.ok = code == 0
            s.output = code == 0 ? "存到 \(path.path)" : out
        case .volume:
            let level = Int(s.arg) ?? 50
            let script = "set volume output volume \(max(0, min(100, level)))"
            let (code, out) = tool("/usr/bin/osascript", ["-e", script])
            s.ok = code == 0
            s.output = code == 0 ? "音量 \(level)%" : out
        case .mute:
            let on = s.arg.lowercased() != "off"
            let script = "set volume output muted \(on ? "true" : "false")"
            let (code, out) = tool("/usr/bin/osascript", ["-e", script])
            s.ok = code == 0
            s.output = code == 0 ? (on ? "已静音" : "已恢复声音") : out
        case .lockScreen:
            let (code, out) = tool("/usr/bin/pmset", ["displaysleepnow"])
            s.ok = code == 0
            s.output = code == 0 ? "已锁屏" : out
        case .say:
            let (code, out) = tool("/usr/bin/say", [s.arg])
            s.ok = code == 0
            s.output = code == 0 ? "读完了" : out
        case .shell:
            guard approved else { return fail(s, "任意命令必须先批准") }
            let (code, out) = tool("/bin/zsh", ["-c", s.arg])
            s.ok = code == 0
            s.output = out.isEmpty ? (code == 0 ? "命令跑完了，没有输出" : "退出码 \(code)") : out
        case .applescript:
            guard approved else { return fail(s, "脚本必须先批准") }
            let (code, out) = tool("/usr/bin/osascript", ["-e", s.arg])
            s.ok = code == 0
            s.output = out.isEmpty ? (code == 0 ? "脚本跑完了" : "退出码 \(code)") : out
        case .mcp:
            return fail(s, "MCP 调用只能由 MCP 审批链路执行")
        case .agentTool:
            return fail(s, "内置 Agent 工具只能由 Agent 审批链路执行")
        }

        // 兜底：有些命令要靠用户自己给 App 授权，把系统原话带出去
        if s.ok != true, let out = s.output, !out.isEmpty {
            s.output = out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        _ = env
        return s
    }

    /// 只读命令（查状态类）可以直接跑，写操作一律挡下
    static let readOnlyTools: Set<String> = ["ls", "pwd", "date", "whoami", "df", "du", "uptime",
                                             "ps", "sw_vers", "uname", "mdls", "mdfind", "vm_stat", "sysctl"]

    static func shellReadOnly(_ cmd: String) -> Bool {
        let t = cmd.trimmingCharacters(in: .whitespaces)
        let banned = ["rm ", "mv ", "cp ", "chmod", "chown", "sudo", "dd ", "mkfs", "curl", "wget",
                      "ssh", "scp", "kill", "launchctl", "defaults ", "git ", "npm", "pip", "brew ",
                      ";", "&&", "||", "|", ">", "<", "`", "$(", "open ", "osascript"]
        if banned.contains(where: { t.contains($0) }) { return false }
        guard let first = t.split(separator: " ").first.map(String.init) else { return false }
        guard readOnlyTools.contains(first) else { return false }
        // ps/grep 之类带参数没问题，但别让它读任意目录以外的私密文件——只读本身风险低，放行
        return true
    }

    // MARK: 留痕（MD 审批单）

    static func stamp(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "zh_CN")
        return f.string(from: date)
    }

    static func readableTime(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "zh_CN")
        return f.string(from: date)
    }

    static func reportDirectory() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("灵动岛/操控记录", isDirectory: true)
    }

    @discardableResult
    static func writeReport(request: String,
                            verdict: ControlVerdict,
                            steps: [ControlStep],
                            pending: [ControlStep],
                            note: String) -> URL? {
        let dir = reportDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("操控-\(stamp()).md")

        var md = """
        # 灵动岛 · AI 操控记录

        - 时间：\(readableTime())
        - 指令：\(request)
        - 判定：\(verdict.isControl ? "需要操作电脑" : "不需要")（置信度 \(Int(verdict.confidence * 100))%，来源：\(verdict.source.rawValue)）
        - 依据：\(verdict.reason)
        - 结论：\(note)

        ## 执行步骤

        """
        if steps.isEmpty {
            md += "（这一步没有可执行的动作，AI 只做了判断）\n"
        } else {
            md += "| # | 动作 | 参数 | 做了什么 | 结果 |\n| --- | --- | --- | --- | --- |\n"
            for (i, s) in steps.enumerated() {
                let status = s.ok == true ? "✅ 成功" : "❌ 失败"
                md += "| \(i + 1) | \(s.action.title) | \(s.arg.isEmpty ? "—" : s.arg) | \(s.intent) | \(status) |\n"
            }
        }

        if !pending.isEmpty {
            md += "\n## 待审批\n\n下面这些会改动系统或执行任意代码，AI 没有动，等你点头：\n\n"
            for (i, s) in pending.enumerated() {
                md += "\(i + 1). **\(s.action.title)** — \(s.intent)\n   - 参数：`\(s.arg)`\n"
            }
            md += "\n回一句「批准」就执行，回「取消」就丢掉。\n"
        }

        let outputs = steps.filter { !($0.output ?? "").isEmpty }
        if !outputs.isEmpty {
            md += "\n## 系统原话\n\n"
            for s in outputs {
                md += "### \(s.action.title)\n\n```\n\(s.output ?? "")\n```\n\n"
            }
        }

        md += "\n---\n本文件由灵动岛 AI 自动生成，用于复盘每次接管电脑的过程。\n"
        do {
            try md.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    // MARK: 小工具

    private static func fail(_ s: ControlStep, _ why: String) -> ControlStep {
        var out = s
        out.ok = false
        out.output = why
        return out
    }

    @discardableResult
    static func tool(_ path: String, _ args: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        p.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8) ?? ""
        return (p.terminationStatus, text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
