import AppKit
import ApplicationServices

/// QuickTime Player 不往系统「正在播放」上报（MediaRemote 查出来是空的）。
/// 但它是个原生 App，播放控件本身就是系统滑块：当前秒数、总时长都挂在
/// AXSlider 上，直接读就准，不用截屏，也不用屏幕录制权限。
final class QuickTimeNowPlaying {
    static let shared = QuickTimeNowPlaying()

    struct Snapshot {
        var title: String
        var elapsed: Double
        var duration: Double
        var playing: Bool
    }

    private var cachedPID: pid_t?
    private var last: Snapshot?
    private var lastStamp: Date?
    /// 连续读不到滑块（用户把文稿关掉了）就清空，别留一个幽灵曲目
    private var misses = 0

    var isTrusted: Bool { AXIsProcessTrusted() }

    func fetch() -> Snapshot? {
        guard AXIsProcessTrusted() else { return advanceCached() }
        guard let app = runningApp() else {
            last = nil
            lastStamp = nil
            misses = 0
            return nil
        }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        guard let windows = attr(axApp, kAXWindowsAttribute) as? [AXUIElement], let win = windows.first else {
            return missAndMaybeClear()
        }

        var timeline: AXUIElement?
        var played: AXUIElement?
        var depthGuard = 0
        walk(win, depth: 0, guard: &depthGuard) { el, role, desc in
            if role == "AXSlider" {
                if desc.contains("时间线") || desc.contains("timeline") { timeline = el }
                else if desc.contains("音量") { /* 音量滑块，不用 */ }
                else if timeline == nil, let maxV = number(el, kAXMaxValueAttribute), maxV > 5 { timeline = el }
            } else if role == "AXCheckBox", desc.contains("播放") || desc.contains("play") {
                played = el
            }
        }

        guard let timeline,
              let duration = number(timeline, kAXMaxValueAttribute), duration > 0.5 else {
            return missAndMaybeClear()
        }
        misses = 0
        let elapsed = min(max(number(timeline, kAXValueAttribute) ?? 0, 0), duration)
        // 播放/暂停复选框：1 表示在播。读不到就按「秒数在动」判断
        var playing = (number(played, kAXValueAttribute) ?? 1) >= 1
        if let last, abs(elapsed - last.elapsed) < 0.05, let stamp = lastStamp,
           Date().timeIntervalSince(stamp) > 2, last.duration == duration, last.title == docTitle(win) {
            playing = false
        }

        let rawTitle = docTitle(win)
        let snap = Snapshot(title: rawTitle, elapsed: elapsed, duration: duration, playing: playing)
        last = snap
        lastStamp = Date()
        return snap
    }

    private func missAndMaybeClear() -> Snapshot? {
        misses += 1
        if misses >= 8 {
            last = nil
            lastStamp = nil
            misses = 0
            return nil
        }
        return advanceCached()
    }

    /// 控件自动隐藏后读不到树，就按墙钟继续走，别让进度条停住或回零
    private func advanceCached() -> Snapshot? {        guard var snap = last, let stamp = lastStamp else { return nil }
        if snap.playing {
            snap.elapsed = min(snap.elapsed + Date().timeIntervalSince(stamp), snap.duration)
        }
        last = snap
        lastStamp = Date()
        return snap
    }

    // MARK: - 找进程与窗口标题

    private func runningApp() -> NSRunningApplication? {
        if let pid = cachedPID, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated {
            return app
        }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.QuickTimePlayerX").first else {
            cachedPID = nil
            return nil
        }
        cachedPID = app.processIdentifier
        return app
    }

    private func docTitle(_ win: AXUIElement) -> String {
        var title = (attr(win, kAXTitleAttribute) as? String) ?? ""
        if title.isEmpty, let children = attr(win, kAXChildrenAttribute) as? [AXUIElement] {
            for child in children {
                if let t = attr(child, kAXTitleAttribute) as? String, !t.isEmpty { title = t; break }
                if let v = attr(child, kAXValueAttribute) as? String, !v.isEmpty { title = v; break }
            }
        }
        title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        for ext in [".mp3", ".m4a", ".wav", ".aiff", ".aif", ".mp4", ".mov", ".flac", ".caf"] {
            if title.lowercased().hasSuffix(ext) { title = String(title.dropLast(ext.count)) }
        }
        return title.isEmpty ? "QuickTime" : title
    }

    // MARK: - AX 遍历

    private func walk(_ el: AXUIElement, depth: Int, guard depthGuard: inout Int,
                      visit: (AXUIElement, String, String) -> Void) {
        if depth > 6 { return }
        depthGuard += 1
        if depthGuard > 400 { return }
        let role = (attr(el, kAXRoleAttribute) as? String) ?? ""
        let desc = (attr(el, kAXDescriptionAttribute) as? String) ?? ""
        if !role.isEmpty { visit(el, role, desc) }
        if let kids = attr(el, kAXChildrenAttribute) as? [AXUIElement] {
            for kid in kids { walk(kid, depth: depth + 1, guard: &depthGuard, visit: visit) }
        }
    }

    private func number(_ el: AXUIElement?, _ name: String) -> Double? {
        guard let el, let raw = attr(el, name) else { return nil }
        if let n = raw as? NSNumber { return n.doubleValue }
        if let s = raw as? String { return Double(s) }
        return nil
    }

    private func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
        return value
    }
}
