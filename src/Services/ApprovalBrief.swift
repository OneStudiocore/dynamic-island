import Foundation

/// 审批单压缩器。
///
/// 审批单本身（JSON + 完整 MD）照旧落盘，留作事后审计；但用户不该为了点一下
/// 「同意」去读一整篇 MD。这里用本机最小的 Qwen（0.5B）把「它要干什么」
/// 压成一句话，失败就退回规则拼接，绝不卡住审批。
enum ApprovalBrief {

    /// 0.5B，装在本机 Ollama 里，几百兆，出摘要通常 1 秒内
    static let model = "qwen2.5:0.5b"

    // 0.5B 很小，只吃「动作：xxx」这种规整输入；加例子和禁令就能稳定成一句话
    private static let system = """
    你是审批单压缩器：把几行动作合成一句中文，用逗号连接，不超过 30 个字。
    只输出这句话，不要编号、不要解释、不要重复。
    """

    /// 规则兜底：小模型没跑起来时也能给出一句话
    static func fallback(_ steps: [ApprovalStep]) -> String {
        guard !steps.isEmpty else { return L("按上面的指令动电脑") }
        let head = steps.prefix(2).map { step -> String in
            let intent = step.intent.trimmingCharacters(in: .whitespaces)
            if intent.isEmpty {
                let title = ControlAction(rawValue: step.action)?.title ?? step.action
                return step.arg.isEmpty ? title : "\(title)：\(step.arg)"
            }
            return intent
        }
        var text = head.joined(separator: "；")
        if steps.count > 2 { text += " 等 \(steps.count) 步" }
        if steps.contains(where: { $0.needsApproval }) { text += "（不可逆）" }
        return String(text.prefix(48))
    }

    private static func payload(_ steps: [ApprovalStep], request: String) -> String {
        // 一行一个「动作」，不带序号：小模型看到 1. 2. 就会把序号抄回来
        var lines = ["把下面这些动作合成一句中文，用逗号连接，不超过30字，不要编号，只输出这句："]
        for s in steps {
            var line = "动作："
            if s.intent.isEmpty {
                let name = ControlAction(rawValue: s.action)?.title ?? s.action
                line += s.arg.isEmpty ? name : "\(name)\(s.arg.prefix(60))"
            } else {
                line += s.intent
            }
            lines.append(line)
        }
        if lines.count == 1 { lines.append("动作：按上面的指令动电脑") }
        return lines.joined(separator: "\n")
    }

    /// 收拾小模型的输出：去编号、中文标点、去掉重复句，只留一句
    static func tidy(_ raw: String, needsApproval: Bool) -> String {
        var t = raw.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        // 去掉开头的序号和项目符号（"1.", "1、", "- "）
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
        // 模型偶尔会把同一句重复两遍，按逗号切一遍去重
        var parts: [String] = []
        for piece in t.components(separatedBy: "，") {
            let p = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            if p.isEmpty { continue }
            if parts.contains(p) { continue }
            parts.append(p)
        }
        t = parts.joined(separator: "，")
        t = String(t.prefix(42))
        if needsApproval { t += "（不可逆）" }
        return t
    }

    /// 问小模型要一句话；超时或报错就走兜底
    static func make(baseURL: URL?, steps: [ApprovalStep], request: String) async -> String {
        guard let baseURL else { return fallback(steps) }
        do {
            let raw = try await LlamaService.complete(
                baseURL: baseURL,
                model: model,
                messages: [
                    ChatMessage("system", system),
                    ChatMessage("user", payload(steps, request: request))
                ],
                numCtx: 1024,
                temperature: 0.1,
                maxTokens: 48,
                timeout: 9
            )
            let needs = steps.contains { $0.needsApproval }
            let line = tidy(raw, needsApproval: needs)
                .trimmingCharacters(in: .whitespacesAndNewlines
                    .union(CharacterSet(charactersIn: "「」\"'“”")))
            if line.count >= 4 { return line }
            return fallback(steps)
        } catch {
            return fallback(steps)
        }
    }
}
