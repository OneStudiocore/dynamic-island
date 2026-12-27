import SwiftUI
import AppKit

// MARK: - v1.7 自动化配方中心

struct RecipeCenterView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject private var store = RecipeStore.shared

    private let s: CGFloat
    private let accent: Color

    init(model: IslandModel, scale: CGFloat, accent: Color = .white) {
        self.model = model
        self.s = scale
        // 配方中心统一为灰白配色，避免和操作级警告/危险色抢视觉。
        self.accent = .white
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 8 * s) {
                quickActions
                recipeList
                runHistory
            }
            .padding(.trailing, 4 * s)
            .padding(.bottom, 4 * s)
        }
        .onAppear {
            // 首次进入时给存在且尚未预览的默认配方生成一次计划，让页面不是空表单。
            for recipe in store.recipes.prefix(2) where store.plans[recipe.id] == nil {
                Task { await store.makePlan(for: recipe) }
            }
        }
    }

    // MARK: - 快捷动作

    private var quickActions: some View {
        sectionCard(title: "快捷动作", symbol: "bolt.fill") {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6 * s),
                                GridItem(.flexible(), spacing: 6 * s)],
                      spacing: 6 * s) {
                actionButton("压缩文件", symbol: "archivebox") {
                    model.pickFilesForQuickOp(.compress)
                }
                actionButton("转换格式", symbol: "arrow.triangle.2.circlepath") {
                    model.pickFilesForQuickOp(.convert)
                }
                actionButton("总结剪贴板", symbol: "doc.text.magnifyingglass") {
                    model.prepareClipboardAction(.summarize)
                }
                actionButton("翻译剪贴板", symbol: "character.bubble") {
                    model.prepareClipboardAction(.translate)
                }
            }
            Text("文件会先进入工作台左列，再由你拖入操作槽；剪贴板动作只生成草稿，不会自动发送。")
                .font(.system(size: 7 * s))
                .foregroundColor(.white.opacity(0.32))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func actionButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5 * s) {
                Image(systemName: symbol)
                    .font(.system(size: 9 * s, weight: .semibold))
                    .foregroundColor(accent.opacity(0.86))
                    .frame(width: 14 * s)
                Text(title)
                    .font(.system(size: 7.8 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.84))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8 * s)
            .frame(height: 28 * s)
        }
        .buttonStyle(IslandCapsuleButtonStyle())
    }

    // MARK: - 配方

    private var recipeList: some View {
        sectionCard(title: "文件夹配方", symbol: "wand.and.stars") {
            HStack(spacing: 6 * s) {
                Text("先预览移动结果，执行前自动备份；同盘移动也保留可撤销清单。")
                    .font(.system(size: 7 * s))
                    .foregroundColor(.white.opacity(0.34))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                smallButton("新建") { store.addCustomRecipe() }
                smallButton("记录目录") { store.openRecordRoot() }
            }

            if let error = store.errorMessage {
                messageBar(error, danger: true)
            } else if let status = store.statusMessage {
                messageBar(status, danger: false)
            }

            VStack(spacing: 6 * s) {
                ForEach(store.recipes) { recipe in
                    recipeCard(recipe)
                }
            }
        }
    }

    private func recipeCard(_ recipe: Recipe) -> some View {
        let plan = store.plans[recipe.id]
        let isPlanning = store.planningID == recipe.id
        let isRunning = store.runningID == recipe.id
        let needsBackupConfirm = store.backupConfirmationRecipeID == recipe.id

        return VStack(alignment: .leading, spacing: 7 * s) {
            HStack(alignment: .top, spacing: 7 * s) {
                Image(systemName: recipe.symbol)
                    .font(.system(size: 11 * s, weight: .semibold))
                    .foregroundColor(accent.opacity(0.82))
                    .frame(width: 16 * s, height: 16 * s)

                VStack(alignment: .leading, spacing: 2 * s) {
                    Text(recipe.name)
                        .font(.system(size: 8.8 * s, weight: .semibold))
                        .foregroundColor(.white.opacity(0.9))
                    Text(recipe.detail)
                        .font(.system(size: 7 * s))
                        .foregroundColor(.white.opacity(0.36))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(recipe.rootPath)
                        .font(.system(size: 6.6 * s, design: .monospaced))
                        .foregroundColor(.white.opacity(0.42))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 0)

                if !recipe.builtin {
                    Button {
                        store.remove(recipe)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 7.5 * s))
                            .foregroundColor(Color(red: 1, green: 0.58, blue: 0.54).opacity(0.75))
                            .frame(width: 20 * s, height: 20 * s)
                    }
                    .buttonStyle(.plain)
                    .help("删除配方（不会删除文件夹）")
                }
            }

            HStack(spacing: 5 * s) {
                Picker("", selection: strategyBinding(recipe)) {
                    ForEach(RecipeStrategy.allCases, id: \.self) { strategy in
                        Text(strategy.title).tag(strategy)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 92 * s)
                .controlSize(.small)

                Spacer(minLength: 0)
                smallButton("选择文件夹") { store.chooseFolder(for: recipe) }
                smallButton("访达") { store.revealRoot(recipe) }
                if isPlanning {
                    smallButton("扫描中…") {}
                        .disabled(true)
                } else {
                    smallButton(plan == nil ? "生成预览" : "重新预览") {
                        Task { await store.makePlan(for: recipe) }
                    }
                }
            }

            if let plan {
                planPreview(recipe: recipe,
                            plan: plan,
                            isRunning: isRunning,
                            needsBackupConfirm: needsBackupConfirm)
            }
        }
        .padding(8 * s)
        .background(RoundedRectangle(cornerRadius: 9 * s, style: .continuous)
            .fill(Color.white.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 9 * s, style: .continuous)
            .stroke(Tokens.S.stroke, lineWidth: 0.7 * s))
    }

    private func planPreview(recipe: Recipe,
                             plan: RecipePlan,
                             isRunning: Bool,
                             needsBackupConfirm: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5 * s) {
            HStack(spacing: 5 * s) {
                Text("\(plan.items.count) 个文件")
                    .font(.system(size: 7.4 * s, weight: .semibold))
                    .foregroundColor(accent.opacity(0.86))
                Text(RecipeStore.formatBytes(plan.totalBytes))
                    .font(.system(size: 6.8 * s, design: .monospaced))
                    .foregroundColor(.white.opacity(0.38))
                if plan.skippedDirectories > 0 {
                    Text("跳过 \(plan.skippedDirectories) 个文件夹")
                        .font(.system(size: 6.8 * s))
                        .foregroundColor(.white.opacity(0.3))
                }
                Spacer(minLength: 0)
            }

            ForEach(plan.items.prefix(5)) { item in
                HStack(spacing: 5 * s) {
                    Text((item.sourcePath as NSString).lastPathComponent)
                        .lineLimit(1)
                        .foregroundColor(.white.opacity(0.68))
                    Image(systemName: "arrow.right")
                        .font(.system(size: 6 * s))
                        .foregroundColor(.white.opacity(0.28))
                    Text("\(item.category)/\((item.destinationPath as NSString).lastPathComponent)")
                        .lineLimit(1)
                        .foregroundColor(accent.opacity(0.68))
                    Spacer(minLength: 0)
                }
                .font(.system(size: 6.8 * s, design: .monospaced))
            }

            if plan.items.count > 5 {
                Text("还有 \(plan.items.count - 5) 项，执行记录中会保存完整映射。")
                    .font(.system(size: 6.8 * s))
                    .foregroundColor(.white.opacity(0.3))
            }

            ForEach(plan.warnings, id: \.self) { warning in
                Text(warning)
                    .font(.system(size: 6.8 * s))
                    .foregroundColor(Color(red: 1, green: 0.78, blue: 0.42).opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if needsBackupConfirm {
                Text("超过自动快照上限。请确认时间机器或外置盘已有近期备份；也可以先取消，手动备份后再执行。")
                    .font(.system(size: 7 * s))
                    .foregroundColor(Color(red: 1, green: 0.72, blue: 0.46))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6 * s) {
                    smallButton("取消") { store.clearPlan(recipe.id) }
                    smallButton(isRunning ? "执行中…" : "我已有系统备份并继续",
                                role: .destructive) {
                        Task { await store.confirmLargeRunWithSystemBackup(recipe) }
                    }
                    .disabled(isRunning)
                }
            } else {
                HStack(spacing: 6 * s) {
                    Spacer(minLength: 0)
                    smallButton("收起预览") { store.clearPlan(recipe.id) }
                    smallButton(isRunning ? "整理中…" : "确认并整理", role: .destructive) {
                        Task { await store.requestRun(recipe) }
                    }
                    .disabled(isRunning || plan.isEmpty)
                }
            }
        }
        .padding(7 * s)
        .background(RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
            .fill(Color.black.opacity(0.18)))
    }

    // MARK: - 历史

    private var runHistory: some View {
        sectionCard(title: "最近执行与撤销", symbol: "clock.arrow.circlepath") {
            if store.runs.isEmpty {
                Text("还没有执行过配方。每次移动都会保存文件映射、审计记录和备份位置。")
                    .font(.system(size: 7.2 * s))
                    .foregroundColor(.white.opacity(0.34))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 5 * s) {
                    ForEach(store.runs.prefix(6)) { run in
                        runRow(run)
                    }
                }
            }
        }
    }

    private func runRow(_ run: RecipeRun) -> some View {
        VStack(alignment: .leading, spacing: 4 * s) {
            HStack(spacing: 6 * s) {
                Text(run.recipeName)
                    .font(.system(size: 7.8 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.84))
                Text("\(run.movedCount)/\(run.plannedCount)")
                    .font(.system(size: 6.8 * s, design: .monospaced))
                    .foregroundColor(run.failedCount == 0
                                      ? Color(red: 0.48, green: 0.82, blue: 0.60)
                                      : Color(red: 1, green: 0.66, blue: 0.42))
                Spacer(minLength: 0)
                smallButton("记录") { store.reveal(run) }
                if run.canUndo {
                    smallButton(store.undoingID == run.id ? "撤销中…" : "撤销") {
                        Task { await store.undo(run) }
                    }
                    .disabled(store.undoingID == run.id)
                }
            }
            Text(run.finishedAt)
                .font(.system(size: 6.6 * s, design: .monospaced))
                .foregroundColor(.white.opacity(0.32))
            if let undoMessage = run.undoMessage {
                Text(undoMessage)
                    .font(.system(size: 6.8 * s))
                    .foregroundColor(accent.opacity(0.72))
            } else if run.failedCount > 0 {
                Text("\(run.failedCount) 项失败，可打开记录查看原因。")
                    .font(.system(size: 6.8 * s))
                    .foregroundColor(Color(red: 1, green: 0.62, blue: 0.56))
            }
        }
        .padding(7 * s)
        .background(RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
            .fill(Tokens.S.card))
    }

    // MARK: - 组件

    private func strategyBinding(_ recipe: Recipe) -> Binding<RecipeStrategy> {
        Binding(
            get: { recipe.strategy },
            set: { newValue in
                var updated = recipe
                updated.strategy = newValue
                store.update(updated)
                Task { await store.makePlan(for: updated) }
            }
        )
    }

    private func messageBar(_ text: String, danger: Bool) -> some View {
        let color = danger
            ? Color(red: 1, green: 0.62, blue: 0.56)
            : accent
        return Text(text)
            .font(.system(size: 7.1 * s))
            .foregroundColor(color.opacity(0.9))
            .fixedSize(horizontal: false, vertical: true)
            .padding(7 * s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
                .fill(color.opacity(0.08)))
    }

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
            .fill(Tokens.S.card))
        .overlay(RoundedRectangle(cornerRadius: 10 * s, style: .continuous)
            .stroke(Tokens.S.stroke, lineWidth: 0.7 * s))
    }

    private func smallButton(_ title: String,
                             role: ButtonRole? = nil,
                             action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Text(title)
                .font(.system(size: 7.4 * s, weight: .semibold))
                .padding(.horizontal, 8 * s)
                .frame(height: 21 * s)
        }
        .buttonStyle(IslandCapsuleButtonStyle(destructive: role == .destructive))
    }
}
