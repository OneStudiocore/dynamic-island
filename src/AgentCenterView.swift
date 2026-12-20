import SwiftUI
import AppKit

// MARK: - 数据模型

struct AgentBackupSummary: Identifiable, Sendable {
    let id: String
    let createdAt: String
    let reason: String
    let entryCount: Int
    let url: URL
}

struct AgentAuditItem: Identifiable, Sendable {
    let id = UUID()
    let time: String
    let tool: String
    let category: String
    let target: String
    let approval: String
    let backupDir: String?
    let result: String

    var shortTime: String {
        // 时间格式固定为 yyyy-MM-dd HH:mm:ss；岛上只展示时分秒，完整时间放 tooltip。
        guard let space = time.firstIndex(of: " ") else { return time }
        return String(time[time.index(after: space)...])
    }

    var isRejected: Bool {
        approval.contains("拒绝") || result.contains("用户拒绝")
    }

    var isFailed: Bool {
        result.contains("失败") || result.contains("错误") || result.contains("无效")
    }
}

struct AgentRestoreOutcome: Sendable {
    let restoredCount: Int
    let unchangedCount: Int
    let safetyPath: String?
}

// MARK: - Store

@MainActor
final class AgentCenterStore: ObservableObject {
    static let shared = AgentCenterStore()

    @Published var backups: [AgentBackupSummary] = []
    @Published var records: [AgentAuditItem] = []
    @Published var statusMessage: String?
    @Published var isLoading = false
    @Published var isRestoring = false

    private init() {}

    func refresh() {
        isLoading = true
        Task.detached {
            let backups = Self.loadBackups()
            let records = Self.loadAuditRecords()
            await MainActor.run {
                self.backups = backups
                self.records = records
                self.isLoading = false
            }
        }
    }

    func openBackupRoot() {
        AgentBackup.openRoot()
    }

    func openAuditRoot() {
        let url = AgentAudit.directory
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func revealBackup(_ path: String?) {
        guard let path else {
            openBackupRoot()
            return
        }
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: url.path) {
            reveal(url)
        } else {
            openBackupRoot()
        }
    }

    func restore(_ batch: AgentBackupSummary) {
        isRestoring = true
        statusMessage = nil
        let url = batch.url
        Task.detached {
            do {
                let result = try AgentBackup.restore(batchAt: url)
                let outcome = AgentRestoreOutcome(
                    restoredCount: result.restoredCount,
                    unchangedCount: result.unchangedCount,
                    safetyPath: result.safetyBackup?.path
                )
                await MainActor.run {
                    self.isRestoring = false
                    if outcome.restoredCount == 0 {
                        self.statusMessage = "没有需要恢复的文件；原文件和备份一致，或备份内容缺失。"
                    } else {
                        var text = "已恢复 \(outcome.restoredCount) 项，\(outcome.unchangedCount) 项原本一致。"
                        if let safetyPath = outcome.safetyPath {
                            text += "恢复前的当前版本已另存：\(safetyPath)"
                        }
                        self.statusMessage = text
                    }
                    self.refresh()
                }
            } catch {
                await MainActor.run {
                    self.isRestoring = false
                    self.statusMessage = "恢复失败：\(error.localizedDescription)"
                }
            }
        }
    }

    nonisolated private static func loadBackups() -> [AgentBackupSummary] {
        let fm = FileManager.default
        let root = AgentBackup.root
        guard let dirs = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        return dirs
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .compactMap { dir -> AgentBackupSummary? in
                let manifestURL = dir.appendingPathComponent("manifest.json")
                guard let data = try? Data(contentsOf: manifestURL),
                      let manifest = try? JSONDecoder().decode(AgentBackup.Manifest.self, from: data)
                else { return nil }
                return AgentBackupSummary(
                    id: manifest.id,
                    createdAt: manifest.createdAt,
                    reason: manifest.reason,
                    entryCount: manifest.entries.count,
                    url: dir
                )
            }
            .sorted { $0.id > $1.id }
            .prefix(30)
            .map { $0 }
    }

    nonisolated private static func loadAuditRecords() -> [AgentAuditItem] {
        let fm = FileManager.default
        let directory = AgentAudit.directory
        guard let files = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let jsonlFiles = files
            .filter { $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .prefix(3)

        var items: [AgentAuditItem] = []
        let decoder = JSONDecoder()

        for file in jsonlFiles {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n").reversed() {
                guard let data = String(line).data(using: .utf8),
                      let record = try? decoder.decode(AgentAudit.Record.self, from: data)
                else { continue }
                items.append(AgentAuditItem(
                    time: record.time,
                    tool: record.tool,
                    category: record.category,
                    target: record.target,
                    approval: record.approval,
                    backupDir: record.backupDir,
                    result: record.result
                ))
                if items.count >= 80 { return items }
            }
        }
        return items
    }
}

// MARK: - View

