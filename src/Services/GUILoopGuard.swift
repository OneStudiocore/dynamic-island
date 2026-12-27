import Foundation

/// GUI 循环防呆：本地小模型没有「刚才干过什么」的记忆，
/// 同一屏反复点同一个控件、或连点几步界面一点没变，它会一直空转。
/// 这里替它记账，踩到线就停，并把「试过哪些」交回给用户。
final class GUILoopGuard {
    static let shared = GUILoopGuard()

    private var lastActionKey: String?
    private var repeatCount = 0
    private var lastScreenHash: String?
    private var stagnantSteps = 0
    private var triedIndices: [Int] = []
    private var guiSteps = 0

    private let maxStagnantSteps = 3
    private let maxRepeatSameAction = 2
    private let maxGuiStepsWithoutProgress = 6

    func reset() {
        lastActionKey = nil
        repeatCount = 0
        lastScreenHash = nil
        stagnantSteps = 0
        triedIndices = []
        guiSteps = 0
        lastWebTarget = nil
    }

    /// 已经点过且没带来进展的编号，喂回给模型避免它反复点同一个。
    var blockedIndices: [Int] { triedIndices }

    /// 真正执行前问一句：这一步该不该被拦。返回非 nil 表示要停下并把这句告诉用户。
    func beforeRun(_ call: MCPToolSyntax.Call) -> String? {
        guard Self.isGUI(call.tool) else { return nil }
        // 网页 DOM 点击没有候选清单指纹，只做“完全相同动作”防重复；
        // 步数/停滞上限只对能拿到界面指纹的坐标与 AX 操控生效，避免多步表单被误杀。
        let budgeted = Self.isStepBudgeted(call.tool)
        if budgeted { guiSteps += 1 }

        var stopReason: String?

        let key = Self.actionKey(call)
        if key == lastActionKey {
            repeatCount += 1
            if repeatCount >= maxRepeatSameAction {
                stopReason = "同一步操作已经连续重复 \(repeatCount) 次（\(Self.describe(call))），界面没有变化，我先停下。"
            }
        } else {
            lastActionKey = key
            repeatCount = 0
        }

        if budgeted, stopReason == nil, guiSteps > maxGuiStepsWithoutProgress {
            stopReason = "已经连续做了 \(guiSteps) 步界面操作，没看到任何进展，我先停下，避免继续空转。"
        }

        if budgeted, stopReason == nil, stagnantSteps >= maxStagnantSteps {
            stopReason = "连续 \(stagnantSteps) 步操作后界面完全没变，我先停下。"
        }

        if let reason = stopReason {
            Self.audit(reason: reason, call: call,
                       guiSteps: guiSteps, stagnantSteps: stagnantSteps,
                       blockedIndices: triedIndices)
        }
        return stopReason
    }

    // MARK: - 审计

