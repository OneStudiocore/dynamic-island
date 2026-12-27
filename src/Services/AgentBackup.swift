import AppKit
import Foundation

// MARK: - Agent 文件操作备份

/// 每次写入 / 移动 / 删除前，把受影响的原文件复制到：
/// `~/Documents/灵动岛/Agent备份/<时间>/files/...`
/// 同时写 manifest.json 和人读的恢复说明。
///
/// 注意：这是“误操作兜底快照”，不是 Time Machine 或外置盘备份的替代品。
enum AgentBackup {

    struct Entry: Codable {
        var operation: String
        var originalPath: String
        var backupPath: String?
        var destinationPath: String?
        var note: String?
    }

    struct Manifest: Codable {
        var id: String
        var createdAt: String
        var reason: String
        var entries: [Entry]
    }

    static var root: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Documents")
        return docs.appendingPathComponent("灵动岛/Agent备份", isDirectory: true)
    }

    static func newBatchID() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "zh_CN")
        return "\(f.string(from: Date()))-\(String(UUID().uuidString.prefix(4)).lowercased())"
    }

    /// 估算一批 URL 的总大小；目录会递归累加。
    static func totalSize(of urls: [URL]) throws -> Int64 {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .totalFileAllocatedSizeKey]
        var total: Int64 = 0
        for url in urls {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                guard let enumerator = FileManager.default.enumerator(
                    at: url,
                    includingPropertiesForKeys: keys,
                    options: [.skipsHiddenFiles]) else { continue }
                for case let fileURL as URL in enumerator {
                    let v = try? fileURL.resourceValues(forKeys: Set(keys))
                    total += Int64(v?.fileSize ?? v?.totalFileAllocatedSize ?? 0)
                }
            } else {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }

    /// 复制一批已存在的源文件。重复路径只备份一次。
    /// - Returns: 备份目录 URL；如果没有可备份文件则返回 nil。
    @discardableResult
    static func snapshot(operation: String,
                         sources: [URL],
                         destinations: [URL] = [],
                         reason: String = "用户未确认已有 Time Machine / 外置盘备份，App 自动保留改动前版本") throws -> URL? {
        let fm = FileManager.default
        let uniqueSources = uniqueExisting(sources + destinations)
        guard !uniqueSources.isEmpty else { return nil }

        // 单批快照上限 2GB，避免模型一条命令把整块盘复制爆；更大的操作应先做系统级备份。
        let size = try totalSize(of: uniqueSources)
        let limit: Int64 = 2_000_000_000
        guard size <= limit else {
            throw AgentBackupError.tooLarge(size)
        }

        let id = newBatchID()
        let batchDir = root.appendingPathComponent(id, isDirectory: true)
        let filesDir = batchDir.appendingPathComponent("files", isDirectory: true)
        try fm.createDirectory(at: filesDir, withIntermediateDirectories: true)

        var entries: [Entry] = []
        for original in uniqueSources {
            let backupURL = backupLocation(for: original, under: filesDir)
            try fm.createDirectory(at: backupURL.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            if fm.fileExists(atPath: backupURL.path) {
                try fm.removeItem(at: backupURL)
            }
            try fm.copyItem(at: original, to: backupURL)
            entries.append(Entry(operation: operation,
                                 originalPath: original.path,
                                 backupPath: backupURL.path,
                                 destinationPath: nil,
                                 note: nil))
        }

        let manifest = Manifest(id: id,
                               createdAt: ApprovalBridge.nowText(),
                               reason: reason,
                               entries: entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(manifest) {
            try data.write(to: batchDir.appendingPathComponent("manifest.json"),
                           options: .atomic)
        }

        let md = markdown(manifest)
        try md.write(to: batchDir.appendingPathComponent("恢复说明.md"),
                     atomically: true, encoding: .utf8)
        return batchDir
    }

    /// 删除操作不直接 `removeItem`：优先进系统废纸篓；调用方还可先做快照。
    static func moveToTrash(_ url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    static func openRoot() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        NSWorkspace.shared.open(root)
    }

    struct RestoreResult {
        var restoredCount: Int
        var unchangedCount: Int
        var safetyBackup: URL?
    }

    /// 把一个备份批次复制回原路径。
    ///
    /// 恢复前若目标位置已有不同内容，会先把这些“当前版本”再快照一次，
    /// 避免恢复旧文件时把用户后来改过的内容直接覆盖没。
    /// 移动 / 改名产生的新位置不会被删除，因此恢复后可能同时存在新旧两份。
    @discardableResult
    static func restore(batchAt batchDir: URL) throws -> RestoreResult {
        let fm = FileManager.default
        let manifestURL = batchDir.appendingPathComponent("manifest.json")
        let data = try Data(contentsOf: manifestURL)
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        let filesDir = batchDir.appendingPathComponent("files", isDirectory: true)
            .resolvingSymlinksInPath()

        var changedOriginals: [URL] = []
        var validPairs: [(original: URL, backup: URL)] = []

        for entry in manifest.entries {
            guard let backupPath = entry.backupPath else { continue }
            let backup = URL(fileURLWithPath: backupPath).resolvingSymlinksInPath()
            let original = URL(fileURLWithPath: entry.originalPath)
            guard fm.fileExists(atPath: backup.path) else { continue }
            guard backup.path == filesDir.path || backup.path.hasPrefix(filesDir.path + "/") else {
                continue
            }

            if fm.fileExists(atPath: original.path),
               !fm.contentsEqual(atPath: original.path, andPath: backup.path) {
                changedOriginals.append(original)
            }
            validPairs.append((original, backup))
        }

        guard !validPairs.isEmpty else {
            return RestoreResult(restoredCount: 0, unchangedCount: 0, safetyBackup: nil)
        }

        let safety: URL?
        if !changedOriginals.isEmpty {
            safety = try snapshot(
                operation: "恢复前保护",
                sources: changedOriginals,
                reason: "从 Agent 备份恢复旧版本前，自动保存当前目标文件"
            )
        } else {
            safety = nil
        }

        var restored = 0
        var unchanged = 0
        for pair in validPairs {
            let original = pair.original
            let backup = pair.backup
            let parent = original.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)

            if fm.fileExists(atPath: original.path) {
                if fm.contentsEqual(atPath: original.path, andPath: backup.path) {
                    unchanged += 1
                    continue
                }
                try fm.removeItem(at: original)
            }
            try fm.copyItem(at: backup, to: original)
            restored += 1
        }

        return RestoreResult(restoredCount: restored,
                            unchangedCount: unchanged,
                            safetyBackup: safety)
    }

    // MARK: - Private

    private static func uniqueExisting(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var out: [URL] = []
        for url in urls where FileManager.default.fileExists(atPath: url.path) {
            let path = url.resolvingSymlinksInPath().path
            if !seen.contains(path) {
                seen.insert(path)
                out.append(URL(fileURLWithPath: path))
            }
        }
        return out
    }

    /// 把 `/Users/niuniu/a.txt` 映射成 `files/Users/niuniu/a.txt`，保留原始目录结构。
    private static func backupLocation(for original: URL, under filesDir: URL) -> URL {
        let path = original.resolvingSymlinksInPath().path
        let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
        return filesDir.appendingPathComponent(trimmed)
    }

    private static func markdown(_ m: Manifest) -> String {
        var text = """
        # 灵动岛 Agent 操作前备份

        - 批次：`\(m.id)`
        - 时间：\(m.createdAt)
        - 原因：\(m.reason)

        ## 备份的文件

        """
        for e in m.entries {
            text += "- \(e.operation)：`\(e.originalPath)` → `\(e.backupPath ?? "")`\n"
        }
        text += """

        ## 怎么恢复

        1. 在 `files/` 下按原路径找到文件。
        2. 手动复制回原位置；如果原位置已有新文件，先把新文件另存一份再覆盖。
        3. 移动 / 改名类操作也可参考 `manifest.json` 里的原始路径。

        这份快照只保存被 AI 改动前的文件，不能替代时间机器或外置盘备份。
        """
        return text
    }
}

