import Foundation

/// 审批单压缩器。
///
/// 审批单本身（JSON + 完整 MD）照旧落盘，留作事后审计；但用户不该为了点一下
/// 「同意」去读一整篇 MD。卡片上半部分是规则拼的「动作 + 参数」，下半部分才是
/// 这里用本机最小的 Qwen（0.5B）压出来的一句话，失败就退回规则拼接，绝不卡住审批。
enum ApprovalBrief {

    /// 0.5B，装在本机 Ollama 里，几百兆，出摘要通常 1 秒内
    static let model = "qwen2.5:0.5b"

    // 0.5B 很小，只吃「动作：xxx」这种规整输入；加例子和禁令就能稳定成一句话
    private static let system = """
    你是审批单压缩器：把几行动作合成一句中文，用逗号连接，不超过 30 个字。
    只输出这句话，不要编号、不要解释、不要重复。
    """

    /// 审批单 → 卡片用的动作数组（纯数据，规则拼行时不经过模型）
    static func actions(_ steps: [ApprovalStep]) -> [ApprovalAction] {
        steps.map { s in
            ApprovalAction(
                title: ControlAction(rawValue: s.action)?.title ?? s.action,
                arg: s.arg,
                intent: s.intent,
                irreversible: s.needsApproval
            )
        }
    }

    /// 岛内刚拆出来的步骤 → 卡片动作数组
    static func actions(_ steps: [ControlStep]) -> [ApprovalAction] {
        steps.map { s in
            ApprovalAction(
                title: s.action.title,
                arg: s.arg,
                intent: s.intent,
                irreversible: s.needsApproval
            )
        }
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

    /// 问小模型要一句话；超时或报错就走兜底
    static func make(baseURL: URL?, steps: [ApprovalStep], request: String) async -> String {
        let actions = actions(steps)
        guard let baseURL else { return ApprovalText.fallback(actions) }
        do {
            let raw = try await LlamaService.complete(
                baseURL: baseURL,
                model: model,
                messages: [
                    ChatMessage("system", system),
                    ChatMessage("user", payload(steps, request: request))
                ],
                numCtx: LlamaService.unifiedNumCtx,
                temperature: 0.1,
                maxTokens: 48,
                timeout: 9
            )
            let needs = steps.contains { $0.needsApproval }
            let line = ApprovalText.tidy(raw, needsApproval: needs)
                .trimmingCharacters(in: .whitespacesAndNewlines
                    .union(CharacterSet(charactersIn: "「」\"'“”")))
            if line.count >= 4 { return line }
            return ApprovalText.fallback(actions)
        } catch {
            return ApprovalText.fallback(actions)
        }
    }
}
