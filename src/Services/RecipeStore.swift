import Foundation
import AppKit

// MARK: - 自动化配方模型与执行记录

struct Recipe: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var detail: String
    var symbol: String
    var rootPath: String
    var strategy: RecipeStrategy
    var builtin: Bool
    var createdAt: Date

    init(id: UUID = UUID(),
         name: String,
         detail: String,
         symbol: String,
         rootPath: String,
         strategy: RecipeStrategy,
         builtin: Bool = false,
         createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.detail = detail
        self.symbol = symbol
        self.rootPath = rootPath
        self.strategy = strategy
        self.builtin = builtin
        self.createdAt = createdAt
    }
}

struct RecipeMoveResult: Codable, Equatable, Identifiable {
    var id: String { item.id }
    let item: RecipeMoveItem
    let ok: Bool
    let error: String?
}

struct RecipeRun: Identifiable, Codable, Equatable {
    var id: String
    let recipeID: UUID
    let recipeName: String
    let rootPath: String
    let startedAt: String
    let finishedAt: String
    let plannedCount: Int
    let movedCount: Int
    let failedCount: Int
    let backupPath: String?
    let recordPath: String
    let results: [RecipeMoveResult]
    var undoneAt: String?
    var undoMessage: String?

    var canUndo: Bool { movedCount > 0 && undoneAt == nil }
}

enum RecipeRunError: LocalizedError {
    case emptyPlan
    case backupRequired(Int64)
    case unsafeDestination(String)

    var errorDescription: String? {
        switch self {
        case .emptyPlan:
            return "没有需要移动的文件。"
        case .backupRequired(let bytes):
            return "待整理文件约 \(RecipeStore.formatBytes(bytes))，超过自动快照 2GB 上限。请先确认时间机器或外置盘备份，再选择“我已有系统备份并继续”。"
        case .unsafeDestination(let path):
            return "目标位置超出了所选文件夹：\(path)"
        }
    }
}

@MainActor
final class RecipeStore: ObservableObject {
    static let shared = RecipeStore()

    @Published var recipes: [Recipe] = []
    @Published var runs: [RecipeRun] = []
    @Published var plans: [UUID: RecipePlan] = [:]
    @Published var planningID: UUID?
    @Published var runningID: UUID?
    @Published var undoingID: String?
    @Published var statusMessage: String?
    @Published var errorMessage: String?
    /// 大目录需要用户明确确认已有时间机器/外置盘备份。
    @Published var backupConfirmationRecipeID: UUID?
    @Published var focusRecipeID: UUID?

    private let directory: URL
    private let recipesURL: URL
    private let runsURL: URL

    private init() {
        directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/灵动岛/Recipe记录", isDirectory: true)
        recipesURL = directory.appendingPathComponent("recipes.json")
        runsURL = directory.appendingPathComponent("runs.json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        load()
    }

    // MARK: 持久化

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let data = try? Data(contentsOf: recipesURL),
           let saved = try? decoder.decode([Recipe].self, from: data) {
            recipes = saved
        } else {
            recipes = Self.defaultRecipes()
            saveRecipes()
        }

        if let data = try? Data(contentsOf: runsURL),
           let saved = try? decoder.decode([RecipeRun].self, from: data) {
            runs = saved
        }
    }

