import AppKit
import ApplicationServices

/// 汽水音乐、QQ 音乐这类播放器不往系统「正在播放」上报（MediaRemote 查到的是空的），
/// 只能从它们自己的界面里把正在放的那首歌读出来。用的是系统的无障碍接口，不需要屏幕录制。
final class AXNowPlaying {
    static let shared = AXNowPlaying()

    struct Snapshot {
        var title: String
        var artist: String
        var elapsed: Double = 0
        var duration: Double = 0
        var playing: Bool = true
        var bundleID: String = ""
        var platform: String = ""
        var artwork: NSImage?
    }

    /// 支持从界面读取的播放器（顺序即优先级）
    static let targets: [(bundle: String, name: String)] = [
        ("com.soda.music", "汽水音乐"),
        ("com.tencent.QQMusicMac", "QQ 音乐")
    ]

    struct TextNode {
        var value: String
        var frame: CGRect
        var order: Int
    }

    private var lastSeen: [String: (elapsed: Double, at: Date)] = [:]
    private var artCache: [String: NSImage] = [:]
    private var pending: Set<String> = []

    var isTrusted: Bool { AXIsProcessTrusted() }

    func requestTrust() {
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    /// 有没有上面这几个播放器正在开着（用来决定要不要去读界面）
    func playingApp() -> (app: NSRunningApplication, name: String)? {
        for target in Self.targets {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: target.bundle).first else { continue }
            if let snap = read(app: app, name: target.name), !snap.title.isEmpty {
                return (app, target.name)
            }
        }
        return nil
    }

