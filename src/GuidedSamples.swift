import AppKit
import Foundation
import SwiftUI

/// 一键体验流程使用的安全示例目录。所有文件都集中在「文稿/灵动岛/体验示例」，
/// 不碰下载、桌面或用户已有文件；整理示例默认只让 Agent 扫描和出方案。
enum GuidedSampleStore {
    static var root: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Documents")
        return docs.appendingPathComponent("灵动岛/体验示例", isDirectory: true)
    }

    static var workbenchDirectory: URL {
        root.appendingPathComponent("工作台", isDirectory: true)
    }

    static var organizeDirectory: URL {
        root.appendingPathComponent("整理下载", isDirectory: true)
    }

    @discardableResult
    static func prepareWorkbenchFiles() -> [URL] {
        let dir = workbenchDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let textFiles = [
            ("欢迎使用工作台.txt", "把我从左侧列表拖到「源文件」槽，再选择压缩成 ZIP。\n"),
            ("第二个示例.txt", "压缩和转换都不会修改左侧原文件。\n")
        ]

        var urls: [URL] = []
        for (name, content) in textFiles {
            let url = dir.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: url.path) {
                try? content.write(to: url, atomically: true, encoding: .utf8)
            }
            urls.append(url)
        }

        let imageURL = dir.appendingPathComponent("示例图片.png")
        if !FileManager.default.fileExists(atPath: imageURL.path),
           let png = makeSamplePNG() {
            try? png.write(to: imageURL, options: .atomic)
        }
        if FileManager.default.fileExists(atPath: imageURL.path) {
            urls.append(imageURL)
        }

        return urls
    }

    @discardableResult
    static func prepareOrganizeFiles() -> URL {
        let dir = organizeDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let files: [(String, String)] = [
            ("照片-001.jpg", "这是整理演示用的占位文件，不会真的修改照片内容。\n"),
            ("照片-002.heic", "示例：可按图片类型或拍摄日期归类。\n"),
            ("会议记录.pdf", "示例文档。\n"),
            ("待办笔记.txt", "示例文本。\n"),
            ("短片片段.mp4", "示例视频占位文件。\n"),
            ("录音.m4a", "示例音频占位文件。\n"),
            ("资料包.zip", "示例压缩包。\n"),
            ("未命名文件", "没有扩展名的文件，可以放进「其他」。\n")
        ]

        for (name, content) in files {
            let url = dir.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: url.path) {
                try? content.write(to: url, atomically: true, encoding: .utf8)
            }
        }
        return dir
    }

    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private static func makeSamplePNG() -> Data? {
        let size = NSSize(width: 320, height: 180)
        let image = NSImage(size: size)
        image.lockFocus()

        let colors: [NSColor] = [
            NSColor(red: 0.30, green: 0.58, blue: 0.95, alpha: 1),
            NSColor(red: 0.42, green: 0.82, blue: 0.62, alpha: 1),
            NSColor(red: 0.98, green: 0.72, blue: 0.36, alpha: 1)
        ]
        for (index, color) in colors.enumerated() {
            color.setFill()
            let rect = NSRect(x: CGFloat(index) * size.width / 3,
                              y: 0,
                              width: size.width / 3,
                              height: size.height)
            rect.fill()
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 24, weight: .semibold),
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph
        ]
        let text = "示例图片" as NSString
        text.draw(in: NSRect(x: 0, y: size.height / 2 - 16,
                             width: size.width, height: 40),
                  withAttributes: attrs)
        image.unlockFocus()

        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

@MainActor
extension IslandModel {
    /// 体验 1：先切回 AI 页，再走和输入框按钮完全相同的框选提问链路。
    func startGuidedRegionSample() {
        workHubMode = nil
        codingMode = false
        imageMode = false
        videoMode = false
        select(.chat)
        showTransient(.notice("马上收起灵动岛；拖一个框，松手后截图会进入对话"), duration: 2.2)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            self?.captureScreenRegion()
        }
    }

    /// 体验 2：生成示例文件、加入暂存列表，并打开压缩操作页等待用户拖入。
    func startGuidedWorkbenchSample() {
        workHubMode = nil
        let urls = GuidedSampleStore.prepareWorkbenchFiles()
        StashStore.shared.stash(urls)
        stashedFiles = StashStore.shared.files
        if let first = urls.first {
            selectedStashedID = stashedFiles.first(where: { $0.path == first.path })?.id
        }

        select(.files)
        partsWorkbenchOpen = true
        openOp(.compress)
        showTransient(.notice("把左侧示例文件拖到「源文件」槽，再点开始压缩"), duration: 3.0)
    }

    /// 体验 3：准备示例下载目录，并填入只扫描、只出计划的安全指令。
    @discardableResult
    func startGuidedOrganizeSample() -> URL {
        let directory = GuidedSampleStore.prepareOrganizeFiles()
        workHubMode = nil
        codingMode = false
        imageMode = false
        videoMode = false
        startNewChat()
        select(.chat)
        chatDraft = """
        这是一个专门用于体验的示例整理目录：\(directory.path)

        请先用 local.list_files 查看文件，然后给出按类型分类的整理方案（列出每个文件要移动到的目标文件夹）。
        这一步只允许扫描和说明方案，不要调用移动、删除、改名或 shell 工具；等我明确确认方案并完成审批后再执行。
        """
        showTransient(.notice("示例目录已准备，确认输入框内容后发送即可"), duration: 2.4)
        return directory
    }
}

