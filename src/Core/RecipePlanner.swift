import Foundation

// MARK: - 自动化配方规划

/// 配方目前只做最安全的“文件夹整理”：先生成可预览的移动计划，
/// 用户确认并完成备份策略后，RecipeStore 才真正落盘。
enum RecipeCategory: String, Codable, CaseIterable, Equatable {
    case images
    case videos
    case audio
    case documents
    case archives
    case installers
    case code
    case other

    var title: String {
        switch self {
        case .images: return "图片"
        case .videos: return "视频"
        case .audio: return "音频"
        case .documents: return "文档"
        case .archives: return "压缩包"
        case .installers: return "安装包"
        case .code: return "代码"
        case .other: return "其他"
        }
    }

    static func classify(fileName: String) -> RecipeCategory {
        let ext = (fileName as NSString).pathExtension.lowercased()
        return classify(extension: ext)
    }

    static func classify(extension ext: String) -> RecipeCategory {
        let e = ext.lowercased()
        let sets: [(RecipeCategory, Set<String>)] = [
            (.images, ["png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "bmp", "tiff", "tif", "svg", "raw", "nef", "cr2"]),
            (.videos, ["mp4", "mov", "m4v", "avi", "mkv", "webm", "flv", "wmv", "mpeg", "mpg", "3gp"]),
            (.audio, ["mp3", "wav", "aac", "m4a", "flac", "ogg", "wma", "opus", "aiff", "ape"]),
            (.documents, ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "md", "rtf", "pages", "numbers", "key", "csv", "docm", "xlsm"]),
            (.archives, ["zip", "rar", "7z", "tar", "gz", "bz2", "xz"]),
            (.installers, ["dmg", "pkg", "exe", "msi", "ipa", "apk", "deb", "rpm"]),
            (.code, ["swift", "js", "ts", "jsx", "tsx", "py", "java", "kt", "go", "rs", "c", "h", "cpp", "hpp", "json", "html", "css", "yml", "yaml", "sh", "sql"])
        ]
        return sets.first(where: { $0.1.contains(e) })?.0 ?? .other
    }
}

enum RecipeStrategy: String, Codable, CaseIterable, Equatable {
    /// 图片/视频/文档……
    case category
    /// 图片/2026-12/……
    case categoryMonth
    /// 2026-12/……
    case month

    var title: String {
        switch self {
        case .category: return "按类型"
        case .categoryMonth: return "类型 + 月份"
        case .month: return "按月份"
        }
    }
}

struct RecipeMoveItem: Codable, Equatable, Identifiable {
    /// 源路径本身唯一；规划阶段同一个文件不会出现两次。
    var id: String { sourcePath }
    let sourcePath: String
    let destinationPath: String
    let category: String
    let month: String
    let bytes: Int64
}

struct RecipePlan: Codable, Equatable {
    var rootPath: String
    var strategy: RecipeStrategy
    var items: [RecipeMoveItem]
    var skippedHidden: Int
    var skippedDirectories: Int
    var skippedInPlace: Int
    var totalBytes: Int64
    var warnings: [String]

    var isEmpty: Bool { items.isEmpty }
}

enum RecipePlanError: LocalizedError, Equatable {
    case folderMissing
    case unsafeRoot(String)
    case noPermission

    var errorDescription: String? {
        switch self {
        case .folderMissing:
            return "文件夹不存在或已被移动。"
        case .unsafeRoot(let path):
            return "为避免误操作系统目录，不能整理 \(path)。请选择下载、桌面或某个具体资料文件夹。"
        case .noPermission:
            return "没有读取这个文件夹的权限，可在系统设置的「隐私与安全性 → 文件与文件夹」中允许。"
        }
    }
}

enum RecipePlanner {

    /// 不允许把整盘、用户主目录或系统目录作为整理根。
    static func isAllowedRoot(_ rawPath: String) -> Bool {
        let path = PathGuard.canonical(rawPath)
        let home = PathGuard.canonical(NSHomeDirectory())
        let blockedExact: Set<String> = [
            "/", "/Users", "/Applications", "/Library", "/System",
            "/usr", "/etc", "/bin", "/sbin", "/private", "/var",
            "/dev", "/cores", "/opt", home
        ]
        if blockedExact.contains(path) { return false }

        let blockedPrefixes = ["/System/", "/Library/", "/usr/", "/etc/", "/bin/", "/sbin/",
                               "/private/", "/var/", "/dev/", "/cores/"]
        return !blockedPrefixes.contains { path.hasPrefix($0) }
    }