    /// 防循环拦截记录：追加到应用支持目录的 JSONL，便于事后排查 Agent 为什么停手。
    /// 审计失败不能影响操控主流程，因此全程静默。
    static func audit(reason: String,
                      call: MCPToolSyntax.Call?,
                      guiSteps: Int,
                      stagnantSteps: Int,
                      blockedIndices: [Int]) {
        let url = AppLocations.supportDirectory("AgentAudit")
            .appendingPathComponent("gui-loop-guard.jsonl", isDirectory: false)
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let formatter = ISO8601DateFormatter()
        var entry: [String: Any] = [
            "ts": formatter.string(from: Date()),
            "event": "loop_guard_stop",
            "reason": reason,
            "guiSteps": guiSteps,
            "stagnantSteps": stagnantSteps,
            "blockedIndices": blockedIndices,
        ]
        if let call {
            entry["tool"] = call.tool
            // 参数可能很长（含整段提示），审计只留前 500 字符。
            entry["argsPreview"] = String(call.argsJSON.prefix(500))
        }
        guard let data = try? JSONSerialization.data(withJSONObject: entry),
              let line = String(data: data, encoding: .utf8) else { return }
        let lineWithNewline = line + "\n"

        if FileManager.default.fileExists(atPath: url.path),
           let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            if let bytes = lineWithNewline.data(using: .utf8) {
                try? handle.write(contentsOf: bytes)
            }
        } else {
            try? lineWithNewline.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// 执行完记一笔：界面指纹变了说明有进展，重置停滞计数。
    func afterRun(_ call: MCPToolSyntax.Call, result: String) {
        guard Self.isGUI(call.tool) else { return }
        if let idx = Self.clickedIndex(call) {
            if !triedIndices.contains(idx) { triedIndices.append(idx) }
        }

        if Self.isStepBudgeted(call.tool) {
            // 坐标/AX 操控：用候选清单指纹驱动停滞与步数预算。
            guard let hash = Self.screenFingerprint(result) else { return }
            if hash == lastScreenHash {
                stagnantSteps += 1
            } else {
                resetProgress(hash: hash)
            }
        } else if call.tool == "local.web_click" {
            // 网页点击：只在目标链接变化（真翻页/跳转）时解除重复计数，
            // 不参与基于候选清单的停滞预算，避免同页多步表单被误判。
            guard let target = Self.webTargetFingerprint(result) else { return }
            if target != lastWebTarget {
                lastWebTarget = target
                repeatCount = 0
                lastActionKey = nil
            }
        }
    }

    private var lastWebTarget: String?

    private func resetProgress(hash: String) {
        // 界面指纹变了说明上一步带来了真实进展（例如连点“下一页”），
        // 重复计数必须一起清零，否则合法的连续翻页会被误判成死循环。
        stagnantSteps = 0
        guiSteps = 0
        repeatCount = 0
        lastActionKey = nil
        lastScreenHash = hash
    }

    // MARK: - 判定细节

    /// 所有会改动/观察界面的工具：都参与“完全相同动作”重复拦截。
    static func isGUI(_ tool: String) -> Bool {
        isStepBudgeted(tool) || tool == "local.web_click"
    }

    /// 能稳定拿到界面指纹、适合步数与停滞预算的坐标/AX 工具。
    static func isStepBudgeted(_ tool: String) -> Bool {
        tool == "local.mouse_action" || tool == "local.keyboard_action"
            || tool == "local.gui_screenshot" || tool == "local.gui_candidates"
    }

    private static func clickedIndex(_ call: MCPToolSyntax.Call) -> Int? {
        guard call.tool == "local.mouse_action" else { return nil }
        guard let data = call.argsJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        if let n = obj["index"] as? Int { return n }
        if let n = obj["index"] as? Double { return Int(n) }
        return nil
    }

    private static func actionKey(_ call: MCPToolSyntax.Call) -> String {
        call.tool + "|" + call.argsJSON
    }

    private static func describe(_ call: MCPToolSyntax.Call) -> String {
        call.tool + " " + call.argsJSON
    }

    /// WebClick 成功回传里的目标链接标记 `[web_target:...]`，用于识别真跳转。
    static func webTargetFingerprint(_ text: String) -> String? {
        guard let marker = text.range(of: "[web_target:") else { return nil }
        let start = marker.upperBound
        guard let end = text[start...].firstIndex(of: "]") else { return nil }
        let target = String(text[start..<end]).trimmingCharacters(in: .whitespaces)
        return target.isEmpty ? nil : target
    }

    /// 候选清单就是界面的指纹：每次截图/查清单，把编号+名称抓出来做哈希。
    static func screenFingerprint(_ text: String) -> String? {
        guard let range = text.range(of: "候选控件") else { return nil }
        let block = String(text[range.lowerBound...]).split(separator: "\n").prefix(45)
        guard block.count > 1 else { return nil }
        return String(block.joined(separator: "\n").hashValue)
    }
}