// MARK: - 体验中心视图

struct GuidedSamplesView: View {
    @ObservedObject private var model: IslandModel
    private let s: CGFloat
    private let accent: Color

    @State private var workbenchURL: URL?
    @State private var organizeURL: URL?

    init(model: IslandModel, scale: CGFloat, accent: Color) {
        self.model = model
        self.s = scale
        self.accent = accent
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 8 * s) {
                sampleCard(
                    index: "1",
                    symbol: "viewfinder",
                    title: "框一块屏幕问 AI",
                    detail: "岛会先让开，松手后自动把截图挂到对话里。适合试 OCR、报错截图和界面提问。",
                    buttonTitle: "开始框选",
                    secondaryTitle: nil,
                    action: { model.startGuidedRegionSample() },
                    secondaryAction: nil
                )

                sampleCard(
                    index: "2",
                    symbol: "archivebox",
                    title: "拖文件压缩或转换",
                    detail: "生成两个文本和一张 PNG，自动打开压缩页；把左侧文件拖进源槽即可，不会改动原文件。",
                    buttonTitle: "准备文件并打开",
                    secondaryTitle: workbenchURL == nil ? nil : "打开目录",
                    action: {
                        let files = GuidedSampleStore.prepareWorkbenchFiles()
                        workbenchURL = files.first?.deletingLastPathComponent()
                        model.startGuidedWorkbenchSample()
                    },
                    secondaryAction: {
                        if let workbenchURL { GuidedSampleStore.reveal(workbenchURL) }
                    }
                )

                sampleCard(
                    index: "3",
                    symbol: "sparkles",
                    title: "看 Agent 整理示例目录",
                    detail: "生成模拟下载目录，并填好“只扫描、先出方案”的指令。未确认前不会移动、删除或改名。",
                    buttonTitle: "生成整理指令",
                    secondaryTitle: organizeURL == nil ? nil : "打开目录",
                    action: {
                        organizeURL = model.startGuidedOrganizeSample()
                    },
                    secondaryAction: {
                        if let organizeURL { GuidedSampleStore.reveal(organizeURL) }
                    }
                )

                Text("示例文件只放在「文稿/灵动岛/体验示例」，不需要时可以整个删除。")
                    .font(.system(size: 7 * s))
                    .foregroundColor(.white.opacity(0.32))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2 * s)
            }
            .padding(.trailing, 4 * s)
            .padding(.bottom, 4 * s)
        }
        .onAppear {
            workbenchURL = GuidedSampleStore.workbenchDirectory
            organizeURL = GuidedSampleStore.organizeDirectory
        }
    }

    private func sampleCard(index: String,
                            symbol: String,
                            title: String,
                            detail: String,
                            buttonTitle: String,
                            secondaryTitle: String?,
                            action: @escaping () -> Void,
                            secondaryAction: (() -> Void)?) -> some View {
        VStack(alignment: .leading, spacing: 7 * s) {
            HStack(spacing: 7 * s) {
                ZStack {
                    Circle()
                        .fill(accent.opacity(0.14))
                    Text(index)
                        .font(.system(size: 9 * s, weight: .bold, design: .rounded))
                        .foregroundColor(accent)
                }
                .frame(width: 22 * s, height: 22 * s)

                Image(systemName: symbol)
                    .font(.system(size: 10 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.72))

                Text(title)
                    .font(.system(size: 10 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))
                Spacer(minLength: 0)
            }

            Text(detail)
                .font(.system(size: 7.6 * s))
                .foregroundColor(.white.opacity(0.42))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6 * s) {
                Button(action: action) {
                    Text(buttonTitle)
                        .font(.system(size: 7.8 * s, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10 * s)
                        .frame(height: 23 * s)
                        .background(Capsule().fill(accent.opacity(0.82)))
                }
                .buttonStyle(.plain)

                if let secondaryTitle, let secondaryAction {
                    Button(action: secondaryAction) {
                        Text(secondaryTitle)
                            .font(.system(size: 7.8 * s, weight: .medium))
                            .foregroundColor(.white.opacity(0.72))
                            .padding(.horizontal, 10 * s)
                            .frame(height: 23 * s)
                            .background(Capsule().fill(Color.white.opacity(0.075)))
                            .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 0.5 * s))
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(10 * s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 11 * s, style: .continuous)
            .fill(Color.white.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 11 * s, style: .continuous)
            .stroke(Color.white.opacity(0.06), lineWidth: 0.6 * s))
    }
}
