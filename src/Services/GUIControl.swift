import Foundation
import AppKit
import CoreGraphics

/// 虚拟鼠标 / 键盘。所有事件都通过 macOS 原生 HID 事件通道投递，
/// 因此必须由用户在「系统设置 → 隐私与安全性 → 辅助功能」里授权。
enum GUIControl {
    enum GUIError: LocalizedError {
        case accessibilityDenied
        case screenRecordingDenied
        case invalidCoordinate(String)
        case invalidArgument(String)
        case eventFailed(String)
        case executionFailed(String)

        var errorDescription: String? {
            switch self {
            case .accessibilityDenied:
                return "灵动岛还没有辅助功能权限。请在系统设置 → 隐私与安全性 → 辅助功能中允许后再试。"
            case .screenRecordingDenied:
                return "灵动岛还没有屏幕录制权限，无法回读屏幕截图。"
            case .invalidCoordinate(let value):
                return "坐标不合法：\(value)。请使用 0...1 的归一化坐标。"
            case .invalidArgument(let value):
                return "参数不合法：\(value)"
            case .eventFailed(let value):
                return "系统输入事件创建失败：\(value)"
            case .executionFailed(let value):
                return value
            }
        }
    }

    struct ScreenInfo {
        let pointWidth: CGFloat
        let pointHeight: CGFloat
        let originX: CGFloat
        let originY: CGFloat

        var promptText: String {
            "主屏幕点尺寸 \(Int(pointWidth))×\(Int(pointHeight))，原点 (\(Int(originX)), \(Int(originY)))；工具坐标使用 0...1 归一化值。"
        }
    }

    /// Agent 正在投递合成输入事件时，本地快捷键 / 岛外点击监听不要把这些事件误当成用户操作。
    static var synthesizingMouse = false
    static var synthesizingKey = false

    // MARK: - 权限与状态

    @discardableResult
    static func ensureAccessibility(prompt: Bool = true) throws -> Bool {
        if AXIsProcessTrusted() { return true }
        if prompt {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        }
        throw GUIError.accessibilityDenied
    }