    func fetch() -> Snapshot? {
        guard isTrusted else { return nil }
        for target in Self.targets {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: target.bundle).first else { continue }
            if let snap = read(app: app, name: target.name), !snap.title.isEmpty {
                return snap
            }
        }
        return nil
    }

    // MARK: - 读界面

    private func read(app: NSRunningApplication, name: String) -> Snapshot? {
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var nodes: [TextNode] = []
        var images: [(url: String, frame: CGRect)] = []
        var order = 0

        func collect(_ el: AXUIElement, _ depth: Int) {
            if depth > 22 || nodes.count > 600 { return }
            let role = attr(el, kAXRoleAttribute) as? String ?? ""
            if role == "AXStaticText" {
                let value = (attr(el, kAXValueAttribute) as? String) ?? ""
                if !value.isEmpty, let frame = frame(of: el) {
                    nodes.append(TextNode(value: value, frame: frame, order: order))
                    order += 1
                }
            } else if role == "AXImage" {
                if let raw = attr(el, "AXURL") {
                    let url = (raw as? URL)?.absoluteString ?? (raw as? String) ?? ""
                    if !url.isEmpty, let frame = frame(of: el) {
                        images.append((url, frame))
                    }
                }
            }
            if let kids = attr(el, kAXChildrenAttribute) as? [AXUIElement] {
                for kid in kids { collect(kid, depth + 1) }
            }
        }

        guard let windows = attr(axApp, kAXWindowsAttribute) as? [AXUIElement], !windows.isEmpty else { return nil }
        for window in windows.prefix(2) { collect(window, 0) }
        guard !nodes.isEmpty else { return nil }

        guard let parsed = parse(nodes, bundle: app.bundleIdentifier ?? "") else { return nil }

        var snap = Snapshot(title: parsed.title, artist: parsed.artist, bundleID: parsed.bundle, platform: name)
        snap.elapsed = parsed.elapsed
        snap.duration = parsed.duration
        snap.playing = isAdvancing(bundle: parsed.bundle, elapsed: parsed.elapsed)

        // 播放条左边那张封面：取标题左侧最近的一张图
        let titleFrame = parsed.titleFrame
        let near = images.filter { img in
            img.frame.minX < titleFrame.minX
                && titleFrame.minX - img.frame.maxX < 60
                && abs(img.frame.midY - titleFrame.midY) < 90
        }.sorted { abs($0.frame.midY - titleFrame.midY) < abs($1.frame.midY - titleFrame.midY) }.first
        if let near {
            snap.artwork = artwork(for: near.url)
        }
        return snap
    }

    /// 判断是不是真的在走：进度有没有往前挪
    private func isAdvancing(bundle: String, elapsed: Double) -> Bool {
        defer { lastSeen[bundle] = (elapsed, Date()) }
        guard let prev = lastSeen[bundle] else { return true }
        if abs(prev.elapsed - elapsed) < 0.01, Date().timeIntervalSince(prev.at) > 3.5 { return false }
        return true
    }

    /// AXURL 回来的是 CFURL，不是 String，得先桥接成 URL
    private func imageURL(_ el: AXUIElement) -> String? {
        guard let raw = attr(el, "AXURL") else { return nil }
        if let s = raw as? String, !s.isEmpty { return s }
        if let u = raw as? URL { return u.absoluteString }
        let text = "\(raw)"
        return text.hasPrefix("http") ? text : nil
    }

    /// 封面图缓存在本地，第一次拿到 URL 时下载，下一次轮询就用上了
    private func artwork(for url: String) -> NSImage? {
        if let cached = artCache[url] { return cached }
        guard !pending.contains(url), let u = URL(string: url) else { return nil }
        pending.insert(url)
        URLSession.shared.dataTask(with: u) { [weak self] data, _, _ in
            guard let self else { return }
            DispatchQueue.main.async {
                self.pending.remove(url)
                if let data, let img = NSImage(data: data) {
                    if self.artCache.count > 24 { self.artCache.removeAll() }
                    self.artCache[url] = img
                }
            }
        }.resume()
        return nil
    }

    // MARK: - 解析

    private struct Parsed {
        var title: String
        var artist: String
        var elapsed: Double
        var duration: Double
        var bundle: String
        var titleFrame: CGRect
    }

    private func parse(_ nodes: [TextNode], bundle: String) -> Parsed? {
        let timeRe = try? NSRegularExpression(pattern: "^\\s*(\\d{1,3}):(\\d{2})\\s*[/／·]\\s*(\\d{1,3}):(\\d{2})\\s*$")
        let singleRe = try? NSRegularExpression(pattern: "^\\s*(\\d{1,3}):(\\d{2})\\s*$")
        let ignore: Set<String> = ["VIP", ",", "，", "/", "·", "极高音质", "高音质", "标准音质", "无损音质", "音质"]

        func secs(_ m: NSTextCheckingResult?, _ s: String, _ i: Int, _ j: Int) -> Double? {
            guard let m, let r1 = Range(m.range(at: i), in: s), let r2 = Range(m.range(at: j), in: s),
                  let a = Double(s[r1]), let b = Double(s[r2]) else { return nil }
            return a * 60 + b
        }

        // 找到播放条里的「00:04 / 04:12」
        var anchorIndex: Int?
        var anchorNode: TextNode?
        var elapsed: Double = 0
        var duration: Double = 0
        for (i, node) in nodes.enumerated() {
            let s = node.value
            if let re = timeRe, let m = re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) {
                anchorIndex = i
                anchorNode = node
                elapsed = secs(m, s, 1, 2) ?? 0
                duration = secs(m, s, 3, 4) ?? 0
                break
            }
        }

        // 整条界面“最近一条”信息：汽水音乐播放条的两个时间是分开的两段文本
        if anchorIndex == nil {
            for (i, node) in nodes.enumerated() {
                let s = node.value
                guard let re = singleRe, let m = re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) else { continue }
                // 连续两段 mm:ss 才算播放条
                let next = nodes[(i + 1)...].first { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty && $0.frame.minY == node.frame.minY || abs($0.frame.minY - node.frame.minY) < 4 }
                if let next, let m2 = singleRe?.firstMatch(in: next.value, range: NSRange(location: 0, length: (next.value as NSString).length)) {
                    anchorIndex = i
                    elapsed = secs(m, s, 1, 2) ?? 0
                    duration = secs(m2, next.value, 1, 2) ?? 0
                    break
                }
            }
        }

        var candidates: [TextNode] = []
        if let anchorNode {
            // 只取「时间那一行」附近的文本：播放条的封面/歌名/歌手都挤在这一条里，
            // 上下的歌单行不会被误当成歌名（汽水音乐点开封面变大时尤其容易串）
            let band = nodes.filter { node in
                abs(node.frame.midY - anchorNode.frame.midY) < 80
                    && node.frame.minX > anchorNode.frame.minX - 400
                    && node.frame.minX < anchorNode.frame.minX + 420
            }
            candidates = band.sorted { $0.frame.minX < $1.frame.minX }
        } else {
            // 兜底：取窗口底部那一条里的文本
            let maxY = nodes.map { $0.frame.maxY }.max() ?? 0
            let band = nodes.filter { $0.frame.maxY > maxY - 140 && $0.frame.height >= 8 }
            candidates = Array(band.prefix(8))
        }

        let kept = candidates.filter { node in
            let t = node.value.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || ignore.contains(t) { return false }
            if node.value == anchorNode?.value { return false }
            if t.allSatisfy({ $0.isNumber }) { return false }
            if timeRe.map({ r in r.firstMatch(in: node.value, range: NSRange(location: 0, length: (node.value as NSString).length)) != nil }) ?? false {
                return false
            }
            return true
        }

        guard anchorNode != nil, let first = kept.first else { return nil }
        // 播放条是两行：第一行歌名，第二行歌手（有的平台把专辑跟在歌手后面）
        var rest = kept.dropFirst().filter { $0.frame.minY >= first.frame.minY + 5 }
        // 歌手下行如果还有第三行（专辑名），只取最靠近歌名的那一行
        if let firstLineY = rest.map({ $0.frame.minY }).min() {
            rest = rest.filter { abs($0.frame.minY - firstLineY) < 5 }
        }
        let sameLine = kept.dropFirst().filter { $0.frame.minY < first.frame.minY + 5 }
        var artist = ""
        var joinWithComma = false
        for node in (rest.isEmpty ? sameLine : rest) {
            let t = node.value.trimmingCharacters(in: .whitespaces)
            if t == "," || t == "，" || t == "、" {
                joinWithComma = !artist.isEmpty
                continue
            }
            if t.count > 40 { break }
            if t.allSatisfy({ $0.isNumber }) { continue }
            if artist.isEmpty {
                artist = t
            } else if joinWithComma {
                artist += ", " + t
                joinWithComma = false
            } else {
                artist += " " + t
            }
        }
        artist = artist.trimmingCharacters(in: .whitespaces)
        return Parsed(title: first.value.trimmingCharacters(in: .whitespaces),
                      artist: artist,
                      elapsed: elapsed,
                      duration: duration,
                      bundle: bundle,
                      titleFrame: first.frame)
    }

    // MARK: - AX helpers

    private func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func frame(of el: AXUIElement) -> CGRect? {
        var pos: CFTypeRef?
        var size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pos) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &size) == .success,
              let p = pos, let s = size,
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var sz = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(s as! AXValue, .cgSize, &sz)
        return CGRect(origin: point, size: sz)
    }
}
