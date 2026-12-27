import Foundation

/// 网页按钮走 DOM 点，不靠眼睛挑编号。
/// 苹果官网这种一屏上百个链接的页面，候选清单 40 条根本装不下目标，
/// 视觉模型只会复读页面文字；按文字直接找元素点，稳得多。
enum WebClick {
    /// 需要在 Safari「开发」菜单里勾上「允许从 Apple 事件执行 JavaScript」。
    static func click(text raw: String) -> String {
        let goalText = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard !goalText.isEmpty else { return "没有提供要点击的网页文字。" }

        // 用 JSON 编码生成 JS 字符串字面量，避免引号/换行/Unicode 行分隔符注入或语法错误。
        guard let goalLiteral = try? jsonStringLiteral(goalText) else {
            return "网页文字编码失败。"
        }

        let js = """
        (() => {
          const goal = \(goalLiteral).trim();
          if (!goal) return 'EMPTY';
          const norm = s => (s || '').replace(/\\s+/g, ' ').trim();
          const all = [...document.querySelectorAll('a, button, [role="button"], input[type="submit"], summary, [onclick]')];
          const visible = all.filter(e => {
            const r = e.getBoundingClientRect();
            const st = getComputedStyle(e);
            return r.width > 2 && r.height > 2 && st.visibility !== 'hidden' && st.display !== 'none';
          });
          const label = e => norm(e.innerText || e.value || e.getAttribute('aria-label') || e.title);
          let el = visible.find(e => label(e) === goal)
                || visible.find(e => label(e).toLowerCase() === goal.toLowerCase())
                || visible.find(e => label(e).includes(goal))
                || visible.find(e => goal.includes(label(e)) && label(e).length >= 2)
                || visible.find(e => norm(e.textContent).includes(goal));
          if (!el) {
            const near = visible.map(label).filter(Boolean).slice(0, 40);
            return 'NOT_FOUND total=' + visible.length + ' near=' + JSON.stringify(near);
          }
          el.scrollIntoView({block: 'center'});
          // 带回目标 href：分页“下一页”等同文案但目标 URL 不同，
          // 防循环守卫据此区分“真翻页”和“原地重复点同一个按钮”。
          const href = el.href || el.getAttribute('href') || '';
          el.click();
          return 'CLICKED ' + label(el).slice(0, 60) + ' || ' + href;
        })()
        """
        // 一次性随机临时文件，避免固定 /tmp 路径被预判或符号链接替换；执行完即删。
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("island-web-click-\(UUID().uuidString).js")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        do {
            try js.write(to: fileURL, atomically: true, encoding: .utf8)
        } catch {
            return "写入脚本失败：\(error.localizedDescription)"
        }
        let pathLiteral = appleScriptString(fileURL.path)

        let script = """
        set jsCode to (read POSIX file \(pathLiteral) as «class utf8»)
        tell application "Safari"
          if (count of windows) is 0 then return "NO_WINDOW"
          do JavaScript jsCode in current tab of front window
        end tell
        """
        var err: NSDictionary?
        let out = NSAppleScript(source: script)?.executeAndReturnError(&err)
        if let err {
            let code = err[NSAppleScript.errorNumber] as? Int ?? 0
            if code == -1723 || code == -1712 {
                return """
                Safari 没开「允许从 Apple 事件执行 JavaScript」：Safari 设置 → 开发（没这菜单先在「高级」里勾上显示）→ 勾选「允许从 Apple 事件执行 JavaScript」，然后再试一次。
                """
            }
            return "网页点击失败：\(err[NSAppleScript.errorMessage] as? String ?? "未知错误")"
        }
        let result = out?.stringValue ?? ""
        if result == "NO_WINDOW" { return "Safari 没有打开的窗口。" }
        if result.hasPrefix("NOT_FOUND") {
            return "页面上没找到写着「\(goalText)」的可点元素。候选（前 40 个）：\(result.replacingOccurrences(of: "NOT_FOUND ", with: ""))"
        }
        if result.hasPrefix("CLICKED") {
            let payload = String(result.dropFirst("CLICKED".count))
                .trimmingCharacters(in: .whitespaces)
            let parts = payload.components(separatedBy: " || ")
            let label = parts.first?.trimmingCharacters(in: .whitespaces) ?? payload
            let href = parts.count > 1
                ? parts.dropFirst().joined(separator: " || ").trimmingCharacters(in: .whitespaces)
                : ""
            if href.isEmpty {
                return "已按文字点击网页元素：\(label)"
            }
            return "已按文字点击网页元素：\(label) [web_target:\(href)]"
        }
        return "网页点击返回：\(result)"
    }

    /// 把 Swift 字符串编码成合法的 JSON（同时也是合法的 JS）字符串字面量，含首尾引号。
    private static func jsonStringLiteral(_ raw: String) throws -> String {
        let data = try JSONEncoder().encode(raw)
        guard let literal = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "WebClick", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "UTF-8 编码失败"])
        }
        return literal
    }

    /// AppleScript 字符串字面量转义：路径虽由本机生成，仍按不可信内容处理反斜杠与引号。
    private static func appleScriptString(_ raw: String) -> String {
        let escaped = raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
