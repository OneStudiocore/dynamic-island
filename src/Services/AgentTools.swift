import Foundation
import AppKit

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
    /// 需要作为视觉工具结果回灌给模型的 data URL 图片。
    var images: [String] = []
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
            id: "local.search_files",
            displayName: "搜索文件与应用",
            description: "用 Spotlight 按文件名、应用名搜索个人目录和 /Volumes 下的外置盘；没有结果时再列目录，判断外置盘是否挂载或索引是否缺失。",
            schemaJSON: #"""
            {"type":"object","properties":{"query":{"type":"string","description":"文件名、应用名或关键词，例如 微信、报告.pdf、WeChat"},"path":{"type":"string","description":"可选，只搜索这个目录；默认搜索个人目录和 /Volumes"},"limit":{"type":"integer","description":"最多返回条数，默认 50，最大 200"}},"required":["query"]}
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
            id: "local.open_app",
            displayName: "打开应用",
            description: "按应用名打开一个 macOS 应用，例如 Safari、访达、系统设置。只负责启动，不代替后续点击和输入。",
            schemaJSON: #"""
            {"type":"object","properties":{"name":{"type":"string","description":"应用名称，例如 Safari"}},"required":["name"]}
            """#,
            risk: .write
        ),
        AgentToolInfo(
            id: "local.open_url",
            displayName: "打开网址",
            description: "用默认浏览器打开一个 http/https 网址。默认自动执行；不会自动点击网页内容。",
            schemaJSON: #"""
            {"type":"object","properties":{"url":{"type":"string","description":"完整网址，例如 https://www.microsoft.com/software-download/"}},"required":["url"]}
            """#,
            risk: .write
        ),
        AgentToolInfo(
            id: "local.gui_state",
            displayName: "查看电脑控制权限",
            description: "查看当前前台 App、屏幕尺寸，以及辅助功能权限是否就绪。不需要参数，也不会移动鼠标或输入。",
            schemaJSON: #"{"type":"object","properties":{}}"#,
            risk: .readOnly
        ),
        AgentToolInfo(
            id: "local.gui_screenshot",
            displayName: "截取屏幕",
            description: "截取当前屏幕并作为图片返回，用于确认界面元素位置和点击后的变化。坐标体系为 0...1 归一化坐标。",
            schemaJSON: #"{"type":"object","properties":{}}"#,
            risk: .readOnly
        ),
        AgentToolInfo(
            id: "local.gui_candidates",
            displayName: "界面控件清单",
            description: "返回当前界面的编号候选控件清单，每行「编号 类型「名称」」，与截取屏幕配合使用。优先用编号点击（index），比估算坐标更准。",
            schemaJSON: #"{"type":"object","properties":{}}"#,
            risk: .readOnly
        ),
        AgentToolInfo(
            id: "local.mouse_action",
            displayName: "虚拟鼠标操作",
            description: "移动、单击、双击、右键点击或滚动。优先传 index（界面控件清单里的编号），系统会用无障碍矩形算出精确坐标；没有编号时再传 x/y 归一化坐标（左上角 0,0，右下角 1,1）。低风险连续操控默认自动执行，敏感确认节点仍需交给用户。",
            schemaJSON: #"""
            {"type":"object","properties":{"action":{"type":"string","enum":["move","click","double_click","right_click","scroll"],"description":"鼠标动作"},"index":{"type":"integer","description":"界面控件清单里的编号，推荐优先使用"},"x":{"type":"number","description":"横向位置，0 到 1；没有 index 时必填"},"y":{"type":"number","description":"纵向位置，0 到 1；没有 index 时必填"},"scroll_delta":{"type":"number","description":"仅 scroll 使用：正数向上，负数向下，建议 -10 到 10"}},"required":["action"]}
            """#,
            risk: .dangerous
        ),
        AgentToolInfo(
            id: "local.keyboard_action",
            displayName: "虚拟键盘输入",
            description: "输入一段文本，或发送快捷键。hotkey 的 keys 使用小写键名并用 + 连接，例如 cmd+l、cmd+c、return、escape。默认连续执行；密码、支付、验证码和最终保存确认必须交给用户。",
            schemaJSON: #"""
            {"type":"object","properties":{"action":{"type":"string","enum":["type","hotkey"],"description":"type 为输入文本，hotkey 为快捷键"},"text":{"type":"string","description":"action=type 时要输入的文本"},"keys":{"type":"string","description":"action=hotkey 时的组合键，例如 cmd+l"}},"required":["action"]}
            """#,
            risk: .dangerous
        ),
        AgentToolInfo(
            id: "local.web_click",
            displayName: "网页按文字点击",
            description: "在 Safari 当前页面里按可见文字直接点击链接或按钮（走 DOM，不看截图）。官网、商店这类一屏上百个链接的页面优先用这个，比在候选清单里挑编号可靠得多。text 传页面上看得见的按钮文字。",
            schemaJSON: #"{"type":"object","properties":{"text":{"type":"string","description":"页面上看得见的按钮/链接文字，例如 了解更多、折扣专区"}},"required":["text"]}"#,
            risk: .readOnly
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
        case "local.open_app", "local.open_url": return "app.open"
        case "local.mouse_action", "local.keyboard_action", "local.web_click": return "gui.control"
        case "local.gui_screenshot", "local.gui_state": return "gui.read"
        case "local.search_files": return "file.search"
        case askToolID: return "interactive"
        default:
            if requiresApproval(id) { return "unknown.dangerous" }
            return "read"
        }
    }

    /// 多步文件 / 网页 / GUI 任务交给 Agent 工具循环，而不是旧的单步规则控制器。
    static func prefersStructuredLoop(for text: String) -> Bool {
        let fileKeywords = ["删除", "删掉", "移动文件", "移到", "改名", "重命名", "批量改",
                            "写入文件", "新建文件", "创建文件", "整理文件", "归档文件"]
        let guiKeywords = ["打开", "启动", "点开", "鼠标", "点击", "单击", "双击", "右键", "滚动", "输入文字", "快捷键",
                           "网页", "网站", "官网", "浏览器", "微信", "qq", "safari", "chrome", "edge",
                           "下载", "填写", "表单", "下拉菜单", "安装向导", "下一步", "地址栏",
                           "截屏", "截图", "屏幕", "gui_screenshot", "mouse_action",
                           "keyboard_action", "open_url", "open_app",
                           "官网", "网页", "web_click", "页面上"]
        let searchKeywords = ["搜索文件", "找文件", "查找文件", "文件在哪", "索引", "spotlight",
                              "mdfind", "外置盘", "移动硬盘", "u盘", "U盘", "/Volumes"]
        let lowered = text.lowercased()
        let wantsSearch = searchKeywords.contains { lowered.contains($0.lowercased()) }
        return fileKeywords.contains { text.contains($0) }
            || guiKeywords.contains { lowered.contains($0.lowercased()) }
            || wantsSearch
    }

    /// 本地小模型完成一个中间动作后容易用“请告诉我下一步”收尾。
    /// 这里只识别明显的等待式回复；真正的敏感操作和用户明确停止点不自动催跑。
    static func shouldAutoContinue(prompt: String,
                                   answer: String,
                                   executedToolCalls: Int,
                                   autoContinuationCount: Int) -> Bool {
        guard autoContinuationCount < 2 else { return false }
        let actionable = executedToolCalls > 0 || prefersStructuredLoop(for: prompt)
        guard actionable else { return false }

        let blockedPhrases = [
            "密码", "支付", "付款", "验证码", "短信验证", "指纹", "面容",
            "系统权限", "辅助功能权限", "屏幕录制权限", "保存位置", "下载位置",
            "需要你手动", "请你接管", "请手动", "无法代替你",
            "用户拒绝", "没有执行", "已取消", "权限被拒绝"
        ]
        if blockedPhrases.contains(where: { answer.contains($0) }) { return false }

        let waitingPhrases = [
            "准备好", "告知下一步", "告诉我下一步", "下一步指示", "下一步操作",
            "是否继续", "要不要继续", "需要我继续吗", "等待您", "等待你",
            "等你确认", "等您确认", "请确认后", "请告诉我", "您确认后", "你确认后",
            "告知我您准备", "告诉我你准备", "准备好后告知", "准备好后告诉"
        ]
        let normalized = answer.replacingOccurrences(of: "\n", with: " ")
        return waitingPhrases.contains { normalized.localizedCaseInsensitiveContains($0) }
    }

    /// 这些工具可能改动用户文件，首次执行前需要确认备份策略；GUI 操作不涉及文件快照。
    static func needsBackupConfirmation(_ id: String) -> Bool {
        switch id {
        case "local.write_file", "local.move_file", "local.batch_rename",
             "local.delete_file", "local.run_shell":
            return true
        default:
            return false
        }
    }

    /// 工具调用行为规则；文本协议和 Ollama 原生 tools 共用。
    static func behaviorPromptBlock() -> String? {
        guard isEnabled, !tools.isEmpty else { return nil }
        return #"""
        你是灵动岛的本机操作 Agent。用户给的是完整目标，不是每一步的按钮指令；开始后要自主连续完成「观察 → 动作 → 再观察 → 下一步」。

        规则：
        1. 一次只调用一个工具；不确定路径就先查看目录，不确定界面位置就先截图。
        2. 拿到工具返回后立即判断下一步；能直接回答的问题不要调工具。
        3. 工具返回的文件名、数字、路径和界面状态要原样使用，不要编造没读到的内容。
        4. 打开 App/网址、截图、界面观察、连续鼠标键盘操控和文件搜索属于低风险操作，本会话可自动执行并写审计；文件写入/移动/删除、任意 shell 仍必须经过人工批准。拿到成功结果前，不要声称已经执行。
        5. 删除、移动、批量改名前必须先核对路径；批量操作要给出明确文件列表，不能用猜的通配符。删除操作不能因为用户一句模糊指令就静默执行。
        6. 操作图形界面时先截图，不要凭应用名瞎猜按钮坐标；点击、滚动或输入后再次截图确认。坐标使用 0...1 归一化值，左上角 (0,0)，右下角 (1,1)。
        7. 浏览器任务优先走确定路径：open_app 打开浏览器或 open_url 直达网页；需要输入网址时用 keyboard_action 发送 cmd+l、输入网址并回车。密码、支付、授权、下载保存位置、系统权限和验证码必须交给用户。
        8. 找不到 App、文件或外置盘时不要立刻画叉结束：先用 search_files 查 Spotlight，再用 list_files 查看 /Volumes 和常见目录；应用中文名可能对应英文包名（例如 微信=WeChat、访达=Finder）。若外置盘未挂载、Spotlight 无索引或系统权限拒绝，明确说明需要用户处理的那一步，并给出已尝试的路径。
        9. macOS 路径逻辑：用户文件通常在 /Users/当前用户；外置盘和磁盘映像在 /Volumes；系统应用在 /System/Applications，第三方应用常在 /Applications；~ 表示当前用户主目录。遇到权限、登录、支付、验证码、最终保存确认时停止并交给用户。
        10. 缺少关键路径、方案选择或用户授权时才向用户提问，不要猜重要决定。
        11. 不读取或写入密钥、凭证、钥匙串。
        12. 不要在普通步骤之间询问“准备好了吗 / 是否继续 / 请告知下一步”；审批由系统卡片处理，批准后直接继续。只有任务完成、到达用户指定停止点，或遇到密码、支付、验证码、系统权限、最终保存/下载确认时才暂停。
        13. open_app / open_url 只负责把界面带到起点；随后必须继续截图、定位、点击、滚动或输入，不能打开页面后就结束。
        """#
    }

    /// 喂给文本工具协议的完整说明，云端和不支持原生 tools 的本地模型使用。
    static func promptBlock(limit: Int = 20) -> String? {
        guard let rules = behaviorPromptBlock() else { return nil }
        let list = tools.prefix(limit).map { tool in
            "- \(tool.id)：\(tool.description)\n  参数 schema：\(tool.schemaJSON)"
        }.joined(separator: "\n")

        return rules + #"""

        需要调用工具时，在回答最后单独输出一个代码块，格式严格如下：

        ```tool
        {"tool": "local.list_files", "args": {"path": "~/Downloads"}}
        ```

        可用内置工具：
        """# + "\n" + list
    }

    /// 按当前目标裁剪原生工具，避免每轮都把十几份 schema 塞进上下文。
    static func ollamaTools(for goal: String? = nil, limit: Int = 20) -> [LlamaService.ToolDefinition] {
        guard isEnabled else { return [] }
        let selected: [AgentToolInfo]
        if let goal, !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let text = goal.lowercased()
            var ids: Set<String> = [askToolID, "local.system_info"]
            let guiWords = [
                "点击", "单击", "双击", "右键", "鼠标", "键盘", "输入", "快捷键", "滚动",
                "截图", "屏幕", "浏览器", "网页", "网址", "下载", "按钮", "窗口", "前台",
                "safari", "chrome", "edge", "url", "http", "www", "gui", "app", "应用"
            ]
            let fileWords = [
                "文件", "文件夹", "目录", "移动", "重命名", "改名", "删除", "整理",
                "下载的文件", "文档", "表格", "图片", "压缩", "转换", "path", "folder",
                "搜索", "查找", "索引", "spotlight", "mdfind", "外置盘", "硬盘", "/volumes"
            ]
            let shellWords = ["终端", "命令", "shell", "脚本", "运行"]
            let wantsGUI = guiWords.contains { text.contains($0) }
            let wantsFiles = fileWords.contains { text.contains($0) }
            let wantsShell = shellWords.contains { text.contains($0) }

            if wantsGUI {
                ids.formUnion([
                    "local.open_app", "local.open_url", "local.gui_state",
                    "local.gui_screenshot", "local.gui_candidates",
                    "local.mouse_action", "local.keyboard_action", "local.web_click"
                ])
            }
            if wantsFiles {
                ids.formUnion([
                    "local.list_files", "local.search_files", "local.read_file", "local.write_file",
                    "local.move_file", "local.batch_rename", "local.delete_file"
                ])
            }
            if wantsShell { ids.insert("local.run_shell") }

            // 没识别出明确域时不要误裁剪；混合任务取并集，仍比全量小。
            let recognized = wantsGUI || wantsFiles || wantsShell
            selected = recognized ? tools.filter { ids.contains($0.id) } : tools
        } else {
            selected = tools
        }

        return selected.prefix(limit).map { tool in
            let parameters = (try? JSONDecoder().decode(
                LlamaService.JSONValue.self,
                from: Data(tool.schemaJSON.utf8)
            )) ?? .object([:])
            return LlamaService.ToolDefinition(function: .init(
                name: tool.id,
                description: tool.description,
                parameters: parameters
            ))
        }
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
        case "local.open_app":
            guard let name = args["name"] as? String, !name.isEmpty else {
                throw AgentToolError.missingArgument("name")
            }
            let canonical = ComputerControl.canonicalAppName(name)
            return AgentApprovalPreview(target: canonical,
                                        summary: "打开应用：\(canonical)",
                                        detail: nil)
        case "local.open_url":
            guard let url = args["url"] as? String,
                  let parsed = URL(string: url),
                  let scheme = parsed.scheme?.lowercased(),
                  ["http", "https"].contains(scheme) else {
                throw AgentToolError.invalidArgument("url 必须是合法的 http/https 网址")
            }
            return AgentApprovalPreview(target: url,
                                        summary: "用默认浏览器打开网址",
                                        detail: url)
        case "local.mouse_action":
            let action = args["action"] as? String ?? "click"
            let x = doubleValue(args["x"])
            let y = doubleValue(args["y"])
            let whereText: String
            if let x, let y {
                whereText = "屏幕位置 \(Int(x * 100))%, \(Int(y * 100))%"
            } else {
                whereText = "当前鼠标位置"
            }
            let title: String
            switch action {
            case "move": title = "移动鼠标"
            case "double_click": title = "双击"
            case "right_click": title = "右键点击"
            case "scroll": title = "滚动鼠标"
            default: title = "单击"
            }
            return AgentApprovalPreview(target: whereText,
                                        summary: "\(title)：\(whereText)",
                                        detail: "前台应用：\(GUIControl.frontmostAppName())")
        case "local.keyboard_action":
            let action = args["action"] as? String ?? "type"
            if action == "hotkey" {
                let keys = args["keys"] as? String ?? ""
                return AgentApprovalPreview(target: keys,
                                            summary: "发送快捷键 \(keys)",
                                            detail: "前台应用：\(GUIControl.frontmostAppName())")
            } else {
                let text = args["text"] as? String ?? ""
                let preview = text.count > 160 ? String(text.prefix(160)) + "…" : text
                return AgentApprovalPreview(target: preview,
                                            summary: "输入文本（\(text.count) 字符）",
                                            detail: "前台应用：\(GUIControl.frontmostAppName())\n\n\(preview)")
            }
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

    private static func doubleValue(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return Double(text) }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    /// 有 index 时优先用无障碍矩形换算坐标；没有 index 才用模型给的归一化坐标。
    private static func performMouse(action: String,
                                     index: Int?,
                                     x: Double?,
                                     y: Double?,
                                     scrollDelta: Double?) throws -> String {
        guard let index else {
            return try GUIControl.mouse(action: action, x: x, y: y, scrollDelta: scrollDelta)
        }

        guard let candidate = GUICandidates.candidate(at: index) else {
            let snap = GUICandidates.snapshot(forceRefresh: true)
            let total = snap.candidates.count
            throw AgentToolError.invalidArgument(
                total == 0
                ? "当前界面没有可用的编号清单（共 0 项），请改用 x/y 归一化坐标。"
                : "清单里没有第 \(index) 项，当前共 \(total) 项（编号 0...\(total - 1)），请重新确认编号。"
            )
        }

        let info = GUIControl.screenInfo()
        guard info.pointWidth > 0, info.pointHeight > 0 else {
            throw AgentToolError.invalidArgument("屏幕尺寸读取失败，请改用 x/y 坐标。")
        }

        // 「窗口」候选在点击类动作下代表“把那个窗口切到前台”，不是点它的某个像素；
        // 滚动则直接把光标移到窗口中心发滚轮事件，不做窗口提升拦截。
        if candidate.role == "窗口", action != "scroll" {
            let raised = GUICandidates.activateWindow(candidate)
            GUICandidates.invalidate()
            return raised
                ? "已切换到第 \(index) 项 窗口「\(candidate.title)」"
                : "已激活第 \(index) 项 窗口所属应用「\(candidate.title)」，但窗口未能置前，可再确认窗口标题。"
        }

        let center = candidate.center
        let nx = Double((center.x - info.originX) / info.pointWidth)
        let ny = Double((center.y - info.originY) / info.pointHeight)
        guard (0...1).contains(nx), (0...1).contains(ny) else {
            throw AgentToolError.invalidArgument("第 \(index) 项不在主屏幕范围内，请改用 x/y 坐标。")
        }

        let output = try GUIControl.mouse(action: action, x: nx, y: ny, scrollDelta: scrollDelta)
        let label: String
        switch action {
        case "move": label = "移动鼠标到"
        case "scroll": label = "在"
        case "double_click": label = "双击"
        case "right_click": label = "右键单击"
        default: label = "单击"
        }
        if action == "scroll" {
            return "滚动第 \(index) 项 \(candidate.role)「\(candidate.title)」区域，\(output)"
        }
        return "\(label)第 \(index) 项 \(candidate.role)「\(candidate.title)」，\(output)"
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
        case "local.search_files":
            guard let query = args["query"] as? String, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AgentToolError.missingArgument("query")
            }
            let limit = (args["limit"] as? NSNumber)?.intValue ?? 50
            return AgentToolResult(text: try searchFiles(query: query,
                                                         path: args["path"] as? String,
                                                         limit: limit))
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
        case "local.open_app":
            guard let name = args["name"] as? String, !name.isEmpty else {
                throw AgentToolError.missingArgument("name")
            }
            return AgentToolResult(text: try openApplication(name))
        case "local.open_url":
            guard let url = args["url"] as? String,
                  let parsed = URL(string: url),
                  let scheme = parsed.scheme?.lowercased(),
                  ["http", "https"].contains(scheme) else {
                throw AgentToolError.invalidArgument("url 必须是合法的 http/https 网址")
            }
            return AgentToolResult(text: openURL(parsed))
        case "local.gui_state":
            return AgentToolResult(text: GUIControl.stateDescription())
        case "local.gui_candidates":
            let snap = GUICandidates.snapshot(forceRefresh: true)
            let info = GUIControl.screenInfo()
            return AgentToolResult(text: "前台应用：\(snap.appName)\n\(snap.text)\n\(info.promptText) 点击时优先传 index。")
        case "local.gui_screenshot":
            let dataURL = try GUIControl.screenshotDataURL()
            let info = GUIControl.screenInfo()
            let snap = GUICandidates.snapshot(forceRefresh: true)
            return AgentToolResult(
                text: "截图已返回。前台应用：\(snap.appName)\n\(snap.text)\n\(info.promptText) 优先用 index 点击清单里的控件；清单里没有目标时才用 0...1 归一化坐标。",
                images: [dataURL])
        case "local.mouse_action":
            let action = args["action"] as? String ?? "click"
            let output = try performMouse(action: action,
                                          index: intValue(args["index"]),
                                          x: doubleValue(args["x"]),
                                          y: doubleValue(args["y"]),
                                          scrollDelta: doubleValue(args["scroll_delta"]))
            GUICandidates.invalidate()
            return AgentToolResult(text: output)
        case "local.web_click":
            let text = (args["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { throw AgentToolError.invalidArgument("text 不能为空") }
            return AgentToolResult(text: WebClick.click(text: text))
        case "local.keyboard_action":
            let action = args["action"] as? String ?? "type"
            let output = try GUIControl.keyboard(
                action: action,
                text: args["text"] as? String,
                keys: args["keys"] as? String)
            GUICandidates.invalidate()
            return AgentToolResult(text: output)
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

    // MARK: - Spotlight 搜索

    private static func searchFiles(query rawQuery: String,
                                    path rawPath: String?,
                                    limit requestedLimit: Int) throws -> String {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !query.contains("\n") else {
            throw AgentToolError.invalidArgument("搜索关键词不能为空或包含换行")
        }
        let limit = min(200, max(10, requestedLimit))

        let roots: [URL]
        if let rawPath, !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            roots = [try resolveReadPath(rawPath, mustBeDirectory: true)]
        } else {
            var defaults = [URL(fileURLWithPath: NSHomeDirectory())]
            let volumesURL = URL(fileURLWithPath: "/Volumes")
            if let volumes = try? FileManager.default.contentsOfDirectory(
                at: volumesURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) {
                for url in volumes {
                    let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    if values?.isDirectory == true, values?.isSymbolicLink != true {
                        defaults.append(url)
                    }
                }
            }
            roots = defaults
        }

        var seen = Set<String>()
        var entries: [[String: Any]] = []
        var searchedRoots: [String] = []
        var failedRoots: [[String: String]] = []

        for root in roots {
            searchedRoots.append(root.path)
            let nameResult = runProcess("/usr/bin/mdfind",
                                        arguments: ["-onlyin", root.path, "-name", query],
                                        timeout: 12)
            var lines = nameResult.output
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map(String.init)

            // 文件名没命中时再走一次 Spotlight 全文/元数据索引，覆盖中文显示名与内容关键词。
            if lines.isEmpty, nameResult.timedOut == false {
                let fullResult = runProcess("/usr/bin/mdfind",
                                            arguments: ["-onlyin", root.path, query],
                                            timeout: 12)
                lines = fullResult.output
                    .split(separator: "\n", omittingEmptySubsequences: true)
                    .map(String.init)
                if fullResult.timedOut {
                    failedRoots.append(["path": root.path, "reason": "Spotlight 搜索超时"])
                }
            } else if nameResult.timedOut {
                failedRoots.append(["path": root.path, "reason": "Spotlight 文件名搜索超时"])
            }

            for line in lines {
                if entries.count >= limit { break }
                let candidate = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !candidate.isEmpty, !seen.contains(candidate) else { continue }
                guard let url = try? canonicalAllowedPath(candidate),
                      FileManager.default.fileExists(atPath: url.path) else { continue }
                seen.insert(url.path)
                let values = try? url.resourceValues(forKeys: [
                    .isDirectoryKey, .fileSizeKey, .contentModificationDateKey
                ])
                entries.append([
                    "name": url.lastPathComponent,
                    "path": url.path,
                    "type": (values?.isDirectory ?? false) ? "dir" : "file",
                    "size": values?.fileSize ?? 0,
                    "modified": values?.contentModificationDate?.ISO8601Format() ?? ""
                ])
            }
            if entries.count >= limit { break }
        }

        var payload: [String: Any] = [
            "query": query,
            "roots": searchedRoots,
            "count": entries.count,
            "truncated": entries.count >= limit,
            "entries": entries
        ]
        if !failedRoots.isEmpty { payload["warnings"] = failedRoots }
        if entries.isEmpty {
            let mountedVolumes = (try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? []
            payload["hint"] = """
            Spotlight 没有返回可访问结果。请继续用 local.list_files 检查搜索根目录；\
            外置盘应挂载在 /Volumes 下，当前挂载项：\(mountedVolumes.joined(separator: ", "))。\
            若目录存在但读取失败，通常是磁盘未挂载、磁盘格式不受支持或缺少完全磁盘访问权限。
            """
        }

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

    // MARK: - 应用与网址

    private static func openApplication(_ rawName: String) throws -> String {
        let name = ComputerControl.canonicalAppName(rawName)
        let result = runProcess("/usr/bin/open", arguments: ["-a", name])
        if result.status == 0 {
            return "已打开 \(name)。"
        }
        if let appURL = ComputerControl.findApp(named: name) ?? spotlightApp(named: name) {
            let fallback = runProcess("/usr/bin/open", arguments: [appURL.path])
            if fallback.status == 0 {
                return "已打开 \(appURL.deletingPathExtension().lastPathComponent)。"
            }
            throw AgentToolError.invalidArgument(fallback.output.isEmpty ? "无法打开应用 \(name)" : fallback.output)
        }
        throw AgentToolError.notFound("\(name)；已尝试 /Applications、系统应用目录和 Spotlight 应用索引")
    }

    /// 常见目录找不到时，让 Spotlight 按应用包名和本地化显示名再找一次（例如“微信”对应 WeChat.app）。
    private static func spotlightApp(named rawName: String) -> URL? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count >= 2 else { return nil }
        let safe = name.replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\"", with: "")
        let predicate = """
        kMDItemContentType == 'com.apple.application-bundle' && \
        (kMDItemFSName == '*\(safe)*'cd || kMDItemDisplayName == '*\(safe)*'cd)
        """
        let result = runProcess("/usr/bin/mdfind", arguments: [predicate], timeout: 10)
        for line in result.output.split(separator: "\n", omittingEmptySubsequences: true) {
            let path = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            guard path.hasSuffix(".app"),
                  FileManager.default.fileExists(atPath: path) else { continue }
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    private static func openURL(_ url: URL) -> String {
        if NSWorkspace.shared.open(url) {
            return "已在默认浏览器打开 \(url.absoluteString)。"
        }
        return "系统拒绝打开网址：\(url.absoluteString)"
    }

    private static func runProcess(_ path: String,
                                   arguments: [String],
                                   timeout: TimeInterval = 30) -> (status: Int32, output: String, timedOut: Bool) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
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

        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return (-1, error.localizedDescription, false)
        }

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }

        var timedOut = false
        if process.isRunning {
            timedOut = true
            process.terminate()
            Thread.sleep(forTimeInterval: 0.5)
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        process.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil

        lock.lock()
        let text = String(data: output, encoding: .utf8) ?? ""
        lock.unlock()
        return (process.terminationStatus, text, timedOut)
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
    case invalidArgument(String)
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
        case .invalidArgument(let message): return message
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