struct AgentCenterView: View {
    @ObservedObject private var store = AgentCenterStore.shared
    @ObservedObject private var grants = AgentGrantStore.shared
    @State private var pendingRestore: AgentBackupSummary?

    private let s: CGFloat
    private let accent: Color

    init(scale: CGFloat, accent: Color) {
        self.s = scale
        self.accent = accent
    }

    private let knownCategories: [(id: String, title: String, detail: String)] = [
        ("file.write", "写入与覆盖", "新建文件、改写内容、覆盖已有文件"),
        ("file.organize", "移动与整理", "移动、批量改名、整理文件位置"),
        ("file.delete", "删除文件", "删除前优先进入废纸篓并保留快照"),
        ("shell", "终端命令", "运行 shell；无法精确回滚命令内部改动")
    ]

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 8 * s) {
                grantSection
                backupSection
                auditSection
            }
            .padding(.trailing, 4 * s)
            .padding(.bottom, 4 * s)
        }
        .onAppear { store.refresh() }
        .confirmationDialog(
            "恢复这批备份？",
            isPresented: Binding(
                get: { pendingRestore != nil },
                set: { if !$0 { pendingRestore = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("恢复旧版本", role: .destructive) {
                if let batch = pendingRestore {
                    store.restore(batch)
                }
                pendingRestore = nil
            }
            Button("取消", role: .cancel) { pendingRestore = nil }
        } message: {
            Text("如果原位置已有不同文件，会先自动保存当前版本。移动或改名后产生的新文件不会被自动删除。")
        }
    }

    // MARK: - 授权

    private var grantSection: some View {
        sectionCard(title: "本会话授权", symbol: "checkmark.shield.fill") {
            if grants.grantedList.isEmpty {
                emptyHint("还没有长期授权。写入、整理、删除和命令执行都会逐次询问。")
            } else {
                VStack(spacing: 5 * s) {
                    ForEach(grants.grantedList, id: \.self) { category in
                        grantRow(category)
                    }
                }
            }

            HStack(spacing: 6 * s) {
                Text("新建/清空对话或重启 App 后自动撤销。")
                    .font(.system(size: 7 * s))
                    .foregroundColor(.white.opacity(0.32))
                Spacer(minLength: 0)
                if !grants.grantedList.isEmpty {
                    smallButton("全部撤销", role: .destructive) {
                        grants.revokeAll()
                    }
                }
            }
            .padding(.top, 2 * s)
        }
    }

    private func grantRow(_ category: String) -> some View {
        let info = categoryInfo(category)
        return HStack(alignment: .top, spacing: 7 * s) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 10 * s))
                .foregroundColor(Color(red: 0.42, green: 0.82, blue: 0.58))
                .padding(.top, 1 * s)

            VStack(alignment: .leading, spacing: 2 * s) {
                Text(info.title)
                    .font(.system(size: 8.5 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.88))
                Text(info.detail)
                    .font(.system(size: 7 * s))
                    .foregroundColor(.white.opacity(0.38))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4 * s)
            smallButton("撤销") {
                grants.revoke(category)
            }
        }
        .padding(7 * s)
        .background(RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
            .fill(Color.white.opacity(0.045)))
    }

    private func categoryInfo(_ id: String) -> (title: String, detail: String) {
        knownCategories.first { $0.id == id }
            .map { ($0.title, $0.detail) }
            ?? (id, "其他需要审批的工具类别")
    }

    // MARK: - 备份

    private var backupSection: some View {
        sectionCard(title: "操作前备份", symbol: "externaldrive.badge.timemachine") {
            HStack(spacing: 6 * s) {
                Text("自动快照保存在「文稿/灵动岛/Agent备份」，不替代时间机器或外置盘备份。")
                    .font(.system(size: 7 * s))
                    .foregroundColor(.white.opacity(0.34))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                smallButton("备份目录") { store.openBackupRoot() }
                smallButton("刷新") { store.refresh() }
            }

            if let message = store.statusMessage {
                Text(message)
                    .font(.system(size: 7.2 * s))
                    .foregroundColor(accent.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(7 * s)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8 * s)
                        .fill(accent.opacity(0.08)))
            }

            if store.backups.isEmpty {
                emptyHint("还没有 Agent 文件备份。发生覆盖、移动、改名或删除前会按策略自动保存。")
            } else {
                VStack(spacing: 5 * s) {
                    ForEach(store.backups.prefix(8)) { batch in
                        backupRow(batch)
                    }
                }
            }
        }
    }

    private func backupRow(_ batch: AgentBackupSummary) -> some View {
        VStack(alignment: .leading, spacing: 4 * s) {
            HStack(spacing: 6 * s) {
                Text(batch.createdAt)
                    .font(.system(size: 7.8 * s, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.82))
                Text("\(batch.entryCount) 项")
                    .font(.system(size: 6.8 * s, weight: .medium))
                    .foregroundColor(accent.opacity(0.78))
                    .padding(.horizontal, 4 * s)
                    .padding(.vertical, 1 * s)
                    .background(Capsule().fill(accent.opacity(0.10)))
                Spacer(minLength: 0)
                smallButton("访达") { store.reveal(batch.url) }
                smallButton(store.isRestoring ? "恢复中" : "恢复") {
                    pendingRestore = batch
                }
                .disabled(store.isRestoring)
            }
            Text(batch.reason)
                .font(.system(size: 7 * s))
                .foregroundColor(.white.opacity(0.38))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(7 * s)
        .background(RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
            .fill(Color.white.opacity(0.04)))
    }

    // MARK: - 审计

    private var auditSection: some View {
        sectionCard(title: "最近操作记录", symbol: "list.bullet.rectangle") {
            HStack(spacing: 6 * s) {
                Text("批准、拒绝、执行结果和备份位置都会写入本地 JSONL。")
                    .font(.system(size: 7 * s))
                    .foregroundColor(.white.opacity(0.34))
                Spacer(minLength: 0)
                smallButton("记录目录") { store.openAuditRoot() }
            }

            if store.records.isEmpty {
                emptyHint("本月还没有 Agent 变更记录。")
            } else {
                VStack(spacing: 5 * s) {
                    ForEach(store.records.prefix(30)) { item in
                        auditRow(item)
                    }
                }
            }
        }
    }

    private func auditRow(_ item: AgentAuditItem) -> some View {
        VStack(alignment: .leading, spacing: 3 * s) {
            HStack(spacing: 5 * s) {
                Text(item.shortTime)
                    .font(.system(size: 6.8 * s, design: .monospaced))
                    .foregroundColor(.white.opacity(0.34))
                Text(toolName(item.tool))
                    .font(.system(size: 7.6 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.84))
                Spacer(minLength: 0)
                approvalBadge(item)
            }

            if !item.target.isEmpty {
                Text(item.target)
                    .font(.system(size: 7 * s, design: .monospaced))
                    .foregroundColor(.white.opacity(0.52))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(item.result)
                .font(.system(size: 6.8 * s))
                .foregroundColor(item.isFailed ? Color(red: 1, green: 0.58, blue: 0.52)
                                  : .white.opacity(0.36))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            if item.backupDir != nil {
                Button {
                    store.revealBackup(item.backupDir)
                } label: {
                    HStack(spacing: 3 * s) {
                        Image(systemName: "folder")
                        Text("查看本次备份")
                    }
                    .font(.system(size: 6.8 * s, weight: .medium))
                    .foregroundColor(accent.opacity(0.78))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(7 * s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
            .fill(Color.white.opacity(0.035)))
    }

    private func approvalBadge(_ item: AgentAuditItem) -> some View {
        let color: Color = item.isRejected
            ? Color(red: 1, green: 0.55, blue: 0.50)
            : (item.approval.contains("本会话") ? accent : Color(red: 0.48, green: 0.78, blue: 1))
        return Text(item.approval.isEmpty ? "记录" : item.approval)
            .font(.system(size: 6.4 * s, weight: .semibold))
            .foregroundColor(color.opacity(0.9))
            .lineLimit(1)
            .padding(.horizontal, 4 * s)
            .padding(.vertical, 2 * s)
            .background(Capsule().fill(color.opacity(0.11)))
    }

    // MARK: - 通用组件

    private func sectionCard<Content: View>(title: String,
                                            symbol: String,
                                            @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7 * s) {
            HStack(spacing: 5 * s) {
                Image(systemName: symbol)
                    .font(.system(size: 8.5 * s, weight: .semibold))
                    .foregroundColor(accent.opacity(0.82))
                Text(title)
                    .font(.system(size: 9.5 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))
                Spacer(minLength: 0)
            }
            content()
        }
        .padding(9 * s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10 * s, style: .continuous)
            .fill(Color.white.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 10 * s, style: .continuous)
            .stroke(Color.white.opacity(0.06), lineWidth: 0.6 * s))
    }

    private func emptyHint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 7.2 * s))
            .foregroundColor(.white.opacity(0.34))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 3 * s)
    }

    private func smallButton(_ title: String,
                             role: ButtonRole? = nil,
                             action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Text(title)
                .font(.system(size: 7 * s, weight: .semibold))
                .foregroundColor(role == .destructive
                                  ? Color(red: 1, green: 0.58, blue: 0.54)
                                  : .white.opacity(0.72))
                .padding(.horizontal, 7 * s)
                .frame(height: 20 * s)
                .background(Capsule().fill(Color.white.opacity(0.075)))
                .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 0.5 * s))
        }
        .buttonStyle(.plain)
    }

    private func toolName(_ raw: String) -> String {
        raw.replacingOccurrences(of: "local.", with: "")
    }
}