    static func openAccessibilitySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    static func openScreenRecordingSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        NSWorkspace.shared.open(url)
    }

    static func screenInfo() -> ScreenInfo {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        return ScreenInfo(pointWidth: bounds.width,
                          pointHeight: bounds.height,
                          originX: bounds.minX,
                          originY: bounds.minY)
    }

    static func frontmostAppName() -> String {
        NSWorkspace.shared.frontmostApplication?.localizedName ?? "未知应用"
    }

    static func stateDescription() -> String {
        let trusted = AXIsProcessTrusted()
        let screen = screenInfo()
        return """
        前台应用：\(frontmostAppName())
        辅助功能权限：\(trusted ? "已授权" : "未授权")
        \(screen.promptText)
        """
    }

    // MARK: - 鼠标

    /// - Parameters:
    ///   - x: 横向归一化坐标，0 为最左，1 为最右。
    ///   - y: 纵向归一化坐标，0 为最上，1 为最下。
    static func mouse(action: String,
                      x: Double? = nil,
                      y: Double? = nil,
                      scrollDelta: Double? = nil) throws -> String {
        try ensureAccessibility()
        synthesizingMouse = true
        defer { synthesizingMouse = false }
        let info = screenInfo()

        switch action {
        case "move", "click", "double_click", "right_click":
            guard let x, let y else {
                throw GUIError.invalidArgument("鼠标动作 \(action) 需要 x 和 y")
            }
            let norm = try normalizedPoint(x: x, y: y)
            let point = CGPoint(x: info.originX + info.pointWidth * CGFloat(norm.x),
                                y: info.originY + info.pointHeight * CGFloat(norm.y))
            try postMouse(action: action, at: point)
            let label: String
            switch action {
            case "move": label = "移动鼠标到"
            case "click": label = "单击"
            case "double_click": label = "双击"
            default: label = "右键单击"
            }
            let suffix = norm.note.map { "（\($0)）" } ?? ""
            return "\(label) (\(Int(norm.x * 100))%, \(Int(norm.y * 100))%)，屏幕点 \(Int(point.x)),\(Int(point.y))。\(suffix)"

        case "scroll":
            guard let total = ScrollPlanner.lines(raw: scrollDelta) else {
                throw GUIError.invalidArgument("scroll_delta 不是有效数字（NaN/无穷大）。")
            }
            let point: CGPoint
            if let x, let y {
                point = try displayPoint(x: x, y: y, info: info)
            } else {
                point = CGPoint(x: info.originX + info.pointWidth / 2,
                                y: info.originY + info.pointHeight / 2)
            }
            // 先把光标移到目标位置：滚轮事件投递给光标下的视图，
            // 这比 AX 猜测“哪个是滚动区域”更接近真人操作，也能覆盖 Blender 等自绘视口。
            try postMouseMove(at: point)

            let chunks = ScrollPlanner.chunks(total: total)
            if chunks.isEmpty {
                return "滚动量为 0，未发送滚轮事件。"
            }

            var posted = 0
            for (index, delta) in chunks.enumerated() {
                guard let event = CGEvent(scrollWheelEvent2Source: nil,
                                          units: .line,
                                          wheelCount: 1,
                                          wheel1: delta,
                                          wheel2: 0,
                                          wheel3: 0) else { break }
                event.location = point
                event.post(tap: .cghidEventTap)
                posted += 1
                if index < chunks.count - 1 { usleep(45_000) }
            }

            if posted > 0 {
                let direction = total > 0 ? "向上" : "向下"
                return "在 (\(Int(point.x)), \(Int(point.y))) \(direction)滚动 \(abs(total)) 行（分 \(posted) 个滚轮事件）。"
            }

            // 仅在系统滚轮事件创建失败时，才退回无障碍整页滚动。
            if axScroll(at: point, delta: Int32(total)) {
                return "在 (\(Int(point.x)), \(Int(point.y))) 通过无障碍滚动 \(total > 0 ? "向上" : "向下")。"
            }
            throw GUIError.eventFailed("scroll")

        default:
            throw GUIError.invalidArgument("未知鼠标动作 \(action)")
        }
    }

    private static func normalizedPoint(x: Double, y: Double) throws -> CoordinateNormalizer.Outcome {
        do {
            return try CoordinateNormalizer.normalize(x: x, y: y)
        } catch CoordinateNormalizer.Failure.nonFinite {
            throw GUIError.invalidCoordinate("坐标不是有效数字：x=\(x), y=\(y)")
        } catch CoordinateNormalizer.Failure.outOfRange {
            throw GUIError.invalidCoordinate(
                "x=\(x), y=\(y) 超出范围；请使用 0...1 的归一化坐标（或 0...999 整数刻度）。")
        }
    }

    private static func displayPoint(x: Double, y: Double, info: ScreenInfo) throws -> CGPoint {
        let n = try normalizedPoint(x: x, y: y)
        return CGPoint(x: info.originX + info.pointWidth * CGFloat(n.x),
                       y: info.originY + info.pointHeight * CGFloat(n.y))
    }

    private static func postMouseMove(at point: CGPoint) throws {
        guard let move = CGEvent(mouseEventSource: nil,
                                mouseType: .mouseMoved,
                                mouseCursorPosition: point,
                                mouseButton: .left) else {
            throw GUIError.eventFailed("mouse move")
        }
        move.post(tap: .cghidEventTap)
        usleep(60_000)
    }

    // MARK: - 无障碍滚动兜底

    private static func axScroll(at point: CGPoint, delta: Int32) -> Bool {
        let system = AXUIElementCreateSystemWide()
        var hit: AXUIElement?
        AXUIElementCopyElementAtPosition(system,
                                          Float(point.x),
                                          Float(point.y),
                                          &hit)

        let myPID = ProcessInfo.processInfo.processIdentifier
        let targetPID: pid_t?
        if let hitPID = axPID(hit), hitPID != myPID {
            targetPID = hitPID
        } else {
            targetPID = ScreenContext.frontWindow()?.pid
        }
        guard let targetPID else { return false }

        if let app = NSRunningApplication(processIdentifier: targetPID) {
            app.activate(options: [])
        }

        let appElement = AXUIElementCreateApplication(targetPID)
        var start: AXUIElement? = focusedElement(appElement) ?? mainWindowElement(appElement)
        if let hitPID = axPID(hit), hitPID == targetPID {
            start = hit
        }

        var scrollArea: AXUIElement? = closestScrollArea(upFrom: start)
        if scrollArea == nil, let start {
            scrollArea = firstScrollArea(descendingFrom: start)
        }
        guard let area = scrollArea, axRole(area) == "AXScrollArea" else { return false }

        let action: CFString = delta > 0 ? "AXScrollUpByPage" as CFString
                                        : "AXScrollDownByPage" as CFString
        return AXUIElementPerformAction(area, action) == .success
    }

    private static func focusedElement(_ appElement: AXUIElement) -> AXUIElement? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(appElement,
                                           kAXFocusedUIElementAttribute as CFString,
                                           &value) == .success,
              let raw = value else { return nil }
        return raw as! AXUIElement
    }

    private static func mainWindowElement(_ appElement: AXUIElement) -> AXUIElement? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(appElement,
                                           kAXMainWindowAttribute as CFString,
                                           &value) == .success,
              let raw = value else { return nil }
        return raw as! AXUIElement
    }

    private static func closestScrollArea(upFrom element: AXUIElement?) -> AXUIElement? {
        var currentElement: AXUIElement? = element
        for _ in 0..<12 {
            guard let current = currentElement else { return nil }
            if axRole(current) == "AXScrollArea" { return current }
            currentElement = axParent(current)
        }
        return nil
    }

    private static func firstScrollArea(descendingFrom element: AXUIElement?, depth: Int = 0) -> AXUIElement? {
        guard let element, depth < 10 else { return nil }
        if axRole(element) == "AXScrollArea" { return element }

        var children: AnyObject?
        guard AXUIElementCopyAttributeValue(element,
                                            kAXChildrenAttribute as CFString,
                                            &children) == .success,
              let rawChildren = children as? [AXUIElement] else { return nil }
        for child in rawChildren {
            if let found = firstScrollArea(descendingFrom: child, depth: depth + 1) {
                return found
            }
        }
        return nil
    }

    private static func activateElementApp(_ element: AXUIElement) {
        guard let pid = axPID(element),
              pid != ProcessInfo.processInfo.processIdentifier,
              let app = NSRunningApplication(processIdentifier: pid) else { return }
        app.activate(options: [])
    }

    private static func axRole(_ element: AXUIElement?) -> String? {
        guard let element else { return nil }
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element,
                                           kAXRoleAttribute as CFString,
                                           &value) == .success else { return nil }
        return value as? String
    }

    private static func axPID(_ element: AXUIElement?) -> pid_t? {
        guard let element else { return nil }
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element,
                                           "AXPID" as CFString,
                                           &value) == .success else { return nil }
        return (value as? NSNumber)?.int32Value
    }

    private static func axParent(_ element: AXUIElement?) -> AXUIElement? {
        guard let element else { return nil }
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element,
                                           "AXParent" as CFString,
                                           &value) == .success,
              let raw = value else { return nil }
        return raw as! AXUIElement
    }

    private static func postMouse(action: String, at point: CGPoint) throws {
        try postMouseMove(at: point)

        let button: CGMouseButton = action == "right_click" ? .right : .left
        let downType: CGEventType = action == "right_click" ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = action == "right_click" ? .rightMouseUp : .leftMouseUp
        let clicks = action == "double_click" ? 2 : 1

        for index in 1...clicks {
            guard let down = CGEvent(mouseEventSource: nil,
                                     mouseType: downType,
                                     mouseCursorPosition: point,
                                     mouseButton: button),
                  let up = CGEvent(mouseEventSource: nil,
                                   mouseType: upType,
                                   mouseCursorPosition: point,
                                   mouseButton: button) else {
                throw GUIError.eventFailed(action)
            }
            let state = Int64(index)
            down.setIntegerValueField(.mouseEventClickState, value: state)
            up.setIntegerValueField(.mouseEventClickState, value: state)
            down.post(tap: .cghidEventTap)
            usleep(35_000)
            up.post(tap: .cghidEventTap)
            usleep(70_000)
        }
    }

    // MARK: - 键盘

    static func keyboard(action: String, text: String? = nil, keys: String? = nil) throws -> String {
        try ensureAccessibility()
        synthesizingKey = true
        defer { synthesizingKey = false }

        switch action {
        case "type":
            guard let text, !text.isEmpty else {
                throw GUIError.invalidArgument("type 动作需要 text")
            }
            try typeText(text)
            return "已输入 \(text.count) 个字符。"

        case "hotkey":
            guard let keys, !keys.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw GUIError.invalidArgument("hotkey 动作需要 keys，例如 cmd+l")
            }
            try hotkey(keys)
            return "已发送快捷键 \(keys)。"

        default:
            throw GUIError.invalidArgument("未知键盘动作 \(action)")
        }
    }

    private static func typeText(_ text: String) throws {
        for character in text {
            if character == "\n" {
                try postVirtualKey(36, flags: [])
                continue
            }
            if character == "\t" {
                try postVirtualKey(48, flags: [])
                continue
            }

            let units = Array(String(character).utf16)
            var mutableUnits = units
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else {
                throw GUIError.eventFailed("unicode type")
            }
            down.keyboardSetUnicodeString(stringLength: mutableUnits.count, unicodeString: &mutableUnits)
            up.keyboardSetUnicodeString(stringLength: mutableUnits.count, unicodeString: &mutableUnits)
            down.post(tap: .cghidEventTap)
            usleep(18_000)
            up.post(tap: .cghidEventTap)
            usleep(24_000)
        }
    }

    private static func hotkey(_ combo: String) throws {
        let parts = combo.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .components(separatedBy: CharacterSet(charactersIn: "+-"))
            .filter { !$0.isEmpty }
        guard let keyName = parts.last else {
            throw GUIError.invalidArgument(combo)
        }

        var flags: CGEventFlags = []
        for modifier in parts.dropLast() {
            switch modifier {
            case "cmd", "command", "meta": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "alt", "option", "opt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            case "fn", "function": flags.insert(.maskSecondaryFn)
            default: throw GUIError.invalidArgument("未知修饰键 \(modifier)")
            }
        }

        guard let keyCode = virtualKeyCode(keyName) else {
            throw GUIError.invalidArgument("未知按键 \(keyName)")
        }
        try postVirtualKey(keyCode, flags: flags)
    }

    private static func postVirtualKey(_ code: CGKeyCode, flags: CGEventFlags) throws {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else {
            throw GUIError.eventFailed("key \(code)")
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        usleep(35_000)
        up.post(tap: .cghidEventTap)
    }

    private static func virtualKeyCode(_ name: String) -> CGKeyCode? {
        let map: [String: CGKeyCode] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7,
            "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16,
            "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24,
            "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32,
            "[": 33, "i": 34, "p": 35, "return": 36, "enter": 36, "l": 37, "j": 38,
            "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
            ".": 47, "tab": 48, "space": 49, "`": 50, "delete": 51, "backspace": 51,
            "escape": 53, "esc": 53,
            "left": 123, "leftarrow": 123, "right": 124, "rightarrow": 124,
            "down": 125, "downarrow": 125, "up": 126, "uparrow": 126
        ]
        return map[name]
    }

    // MARK: - 屏幕回读

    /// 截主屏幕并压缩成 JPEG data URL，供支持视觉的模型确认点击结果。
    static func screenshotDataURL(maxWidth: CGFloat = 1024, quality: CGFloat = 0.6) throws -> String {
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            throw GUIError.screenRecordingDenied
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("dynamic-island-gui-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", url.path]
        try task.run()
        task.waitUntilExit()

        guard task.terminationStatus == 0,
              let image = NSImage(contentsOf: url),
              image.size.width > 1, image.size.height > 1 else {
            throw GUIError.executionFailed("截图失败；如果系统弹出了屏幕录制授权，请允许后重试。")
        }

        let scale = min(1, maxWidth / image.size.width)
        let targetSize = NSSize(width: floor(image.size.width * scale),
                                height: floor(image.size.height * scale))
        let resized = NSImage(size: targetSize)
        resized.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: targetSize),
                   from: NSRect(origin: .zero, size: image.size),
                   operation: .copy,
                   fraction: 1)
        resized.unlockFocus()

        guard let tiff = resized.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality]) else {
            throw GUIError.executionFailed("截图压缩失败。")
        }
        return "data:image/jpeg;base64," + jpeg.base64EncodedString()
    }
}
