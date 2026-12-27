import Foundation

// MARK: - 路径守卫
//
// 独立成 Core：不碰 AppKit、不读全局状态，可以被 Tests 直接编进来跑。
// 规则只有三条：不许带 `..` 路径段、不许穿进系统目录、必须落在授权的根里。
// 解析顺序是「先标准化（吃掉 ./ 和重复斜杠），再解析软链」——反过来的话
// 软链指向的 `..` 会绕过第一道检查。
//
// 【借鉴 Claude Computer Use / UI-TARS】桌面 Agent 的文件写入必须有独立于模型
// 自觉的确定性沙箱：模型生成的路径不可信，且“新建文件”场景同样要防父目录软链逃逸。

enum PathGuard {

    /// 会拒绝的目录：系统区、挂载卷、私有目录。整棵树都不许脚本碰。
    static let forbiddenRoots = [
        "/System", "/Library", "/usr", "/etc", "/bin", "/sbin",
        "/private", "/Volumes", "/dev", "/cores", "/var"
    ]

    static func canonical(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let standardized = (expanded as NSString).standardizingPath

        // 【安全加固】NSString 的 resolvingSymlinksInPath 在“最终叶子不存在”时
        // 可能原样返回，导致新建文件场景下父目录软链不被解析。这里手动向上找
        // 最长的“已存在祖先”，先解析它的全部软链，再把不存在的尾部段拼回去。
        var existing = standardized
        var tail: [String] = []
        let fm = FileManager.default
        while !fm.fileExists(atPath: existing), existing != "/", !existing.isEmpty {
            let last = (existing as NSString).lastPathComponent
            if last == "/" || last.isEmpty { break }
            tail.insert(last, at: 0)
            existing = (existing as NSString).deletingLastPathComponent
        }

        var resolved = (existing as NSString).resolvingSymlinksInPath
        if !tail.isEmpty {
            resolved = (resolved as NSString).appendingPathComponent(tail.joined(separator: "/"))
        }
        return resolved.count > 1 && resolved.hasSuffix("/")
            ? String(resolved.dropLast())
            : resolved
    }

    /// 是否包含真正的 `..` 路径段。
    /// 【体验修复】旧实现用子串 `contains("..")`，会误伤 `report..final.txt`
    /// 这类合法文件名；按路径段精确匹配只拦截目录回溯。
    static func containsParentTraversal(_ path: String) -> Bool {
        let expanded = (path as NSString).expandingTildeInPath
        return expanded.split(separator: "/", omittingEmptySubsequences: false)
            .contains { $0 == ".." }
    }

    /// 授予的根：如果给的是文件路径，退到它的父目录。
    static func rootFor(_ path: String) -> String {
        let c = canonical(path)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: c, isDirectory: &isDir), isDir.boolValue {
            return c
        }
        let parent = (c as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }

    static func commonRoot(of paths: [String]) -> String? {
        guard var prefix = paths.first else { return nil }
        for p in paths.dropFirst() {
            while !(p == prefix || p.hasPrefix(prefix + "/")) && prefix != "/" {
                prefix = (prefix as NSString).deletingLastPathComponent
            }
        }
        return prefix.isEmpty ? nil : prefix
    }

    /// 必须在根内，且不能穿出系统目录或带 `..` 路径段。
    static func isInside(_ path: String, root: String) -> Bool {
        if containsParentTraversal(path) { return false }
        let c = canonical(path)
        let r = canonical(root)

        if forbiddenRoots.contains(where: { c == $0 || c.hasPrefix($0 + "/") }) { return false }

        // 前缀比较必须带斜杠，否则 /Users/a 会误放行 /Users/abc
        return c == r || c.hasPrefix(r + "/")
    }
}
