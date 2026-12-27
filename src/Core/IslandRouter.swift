import Foundation

// MARK: - URL Scheme / CLI 路由

/// 灵动岛对外暴露的安全深链。
///
/// 设计边界：URL 可能由网页或其他 App 唤起，因此路由只负责“打开界面、填入草稿、
/// 生成预览或拉起系统文件选择器”。真正的文件移动、Agent 写操作和命令执行仍必须
/// 走 App 内既有的预览/审批/备份链路，不能因为带了 URL 参数就自动落盘。
enum IslandRoute: Equatable {
    case open(panel: String?, hub: String?)
    case ask(text: String)
    case clipboard(action: String)
    case workbench(op: String)
    case recipe(id: String?)
    case settings(section: String?)
}

enum IslandRouter {
    static let schemes: Set<String> = ["dynamicisland", "lingdongdao"]

    static let allowedHubs: Set<String> = [
        "skills", "scheduled", "external", "agent", "health", "samples", "recipes"
    ]

    static let allowedPanels: Set<String> = [
        "home", "launcher", "files", "music", "timer",
        "clipboard", "chat", "todo", "notes"
    ]

    static func parse(_ rawURL: URL) -> IslandRoute? {
        guard let components = URLComponents(url: rawURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              schemes.contains(scheme) else {
            return nil
        }

        let action = routeAction(from: components)
        let query = queryItems(components)

        switch action {
        case "", "open", "show":
            let panel = cleaned(query["panel"])
            let hub = cleaned(query["hub"])
            if let panel, !allowedPanels.contains(panel) { return nil }
            if let hub, !allowedHubs.contains(hub) { return nil }
            return .open(panel: panel, hub: hub)

        case "ask", "chat":
            guard let text = cleaned(query["text"] ?? query["q"]), !text.isEmpty else { return nil }
            return .ask(text: String(text.prefix(12_000)))

        case "clipboard":
            guard let action = cleaned(query["action"]),
                  ["summarize", "translate"].contains(action) else { return nil }
            return .clipboard(action: action)

        case "workbench", "quick":
            guard let op = cleaned(query["op"]),
                  ["compress", "convert"].contains(op) else { return nil }
            return .workbench(op: op)

        case "recipe", "recipes":
            let id = cleaned(query["id"])
            if let id, UUID(uuidString: id) == nil { return nil }
            return .recipe(id: id)

        case "settings", "preferences":
            return .settings(section: cleaned(query["section"]))

        default:
            return nil
        }
    }

    /// `dynamicisland://open` 的 host 是 open；`dynamicisland:/open` 则可能落在 path。
    private static func routeAction(from components: URLComponents) -> String {
        if let host = components.host?.lowercased(), !host.isEmpty {
            return host
        }
        let path = components.path.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return path.split(separator: "/").first.map(String.init) ?? ""
    }

    private static func queryItems(_ components: URLComponents) -> [String: String] {
        var result: [String: String] = [:]
        for item in components.queryItems ?? [] {
            result[item.name] = item.value
        }
        return result
    }

    private static func cleaned(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
