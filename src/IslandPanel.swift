import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 无边框、不抢焦点、常驻在所有空间最上层的悬浮面板
final class IslandWindow: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isMovable = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        // 输入框要能在不激活整个 App 的情况下拿到键盘焦点。
        // 之前 becomesKeyOnlyIfNeeded = true，第一次点输入框只会把面板点亮，
        // click 被吞掉，表现就是「点不进去、打不了字」。
        becomesKeyOnlyIfNeeded = false
        acceptsMouseMovedEvents = true
        // 窗口按最大面板（三栏控制台）预放大，透明区域很多；启动时先让整窗穿透，
        // 等全局鼠标轮询确认指针真的进了岛，再打开鼠标事件。
        ignoresMouseEvents = true
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// 第一次点进来就先成为 key window，再派发点击。
    /// 否则非激活的悬浮面板会把这一下只当成“唤醒”，输入框拿不到第一响应者。
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            if !isKeyWindow { makeKey() }
            if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        }
        super.sendEvent(event)
    }
}

/// 只让「岛」本身接收鼠标事件，窗口透明区域全部穿透到桌面/菜单栏
final class IslandHostingView<Content: View>: NSHostingView<Content> {
    var hitRectProvider: (() -> CGRect)?
    /// 岛内浮层（模型下拉 / 图片菜单 / 推理面板）会画到面板矩形之外，
    /// 浮层开着的时候整窗放行命中，否则那部分点不动。
    var overlayOpenProvider: (() -> Bool)?
    /// 锁头命中框（浮在面板外），让框外的锁头也能点中
    var lockRectProvider: (() -> CGRect)?
    /// 悬停判定（含迟滞边距），未设置时回退到 hitRect 包含判断
    var hoverInsideProvider: ((NSPoint) -> Bool)?
    var hoverHandler: ((Bool) -> Void)?
    var acceptsDropProvider: (() -> Bool)?
    /// 内部拖拽（列表行）开始时置真：不依赖 pasteboard 表示也放行
    var internalDragProvider: (() -> Bool)?
    /// 内部拖拽落地时由模型回发源文件 URL
    var dropSourceURLProvider: (() -> URL?)?
    var dropHandler: (([URL]) -> Void)?
    var dropStateHandler: ((Bool) -> Void)?
    /// 有效文件拖入岛时回调一次（用于自动切到文件栏）
    var dropEnterHandler: (() -> Void)?

    private var trackingAreaRef: NSTrackingArea?
    private var inside = false

    /// 岛是常驻悬浮面板，用户点进来就是要操作；第一下鼠标不能只用来激活窗口。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingAreaRef { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds,
                               options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                               owner: self,
                               userInfo: nil)
        addTrackingArea(t)
        trackingAreaRef = t
    }

    override func mouseMoved(with event: NSEvent) { evaluate(event) }
    override func mouseEntered(with event: NSEvent) { evaluate(event) }
    override func mouseExited(with event: NSEvent) { setInside(false) }

    private func evaluate(_ event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let chk = hoverInsideProvider {
            setInside(chk(p))
            return
        }
        guard let rect = hitRectProvider?(), rect.width > 0 else { setInside(false); return }
        setInside(rect.contains(p))
    }

    private func setInside(_ value: Bool) {
        guard value != inside else { return }
        inside = value
        hoverHandler?(value)
    }

    // MARK: 拖放进岛（文件暂存）

    private func draggedFileURLs(_ info: NSDraggingInfo) -> [URL] {
        let pb = info.draggingPasteboard
        var urls = (pb.readObjects(forClasses: [NSURL.self],
                                   options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        // 内部拖拽（列表行 onDrag）有时只在 pasteboard 里留 file URL，
        // 限定 fileURLsOnly 读不到时，放宽选项再读一次
        if urls.isEmpty {
            urls = (pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
        }
        // 再兜底：file URL 可能只以 public.fileURL 的 data 挂在某个 item 上
        if urls.isEmpty {
            for item in pb.pasteboardItems ?? [] {
                if let data = item.data(forType: .fileURL),
                   let u = URL(dataRepresentation: data, relativeTo: nil), u.isFileURL {
                    urls.append(u)
                }
            }
        }
        return urls.filter { $0.isFileURL }
    }

    private func dragLog(_ msg: String) {
        // 拖放排障日志默认关闭；需要复现内部拖拽落地问题时，用
        // ISLAND_DRAG_DEBUG=1 启动 App，日志写到 /tmp/island-drag.log。
        guard ProcessInfo.processInfo.environment["ISLAND_DRAG_DEBUG"] != nil else { return }
        let line = "\(Date()): \(msg)\n"
        let url = URL(fileURLWithPath: "/tmp/island-drag.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(line.data(using: .utf8) ?? Data())
            try? handle.close()
        } else {
            try? line.data(using: .utf8)?.write(to: url, options: .atomic)
        }
    }

    private func canAccept(_ info: NSDraggingInfo) -> Bool {
        guard acceptsDropProvider?() == true else { return false }
        guard let rect = hitRectProvider?(), rect.width > 0 else { return false }
        let p = convert(info.draggingLocation, from: nil)
        guard rect.contains(p) else { return false }
        let pb = info.draggingPasteboard
        // 内部拖拽的 file URL 可能在松开鼠标时才写入 pasteboard，先按「含文件类型」放行，
        // performDragOperation 落地那一刻再读 URL；否则拖到槽位上会一直被拒、松手是空的。
        let hasFileType = (pb.types ?? []).contains { type in
            guard let ut = UTType(type.rawValue) else { return false }
            return ut.conforms(to: .fileURL)
        }
        let internalDrag = internalDragProvider?() ?? false
        dragLog("canAccept internal=\(internalDrag) hasType=\(hasFileType) urls=\(draggedFileURLs(info).count) types=\(pb.types ?? [])")
        return internalDrag || hasFileType || !draggedFileURLs(info).isEmpty
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard canAccept(sender) else { return [] }
        dropStateHandler?(true)
        dropEnterHandler?()
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        canAccept(sender) ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropStateHandler?(false)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        canAccept(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropStateHandler?(false)
        var urls = draggedFileURLs(sender)
        // 兜底：直接从 item 的文件类型表示里取 URL
        if urls.isEmpty {
            let pb = sender.draggingPasteboard
            for item in pb.pasteboardItems ?? [] {
                guard let type = item.types.first(where: { UTType($0.rawValue)?.conforms(to: .fileURL) == true }),
                      let data = item.data(forType: type),
                      let u = URL(dataRepresentation: data, relativeTo: nil), u.isFileURL else { continue }
                urls.append(u)
            }
        }
        // 内部拖拽再兜底：直接用拖拽源记下的文件
        if urls.isEmpty, let u = dropSourceURLProvider?() {
            urls = [u]
        }
        dragLog("perform urls=\(urls.count) \(urls.map { $0.lastPathComponent })")
        guard !urls.isEmpty else { return false }
        dropHandler?(urls)
        return true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        // 锁头浮在面板外，单独放行其命中
        if let lock = lockRectProvider?(), lock.width > 0, lock.contains(p) {
            return super.hitTest(point)
        }
        if overlayOpenProvider?() == true { return super.hitTest(point) }
        guard let rect = hitRectProvider?(), rect.width > 0 else { return nil }
        guard rect.contains(p) else { return nil }
        return super.hitTest(point)
    }
}
