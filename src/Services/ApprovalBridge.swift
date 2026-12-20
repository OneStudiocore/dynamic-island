import Foundation

// MARK: - 审批单（文件信箱）

struct ApprovalStep: Codable {
    var action: String
    var arg: String
    var intent: String
    var needsApproval: Bool
    /// 写入文件正文、长命令等需要让人在审批单里看清楚的详情。旧批复文件没有这个字段也能解码。
    var detail: String? = nil
}

struct ApprovalTicket: Codable {
    var id: String
    var createdAt: String
    var request: String
    var reason: String
    var steps: [ApprovalStep]
    var status: String
}

struct ApprovalReply: Codable {
    var id: String
    var approved: Bool
    var approver: String
    var note: String
    var issuedAt: String
}

/// 灵动岛内置 AI 想动电脑时，先把「要干什么、动什么、跑哪条命令」写成审批单，
/// 豆包或用户看一眼、回一份批复文件，App 再照着执行。
/// 都走本地文件，不联网，谁批的、批了几点都留在单子上。
enum ApprovalBridge {

    static func boxDir() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Documents")
        return docs.appendingPathComponent("灵动岛/审批箱", isDirectory: true)
    }

    static func doneDir() -> URL {
        boxDir().appendingPathComponent("已办", isDirectory: true)
    }

    static func newID() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "zh_CN")
        return "\(f.string(from: Date()))-\(String(UUID().uuidString.prefix(4)).lowercased())"
    }

    /// 提交审批单，返回人读的那份 MD 路径
    @discardableResult
    static func submit(_ ticket: ApprovalTicket) -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: boxDir(), withIntermediateDirectories: true)
        try? fm.createDirectory(at: doneDir(), withIntermediateDirectories: true)

        let jsonURL = boxDir().appendingPathComponent("请求-\(ticket.id).json")
        let mdURL = boxDir().appendingPathComponent("请求-\(ticket.id).md")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? enc.encode(ticket) else { return nil }
        do {
            try data.write(to: jsonURL, options: .atomic)
            try markdown(ticket).write(to: mdURL, atomically: true, encoding: .utf8)
            return mdURL
        } catch {
            return nil
        }
    }

    static func markdown(_ t: ApprovalTicket) -> String {
        var md = """
        # 灵动岛 · 电脑操作审批单

        - 单号：`\(t.id)`
        - 提出时间：\(t.createdAt)
        - 原始指令：\(t.request)
        - AI 判断：需要操作电脑
        - 判断依据：\(t.reason)
        - 状态：**等批复**

        ## 它打算做的事

        """
        if t.steps.isEmpty {
            md += "（没拆出具体动作）\n"
        } else {
            md += "| # | 动作 | 参数 | 说明 | 要不要人手点头 |\n| --- | --- | --- | --- | --- |\n"
            for (i, s) in t.steps.enumerated() {
                let mark = s.needsApproval ? "要" : "不要"
                md += "| \(i + 1) | \(s.action) | \(s.arg.isEmpty ? "—" : "`\(s.arg)`") | \(s.intent) | \(mark) |\n"
            }
        }

        let detailed = t.steps.enumerated().filter { ($0.element.detail?.isEmpty == false) }
        if !detailed.isEmpty {
            md += "\n## 操作详情\n"
            for (i, s) in detailed {
                let body = String((s.detail ?? "").prefix(12_000))
                md += "\n### 第 \(i + 1) 步 · \(s.intent)\n\n```\n\(body)\n```\n"
            }
        }

        let apps = t.steps.filter { !["shell", "applescript"].contains($0.action) }
            .map { ControlAction(rawValue: $0.action)?.title ?? $0.action }.joined(separator: "、")
        let scripts = t.steps.filter { ["shell", "applescript"].contains($0.action) }
            .map { "`\($0.arg)`" }.joined(separator: "、")
        md += """

        ## 它要动用的东西

        - 应用 / 系统：\(apps.isEmpty ? "无" : apps)
        - 命令 / 脚本：\(scripts.isEmpty ? "无" : scripts)

        ## 怎么批

        回一份批复文件放在同一个文件夹，名字叫 `批复-\(t.id).json`：

        ```json
        {"id":"\(t.id)","approved":true,"approver":"豆包","note":"可以执行","issuedAt":"\(ApprovalBridge.nowText())"}
        ```

        `approved` 改 `false` 就是不批。App 每 3 秒看一次，看到批复就照着办，并把执行过程另存一份 MD。

        ---
        这份单子由灵动岛 AI 自动生成，批不批由人和豆包决定，AI 不自作主张。
        """
        return md
    }

    static func nowText() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "zh_CN")
        return f.string(from: Date())
    }

    static func poll(id: String) -> ApprovalReply? {
        let url = boxDir().appendingPathComponent("批复-\(id).json")
        guard let data = try? Data(contentsOf: url),
              let reply = try? JSONDecoder().decode(ApprovalReply.self, from: data),
              reply.id == id else { return nil }
        return reply
    }

    @discardableResult
    static func writeReply(id: String, approved: Bool, approver: String, note: String) -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: boxDir(), withIntermediateDirectories: true)
        let reply = ApprovalReply(id: id, approved: approved, approver: approver,
                                  note: note, issuedAt: nowText())
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? enc.encode(reply) else { return false }
        let url = boxDir().appendingPathComponent("批复-\(id).json")
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    /// 办完的单子挪进「已办」，别让信箱一直堆着
    static func archive(id: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: doneDir(), withIntermediateDirectories: true)
        for name in ["请求-\(id).json", "请求-\(id).md", "批复-\(id).json"] {
            let from = boxDir().appendingPathComponent(name)
            let to = doneDir().appendingPathComponent(name)
            if fm.fileExists(atPath: from.path) {
                try? fm.removeItem(at: to)
                try? fm.moveItem(at: from, to: to)
            }
        }
    }

    /// 信箱里还压着几单没人批
    static func pendingCount() -> Int {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: boxDir().path) else { return 0 }
        return files.filter { $0.hasPrefix("请求-") && $0.hasSuffix(".json") }.count
    }
}