enum AgentBackupError: LocalizedError {
    case tooLarge(Int64)

    var errorDescription: String? {
        switch self {
        case .tooLarge(let size):
            return "待备份文件约 \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))，超过 2GB 自动快照上限；请先确认时间机器/外置盘备份，或缩小操作范围。"
        }
    }
}

// MARK: - 操作审计 JSONL

/// 即使本会话选择“始终允许”，也把每次 Agent 变更落到本地 JSONL，方便事后追查。
enum AgentAudit {

    struct Record: Codable {
        var time: String
        var tool: String
        var category: String
        var target: String
        var argumentsJSON: String
        var approval: String
        var backupDir: String?
        var result: String
    }

    static var directory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Documents")
        return docs.appendingPathComponent("灵动岛/Agent操作记录", isDirectory: true)
    }

    static func log(tool: String,
                    category: String,
                    target: String,
                    argumentsJSON: String,
                    approval: String,
                    backupDir: URL?,
                    result: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM"
        f.locale = Locale(identifier: "zh_CN")
        let url = directory.appendingPathComponent("agent-\(f.string(from: Date())).jsonl")

        // 【借鉴 Claude Computer Use 审计最小化】落盘前统一脱敏，避免工具参数/错误文本中的密钥进入 JSONL。
        let record = Record(time: ApprovalBridge.nowText(),
                            tool: tool,
                            category: category,
                            target: AuditSanitizer.redact(String(target.prefix(500))),
                            argumentsJSON: AuditSanitizer.redact(String(argumentsJSON.prefix(20_000))),
                            approval: approval,
                            backupDir: backupDir?.path,
                            result: AuditSanitizer.redact(String(result.prefix(2_000))))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(record),
              var line = String(data: data, encoding: .utf8) else { return }
        line += "\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// 单独记录审批决定。审批同意/拒绝发生在工具真正执行之前，不能只靠执行结果日志反推；
    /// 尤其是“拒绝”和 MCP 调用，此前可能没有任何审计行。
    static func logApproval(ticketID: String,
                            tool: String,
                            approved: Bool,
                            approver: String,
                            scope: String,
                            note: String,
                            argumentsJSON: String = "") {
        let decision = approved ? "approved / \(scope)" : "denied / \(scope)"
        log(tool: "approval.\(tool)",
            category: "审批",
            target: ticketID,
            argumentsJSON: argumentsJSON,
            approval: decision,
            backupDir: nil,
            result: "\(approver)：\(note.isEmpty ? (approved ? "同意" : "拒绝") : note)")
    }
}
