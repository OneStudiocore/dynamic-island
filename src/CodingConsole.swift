import SwiftUI

// MARK: - 数据

enum CodingSource: String, CaseIterable {
    case local, cloud, custom

    var title: String {
        switch self {
        case .local: return "本地"
        case .cloud: return "云端"
        case .custom: return "自定义"
        }
    }
}

struct CodingFolder: Identifiable, Hashable {
    var id: String { path }
    let name: String
    let path: String
}

struct CodingEntry: Identifiable, Equatable {
    enum Kind { case user, system, assistant, command, output, file, error }
    let id = UUID()
    let kind: Kind
    var text: String
    let time = Date()
}

// MARK: - 代码控制台

struct CodingConsoleView: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    private var draft: Binding<String> {
        Binding(get: { model.codingDraft }, set: { model.codingDraft = $0 })
    }

    private var projectName: String {
        let name = URL(fileURLWithPath: model.codexWorkspace).lastPathComponent
        return name.isEmpty ? "项目" : name
    }

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                header
                Rectangle().fill(Color.white.opacity(0.14)).frame(height: 0.7 * s)
                log
                inputBar
            }

            if model.codingModelMenu { modelMenu }
            if model.codingKeyEditor { keyEditor }
        }
    }

    // MARK: 顶栏

    private var header: some View {
        HStack(spacing: 7 * s) {
            Button {
                model.changeCodingProject()
            } label: {
                HStack(spacing: 5 * s) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 10 * s, weight: .semibold))
                        .foregroundColor(model.effectiveAccent)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(projectName)
                            .font(.system(size: 11 * s, weight: .semibold))
                            .foregroundColor(.white.opacity(0.92))
                            .lineLimit(1)
                        Text(model.codexWorkspace)
                            .font(.system(size: 7.2 * s))
                            .foregroundColor(.white.opacity(0.34))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 6.5 * s, weight: .bold))
                        .foregroundColor(.white.opacity(0.35))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("换一个项目文件夹")

            Spacer(minLength: 4 * s)

            if !model.codingStatus.isEmpty {
                HStack(spacing: 3 * s) {
                    Circle()
                        .fill(model.chatBusy ? model.effectiveAccent : Color.white.opacity(0.3))
                        .frame(width: 4.5 * s, height: 4.5 * s)
                    Text(model.codingStatus)
                        .font(.system(size: 8 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }

            modelChip

            if model.codingNeedsKey {
                Button {
                    model.codingKeyDraft = ""
                    withAnimation(IslandModel.quick) { model.codingKeyEditor = true }
                } label: {
                    Image(systemName: "key.slash")
                        .font(.system(size: 9 * s, weight: .semibold))
                        .foregroundColor(Color(red: 1, green: 0.66, blue: 0.28))
                        .frame(width: 20 * s, height: 20 * s)
                        .background(Circle().fill(Color(red: 1, green: 0.66, blue: 0.28).opacity(0.14)))
                }
                .buttonStyle(.plain)
                .help("填 API Key")
            }

            if model.chatBusy {
                Button { model.stopChat() } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 7.5 * s, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 20 * s, height: 20 * s)
                        .background(Circle().fill(Color(red: 1, green: 0.36, blue: 0.34).opacity(0.8)))
                }
                .buttonStyle(.plain)
                .help("停止")
            }

            Button { model.closeCodingConsole() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8 * s, weight: .bold))
                    .foregroundColor(.white.opacity(0.45))
                    .frame(width: 20 * s, height: 20 * s)
                    .background(Circle().fill(Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .help("收起控制台")
        }
        .padding(.horizontal, 8 * s)
        .frame(height: 38 * s)
    }

    private var modelChip: some View {
        Button {
            withAnimation(IslandModel.menuSpring) { model.codingModelMenu.toggle() }
        } label: {
            HStack(spacing: 3.5 * s) {
                Image(systemName: model.codingSource == .local ? "desktopcomputer" : "cloud.fill")
                    .font(.system(size: 8 * s, weight: .semibold))
                Text(model.codingModelLabel)
                    .font(.system(size: 8.5 * s, weight: .medium))
                    .lineLimit(1)
                    .frame(maxWidth: 150 * s, alignment: .leading)
                Image(systemName: model.codingModelMenu ? "chevron.up" : "chevron.down")
                    .font(.system(size: 6 * s, weight: .bold))
                    .foregroundColor(.white.opacity(0.35))
            }
            .foregroundColor(.white.opacity(0.78))
            .padding(.horizontal, 7 * s)
            .frame(height: 20 * s)
            .background(Capsule().fill(Color.white.opacity(0.075)))
            .overlay(Capsule().strokeBorder(Tokens.S.stroke, lineWidth: 0.6))
        }
        .buttonStyle(.plain)
        .help("选择编码模型")
    }

    // MARK: 日志

    private var log: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5 * s) {
                    if model.codingTurns.isEmpty { emptyState }
                    ForEach(model.codingTurns) { entry in
                        entryRow(entry).id(entry.id)
                    }
                    Color.clear.frame(height: 1).id("coding-bottom")
                }
                .padding(.horizontal, 9 * s)
                .padding(.vertical, 8 * s)
            }
            .onChange(of: model.codingTurns.count) { _, _ in
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo("coding-bottom", anchor: .bottom)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                .fill(Tokens.S.sunken)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                .strokeBorder(Tokens.S.stroke, lineWidth: 0.6)
        )
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6 * s) {
            HStack(spacing: 5 * s) {
                Image(systemName: "terminal")
                    .font(.system(size: 11 * s, weight: .semibold))
                    .foregroundColor(model.effectiveAccent)
                Text("代码控制台")
                    .font(.system(size: 10.5 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
            }
            Text("模型会在「\(projectName)」里读文件、改代码、跑构建。先在上方选模型，再在下面描述任务。")
                .font(.system(size: 8.5 * s))
                .foregroundColor(.white.opacity(0.42))
                .fixedSize(horizontal: false, vertical: true)
            Text("不绑定单一厂商：本机 Ollama、云端 OpenAI 兼容模型、自定义 API 都能用。")
                .font(.system(size: 8 * s))
                .foregroundColor(.white.opacity(0.3))
        }
        .padding(4 * s)
    }

    @ViewBuilder
    private func entryRow(_ entry: CodingEntry) -> some View {
        switch entry.kind {
        case .user:
            HStack {
                Spacer(minLength: 40 * s)
                Text(entry.text)
                    .font(.system(size: 9.5 * s, weight: .medium))
                    .foregroundColor(.white.opacity(0.92))
                    .padding(.horizontal, 8 * s)
                    .padding(.vertical, 5 * s)
                    .background(
                        RoundedRectangle(cornerRadius: 9 * s, style: .continuous)
                            .fill(model.effectiveAccent.opacity(0.28))
                    )
            }
        case .assistant:
            Text(entry.text)
                .font(.system(size: 9.5 * s))
                .foregroundColor(.white.opacity(0.84))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .system:
            Text(entry.text)
                .font(.system(size: 7.8 * s, weight: .medium))
                .foregroundColor(.white.opacity(0.3))
                .textSelection(.enabled)
        case .command:
            Text(entry.text)
                .font(.system(size: 9 * s, design: .monospaced))
                .foregroundColor(Color(red: 0.55, green: 0.9, blue: 0.66))
                .textSelection(.enabled)
                .padding(.horizontal, 7 * s)
                .padding(.vertical, 4 * s)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6 * s, style: .continuous)
                        .fill(Color(red: 0.18, green: 0.75, blue: 0.45).opacity(0.07))
                )
        case .output:
            Text(String(entry.text.prefix(6000)))
                .font(.system(size: 8.2 * s, design: .monospaced))
                .foregroundColor(.white.opacity(0.5))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 3 * s)
        case .file:
            HStack(spacing: 4 * s) {
                Image(systemName: "doc.badge.gearshape")
                    .font(.system(size: 8 * s, weight: .semibold))
                Text(entry.text)
                    .font(.system(size: 8.5 * s, weight: .medium))
                    .textSelection(.enabled)
            }
            .foregroundColor(Color(red: 0.45, green: 0.82, blue: 1.0))
            .padding(.horizontal, 7 * s)
            .padding(.vertical, 3 * s)
            .background(
                Capsule().fill(Color(red: 0.35, green: 0.7, blue: 1.0).opacity(0.10))
            )
        case .error:
            Text(entry.text)
                .font(.system(size: 8.8 * s, weight: .medium))
                .foregroundColor(Color(red: 1.0, green: 0.52, blue: 0.5))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: 输入

    private var inputBar: some View {
        HStack(spacing: 6 * s) {
            Text("›")
                .font(.system(size: 14 * s, weight: .semibold, design: .monospaced))
                .foregroundColor(model.effectiveAccent.opacity(0.8))
                .padding(.leading, 4 * s)

            TextField("", text: draft)
                .textFieldStyle(.plain)
                .font(.system(size: 10 * s, design: .monospaced))
                .foregroundColor(.white.opacity(0.9))
                .padding(.vertical, 6 * s)
                .overlay(alignment: .leading) {
                    if model.codingDraft.isEmpty {
                        Text(emptyInputHint)
                            .font(.system(size: 9 * s))
                            .foregroundColor(.white.opacity(0.26))
                            .allowsHitTesting(false)
                    }
                }
                .onSubmit { model.sendCodingConsolePrompt() }
                .help("描述要改什么；模型会在当前项目里执行")

            Button {
                model.sendCodingConsolePrompt()
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 9.5 * s, weight: .bold))
                    .foregroundColor(.white.opacity(canSend ? 1 : 0.3))
                    .frame(width: 22 * s, height: 22 * s)
                    .background(Circle().fill(canSend ? model.effectiveAccent : Color.white.opacity(0.07)))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .help("发送")
        }
        .padding(.horizontal, 5 * s)
        .frame(height: 34 * s)
        .background(Capsule().fill(Tokens.S.sunken))
        .overlay(Capsule().strokeBorder(
            model.chatBusy ? model.effectiveAccent.opacity(0.4) : Tokens.S.stroke,
            lineWidth: 0.6
        ))
        .padding(.top, 6 * s)
    }

    private var emptyInputHint: String {
        if model.codingNeedsKey { return "先填 API Key…" }
        if model.codingConfig == nil { return "先选一个模型…" }
        return "例如：读一下这个项目，把首页标题改成…"
    }

    private var canSend: Bool {
        !model.codingDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.chatBusy
    }

    /// 菜单按内容收高，模型多时才滚到 310；不要空撑一块。
    private var modelMenuHeight: CGFloat {
        let clouds = model.cloudProviders.filter(\.enabled).count
        let rows = model.llamaModels.count + clouds + 1
        return min(max(126 * s, CGFloat(rows) * 28 * s + 82 * s), 310 * s)
    }

    // MARK: 模型下拉

    private var modelMenu: some View {
        ZStack(alignment: .topTrailing) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(IslandModel.menuSpring) { model.codingModelMenu = false }
                }

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                menuTitle("本地 Ollama", trailing: {
                    Button { model.refreshLlamaModels() } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 8 * s, weight: .semibold))
                            .foregroundColor(.white.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                    .help("刷新本地模型")
                })

                if model.llamaModels.isEmpty {
                    Text("还没拉到本地模型")
                        .font(.system(size: 8.5 * s))
                        .foregroundColor(.white.opacity(0.3))
                        .padding(.horizontal, 8 * s)
                        .frame(height: 24 * s)
                } else {
                    ForEach(model.llamaModels, id: \.self) { name in
                        menuRow(title: name,
                                detail: "本机",
                                selected: model.codingSource == .local && model.codingLocalModel == name,
                                icon: "desktopcomputer") {
                            model.selectCodingLocal(name)
                        }
                    }
                }

                divider

                menuTitle("云端 API", trailing: {
                    Button { model.openSettings() } label: {
                        Text("管理")
                            .font(.system(size: 8 * s, weight: .medium))
                            .foregroundColor(.white.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                })

                if model.cloudProviders.isEmpty {
                    Text("还没配置云端服务商")
                        .font(.system(size: 8.5 * s))
                        .foregroundColor(.white.opacity(0.3))
                        .padding(.horizontal, 8 * s)
                        .frame(height: 24 * s)
                } else {
                    ForEach(model.cloudProviders.filter(\.enabled)) { p in
                        menuRow(title: p.name,
                                detail: p.model.isEmpty ? "没选模型" : p.model,
                                selected: model.codingSource == .cloud && model.codingCloudID == p.id,
                                icon: p.apiKey.isEmpty ? "key.slash" : "cloud.fill") {
                            model.selectCodingCloud(p)
                        }
                    }
                }

                divider

                menuRow(title: "自定义 API…",
                        detail: "Base URL + Key + 模型",
                        selected: model.codingSource == .custom,
                        icon: "slider.horizontal.3") {
                    model.selectCodingCustom()
                }
                }
                .padding(4 * s)
            }
            .frame(width: 300 * s, height: modelMenuHeight, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: Tokens.R.sheet * s, style: .continuous)
                    .fill(Tokens.S.floating)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Tokens.R.sheet * s, style: .continuous)
                    .strokeBorder(Tokens.S.stroke, lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.45), radius: 16 * s, y: 8 * s)
            .padding(.top, 42 * s)
            .padding(.trailing, 8 * s)
        }
        .zIndex(4)
    }

    private var divider: some View {
        Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.6).padding(.vertical, 3 * s)
    }

    private func menuTitle<T: View>(_ text: String, @ViewBuilder trailing: () -> T) -> some View {
        HStack {
            Text(text.uppercased())
                .font(.system(size: 7.2 * s, weight: .semibold))
                .foregroundColor(.white.opacity(0.28))
            Spacer()
            trailing()
        }
        .padding(.horizontal, 8 * s)
        .frame(height: 20 * s)
    }

    private func menuRow(title: String, detail: String, selected: Bool,
                         icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6 * s) {
                Image(systemName: icon)
                    .font(.system(size: 8.5 * s, weight: .semibold))
                    .frame(width: 12 * s)
                    .foregroundColor(selected ? model.effectiveAccent : .white.opacity(0.45))
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(.system(size: 9 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.82))
                        .lineLimit(1)
                    Text(detail)
                        .font(.system(size: 7.2 * s))
                        .foregroundColor(.white.opacity(0.3))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 7.5 * s, weight: .bold))
                        .foregroundColor(model.effectiveAccent)
                }
            }
            .padding(.horizontal, 8 * s)
            .frame(height: 28 * s)
            .background(
                RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
                    .fill(selected ? Color.white.opacity(0.08) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Key / 自定义 API

    private var keyEditor: some View {
        ZStack {
            Color.black.opacity(0.38)
                .contentShape(Rectangle())
                .onTapGesture { dismissKeyEditor() }

            VStack(alignment: .leading, spacing: 8 * s) {
                HStack {
                    Text(model.codingSource == .custom ? "自定义 API" : "API Key")
                        .font(.system(size: 11 * s, weight: .semibold))
                        .foregroundColor(.white.opacity(0.9))
                    Spacer()
                    Button { dismissKeyEditor() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 7.5 * s, weight: .bold))
                            .foregroundColor(.white.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                }

                if model.codingSource == .custom {
                    field("接口地址", text: $model.codingCustomBase, placeholder: "https://api.example.com/v1")
                    field("模型名", text: $model.codingCustomModel, placeholder: "model-id")
                } else {
                    Text(model.codingConfig?.providerName ?? "云端服务商")
                        .font(.system(size: 8.5 * s))
                        .foregroundColor(.white.opacity(0.4))
                }

                SecureField("API Key", text: $model.codingKeyDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 9 * s, design: .monospaced))
                    .foregroundColor(.white.opacity(0.86))
                    .padding(.horizontal, 8 * s)
                    .frame(height: 26 * s)
                    .background(Capsule().fill(Tokens.S.sunken))
                    .overlay(Capsule().strokeBorder(Tokens.S.stroke, lineWidth: 0.6))

                HStack {
                    Text("Key 只存在本机 UserDefaults。")
                        .font(.system(size: 7.2 * s))
                        .foregroundColor(.white.opacity(0.28))
                    Spacer()
                    Button {
                        model.saveCodingCustomEndpoint()
                        model.saveCodingKey()
                    } label: {
                        Text("保存")
                            .font(.system(size: 8.5 * s, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12 * s)
                            .frame(height: 24 * s)
                            .background(Capsule().fill(model.effectiveAccent.opacity(0.8)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(11 * s)
            .frame(width: 330 * s)
            .background(
                RoundedRectangle(cornerRadius: Tokens.R.sheet * s, style: .continuous)
                    .fill(Tokens.S.floating)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Tokens.R.sheet * s, style: .continuous)
                    .strokeBorder(Tokens.S.stroke, lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.5), radius: 18 * s, y: 10 * s)
        }
        .zIndex(5)
    }

    private func field(_ title: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 3 * s) {
            Text(title)
                .font(.system(size: 7.2 * s, weight: .medium))
                .foregroundColor(.white.opacity(0.32))
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 8.5 * s, design: .monospaced))
                .foregroundColor(.white.opacity(0.86))
                .padding(.horizontal, 8 * s)
                .frame(height: 24 * s)
                .background(Capsule().fill(Tokens.S.sunken))
                .overlay(Capsule().strokeBorder(Tokens.S.stroke, lineWidth: 0.6))
        }
    }

    private func dismissKeyEditor() {
        withAnimation(IslandModel.quick) { model.codingKeyEditor = false }
    }
}

// MARK: - 岛内选文件夹

struct CodingSetupView: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    private var roots: [(String, String)] {
        var out: [(String, String)] = [("家目录", NSHomeDirectory())]
        let fm = FileManager.default
        if let d = fm.urls(for: .desktopDirectory, in: .userDomainMask).first {
            out.append(("桌面", d.path))
        }
        if let d = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            out.append(("文稿", d.path))
        }
        if let d = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            out.append(("下载", d.path))
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7 * s) {
            HStack(spacing: 6 * s) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 11 * s, weight: .semibold))
                    .foregroundColor(model.effectiveAccent)
                Text("编码控制台")
                    .font(.system(size: 11.5 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))
                Spacer()
                Button { model.codingSetup = false } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8 * s, weight: .bold))
                        .foregroundColor(.white.opacity(0.4))
                }
                .buttonStyle(.plain)
            }

            Text("选一个项目文件夹。选完岛体会立刻展开成代码控制台。")
                .font(.system(size: 8.3 * s))
                .foregroundColor(.white.opacity(0.38))

            HStack(spacing: 4 * s) {
                Button { model.codingBrowseUp() } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 8 * s, weight: .bold))
                        .foregroundColor(.white.opacity(0.45))
                        .frame(width: 22 * s, height: 24 * s)
                        .background(Capsule().fill(Color.white.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .help("上一级")

                TextField("", text: $model.codingSetupPath)
                    .textFieldStyle(.plain)
                    .font(.system(size: 9 * s, design: .monospaced))
                    .foregroundColor(.white.opacity(0.82))
                    .padding(.horizontal, 8 * s)
                    .frame(height: 24 * s)
                    .background(Capsule().fill(Tokens.S.sunken))
                    .overlay(Capsule().strokeBorder(Tokens.S.stroke, lineWidth: 0.6))
                    .onSubmit { model.setCodingBrowse(model.codingSetupPath) }

                Button { model.chooseCodexWorkspace() } label: {
                    Text("系统…")
                        .font(.system(size: 8 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.55))
                        .padding(.horizontal, 8 * s)
                        .frame(height: 24 * s)
                        .background(Capsule().fill(Color.white.opacity(0.06)))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 4 * s) {
                ForEach(Array(roots.enumerated()), id: \.offset) { pair in
                    Button { model.setCodingBrowse(pair.element.1) } label: {
                        Text(pair.element.0)
                            .font(.system(size: 7.8 * s, weight: .medium))
                            .foregroundColor(.white.opacity(0.48))
                            .padding(.horizontal, 7 * s)
                            .frame(height: 19 * s)
                            .background(Capsule().fill(Color.white.opacity(0.05)))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }

            ScrollView {
                LazyVStack(spacing: 1 * s) {
                    if model.codingSetupFolders.isEmpty {
                        Text("这个文件夹下面没有子文件夹")
                            .font(.system(size: 8.2 * s))
                            .foregroundColor(.white.opacity(0.28))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 10 * s)
                    }
                    ForEach(model.codingSetupFolders) { folder in
                        HStack(spacing: 6 * s) {
                            Button { model.codingBrowseInto(folder) } label: {
                                HStack(spacing: 6 * s) {
                                    Image(systemName: "folder.fill")
                                        .font(.system(size: 8.5 * s))
                                        .foregroundColor(model.effectiveAccent.opacity(0.75))
                                    Text(folder.name)
                                        .font(.system(size: 9 * s))
                                        .foregroundColor(.white.opacity(0.78))
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button { model.enterCodingConsole(path: folder.path) } label: {
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 7.5 * s, weight: .bold))
                                    .foregroundColor(.white.opacity(0.34))
                                    .frame(width: 20 * s, height: 19 * s)
                                    .background(Circle().fill(Color.white.opacity(0.05)))
                            }
                            .buttonStyle(.plain)
                            .help("直接打开这个文件夹")
                        }
                        .padding(.horizontal, 6 * s)
                        .frame(height: 23 * s)
                        .background(
                            RoundedRectangle(cornerRadius: 7 * s, style: .continuous)
                                .fill(Color.white.opacity(0.02))
                        )
                    }
                }
            }
            .frame(maxHeight: .infinity)

            if let error = model.codingSetupError {
                Text(error)
                    .font(.system(size: 8 * s, weight: .medium))
                    .foregroundColor(Color(red: 1, green: 0.5, blue: 0.48))
                    .lineLimit(1)
            }

            Spacer(minLength: 2 * s)

            HStack(spacing: 6 * s) {
                Text(model.codingSetupPath)
                    .font(.system(size: 7.4 * s))
                    .foregroundColor(.white.opacity(0.3))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4 * s)
                Button { model.enterCodingConsole() } label: {
                    HStack(spacing: 4 * s) {
                        Text("打开这个文件夹")
                        Image(systemName: "arrow.right")
                            .font(.system(size: 7.5 * s, weight: .bold))
                    }
                    .font(.system(size: 8.8 * s, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 11 * s)
                    .frame(height: 25 * s)
                    .background(Capsule().fill(model.effectiveAccent.opacity(0.82)))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(11 * s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: Tokens.R.sheet * s, style: .continuous)
                .fill(Tokens.S.floating)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.R.sheet * s, style: .continuous)
                .strokeBorder(Tokens.S.stroke, lineWidth: 0.9)
        )
        .shadow(color: .black.opacity(0.5), radius: 20 * s, y: 10 * s)
        .background(Tokens.S.floating)
    }
}
