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

    var body: some View {
        VStack(spacing: 8 * s) {
            // 两个区域：左文件、右隔空投送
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
