import Foundation
import AppKit
import Vision
import ApplicationServices

/// 一眼「屏幕上下文」：现在在用哪个 App、在看什么窗口、
/// 选中了哪段字、窗口里写了什么（OCR）。
///
/// 抓取与 OCR 在本机完成；发送聊天时，图片和识别文字会随当轮请求交给当前模型端点。
struct ScreenSnapshot {
    var appName: String = ""
    var bundleID: String = ""
    var windowTitle: String = ""
    var selectedText: String = ""
    var ocrText: String = ""
    /// 窗口截图，用于多模态模型「看图」
    var image: NSImage?

    var isEmpty: Bool {
        selectedText.isEmpty && ocrText.isEmpty && windowTitle.isEmpty && image == nil
    }

    /// 塞进 prompt 的一段紧凑描述
    func promptBlock(limit: Int = 1400) -> String {
        var lines: [String] = []
        if !appName.isEmpty {
            lines.append("用户当前在用的 App：\(appName)" + (windowTitle.isEmpty ? "" : "，窗口标题「\(windowTitle)」"))
        }
        if !selectedText.isEmpty {
            lines.append("用户选中的文字：\n" + String(selectedText.prefix(limit)))
        }
        if !ocrText.isEmpty {
            lines.append("屏幕上的可见文字（OCR，可能有识别误差）：\n" + String(ocrText.prefix(limit)))
        }
        guard !lines.isEmpty else { return "" }
        return "【屏幕上下文】\n" + lines.joined(separator: "\n\n") + "\n【屏幕上下文结束】"
    }
}

enum ScreenContext {

    // MARK: 权限

    /// 辅助功能权限（读选中文字用）。没授权就弹一次系统引导。
    @discardableResult
    static func ensureAccessibility(prompt: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as NSString
        return AXIsProcessTrustedWithOptions([key: prompt as CFBoolean] as CFDictionary)
    }

