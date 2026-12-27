import Foundation
import AppKit
import ApplicationServices

/// AX 候选控件清单。
///
/// 思路：把当前界面里「能点的元素」按阅读顺序编号，只把「编号 + 类型 + 名称」交给模型；
/// 模型回答编号后，用无障碍矩形换算出精确坐标再点击。
/// 这样模型不需要做像素回归，命中率由坐标真值兜底，小模型也能做到高可用率。
enum GUICandidates {
    struct Candidate {
        let index: Int
        let role: String
        let title: String
        let rect: CGRect
        let pid: pid_t

        var center: CGPoint {
            CGPoint(x: rect.midX, y: rect.midY)
        }
    }

    struct Snapshot {
        let appName: String
        let candidates: [Candidate]
        let text: String
        let createdAt: Date

        var isEmpty: Bool { candidates.isEmpty }
    }

    /// 只保留最近一次清单，用于「点第 N 项」时换算坐标。
    private static var cache: Snapshot?
    private static let cacheTTL: TimeInterval = 30
    private static let maxCandidates = 40
    private static let maxVisitedNodes = 1500

    // MARK: - 生成清单

    /// 当前任务的文字目标，用来从完整控件树里先捞出「像目标」的控件。
    /// 清单有 40 条上限，网页上有上百个链接时，目标很容易被截断，模型就永远点不到。
    static var focusHint: String?

    static func snapshot(forceRefresh: Bool = false,
                         preferring pid: pid_t? = nil,
                         focus: String? = nil) -> Snapshot {
        if !forceRefresh, let cache, pid == nil, Date().timeIntervalSince(cache.createdAt) < cacheTTL {
            return cache
        }

        var collected: [(role: String, title: String, rect: CGRect, pid: pid_t, interactive: Bool)] = []
        var visited = 0

        // 1. 前台应用窗口内的可点元素（视觉链路可指定「真正要操作的那个应用」，
        //    否则灵动岛自己在前台时清单会全是岛内控件）
        if let app = preferredApp(pid) ?? NSWorkspace.shared.frontmostApplication {
            let appElement = AXUIElementCreateApplication(app.processIdentifier)
            var roots: [AXUIElement] = []
            if let window = focusedWindow(appElement) ?? mainWindow(appElement) {
                roots.append(window)
            }
            for root in roots {
                walk(root,
                     pid: app.processIdentifier,
                     depth: 0,
                     visited: &visited,
                     into: &collected)
            }
        }

        // 2. 屏幕上的其它窗口（复杂软件常同时开好几个窗口，得先能"切到那个窗口"）
        collected.append(contentsOf: screenWindows().map { ("窗口", $0.title, $0.rect, $0.pid, true) })

        // 3. Dock 图标（不在前台窗口里，但用户经常点）
        collected.append(contentsOf: dockItems().map { ($0.role, $0.title, $0.rect, $0.pid, true) })

        // 3. 同一矩形去重（AX 树里同一控件常被多次暴露），顺手滤掉 AX 自动生成的溢出菜单按钮
        var seen = Set<String>()
        let filtered = collected.filter { item in
            guard item.rect.width >= 4, item.rect.height >= 4, !item.title.isEmpty else { return false }
            if isAuxiliaryNoise(item.title) { return false }
            let key = "\(Int(item.rect.minX))-\(Int(item.rect.minY))-\(normalizedTitle(item.title))"
            if seen.contains(key) { return false }
            seen.insert(key)
            return true
        }

        // 4. 同名控件只保留第一个。界面里常有多个「返回」「搜索」，名称一样但位置不同，
        //    模型只能靠名字选，多留一个就等于给它埋一个必然踩的坑。
        //    优先级：窗口内可点控件 > Dock > 静态文字（保留更可能被点的那一个）。
        var seenTitle = Set<String>()
        func isFirstWithTitle(_ item: (role: String, title: String, rect: CGRect, pid: pid_t, interactive: Bool)) -> Bool {
            let key = normalizedTitle(item.title)
            if key.isEmpty || seenTitle.contains(key) { return false }
            seenTitle.insert(key)
            return true
        }

        // 5. 分层配额：表格类窗口里静态文字会淹没真正的按钮，先保可点控件和 Dock，
        //    剩下的名额才给静态文字，避免「工具条按钮被一堆单元格文字挤掉」。
        let interactive = filtered.filter { $0.interactive }
        let windows = interactive.filter { $0.role == "窗口" }.filter(isFirstWithTitle)
        let dock = interactive.filter { $0.role == "Dock图标" }.filter(isFirstWithTitle)
        let windowControls = interactive
            .filter { $0.role != "Dock图标" && $0.role != "窗口" }
            .filter(isFirstWithTitle)
        let labels = filtered.filter { !$0.interactive }.filter(isFirstWithTitle)

        var chosen: [(role: String, title: String, rect: CGRect, pid: pid_t, interactive: Bool)] = []

        // 0. 先按任务关键词捞「像目标」的控件，占住名额，别让上限把目标截掉
        let task = focus ?? focusHint
        if let task, !task.isEmpty {
            let scored = filtered
                .map { item in (item: item, score: matchScore(title: item.title, task: task)) }
                .filter { $0.score > 0 }
                .sorted { $0.score > $1.score }
                .map(\.item)
                .filter(isFirstWithTitle)
            chosen.append(contentsOf: scored.prefix(22))
        }

        chosen.append(contentsOf: windows.prefix(8))
        chosen.append(contentsOf: windowControls.prefix(18))
        chosen.append(contentsOf: dock.prefix(10))
        let remaining = maxCandidates - chosen.count
        if remaining > 0 {
            chosen.append(contentsOf: labels.prefix(remaining))
        }
        if chosen.count > maxCandidates {
            chosen = Array(chosen.prefix(maxCandidates))
        }

        let ordered = chosen
            .sorted { lhs, rhs in
                let ly = Int(lhs.rect.midY / 40)
                let ry = Int(rhs.rect.midY / 40)
                if ly != ry { return ly < ry }
                return lhs.rect.midX < rhs.rect.midX
            }
            .enumerated()
            .map { offset, item in
                Candidate(index: offset,
                          role: item.role,
                          title: item.title,
                          rect: item.rect,
                          pid: item.pid)
            }

        let text: String
        if ordered.isEmpty {
            text = "候选控件：无（当前界面没有可读控件，可直接根据截图给坐标）"
        } else {
            let lines = ordered.map { "\($0.index) \($0.role)「\($0.title)」" }
            text = "候选控件：\n" + lines.joined(separator: "\n")
        }

        let nameApp = preferredApp(pid) ?? NSWorkspace.shared.frontmostApplication
        let snapshot = Snapshot(appName: nameApp?.localizedName ?? "未知应用",
                                candidates: ordered,
                                text: text,
                                createdAt: Date())
        if pid == nil { cache = snapshot }
        return snapshot
    }