    private func saveRecipes() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(recipes) {
            try? data.write(to: recipesURL, options: .atomic)
        }
    }

    private func saveRuns() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(Array(runs.prefix(30))) {
            try? data.write(to: runsURL, options: .atomic)
        }
    }

    nonisolated private static func defaultRecipes() -> [Recipe] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            Recipe(name: "整理下载",
                   detail: "按图片、视频、文档、压缩包等类型归档下载目录顶层文件。",
                   symbol: "arrow.down.circle",
                   rootPath: home + "/Downloads",
                   strategy: .category,
                   builtin: true),
            Recipe(name: "整理桌面",
                   detail: "把桌面上散落的文件按类型收进文件夹，已有文件夹保持不动。",
                   symbol: "rectangle.on.rectangle",
                   rootPath: home + "/Desktop",
                   strategy: .category,
                   builtin: true),
            Recipe(name: "下载按月份归档",
                   detail: "在类型分类下继续按文件创建月份分组，适合长期积累的下载目录。",
                   symbol: "calendar.folder",
                   rootPath: home + "/Downloads",
                   strategy: .categoryMonth,
                   builtin: true)
        ]
    }

    // MARK: 配方编辑

    func addCustomRecipe() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let recipe = Recipe(
            name: "自定义整理",
            detail: "选择一个文件夹，按类型或月份生成可预览的整理方案。",
            symbol: "folder.badge.gearshape",
            rootPath: home,
            strategy: .category,
            builtin: false
        )
        recipes.insert(recipe, at: 0)
        saveRecipes()
    }

    func update(_ recipe: Recipe) {
        guard let idx = recipes.firstIndex(where: { $0.id == recipe.id }) else { return }
        recipes[idx] = recipe
        saveRecipes()
        plans[recipe.id] = nil
        errorMessage = nil
    }

    func remove(_ recipe: Recipe) {
        recipes.removeAll { $0.id == recipe.id }
        plans[recipe.id] = nil
        saveRecipes()
    }

    func chooseFolder(for recipe: Recipe) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: recipe.rootPath)
        panel.prompt = "选择整理文件夹"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var updated = recipe
        updated.rootPath = url.path
        update(updated)
        Task { await makePlan(for: updated) }
    }

    func revealRoot(_ recipe: Recipe) {
        let url = URL(fileURLWithPath: recipe.rootPath)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(directory)
        }
    }

    func openRecordRoot() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(directory)
    }

    func reveal(_ run: RecipeRun) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: run.recordPath)])
    }

    // MARK: 规划与执行

    func makePlan(for recipe: Recipe) async {
        planningID = recipe.id
        errorMessage = nil
        let root = recipe.rootPath
        let strategy = recipe.strategy
        do {
            let plan = try await Task.detached(priority: .userInitiated) {
                try RecipePlanner.makePlan(root: root, strategy: strategy)
            }.value
            plans[recipe.id] = plan
            if plan.isEmpty {
                statusMessage = "「\(recipe.name)」当前没有需要移动的顶层文件。"
            } else {
                statusMessage = "「\(recipe.name)」已生成 \(plan.items.count) 项预览。"
            }
        } catch {
            plans[recipe.id] = nil
            errorMessage = error.localizedDescription
        }
        planningID = nil
    }

    func clearPlan(_ recipeID: UUID) {
        plans[recipeID] = nil
        backupConfirmationRecipeID = nil
    }

    /// URL/CLI 指定配方时定位并生成预览；不存在的 id 静默回落到配方列表。
    func focusRecipe(id: String?) {
        guard let id, let uuid = UUID(uuidString: id),
              let recipe = recipes.first(where: { $0.id == uuid }) else {
            focusRecipeID = nil
            return
        }
        focusRecipeID = uuid
        if plans[uuid] == nil {
            Task { await makePlan(for: recipe) }
        }
    }

    func requestRun(_ recipe: Recipe) async {
        guard let plan = plans[recipe.id] else {
            await makePlan(for: recipe)
            return
        }
        guard !plan.isEmpty else {
            errorMessage = RecipeRunError.emptyPlan.localizedDescription
            return
        }

        if plan.totalBytes > 2_000_000_000 {
            backupConfirmationRecipeID = recipe.id
            errorMessage = RecipeRunError.backupRequired(plan.totalBytes).localizedDescription
            return
        }
        await execute(recipe, plan: plan, systemBackupConfirmed: false)
    }

    func confirmLargeRunWithSystemBackup(_ recipe: Recipe) async {
        guard let plan = plans[recipe.id], !plan.isEmpty else { return }
        backupConfirmationRecipeID = nil
        await execute(recipe, plan: plan, systemBackupConfirmed: true)
    }

    private func execute(_ recipe: Recipe, plan: RecipePlan, systemBackupConfirmed: Bool) async {
        runningID = recipe.id
        errorMessage = nil
        statusMessage = nil

        let result: Result<RecipeRun, Error> = await Task.detached(priority: .userInitiated) {
            try Self.runSynchronously(recipe: recipe,
                                      plan: plan,
                                      systemBackupConfirmed: systemBackupConfirmed,
                                      rootDirectory: self.directory)
        }.result

        switch result {
        case .success(let run):
            runs.insert(run, at: 0)
            saveRuns()
            plans[recipe.id] = nil
            statusMessage = run.failedCount == 0
                ? "已整理 \(run.movedCount) 个文件，可在记录中一键撤销。"
                : "完成 \(run.movedCount) 项，\(run.failedCount) 项失败，详见执行记录。"
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
        runningID = nil
    }

    func undo(_ run: RecipeRun) async {
        undoingID = run.id
        let runID = run.id
        let result: Result<(undone: Int, failed: Int, message: String), Error> = await Task.detached {
            try Self.undoSynchronously(run: run)
        }.result

        switch result {
        case .success(let outcome):
            if let idx = runs.firstIndex(where: { $0.id == runID }) {
                runs[idx].undoneAt = Self.displayDate()
                runs[idx].undoMessage = "已撤销 \(outcome.undone) 项" + (outcome.failed > 0 ? "，\(outcome.failed) 项失败" : "")
                saveRuns()
            }
            statusMessage = outcome.message
        case .failure(let error):
            errorMessage = "撤销失败：\(error.localizedDescription)"
        }
        undoingID = nil
    }

    // MARK: - 同步文件操作（后台线程）

    nonisolated private static func runSynchronously(recipe: Recipe,
                                                     plan: RecipePlan,
                                                     systemBackupConfirmed: Bool,
                                                     rootDirectory: URL) throws -> RecipeRun {
        let started = Date()
        let stamp = stamp(started)
        let recordDir = rootDirectory
            .appendingPathComponent("runs", isDirectory: true)
            .appendingPathComponent("\(stamp)-\(recipe.id.uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: recordDir, withIntermediateDirectories: true)

        var backupURL: URL?
        let approval: String
        if systemBackupConfirmed {
            approval = "用户确认已有时间机器/外置盘备份；仅保存移动清单"
        } else {
            let urls = plan.items.map { URL(fileURLWithPath: $0.sourcePath) }
            backupURL = try AgentBackup.snapshot(
                operation: "recipe.organize",
                sources: urls,
                reason: "配方整理前自动备份"
            )
            approval = "用户预览配方后执行；已自动备份 \(plan.items.count) 项"
        }
        let backupPath = backupURL?.path

        let fm = FileManager.default
        var occupied = Set<String>()
        var results: [RecipeMoveResult] = []
        var moved = 0
        var failed = 0

        for item in plan.items {
            do {
                let source = URL(fileURLWithPath: item.sourcePath)
                let desired = URL(fileURLWithPath: item.destinationPath)
                guard PathGuard.isInside(desired.path, root: plan.rootPath) else {
                    throw RecipeRunError.unsafeDestination(desired.path)
                }
                let parent = desired.deletingLastPathComponent()
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                let destination = RecipePlanner.uniqueDestination(
                    desired,
                    source: source,
                    occupied: &occupied,
                    fileManager: fm
                )
                try fm.moveItem(at: source, to: destination)
                let actual = RecipeMoveItem(
                    sourcePath: item.sourcePath,
                    destinationPath: destination.path,
                    category: item.category,
                    month: item.month,
                    bytes: item.bytes
                )
                results.append(RecipeMoveResult(item: actual, ok: true, error: nil))
                moved += 1
            } catch {
                results.append(RecipeMoveResult(item: item, ok: false, error: error.localizedDescription))
                failed += 1
            }
        }

        let finished = Date()
        let run = RecipeRun(
            id: recordDir.lastPathComponent,
            recipeID: recipe.id,
            recipeName: recipe.name,
            rootPath: plan.rootPath,
            startedAt: displayDate(started),
            finishedAt: displayDate(finished),
            plannedCount: plan.items.count,
            movedCount: moved,
            failedCount: failed,
            backupPath: backupPath,
            recordPath: recordDir.path,
            results: results
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(run) {
            try? data.write(to: recordDir.appendingPathComponent("recipe-run.json"), options: .atomic)
        }

        let md = makeRestoreMarkdown(run)
        try? md.write(to: recordDir.appendingPathComponent("恢复说明.md"),
                      atomically: true, encoding: .utf8)

        AgentAudit.log(
            tool: "recipe.organize",
            category: "file.organize",
            target: plan.rootPath,
            argumentsJSON: argumentsJSON([
                "recipe": recipe.name,
                "planned": String(plan.items.count),
                "moved": String(moved),
                "failed": String(failed),
                "strategy": recipe.strategy.rawValue
            ]),
            approval: approval,
            backupDir: backupURL,
            result: failed == 0 ? "移动成功 \(moved) 项" : "成功 \(moved) 项，失败 \(failed) 项"
        )

        return run
    }

    nonisolated private static func undoSynchronously(run: RecipeRun) throws -> (undone: Int, failed: Int, message: String) {
        let fm = FileManager.default
        var undone = 0
        var failed = 0
        var occupied = Set<String>()

        for result in run.results.reversed() where result.ok {
            let src = URL(fileURLWithPath: result.item.destinationPath)
            let original = URL(fileURLWithPath: result.item.sourcePath)
            do {
                guard fm.fileExists(atPath: src.path) else {
                    failed += 1
                    continue
                }
                let parent = original.deletingLastPathComponent()
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)

                var destination = original
                if fm.fileExists(atPath: original.path) {
                    let base = original.deletingPathExtension().lastPathComponent
                    let ext = original.pathExtension
                    let suffix = "撤销时重名-\(stamp(Date()))"
                    let name = ext.isEmpty ? "\(base) \(suffix)" : "\(base) \(suffix).\(ext)"
                    destination = parent.appendingPathComponent(name)
                }
                destination = RecipePlanner.uniqueDestination(
                    destination,
                    source: src,
                    occupied: &occupied,
                    fileManager: fm
                )
                try fm.moveItem(at: src, to: destination)
                undone += 1
            } catch {
                failed += 1
            }
        }

        AgentAudit.log(
            tool: "recipe.undo",
            category: "file.organize",
            target: run.rootPath,
            argumentsJSON: argumentsJSON([
                "recipe": run.recipeName,
                "undone": String(undone),
                "failed": String(failed)
            ]),
            approval: "用户在配方记录中撤销",
            backupDir: run.backupPath.map { URL(fileURLWithPath: $0) },
            result: "撤销 \(undone) 项，失败 \(failed) 项"
        )

        let message = failed == 0
            ? "已撤销 \(undone) 项，文件回到原位置。"
            : "已撤销 \(undone) 项，\(failed) 项失败；失败项可能已被手动移动。"
        return (undone, failed, message)
    }

    nonisolated private static func makeRestoreMarkdown(_ run: RecipeRun) -> String {
        var lines = [
            "# \(run.recipeName) 移动记录",
            "",
            "- 时间：\(run.startedAt) → \(run.finishedAt)",
            "- 根目录：`\(run.rootPath)`",
            "- 成功：\(run.movedCount)；失败：\(run.failedCount)",
        ]
        if let backup = run.backupPath {
            lines.append("- 执行前备份：`\(backup)`")
        }
        lines += ["", "## 文件映射", ""]
        for item in run.results where item.ok {
            lines.append("- `\(item.item.sourcePath)` → `\(item.item.destinationPath)`")
        }
        lines += ["", "可在灵动岛「自动化配方 → 最近记录」中一键撤销；也可按上面的映射手动移回。"]
        return lines.joined(separator: "\n")
    }

    nonisolated static func formatBytes(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f.string(fromByteCount: bytes)
    }

    nonisolated private static func argumentsJSON(_ values: [String: String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: values),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    nonisolated static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: date)
    }

    nonisolated static func displayDate(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: date)
    }
}
