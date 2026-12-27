import Foundation
import AppKit

/// 检查 GitHub Releases 的公开接口。只读，不自动替换。
/// 「软件更新」页负责呈现，下载与安装交给 UpdateWindow。
struct ReleaseAsset {
    var name: String
    var size: Int64
    var url: URL
    var digest: String?
}

struct UpdateInfo {
    var version: String       // 去掉 v 前缀
    var name: String
    var pageURL: URL
    var notes: String
    var publishedAt: Date?
    var dmg: ReleaseAsset?
    var isPrerelease: Bool
}

enum UpdateChecker {

    static let repo = "OneStudiocore/dynamic-island"
    /// 用于「预发布版本」一行跳转
    static var releasesPage: URL {
        URL(string: "https://github.com/\(repo)/releases")!
    }

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    enum Failure: LocalizedError {
        case network
        case badPayload
        var errorDescription: String? {
            switch self {
            case .network: return L("连不上 GitHub，检查一下网络")
            case .badPayload: return L("GitHub 返回的内容看不懂")
            }
        }
    }

    /// 是否连不上 / 解析失败都在这一个调用里体现，方便页面显示原因
    static func latest(includePrerelease: Bool = false) async throws -> UpdateInfo {
        let endpoint = includePrerelease
            ? "https://api.github.com/repos/\(repo)/releases?per_page=1"
            : "https://api.github.com/repos/\(repo)/releases/latest"
        guard let url = URL(string: endpoint) else { throw Failure.network }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { throw Failure.network }

        var obj: [String: Any]?
        if includePrerelease {
            if let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                obj = arr.first
            }
        } else {
            obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        guard let obj,
              let tag = obj["tag_name"] as? String,
              let html = obj["html_url"] as? String,
              let page = URL(string: html) else { throw Failure.badPayload }

        var version = tag
        while version.hasPrefix("v") || version.hasPrefix("V") { version.removeFirst() }
        let notes = (obj["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        var published: Date?
        if let s = obj["published_at"] as? String {
            published = ISO8601DateFormatter().date(from: s)
        }
        var dmg: ReleaseAsset?
        if let assets = obj["assets"] as? [[String: Any]] {
            let candidates = assets.compactMap { a -> ReleaseAsset? in
                guard let name = a["name"] as? String,
                      let size = a["size"] as? Int64,
                      let raw = a["browser_download_url"] as? String,
                      let u = URL(string: raw) else { return nil }
                return ReleaseAsset(name: name, size: size, url: u,
                                    digest: a["digest"] as? String)
            }
            // 优先 {当前名字}-x.y.dmg；退而求其次任意 .dmg
            dmg = candidates.first { $0.name.lowercased().hasSuffix(".dmg") && $0.name.contains(version) }
                ?? candidates.first { $0.name.lowercased().hasSuffix(".dmg") }
        }

        return UpdateInfo(version: version,
                          name: (obj["name"] as? String) ?? "v\(version)",
                          pageURL: page,
                          notes: String(notes.prefix(2600)),
                          publishedAt: published,
                          dmg: dmg,
                          isPrerelease: (obj["prerelease"] as? Bool) ?? false)
    }

    static var autoCheckEnabled: Bool {
        (UserDefaults.standard.object(forKey: "update.auto") as? Bool) ?? true
    }

    static var includePrereleaseEnabled: Bool {
        UserDefaults.standard.bool(forKey: "update.prerelease")
    }

}

// MARK: - 体积格式化

enum ByteSize {
    static func human(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "" }
        let fmt = ByteCountFormatter()
        fmt.countStyle = .file
        fmt.allowedUnits = bytes >= 1_000_000_000 ? [.useGB] : [.useMB]
        fmt.includesUnit = true
        return fmt.string(fromByteCount: bytes)
    }
}