    static func monthGroup(from date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> String {
        let c = calendar.dateComponents([.year, .month], from: date)
        let y = c.year ?? 1970
        let m = c.month ?? 1
        return String(format: "%04d-%02d", y, m)
    }

    static func destinationURL(fileName: String,
                               root: URL,
                               category: RecipeCategory,
                               month: String,
                               strategy: RecipeStrategy) -> URL {
        let folderParts: [String]
        switch strategy {
        case .category:
            folderParts = [category.title]
        case .categoryMonth:
            folderParts = [category.title, month]
        case .month:
            folderParts = [month]
        }
        var dir = root
        for part in folderParts {
            dir = dir.appendingPathComponent(part, isDirectory: true)
        }
        return dir.appendingPathComponent(fileName)
    }

    /// 若目标已被占用，在扩展名前追加 ` 1`、` 2`……
    static func uniqueDestination(_ desired: URL,
                                  source: URL,
                                  occupied: inout Set<String>,
                                  fileManager: FileManager = .default) -> URL {
        let fm = fileManager
        let ext = desired.pathExtension
        let base = desired.deletingPathExtension().lastPathComponent
        let parent = desired.deletingLastPathComponent()
        var candidate = desired
        var index = 1

        while true {
            let path = candidate.path
            let sameAsSource = fm.fileExists(atPath: path)
                && path == source.resolvingSymlinksInPath().path
            if !occupied.contains(path) && (sameAsSource || !fm.fileExists(atPath: path)) {
                occupied.insert(path)
                return candidate
            }

            let newName: String
            if ext.isEmpty {
                newName = "\(base) \(index)"
            } else {
                newName = "\(base) \(index).\(ext)"
            }
            candidate = parent.appendingPathComponent(newName)
            index += 1
        }
    }

    /// 只整理根目录顶层文件，不递归子文件夹；这样不会把用户已经分好的目录结构搅乱。
    static func makePlan(root rawPath: String,
                         strategy: RecipeStrategy,
                         fileManager: FileManager = .default,
                         calendar: Calendar = Calendar(identifier: .gregorian)) throws -> RecipePlan {
        let rootPath = PathGuard.canonical(rawPath)
        guard isAllowedRoot(rootPath) else { throw RecipePlanError.unsafeRoot(rootPath) }

        let root = URL(fileURLWithPath: rootPath, isDirectory: true)
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            throw RecipePlanError.folderMissing
        }

        let keys: [URLResourceKey] = [
            .isDirectoryKey, .isHiddenKey, .creationDateKey,
            .contentModificationDateKey, .fileSizeKey
        ]
        let entries: [URL]
        do {
            entries = try fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: keys,
                options: []
            )
        } catch {
            throw RecipePlanError.noPermission
        }

        var items: [RecipeMoveItem] = []
        var occupied = Set<String>()
        var skippedHidden = 0
        var skippedDirectories = 0
        var skippedInPlace = 0
        var totalBytes: Int64 = 0
        var warnings: [String] = []

        for url in entries {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isHidden == true || url.lastPathComponent.hasPrefix(".") {
                skippedHidden += 1
                continue
            }
            if values?.isDirectory == true {
                skippedDirectories += 1
                continue
            }

            let category = RecipeCategory.classify(fileName: url.lastPathComponent)
            let date = values?.creationDate ?? values?.contentModificationDate ?? Date()
            let month = monthGroup(from: date, calendar: calendar)
            let desired = destinationURL(fileName: url.lastPathComponent,
                                         root: root,
                                         category: category,
                                         month: month,
                                         strategy: strategy)
            let sourceCanonical = url.resolvingSymlinksInPath()
            if desired.resolvingSymlinksInPath().path == sourceCanonical.path {
                skippedInPlace += 1
                continue
            }

            let destination = uniqueDestination(desired,
                                                source: sourceCanonical,
                                                occupied: &occupied,
                                                fileManager: fileManager)
            let bytes = Int64(values?.fileSize ?? 0)
            totalBytes += bytes
            items.append(RecipeMoveItem(
                sourcePath: sourceCanonical.path,
                destinationPath: destination.path,
                category: category.title,
                month: month,
                bytes: bytes
            ))
        }

        if items.isEmpty {
            warnings.append("顶层没有需要移动的文件；子文件夹不会被递归整理。")
        } else if items.count > 500 {
            warnings.append("本次超过 500 个文件，建议先小范围试用或确认备份盘空间。")
        }

        return RecipePlan(
            rootPath: root.path,
            strategy: strategy,
            items: items,
            skippedHidden: skippedHidden,
            skippedDirectories: skippedDirectories,
            skippedInPlace: skippedInPlace,
            totalBytes: totalBytes,
            warnings: warnings
        )
    }
}
