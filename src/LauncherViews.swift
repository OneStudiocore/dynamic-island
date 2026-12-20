import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 应用启动台

struct LauncherPanel: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 9)

    var body: some View {
        VStack(spacing: 8 * s) {
            HStack(spacing: 6 * s) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10 * s))
                    .foregroundColor(.white.opacity(0.4))
                TextField(L("搜索应用"), text: Binding(
                    get: { model.launcherQuery },
                    set: { model.launcherQuery = $0 }
                ))
                .textFieldStyle(.plain)
                .font(.system(size: 12 * s))
                .foregroundColor(.white)

                if !model.launcherQuery.isEmpty {
                    Button { model.launcherQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 9.5 * s))
                            .foregroundColor(.white.opacity(0.35))
                    }
                    .buttonStyle(.plain)
                }

                Text("\(model.filteredApps.count) 个")
                    .font(.system(size: 8.5 * s, weight: .medium))
                    .foregroundColor(.white.opacity(0.3))
            }
            .padding(.horizontal, 10 * s)
            .padding(.vertical, 7 * s)
            .background(
                RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                    .fill(Tokens.S.chip)
            )

            GeometryReader { area in
                // 视图纵向高度吸附到整数行，避免底部露出半截图标
                let rowGap = 13 * s
                let rowBody = 40 * s + 4 * s + 13 * s
                let rowCount = max(1, Int(floor((area.size.height + rowGap) / (rowBody + rowGap))))
                let snapped = CGFloat(rowCount) * rowBody + CGFloat(rowCount - 1) * rowGap

                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(columns: columns, spacing: 13 * s) {
                    ForEach(model.filteredApps) { app in
                        Button { model.launch(app) } label: {
                            VStack(spacing: 4 * s) {
                                Group {
                                    if let icon = model.appIcon(app) {
                                        Image(nsImage: icon)
                                            .resizable()
                                            .aspectRatio(contentMode: .fit)
                                    } else {
                                        RoundedRectangle(cornerRadius: 8 * s)
                                            .fill(Color.white.opacity(0.1))
                                            .overlay(
                                                Image(systemName: "app.dashed")
                                                    .font(.system(size: 12 * s))
                                                    .foregroundColor(.white.opacity(0.4))
                                            )
                                    }
                                }
                                .frame(width: 40 * s, height: 40 * s)

                                Text(app.name)
                                    .font(.system(size: 9.5 * s))
                                    .foregroundColor(.white.opacity(0.62))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(IslandPressStyle(scale: 0.92))
                        .help(app.name)
                    }
                }
                    .padding(.horizontal, 2 * s)
                    .padding(.bottom, 14 * s)
                }
                .frame(width: area.size.width, height: min(snapped, area.size.height))
                .clipped()
            }

            if model.filteredApps.isEmpty {
                Text(L("没有匹配的应用"))
                    .font(.system(size: 9 * s))
                    .foregroundColor(.white.opacity(0.3))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

// MARK: - 文件暂存

struct FilesPanel: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    /// 源槽自己处理拖放：外部文件走 NSItemProvider，内部列表拖拽优先用 dragSourceID。
    private struct SourceDropDelegate: DropDelegate {
        let model: IslandModel

        func validateDrop(info: DropInfo) -> Bool {
            model.activeOp != nil
        }

        func dropEntered(info: DropInfo) {
            model.opSourceTargeted = true
        }

        func dropExited(info: DropInfo) {
            model.opSourceTargeted = false
        }

        func performDrop(info: DropInfo) -> Bool {
            model.opSourceTargeted = false

            if let url = model.dragSourceURL() {
                model.acceptOpSource(url: url)
                return true
            }

            guard let provider = info.itemProviders(for: [.fileURL]).first else {
                return false
            }

            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var url: URL?
                if let fileURL = item as? URL {
                    url = fileURL
                } else if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let path = item as? String {
                    url = URL(fileURLWithPath: path)
                }

                guard let url, url.isFileURL else { return }
                Task { @MainActor in
                    model.acceptOpSource(url: url)
                }
            }
            return true
        }
    }

    var body: some View {
        VStack(spacing: 8 * s) {
            headerRow
            if model.partsWorkbenchOpen {
                workbenchGrid
                    .transition(.opacity)
            } else {
                normalContent
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(IslandModel.quick, value: model.partsWorkbenchOpen)
        .animation(IslandModel.quick, value: model.activeOp)
        // 工作台态的纯黑由岛体背景层（IslandRootView.bodyFill）整岛铺，
        // 这里不再叠一层内嵌圆角黑块，避免底部出现第二条硬边。
    }

    // MARK: 普通态：拖放区 + 文件列表 + 底栏
    private var normalContent: some View {
        VStack(spacing: 8 * s) {
            HStack(spacing: 6 * s) {
                dropZone
                airDropZone
            }

            if model.stashedFiles.isEmpty {
                Spacer(minLength: 0)
                VStack(spacing: 6 * s) {
                    Image(systemName: "tray")
                        .font(.system(size: 22 * s, weight: .light))
                        .foregroundColor(.white.opacity(0.18))
                    Text(L("暂存的文件会显示在这里"))
                        .font(.system(size: 11 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.46))
                    Text(L("拖入上方区域，或点选文件"))
                        .font(.system(size: 9 * s))
                        .foregroundColor(.white.opacity(0.26))
                }
                .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 4 * s) {
                        ForEach(model.stashedFiles) { file in
                            fileRow(file)
                        }
                    }
                }
            }

            HStack(spacing: 6 * s) {
                Button { model.revealStashFolder() } label: {
                    Text(L("打开暂存目录"))
                        .font(.system(size: 8.5 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.85))
                        .padding(.horizontal, 8 * s)
                        .padding(.vertical, 4 * s)
                        .background(Capsule().fill(Color.white.opacity(0.06)))
                }
                .buttonStyle(.plain)

                Spacer()

                if !model.stashedFiles.isEmpty {
                    Button { model.clearStashed() } label: {
                        Text(L("清空"))
                            .font(.system(size: 8.5 * s, weight: .medium))
                            .foregroundColor(.white.opacity(0.8))
                            .padding(.horizontal, 8 * s)
                            .padding(.vertical, 4 * s)
                            .background(Capsule().fill(Color.white.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: 工作台态：两列长方形格（左右等宽，列内可滚动）
    private var workbenchGrid: some View {
        VStack(spacing: 8 * s) {
            // 上排拉伸吃掉剩余高度：文件列表跟着变高、多显几行，不留中间黑空缺
            HStack(alignment: .top, spacing: 8 * s) {
                gridCell(title: L("文件")) { workbenchFileList }
                gridCell(title: L("操作")) { workbenchActionOrOpPane }
            }
            .frame(maxHeight: .infinity)
            // 进操作页后只留「左列表 + 右操作」一行，添加/隔空投送格收起
            if model.activeOp == nil {
                HStack(alignment: .top, spacing: 8 * s) {
                    gridCell(title: L("添加文件")) { dropZone }
                    gridCell(title: L("隔空投送")) { airDropZone }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func gridCell<Content: View>(title: String,
                                         @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6 * s) {
            Text(title)
                .font(.system(size: 8.5 * s, weight: .semibold))
                .foregroundColor(.white.opacity(0.34))
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(9 * s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12 * s, style: .continuous)
                .fill(Color.white.opacity(0.07))
        )
    }

    private var workbenchFileList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 3 * s) {
                ForEach(model.stashedFiles) { file in
                    let isSel = file.id == model.selectedStashedID
                    HStack(spacing: 5 * s) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: file.path))
                            .resizable()
                            .frame(width: 15 * s, height: 15 * s)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(file.name)
                                .font(.system(size: 9 * s, weight: isSel ? .semibold : .regular))
                                .foregroundColor(.white.opacity(isSel ? 0.92 : 0.62))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(IslandModel.kindLabel(IslandModel.classify(file.url)))
                                .font(.system(size: 7 * s))
                                .foregroundColor(.white.opacity(0.3))
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 7 * s)
                    .padding(.vertical, 3.5 * s)
                    .background(
                        RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
                            .fill(Color.white.opacity(isSel ? 0.12 : 0))
                    )
                    .contentShape(Rectangle())
                    .onTapGesture { model.selectedStashedID = file.id }
                    // 左列表是拖源：按住拖到右侧源文件槽才算导入；同时记下源 id，
                    // 落地时不依赖 pasteboard 表示也能找回文件
                    .onDrag {
                        model.dragSourceID = file.id
                        return NSItemProvider(contentsOf: file.url) ?? NSItemProvider()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var workbenchActions: some View {
        VStack(alignment: .leading, spacing: 6 * s) {
            if let file = model.selectedStashedFile {
                // 上排：压缩、转换 并排
                HStack(spacing: 6 * s) {
                    actionRow(symbol: "archivebox", title: L("压缩成 ZIP"),
                              hint: nil, compact: true) {
                        model.openOp(.compress)
                    }
                    actionRow(symbol: "arrow.triangle.2.circlepath", title: L("转换格式"),
                              hint: nil, compact: true) {
                        model.openOp(.convert)
                    }
                }
                // 下排：问 AI 整宽
                actionRow(symbol: "sparkles", title: L("问 AI"),
                          hint: L("把文件带进对话")) {
                    model.askAIAboutStashed(file)
                }
                actionRow(symbol: "arrow.up.right", title: L("打开"), hint: nil) {
                    NSWorkspace.shared.open(file.url)
                }
                actionRow(symbol: "folder", title: L("在访达显示"), hint: nil) {
                    model.revealStashedFile(file)
                }

                Divider().background(Color.white.opacity(0.08))

                actionRow(symbol: "xmark", title: L("移出暂存"),
                          hint: nil, destructive: true) {
                    model.removeStashed(file)
                }
            } else {
                Text(L("暂存箱是空的，先拖几个文件进来"))
                    .font(.system(size: 9 * s))
                    .foregroundColor(.white.opacity(0.36))
            }
        }
    }

    private func actionRow(symbol: String, title: String, hint: String?,
                           destructive: Bool = false, compact: Bool = false,
                           action: @escaping () -> Void) -> some View {
        Button { action() } label: {
            Group {
                if compact {
                    HStack(spacing: 5 * s) {
                        Image(systemName: symbol)
                            .font(.system(size: 8.5 * s, weight: .medium))
                        Text(title)
                            .font(.system(size: 9 * s, weight: .medium))
                    }
                } else {
                    HStack(spacing: 6 * s) {
                        Image(systemName: symbol)
                            .font(.system(size: 8.5 * s, weight: .medium))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(title)
                                .font(.system(size: 9 * s, weight: .medium))
                            if let hint {
                                Text(hint)
                                    .font(.system(size: 7 * s))
                                    .foregroundColor(.white.opacity(0.3))
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            .foregroundColor(destructive
                ? Color(red: 1, green: 0.4, blue: 0.38)
                : .white.opacity(0.85))
            .padding(.horizontal, 8 * s)
            .padding(.vertical, 5 * s)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 9 * s, style: .continuous)
                    .fill(Color.white.opacity(destructive ? 0.08 : 0.05))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 操作页：源文件 / 格式+进度 / 产出文件

    @ViewBuilder
    private var workbenchActionOrOpPane: some View {
        if model.activeOp == nil {
            workbenchActions
        } else {
            workbenchOpPane
        }
    }

    private var startTitle: String {
        model.activeOp == .compress ? L("开始压缩") : L("开始转换")
    }

    private var workbenchOpPane: some View {
        VStack(alignment: .leading, spacing: 6 * s) {
            sourceSlot
            opControls
            Spacer(minLength: 0)
            outputSlot
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// 源/产出通用槽位：文件占高，空态虚线占位
    private func slotBox<Content: View>(label: String,
                                         @ViewBuilder trailing: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3 * s) {
            Text(label)
                .font(.system(size: 8.5 * s, weight: .semibold))
                .foregroundColor(.white.opacity(0.34))
            trailing()
                .frame(maxWidth: .infinity, minHeight: 62 * s, maxHeight: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10 * s, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                )
        }
    }

    private var sourceSlot: some View {
        slotBox(label: L("源文件")) {
            if let file = model.opSourceFile {
                HStack(spacing: 8 * s) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: file.path))
                        .resizable()
                        .frame(width: 22 * s, height: 22 * s)
                    VStack(alignment: .leading, spacing: 2 * s) {
                        Text(file.name)
                            .font(.system(size: 10 * s, weight: .medium))
                            .foregroundColor(.white.opacity(0.88))
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Text(IslandModel.kindLabel(IslandModel.classify(file.url)))
                            .font(.system(size: 7.5 * s))
                            .foregroundColor(.white.opacity(0.3))
                    }
                    Spacer(minLength: 0)
                }
                .padding(9 * s)
            } else {
                Text(L("把左侧文件拖到这里"))
                    .font(.system(size: 9 * s))
                    .foregroundColor(.white.opacity(0.3))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 10 * s, style: .continuous)
                            .fill(Color.white.opacity(model.opSourceTargeted ? 0.1 : 0.02))
                            .strokeBorder(Color.white.opacity(model.opSourceTargeted ? 0.3 : 0.1),
                                          style: StrokeStyle(lineWidth: 1, dash: model.opSourceTargeted ? [] : [4, 3]))
                    )
                    .padding(9 * s)
                }
        }
        .onDrop(of: [.fileURL], delegate: SourceDropDelegate(model: model))
    }

    private var opControls: some View {
        VStack(alignment: .leading, spacing: 6 * s) {
            // 转换类：目标格式选择
            if model.activeOp == .convert, let file = model.opSourceFile {
                let formats = model.targetFormats(for: IslandModel.classify(file.url))
                if !formats.isEmpty {
                    HStack(spacing: 5 * s) {
                        ForEach(formats, id: \.self) { fmt in
                            let sel = (model.opTargetFormat ?? formats[0]) == fmt
                            Button { model.opTargetFormat = fmt } label: {
                                Text(fmt)
                                    .font(.system(size: 8.5 * s, weight: .medium))
                                    .foregroundColor(.white.opacity(sel ? 0.95 : 0.6))
                                    .padding(.horizontal, 8 * s)
                                    .padding(.vertical, 3 * s)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
                                            .fill(Color.white.opacity(sel ? 0.14 : 0.05))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            // 开始按钮
            Button { model.startOp() } label: {
                HStack(spacing: 4 * s) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 8 * s, weight: .medium))
                    Text(startTitle)
                }
                .font(.system(size: 9 * s, weight: .medium))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5 * s)
                .background(
                    RoundedRectangle(cornerRadius: 10 * s, style: .continuous)
                        .fill(model.effectiveAccent.opacity(0.85))
                )
            }
            .buttonStyle(.plain)
            .disabled(model.opRunning || model.opSourceFile == nil)
            .opacity(model.opRunning || model.opSourceFile == nil ? 0.5 : 1)

            // 进度：阶段 + 百分比 + 预估剩余
            if model.opRunning || model.opPercent > 0 {
                VStack(alignment: .leading, spacing: 3 * s) {
                    HStack(spacing: 5 * s) {
                        Text(model.opPhase)
                            .font(.system(size: 8 * s))
                            .foregroundColor(.white.opacity(0.55))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if !model.opETA.isEmpty {
                            Text(L("剩余") + " " + model.opETA)
                                .font(.system(size: 7.5 * s))
                                .foregroundColor(.white.opacity(0.35))
                        }
                        Text("\(model.opPercent)%")
                            .font(.system(size: 8.5 * s, weight: .medium))
                            .foregroundColor(.white.opacity(0.85))
                    }
                    // 准备阶段只留文字，不放转圈；有真实进度时才显示进度条
                    if model.opProgress > 0 {
                        ProgressView(value: model.opProgress)
                            .tint(.white)
                    }
                }
            }
        }
    }

    private var outputSlot: some View {
        slotBox(label: L("产出文件")) {
            if let out = model.opOutput {
                HStack(spacing: 8 * s) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: out.path))
                        .resizable()
                        .frame(width: 22 * s, height: 22 * s)
                    VStack(alignment: .leading, spacing: 2 * s) {
                        Text(out.name)
                            .font(.system(size: 10 * s, weight: .medium))
                            .foregroundColor(.white.opacity(0.88))
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Text(fileSize(out.path))
                            .font(.system(size: 7.5 * s))
                            .foregroundColor(.white.opacity(0.3))
                    }
                    Spacer(minLength: 0)
                    Button { NSWorkspace.shared.open(out.url) } label: {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9 * s))
                            .foregroundColor(.white.opacity(0.7))
                    }
                    .buttonStyle(.plain)
                    Button { model.revealStashedFile(out) } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 9 * s))
                            .foregroundColor(.white.opacity(0.7))
                    }
                    .buttonStyle(.plain)
                }
                .padding(9 * s)
                .contentShape(Rectangle())
                .onDrag {
                    NSItemProvider(contentsOf: out.url) ?? NSItemProvider()
                }
                .help(L("按住拖到桌面、访达或外置盘"))
            } else {
                Text(L("产出后的文件会显示在这里"))
                    .font(.system(size: 9 * s))
                    .foregroundColor(.white.opacity(0.3))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 10 * s, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.1),
                                          style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    )
                    .padding(9 * s)
                }
        }
    }

    private func fileSize(_ path: String) -> String {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? Int64 else { return "" }
        let fmt = ByteCountFormatter()
        fmt.countStyle = .file
        return fmt.string(fromByteCount: size)
    }

    private var headerRow: some View {
        HStack(spacing: 6 * s) {
            Text(model.partsWorkbenchOpen ? L("文件工作台") : L("文件暂存"))
                .font(.system(size: 9 * s, weight: .semibold))
                .foregroundColor(.white.opacity(0.5))
            Spacer(minLength: 0)
            if model.activeOp != nil {
                Button {
                    withAnimation(IslandModel.quick) { model.closeOp() }
                } label: {
                    HStack(spacing: 4 * s) {
                        Image(systemName: "chevron.left")
                        Text(L("返回"))
                    }
                    .foregroundColor(.white.opacity(0.9))
                    .padding(.horizontal, 9 * s)
                    .padding(.vertical, 5 * s)
                    .background(Capsule().fill(Color.white.opacity(0.09)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(L("返回操作列表"))
            } else {
                Button {
                    withAnimation(IslandModel.quick) { model.partsWorkbenchOpen.toggle() }
                } label: {
                    HStack(spacing: 4 * s) {
                        Image(systemName: model.partsWorkbenchOpen ? "chevron.left" : "wrench.and.screwdriver.fill")
                        Text(model.partsWorkbenchOpen ? L("返回") : L("文件工作台"))
                    }
                    .foregroundColor(.white.opacity(0.85))
                    .padding(.horizontal, 8 * s)
                    .padding(.vertical, 4 * s)
                    .background(Capsule().fill(Color.white.opacity(0.06)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(L("文件工作台：选文件、压缩、转换、问 AI"))
            }
        }
    }

    private var dropZone: some View {
        VStack(spacing: 2 * s) {
            Image(systemName: model.dropTargeted ? "tray.and.arrow.down.fill" : "tray.and.arrow.down")
                .font(.system(size: 13 * s, weight: .medium))
                .foregroundColor(.white.opacity(model.dropTargeted ? 0.95 : 0.5))
            Text(L("文件"))
                .font(.system(size: 9.5 * s, weight: .semibold))
                .foregroundColor(.white.opacity(0.85))
            Text(L("拖入或点选"))
                .font(.system(size: 7.5 * s))
                .foregroundColor(.white.opacity(0.3))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 54 * s)
        .background(
            RoundedRectangle(cornerRadius: 12 * s, style: .continuous)
                .fill(Color.white.opacity(model.dropTargeted ? 0.1 : 0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12 * s, style: .continuous)
                .strokeBorder(Color.white.opacity(model.dropTargeted ? 0.35 : 0.08),
                              style: StrokeStyle(lineWidth: 1, dash: model.dropTargeted ? [] : [5, 4]))
        )
        .contentShape(RoundedRectangle(cornerRadius: 12 * s, style: .continuous))
        .onTapGesture { pickFiles() }
    }

    // 隔空投送区：浅蓝背景的可放入框，文件拖入即弹 AirDrop 选人
    private var airDropZone: some View {
        VStack(spacing: 2 * s) {
            Image(systemName: "rader")
                .font(.system(size: 13 * s, weight: .semibold))
                .foregroundColor(Color(red: 0.05, green: 0.22, blue: 0.45))
            Text(L("隔空投送"))
                .font(.system(size: 9.5 * s, weight: .semibold))
                .foregroundColor(Color(red: 0.05, green: 0.22, blue: 0.45))
            Text(L("把文件拖到这里"))
                .font(.system(size: 7.5 * s))
                .foregroundColor(Color(red: 0.05, green: 0.22, blue: 0.45).opacity(0.7))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 54 * s)
        .background(
            RoundedRectangle(cornerRadius: 12 * s, style: .continuous)
                .fill(Color(red: model.airDropTargeted ? 0.72 : 0.62,
                            green: model.airDropTargeted ? 0.88 : 0.82,
                            blue: 1.0))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12 * s, style: .continuous)
                .strokeBorder(Color(red: 0.2, green: 0.5, blue: 0.85).opacity(model.airDropTargeted ? 0.8 : 0.35),
                              lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 12 * s, style: .continuous))
        .onDrop(of: [.fileURL],
                delegate: AirDropDropDelegate(model: model))
        .help("把文件拖进来，立刻选择隔空投送对象")
    }

    private func fileRow(_ file: StashedFile) -> some View {
        HStack(spacing: 6 * s) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: file.path))
                .resizable()
                .frame(width: 16 * s, height: 16 * s)

            VStack(alignment: .leading, spacing: 0) {
                Text(file.name)
                    .font(.system(size: 9.5 * s, weight: .medium))
                    .foregroundColor(.white.opacity(0.8))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(file.url.deletingLastPathComponent().path)
                    .font(.system(size: 7.5 * s))
                    .foregroundColor(.white.opacity(0.25))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 2 * s)

            Button { NSWorkspace.shared.open(file.url) } label: {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 8.5 * s))
                    .foregroundColor(.white.opacity(0.4))
            }
            .buttonStyle(.plain)
            .help("打开")

            Button { model.removeStashed(file) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5 * s))
                    .foregroundColor(.white.opacity(0.32))
            }
            .buttonStyle(.plain)
            .help("移出暂存")
        }
        .padding(.horizontal, 7 * s)
        .padding(.vertical, 5 * s)
        .background(
            RoundedRectangle(cornerRadius: 9 * s, style: .continuous)
                .fill(Color.white.opacity(0.05))
        )
        .contentShape(Rectangle())
        .onDrag {
            NSItemProvider(contentsOf: file.url) ?? NSItemProvider()
        }
        .help("按住可以拖出去")
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.prompt = "暂存"
        panel.message = "选择要暂存到灵动岛的文件或文件夹"
        if panel.runModal() == .OK {
            model.stash(urls: panel.urls)
        }
    }
}
/// 隔空投送框的拖放目标：拿到文件后立刻弹 AirDrop 选人
struct AirDropDropDelegate: DropDelegate {
    let model: IslandModel

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.fileURL])
    }

    func dropEntered(info: DropInfo) {
        guard validateDrop(info: info) else { return }
        model.airDropTargeted = true
    }

    func dropExited(info: DropInfo) {
        model.airDropTargeted = false
    }

    func performDrop(info: DropInfo) -> Bool {
        model.airDropTargeted = false
        let providers = info.itemProviders(for: [.fileURL])
        guard !providers.isEmpty else { return false }

        // 不能在主线程等待 loadItem：其回调可能就派发到主线程，会和 group.wait 互相死锁。
        // 这里全程异步，全部加载完再回主线程弹 AirDrop。
        let lock = NSLock()
        var urls: [URL] = []
        var completed = 0
        let expected = providers.count

        for provider in providers {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { object, _ in
                if let url = object as? URL {
                    lock.lock(); urls.append(url); lock.unlock()
                } else if let data = object as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) {
                    lock.lock(); urls.append(url); lock.unlock()
                }

                lock.lock()
                completed += 1
                let allDone = completed == expected
                let snapshot = urls
                lock.unlock()

                if allDone {
                    DispatchQueue.main.async {
                        guard !snapshot.isEmpty else { return }
                        model.airDrop(urls: snapshot)
                    }
                }
            }
        }
        return true
    }
}