    /// 屏幕录制权限（截屏/框选用）。没授权就通过系统 API 申请一次，
    /// 否则走 screencapture 子进程时会被静默拒绝，界面上只看到“没框到东西”。
    @discardableResult
    static func ensureScreenCapture(prompt: Bool = false) -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        guard prompt else { return false }
        return CGRequestScreenCaptureAccess()
    }

    // MARK: 主入口

    /// 在前台 App 上抓一份上下文。completion 回主线程。
    static func capture(includeOCR: Bool = true,
                        completion: @escaping (ScreenSnapshot) -> Void) {
        let front = frontWindow()
        var snap = ScreenSnapshot()
        snap.appName = front?.appName ?? NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
        snap.bundleID = front?.bundleID ?? ""
        snap.windowTitle = front?.title ?? ""

        if let pid = front?.pid, ensureAccessibility() {
            snap.selectedText = focusedSelectedText(pid: pid) ?? ""
        }

        guard includeOCR, let win = front, win.bounds.width > 40, win.bounds.height > 40 else {
            DispatchQueue.main.async { completion(snap) }
            return
        }

        captureWindowImage(windowID: win.id, bounds: win.bounds) { image in
            guard let image else {
                DispatchQueue.main.async { completion(snap) }
                return
            }
            snap.image = image
            recognizeText(in: image) { text in
                snap.ocrText = text
                DispatchQueue.main.async { completion(snap) }
            }
        }
    }

    // MARK: 前台窗口

    struct FrontWindow {
        var pid: pid_t
        var id: CGWindowID
        var appName: String
        var bundleID: String
        var title: String
        var bounds: CGRect
    }

    /// 取最前面那个「不是我们自己」的普通窗口
    static func frontWindow() -> FrontWindow? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return nil }
        let myPID = ProcessInfo.processInfo.processIdentifier
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != myPID,
                  let winID = info[kCGWindowNumber as String] as? Int,
                  let dict = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  bounds.width > 120, bounds.height > 80
            else { continue }
            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            // 桌面 / 程序坞 / 控制中心这些不算「用户在看的东西」
            let skip: Set<String> = ["Window Server", "Dock", "Control Center", "Notification Center",
                                     "Spotlight", "SystemUIServer", "loginwindow"]
            if skip.contains(owner) { continue }
            let app = NSRunningApplication(processIdentifier: pid)
            let bundle = app?.bundleIdentifier ?? ""
            if bundle.hasPrefix("local.niuniu.dynamicisland") { continue }
            return FrontWindow(pid: pid,
                               id: CGWindowID(winID),
                               appName: app?.localizedName ?? owner,
                               bundleID: bundle,
                               title: info[kCGWindowName as String] as? String ?? "",
                               bounds: bounds)
        }
        return nil
    }

    // MARK: 选中文字（Accessibility）

    static func focusedSelectedText(pid: pid_t) -> String? {
        let appEl = AXUIElementCreateApplication(pid)
        var focused: AnyObject?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused else { return nil }
        let el = element as! AXUIElement
        var value: AnyObject?
        if AXUIElementCopyAttributeValue(el, kAXSelectedTextAttribute as CFString, &value) == .success,
           let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
        return nil
    }

    // MARK: 截图

    /// 走系统 screencapture 只抓这一个窗口（比 CGWindowListCreateImage 少一堆弃用告警）
    static func captureWindowImage(windowID: CGWindowID,
                                   bounds: CGRect,
                                   completion: @escaping (NSImage?) -> Void) {
        let path = NSTemporaryDirectory() + "di_screen_\(windowID)_\(Int(Date().timeIntervalSince1970)).png"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l\(windowID)", path]
        p.standardError = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice

        // 只回调一次；没有「屏幕录制」权限时 screencapture 可能一直不返回，
        // 4 秒后强制收尾，避免把整个抓取链路拖死。
        let lock = NSLock()
        var finished = false
        func finish(_ img: NSImage?) {
            lock.lock()
            if finished { lock.unlock(); return }
            finished = true
            lock.unlock()
            completion(img)
        }

        // 先把屏幕录制权限要到手；没给就直接收尾，别让 screencapture 挂着等
        if !ensureScreenCapture(prompt: true) {
            finish(nil); return
        }
        p.terminationHandler = { _ in
            defer { try? FileManager.default.removeItem(atPath: path) }
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  !data.isEmpty, let img = NSImage(data: data) else {
                finish(nil); return
            }
            finish(img)
        }
        do { try p.run() } catch { finish(nil); return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
            lock.lock()
            let done = finished
            lock.unlock()
            if !done {
                if p.isRunning { p.terminate() }
                try? FileManager.default.removeItem(atPath: path)
                finish(nil)
            }
        }
    }

    // MARK: 框选一块

    /// 交给系统自己框：鼠标变十字，按住左键拖出范围，松手就抓这一块；Esc 取消。
    /// 不做任何自绘遮罩——用户要的就是 macOS 原生的那个框选。
    static func captureRegion(completion: @escaping (NSImage?) -> Void) {
        let path = NSTemporaryDirectory() + "di_region_\(Int(Date().timeIntervalSince1970 * 1000)).png"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-i", "-x", "-r", "-t", "png", path]
        p.standardError = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice

        // 只回调一次：正常松手、Esc 取消、超时兜底三条路都走这里
        let lock = NSLock()
        var finished = false
        func finish(_ image: NSImage?) {
            lock.lock()
            if finished { lock.unlock(); return }
            finished = true
            lock.unlock()
            DispatchQueue.main.async { completion(image) }
        }

        // 先把屏幕录制权限要到手；没给就直接收尾
        if !ensureScreenCapture(prompt: true) {
            finish(nil); return
        }

        p.terminationHandler = { _ in
            // 取消（Esc / 右键）时根本不会生成文件
            defer { try? FileManager.default.removeItem(atPath: path) }
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  !data.isEmpty, let image = NSImage(data: data) else {
                finish(nil)
                return
            }
            finish(image)
        }
        do {
            try p.run()
        } catch {
            finish(nil)
            return
        }

        // 兜底：框选界面卡住（锁屏、权限没给）时三分钟强制收手，别让岛一直缩着回不来
        DispatchQueue.global().asyncAfter(deadline: .now() + 180) {
            lock.lock()
            let done = finished
            lock.unlock()
            guard !done else { return }
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            try? FileManager.default.removeItem(atPath: path)
            finish(nil)
        }
    }

    // MARK: OCR

    static func recognizeText(in image: NSImage, completion: @escaping (String) -> Void) {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            completion(""); return
        }
        let request = VNRecognizeTextRequest { req, _ in
            guard let obs = req.results as? [VNRecognizedTextObservation] else {
                completion(""); return
            }
            let lines = obs.compactMap { $0.topCandidates(1).first?.string }
            completion(lines.joined(separator: "\n"))
        }
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "en-US"]

        DispatchQueue.global(qos: .userInitiated).async {
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            do { try handler.perform([request]) } catch { completion("") }
        }
    }
}
