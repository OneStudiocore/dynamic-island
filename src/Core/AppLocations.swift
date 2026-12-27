import Foundation

/// 集中管理运行时目录与本机外部工具定位。
///
/// 设计原则：
/// - 不把某一台机器的用户名（`/Users/xxx`）或外置卷名（`/Volumes/xxx`）写死进业务逻辑；
/// - 大数据目录优先放在外置盘上的 `DynamicIsland/<子目录>`，盘未挂载时退回
///   `~/Library/Application Support/DynamicIsland/<子目录>`，保证功能仍可运行；
/// - 卷扫描结果在一次进程内缓存，避免反复读 `/Volumes`。
enum AppLocations {
    /// 历史版本默认使用的外置卷名；存在时仍给予最高优先级，保持老用户数据路径不变。
    static let preferredVolumeName = "macos"
    static let islandDirectoryName = "DynamicIsland"

    // MARK: - 用户目录

    /// 当前用户主目录（等价于旧代码里写死的 `/Users/niuniu`）。
    static var home: String { NSHomeDirectory() }

    /// 拼接主目录下的相对路径，例如 `home("Desktop/a.png")`。
    static func home(_ relativePath: String) -> String {
        (home as NSString).appendingPathComponent(relativePath)
    }

    // MARK: - 应用支持目录

    /// `~/Library/Application Support/DynamicIsland[/子目录]`。
    static func supportDirectory(_ subpath: String? = nil) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                           in: .userDomainMask)[0]
        let root = base.appendingPathComponent(islandDirectoryName, isDirectory: true)
        guard let subpath, !subpath.isEmpty else { return root }
        return root.appendingPathComponent(subpath, isDirectory: true)
    }

    // MARK: - 卷枚举

    /// `/Volumes` 下已挂载的卷名（跳过 `.` 开头的系统隐藏项），按名称排序。
    /// 注意：`Macintosh HD` 是系统盘的数据卷，是否排除由调用方按场景决定。
    static func mountedVolumeNames(includeSystemVolume: Bool = true) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? []
        return names
            .filter { !$0.hasPrefix(".") }
            .filter { includeSystemVolume || $0 != "Macintosh HD" }
            .sorted()
    }

    /// 已挂载卷的根 URL。
    static func mountedVolumeURLs(includeSystemVolume: Bool = true) -> [URL] {
        mountedVolumeNames(includeSystemVolume: includeSystemVolume).map {
            URL(fileURLWithPath: "/Volumes/\($0)", isDirectory: true)
        }
    }

    // MARK: - 外置数据盘

    private struct ExternalRootCache {
        var resolved: URL??
    }
    private static let cacheLock = NSLock()
    private static var cache = ExternalRootCache()

    /// 外置盘上的灵动岛数据根目录 `/Volumes/<卷>/DynamicIsland`。
    ///
    /// 解析顺序：
    /// 1. 历史卷名 `macos` 下已存在 `DynamicIsland` 目录；
    /// 2. `/Volumes` 下任意卷中存在 `DynamicIsland` 目录（跳过隐藏项与系统软链）；
    /// 3. 兼容旧逻辑：`macos` 卷已挂载但目录尚未创建时，仍返回该路径，交由调用方创建。
    /// 都不满足返回 `nil`。
    static func externalIslandRoot() -> URL? {
        cacheLock.lock()
        if let cached = cache.resolved {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let fm = FileManager.default
        var result: URL?

        let volumes = mountedVolumeNames()
        let ordered = [preferredVolumeName] + volumes.filter { $0 != preferredVolumeName }

        for name in ordered {
            let candidate = URL(fileURLWithPath: "/Volumes/\(name)/\(islandDirectoryName)",
                                isDirectory: true)
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
               isDirectory.boolValue {
                result = candidate
                break
            }
        }

        if result == nil, fm.fileExists(atPath: "/Volumes/\(preferredVolumeName)") {
            result = URL(fileURLWithPath: "/Volumes/\(preferredVolumeName)/\(islandDirectoryName)",
                         isDirectory: true)
        }

        cacheLock.lock()
        cache.resolved = result
        cacheLock.unlock()
        return result
    }

    /// 大数据目录（模型、ANE 产物等）：外置盘优先，否则退回应用支持目录。
    /// 注意：视频成片等明确“不占内置盘”的场景不要用这个方法，用
    /// `externalDirectoryOrPreferred`，避免盘没挂时悄悄写满系统盘。
    static func dataDirectory(_ subpath: String) -> URL {
        if let external = externalIslandRoot() {
            return external.appendingPathComponent(subpath, isDirectory: true)
        }
        return supportDirectory(subpath)
    }

    /// 已挂载外置盘上的子目录；没有任何 `DynamicIsland` 卷时返回 nil。
    static func externalDirectory(_ subpath: String) -> URL? {
        externalIslandRoot()?.appendingPathComponent(subpath, isDirectory: true)
    }

    /// 历史首选外置卷上的名义子目录（不要求卷当前已挂载）。
    /// 用于“只允许写外置盘”的功能：盘未挂载时保留该占位路径并由上层提示，
    /// 而不是回退到容量有限的内置系统盘。
    static func preferredExternalDirectory(_ subpath: String) -> URL {
        URL(fileURLWithPath: "/Volumes/\(preferredVolumeName)/\(islandDirectoryName)",
            isDirectory: true)
            .appendingPathComponent(subpath, isDirectory: true)
    }

    /// 外置子目录：优先当前实际扫描到的卷，否则用历史首选卷占位路径。
    static func externalDirectoryOrPreferred(_ subpath: String) -> URL {
        externalDirectory(subpath) ?? preferredExternalDirectory(subpath)
    }

    /// 仅供测试/设置页在卷挂载状态变化后强制重新扫描。
    static func invalidateExternalRootCache() {
        cacheLock.lock()
        cache.resolved = nil
        cacheLock.unlock()
    }

    // MARK: - 外部可执行文件

    /// 按优先级查找命令行工具：App 包内 → 外置 `DynamicIsland/bin` → Homebrew → /usr/local。
    static func bundledTool(named name: String,
                           resourcePath: String? = Bundle.main.resourcePath) -> URL? {
        var candidates: [String] = []
        if let resourcePath, !resourcePath.isEmpty {
            candidates.append((resourcePath as NSString).appendingPathComponent(name))
        }
        if let bin = externalIslandRoot()?
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent(name) {
            candidates.append(bin.path)
        }
        candidates.append("/opt/homebrew/bin/\(name)")
        candidates.append("/usr/local/bin/\(name)")

        let fm = FileManager.default
        return candidates.first { fm.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }
}
