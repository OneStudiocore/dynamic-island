import Foundation

/// 审批卡上那几行文字，全部是规则拼的，不走模型。
///
/// 分工：
///   动作行 —— 谁、动什么，逐字来自审批单，用户扫一眼就知道命令和路径。
///   摘要   —— 模型把整张单子压成一句人话，只做陪衬。
/// 这样即使小模型抽风，卡片上「真相」那一行也永远不会错。
struct ApprovalAction {
    var title: String       // 「运行命令」「打开应用」这类动作名
    var arg: String         // 参数：命令行、路径、应用名
    var intent: String      // 模型写的意图，可能为空
    var irreversible: Bool
}

enum ApprovalText {

    /// 参数太长就保留头尾，中间省略：路径的关键信息通常在头和尾
    static func shorten(_ text: String, limit: Int = 72) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ⏎ ")
        guard t.count > limit, limit > 8 else { return t }
        let head = String(t.prefix(limit - 6))
        let tail = String(t.suffix(5))
        return head + "…" + tail
    }

    /// 一行固定的「动作 + 参数」。没有参数的动作只给动作名。
    static func line(for a: ApprovalAction) -> String {
        let arg = shorten(a.arg)
        return arg.isEmpty ? a.title : "\(a.title)  \(arg)"
    }

    /// 卡片最多摆两行，剩下的折成「另有 N 步」
    static func lines(for actions: [ApprovalAction], limit: Int = 2) -> (lines: [String], more: Int) {
        guard !actions.isEmpty else { return ([L("按上面的指令动电脑")], 0) }
        let shown = actions.prefix(limit).map(line(for:))
        return (Array(shown), max(0, actions.count - shown.count))
    }

    /// 规则兜底：小模型没跑起来时也能给出一句话
    static func fallback(_ actions: [ApprovalAction]) -> String {
        guard !actions.isEmpty else { return L("按上面的指令动电脑") }
        let head = actions.prefix(2).map { a -> String in
            let intent = a.intent.trimmingCharacters(in: .whitespaces)
            if intent.isEmpty {
                return a.arg.isEmpty ? a.title : "\(a.title)：\(shorten(a.arg, limit: 40))"
            }
            return intent
        }
        var text = head.joined(separator: "；")
        if actions.count > 2 { text += " 等 \(actions.count) 步" }
        if actions.contains(where: { $0.irreversible }) { text += "（不可逆）" }
        return String(text.prefix(48))
    }

    /// 收拾小模型的输出：去编号、中文标点、去掉重复句，只留一句
    static func tidy(_ raw: String, needsApproval: Bool) -> String {
        var t = raw.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        let prefixes = ["1. ", "2. ", "3. ", "1.", "2.", "3.", "- ", "• "]
        for p in prefixes {
            while t.hasPrefix(p) { t.removeFirst(p.count) }
        }
        t = t.replacingOccurrences(of: ", ", with: "，")
        t = t.replacingOccurrences(of: ",", with: "，")
        t = t.replacingOccurrences(of: "。", with: "")
        t = t.replacingOccurrences(of: "；", with: "，")
        t = t.replacingOccurrences(of: "（不可逆）", with: "")
        t = t.replacingOccurrences(of: "(不可逆)", with: "")
        var parts: [String] = []
        for piece in t.components(separatedBy: "，") {
            var p = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            // 序号常常出现在第二、三句上（"删除旧素材；2. 打开微信"），逐句再剥一遍
            for prefix in prefixes where p.hasPrefix(prefix) {
                p.removeFirst(prefix.count)
            }
            p = p.trimmingCharacters(in: .whitespaces)
            if p.isEmpty { continue }
            if parts.contains(p) { continue }
            parts.append(p)
        }
        t = parts.joined(separator: "，")
        t = String(t.prefix(42))
        if needsApproval { t += "（不可逆）" }
        return t
    }
}
