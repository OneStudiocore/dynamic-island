import Foundation
import AppKit

/// 应用内检查更新：只读 GitHub Releases 的公开接口，不下载、不自动替换。
/// 查到新版本就把版本号、说明和下载页交给用户，剩下由浏览器或 Homebrew 接手。
struct UpdateInfo {
    var version: String       // 去掉 v 前缀
    var pageURL: URL
    var notes: String
    var publishedAt: Date?
}

enum UpdateChecker {

    static let repo = "OneStudiocore/dynamic-island"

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

    static func latest() async throws -> UpdateInfo {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            throw Failure.network
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { throw Failure.network }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = obj["tag_name"] as? String,
              let html = obj["html_url"] as? String,
              let page = URL(string: html) else { throw Failure.badPayload }
        var version = tag
        if version.hasPrefix("v") { version.removeFirst() }
        let notes = (obj["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var published: Date?
        if let s = obj["published_at"] as? String {
            published = ISO8601DateFormatter().date(from: s)
        }
        return UpdateInfo(version: version, pageURL: page,
                          notes: String(notes.prefix(600)), publishedAt: published)
    }

    /// 手动检查：新版本弹窗，已是最新也给一句话，失败说原因
    static func checkManually() {
        Task { @MainActor in
            do {
                let info = try await latest()
                if VersionCompare.isNewer(info.version, than: currentVersion) {
                    let alert = NSAlert()
                    alert.messageText = L("有新版本 \(info.version)")
                    alert.informativeText = info.notes.isEmpty
                        ? L("当前 \(currentVersion)，可以升级了。")
                        : L("当前 \(currentVersion)。") + "\n\n" + info.notes
                    alert.addButton(withTitle: L("去下载"))
                    alert.addButton(withTitle: L("以后再说"))
                    if alert.runModal() == .alertFirstButtonReturn {
                        NSWorkspace.shared.open(info.pageURL)
                    }
                } else {
                    let alert = NSAlert()
                    alert.messageText = L("已经是最新版本")
                    alert.informativeText = L("当前 \(currentVersion)。")
                    alert.addButton(withTitle: L("好"))
                    alert.runModal()
                }
            } catch {
                let alert = NSAlert()
                alert.messageText = L("检查更新失败")
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: L("好"))
                alert.runModal()
            }
        }
    }
}