    /// 关键词命中打分：整词命中权重最高，其次按二元组命中数量累加。
    static func matchScore(title: String, task: String) -> Int {
        let name = normalizedTitle(title).lowercased()
        let goal = task.lowercased()
        guard !name.isEmpty else { return 0 }
        var score = 0
        if goal.contains(name), name.count >= 2 { score += 6 }
        if name.contains(goal), goal.count >= 2 { score += 6 }
        let chars = Array(goal.filter { !$0.isWhitespace })
        guard chars.count >= 2 else { return score }
        for i in 0..<(chars.count - 1) {
            let pair = String(chars[i...(i + 1)])
            if name.contains(pair) { score += 1 }
        }
        return score
    }

    /// 指定「这次真正要操作的应用」：视觉条在前台时也能拿到目标 App 的控件。
    private static func preferredApp(_ pid: pid_t?) -> NSRunningApplication? {
        guard let pid else { return nil }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
            return NSWorkspace.shared.frontmostApplication
        }
        return NSRunningApplication(processIdentifier: pid)
    }

    static func candidate(at index: Int, refresh: Bool = false) -> Candidate? {
        let snap = snapshot(forceRefresh: refresh)
        return snap.candidates.first { $0.index == index }
    }

    /// 最近一次清单里是否存在该编号。
    static func hasCandidate(index: Int) -> Bool {
        candidate(at: index) != nil
    }

    /// 动作执行后界面会变，清掉缓存，避免用旧矩形点错位置。
    static func invalidate() {
        cache = nil
    }

    // MARK: - AX 遍历

    /// 去重用的名字键：把 AX 自动截断留下的省略号抹掉，避免「夜览…」和「夜览」被当成两个控件。
    static func normalizedTitle(_ title: String) -> String {
        var t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasSuffix("…") || t.hasSuffix("...") {
            t = String(t.dropLast(t.hasSuffix("...") ? 3 : 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return t
    }

    /// AX 给「快捷方式 / 标签页 / 扩展 / 工具栏按钮」自动生成的溢出菜单项。
    ///
    /// 它们的名字里嵌着另一个控件的名字，例如：
    /// - 按钮「可对“Apple”快捷方式执行的更多操作」
    /// - 按钮「“应用商店”的更多选项」
    /// - 按钮「More actions for “Apple”」
    ///
    /// 这类项几乎从来不是用户真正想点的目标，却会因为字面包含目标名把模型吸走
    /// （实测把「链接 Apple」误点成「按钮 可对“Apple”快捷方式执行的更多操作」）。
    /// 判断标准刻意收窄：只有名字里带「对…/“…”的更多…」或英文 more actions for 前缀才算，
    /// 真实按钮就叫「更多操作」的照常保留。
    static func isAuxiliaryNoise(_ title: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        if t.contains("快捷方式执行的更多操作") { return true }
        if t.hasPrefix("可对") && t.contains("更多操作") { return true }
        if t.hasPrefix("“") && (t.hasSuffix("的更多操作") || t.hasSuffix("的更多选项")) { return true }
        if t.hasSuffix("的更多操作") || t.hasSuffix("的更多选项") { return true }
        let lower = t.lowercased()
        if lower.hasPrefix("more actions for") { return true }
        if lower.hasPrefix("show more actions for") { return true }
        if lower.contains("more actions") && (lower.contains("“") || lower.contains("\"")) { return true }
        return false
    }

    private static func walk(_ element: AXUIElement,
                             pid: pid_t,
                             depth: Int,
                             visited: inout Int,
                             into output: inout [(role: String, title: String, rect: CGRect, pid: pid_t, interactive: Bool)]) {
        guard depth < 14, visited < maxVisitedNodes else { return }
        visited += 1

        let role = attributeString(element, kAXRoleAttribute) ?? ""
        let title = firstNonEmpty([
            attributeString(element, kAXTitleAttribute),
            attributeString(element, kAXDescriptionAttribute),
            attributeString(element, kAXValueAttribute),
            attributeString(element, "AXHelp")
        ])
        let rect = frame(element)

        if let rect, let title, !title.isEmpty, title.count >= 1 {
            // 表格单元格的值也会是 AXTextField，所以「可点」不足以判断是不是真控件。
            // 这里先把按钮 / 菜单 / 勾选这类明确目标排在前面，文本类放后面填名额。
            let strong = isStrongControl(role: role)
            let pressable = !strong && !isTextLike(role: role) && hasPressAction(element)
            if strong || pressable || title.count >= 2 {
                output.append((chineseRole(role), title, rect, pid, strong || pressable))
            }
        }

        for child in children(element) {
            walk(child, pid: pid, depth: depth + 1, visited: &visited, into: &output)
        }
    }

    private static func isLabelWorth(rect: CGRect) -> Bool {
        rect.width >= 12 && rect.height >= 8
    }

    private static func isStrongControl(role: String) -> Bool {
        let strongRoles: Set<String> = [
            "AXButton", "AXMenuItem", "AXMenuBarItem", "AXCheckBox", "AXRadioButton",
            "AXPopUpButton", "AXMenuButton", "AXLink", "AXTabGroup", "AXSegmentedControl",
            "AXSlider", "AXComboBox", "AXDisclosureTriangle", "AXDockItem", "AXToolbar",
            "AXSwitch", "AXToggleButton"
        ]
        return strongRoles.contains(role)
    }

    private static func isTextLike(role: String) -> Bool {
        ["AXTextField", "AXTextArea", "AXStaticText", "AXRow", "AXCell", "AXColumn"].contains(role)
    }

    private static func hasPressAction(_ element: AXUIElement) -> Bool {
        var actions: CFArray?
        guard AXUIElementCopyActionNames(element, &actions) == .success,
              let names = actions as? [String] else { return false }
        return names.contains(kAXPressAction as String)
    }

    private static func isClickable(role: String, element: AXUIElement) -> Bool {
        let actionableRoles: Set<String> = [
            "AXButton", "AXMenuItem", "AXMenuBarItem", "AXCheckBox", "AXRadioButton",
            "AXPopUpButton", "AXTextField", "AXTextArea", "AXLink", "AXRow", "AXCell",
            "AXTabGroup", "AXSlider", "AXSegmentedControl", "AXComboBox", "AXMenuButton",
            "AXDisclosureTriangle", "AXToolbar", "AXDockItem"
        ]
        if actionableRoles.contains(role) { return true }
        var actions: CFArray?
        guard AXUIElementCopyActionNames(element, &actions) == .success,
              let names = actions as? [String] else { return false }
        return names.contains("AXPress") || names.contains(kAXPressAction as String)
    }

    /// 屏幕上所有可见窗口（按图层 0、有标题、面积够大过滤）。
    /// 复杂软件常常同时开好几个窗口，"先找到那个窗口"是操作前的第一步。
    private static func screenWindows() -> [(role: String, title: String, rect: CGRect, pid: pid_t)] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let raw = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var result: [(role: String, title: String, rect: CGRect, pid: pid_t)] = []
        for info in raw {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let pidNumber = info[kCGWindowOwnerPID as String] as? Int else { continue }
            let pid = pid_t(pidNumber)
            if pid == ownPID { continue }
            guard let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let x = bounds["X"] as? Double, let y = bounds["Y"] as? Double,
                  let w = bounds["Width"] as? Double, let h = bounds["Height"] as? Double,
                  w >= 320, h >= 200 else { continue }
            let title = (info[kCGWindowName as String] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty else { continue }
            let owner = (info[kCGWindowOwnerName as String] as? String) ?? ""
            // 窗口标题栏可能在屏幕顶端之外，中心点仍可取
            result.append(("窗口", title, CGRect(x: x, y: y, width: w, height: h), pid))
            _ = owner
        }
        return result
    }

    /// 把一个「窗口」候选提到前台：先 AXRaise，再激活所属应用。
    static func activateWindow(_ candidate: Candidate) -> Bool {
        var raised = false
        let appElement = AXUIElementCreateApplication(candidate.pid)
        AXUIElementSetMessagingTimeout(appElement, 2.0)
        if let windows = attributeElementArray(appElement, kAXWindowsAttribute) {
            for window in windows {
                let title = attributeString(window, kAXTitleAttribute)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if title == candidate.title {
                    if AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success {
                        raised = true
                    }
                    break
                }
            }
        }
        if let app = NSRunningApplication(processIdentifier: candidate.pid) {
            app.activate(options: [.activateIgnoringOtherApps])
        }
        return raised
    }

    private static func attributeElementArray(_ element: AXUIElement, _ name: String) -> [AXUIElement]? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success,
              let items = value as? [AXUIElement] else { return nil }
        return items
    }

    private static func dockItems() -> [(role: String, title: String, rect: CGRect, pid: pid_t)] {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return []
        }
        // Dock 应用下面是若干容器（分隔条 / 回收站 / 应用列表），再往下才是 AXDockItem。
        let dockElement = AXUIElementCreateApplication(dock.processIdentifier)
        var result: [(role: String, title: String, rect: CGRect, pid: pid_t)] = []

        func collect(from container: AXUIElement) {
            for item in children(container) {
                if let rect = frame(item) {
                    let title = firstNonEmpty([
                        attributeString(item, kAXTitleAttribute),
                        attributeString(item, kAXDescriptionAttribute)
                    ]) ?? ""
                    if !title.isEmpty, rect.width >= 4, rect.height >= 4 {
                        result.append(("Dock图标", title, rect, dock.processIdentifier))
                        continue
                    }
                }
                // 再深一层，兼容 Dock 结构变化
                collect(from: item)
            }
        }

        for container in children(dockElement) {
            collect(from: container)
        }
        return result
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element,
                                            kAXChildrenAttribute as CFString,
                                            &value) == .success,
              let raw = value as? [AXUIElement] else { return [] }
        return raw
    }

    private static func focusedWindow(_ app: AXUIElement) -> AXUIElement? {
        attributeElement(app, kAXFocusedWindowAttribute)
    }

    private static func mainWindow(_ app: AXUIElement) -> AXUIElement? {
        attributeElement(app, kAXMainWindowAttribute)
    }

    private static func attributeElement(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success,
              let raw = value, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return raw as! AXUIElement
    }

    private static func attributeString(_ element: AXUIElement, _ name: String) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success,
              let raw = value else { return nil }
        if let text = raw as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let number = raw as? NSNumber { return number.stringValue }
        return nil
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        var posValue: AnyObject?
        var sizeValue: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let posRaw = posValue, let sizeRaw = sizeValue,
              CFGetTypeID(posRaw) == AXValueGetTypeID(),
              CFGetTypeID(sizeRaw) == AXValueGetTypeID() else { return nil }

        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posRaw as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeRaw as! AXValue, .cgSize, &size) else { return nil }
        guard size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: point, size: size)
    }

    private static func firstNonEmpty(_ values: [String?]) -> String? {
        for value in values {
            if let value, !value.isEmpty { return value }
        }
        return nil
    }

    private static func chineseRole(_ role: String) -> String {
        let map: [String: String] = [
            "AXButton": "按钮", "AXMenuItem": "菜单项", "AXMenuBarItem": "菜单栏项",
            "AXCheckBox": "勾选框", "AXRadioButton": "单选", "AXPopUpButton": "下拉框",
            "AXTextField": "文本框", "AXTextArea": "多行文本框", "AXStaticText": "文本",
            "AXLink": "链接", "AXRow": "行", "AXCell": "单元格", "AXTabGroup": "标签页",
            "AXSlider": "滑块", "AXSegmentedControl": "分段控件", "AXComboBox": "组合框",
            "AXMenuButton": "菜单按钮", "AXDisclosureTriangle": "展开三角",
            "AXDockItem": "Dock图标", "AXImage": "图标", "AXToolbar": "工具栏"
        ]
        return map[role] ?? role.replacingOccurrences(of: "AX", with: "")
    }
}
