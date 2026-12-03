import Foundation

// MARK: - 路径守卫
//
// 独立成 Core：不碰 AppKit、不读全局状态，可以被 Tests 直接编进来跑。
// 规则只有三条：不许带 `..`、不许穿进系统目录、必须落在授权的根里。
// 解析顺序是「先标准化（吃掉 ./ 和重复斜杠），再解析软链」——反过来的话
// 软链指向的 `..` 会绕过第一道检查。

enum PathGuard {

    /// 会拒绝的目录：系统区、挂载卷、私有目录。整棵树都不许脚本碰。
    static let forbiddenRoots = [
        "/System", "/Library", "/usr", "/etc", "/bin", "/sbin",
        "/private", "/Volumes", "/dev", "/cores", "/var"
    ]

    static func canonical(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let standardized = (expanded as NSString).standardizingPath
        // 存在才解析软链；不存在的目标路径保留字面量，交给 isInside 判前缀
        let resolved = FileManager.default.fileExists(atPath: standardized)
            ? (standardized as NSString).resolvingSymlinksInPath
            : standardized
        return resolved.count > 1 && resolved.hasSuffix("/")
            ? String(resolved.dropLast())
            : resolved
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

    /// 必须在根内，且不能穿出系统目录或带 ..
    static func isInside(_ path: String, root: String) -> Bool {
        let raw = (path as NSString).expandingTildeInPath
        if raw.contains("..") { return false }
        let c = canonical(path)
        let r = canonical(root)

        if forbiddenRoots.contains(where: { c == $0 || c.hasPrefix($0 + "/") }) { return false }

        // 前缀比较必须带斜杠，否则 /Users/a 会误放行 /Users/abc
        return c == r || c.hasPrefix(r + "/")
    }
}
