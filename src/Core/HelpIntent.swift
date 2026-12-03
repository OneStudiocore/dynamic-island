import Foundation

// MARK: - 功能导航意图

/// 把「XX 在哪」变成设置页跳转。逻辑放在 Core 里，方便测试。
enum HelpIntent {
    /// 每个设置页的中文关键词（用于提示模型，以及模型没给指令时兜底）
    static let keywords: [String: [String]] = [
        "general": ["通用", "开机", "启动", "语言", "快捷键", "菜单栏图标", "权限", "备份", "恢复"],
        "tuning": ["精细调节", "动画", "圆角", "模糊", "阴影", "透明度", "手感", "速度"],
        "appearance": ["外观", "尺寸", "宽度", "高度", "颜色", "主题", "刘海", "圆角"],
        "tabs": ["页签", "标签", "标签页", "面板顺序", "隐藏页"],
        "toolbar": ["顶部工具栏", "工具栏", "按钮", "图标"],
        "widgets": ["主页组件", "小组件", "组件", "天气", "番茄钟", "剪贴板", "音乐"],
        "pet": ["桌宠", "宠物", "小猫", "走路", "大小", "掉落"],
        "ai": ["本地 AI", "本地模型", "Ollama", "模型", "推理", "上下文"],
        "cloudAI": ["云端", "云端 AI", "API Key", "密钥", "DeepSeek", "OpenAI"],
        "storage": ["笔记", "暂存", "剪贴板历史", "存储", "清理", "导出"],
        "help": ["排查", "帮助", "故障", "修复", "体检", "报错"],
        "about": ["检查更新", "更新", "版本", "升级", "自动更新"]
    ]

    /// 模型输出里的跳转指令，例如 `[OPEN:appearance]`
    static func parseDirective(_ text: String) -> String? {
        let pattern = "\\[\\s*(?:OPEN|open)\\s*:\\s*([a-zA-Z]+)\\s*\\]"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let m = re.firstMatch(in: text, range: range), m.numberOfRanges > 1 else { return nil }
        let raw = ns.substring(with: m.range(at: 1)).lowercased()
        return keywords.keys.contains(raw) ? raw : nil
    }

    /// DeepSeek R1 会先吐一段思考，再给正式回答；只留 </think> 之后的部分
    static func finalAnswer(_ text: String) -> String {
        guard let r = text.range(of: "</think>") else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return String(text[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func stripDirective(_ text: String) -> String {
        var out = text
        for pattern in ["\\[\\s*(?:OPEN|open)\\s*:\\s*[a-zA-Z]+\\s*\\]",
                        "【\\s*(?:OPEN|open)\\s*:\\s*[a-zA-Z]+\\s*】"] {
            out = out.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 这条回复里是否已经出现了正式答案（DeepSeek 先思考，`</think>` 之后才算答案）
    static func hasAnswer(_ text: String) -> Bool {
        text.contains("</think>")
    }

    /// 用户这句话像不像在报故障（而不是问功能在哪）。命中就直接走体检 + 源码排查。
    static let troubleWords = [
        "崩溃", "闪退", "卡顿", "卡住", "卡一下", "掉帧", "抖动", "没反应", "无响应",
        "不动", "打不开", "开不了", "用不了", "不能用", "报错", "错误", "失败",
        "异常", "坏了", "白条", "黑屏", "发热", "重启", "修复", "排查", "体检", "bug"
    ]

    static func looksLikeTrouble(_ query: String) -> Bool {
        let q = query.lowercased()
        return troubleWords.contains { q.contains($0) }
    }

    /// 模型没给指令、或模型不可用时的兜底：按关键词命中数挑一页
    static func localMatch(_ query: String) -> String? {
        let q = query.lowercased()
        var best: (raw: String, score: Int)?
        for (raw, words) in keywords {
            var score = 0
            for w in words {
                if q.contains(w.lowercased()) {
                    score += max(1, w.count)
                }
            }
            if let b = best, b.score >= score { continue }
            if score > 0 { best = (raw, score) }
        }
        return best?.raw
    }

    /// 给模型看的设置页地图
    static func mapText(_ titles: [String: String]) -> String {
        keywords.keys.sorted().compactMap { raw in
            guard let title = titles[raw] else { return nil }
            let words = keywords[raw]?.prefix(6).joined(separator: "、") ?? ""
            return "- \(raw)：\(title)（\(words)）"
        }.joined(separator: "\n")
    }
}

// MARK: - 源码索引检索

/// 打包时会把 src 下所有 Swift 文件拼成 Resources/SourceIndex.txt。
/// 1.5B 模型的上下文塞不下 1.5MB 源码，所以按症状检索最相关的几段喂给它。
enum SourceDigest {
    struct Chunk {
        let path: String
        var score: Int = 0
    }

    static func split(_ index: String) -> [(path: String, body: String)] {
        var out: [(String, String)] = []
        var currentPath: String?
        var buffer: [String] = []
        func flush() {
            if let path = currentPath, !buffer.isEmpty {
                out.append((path, buffer.joined(separator: "\n")))
            }
            buffer.removeAll()
        }
        for line in index.components(separatedBy: "\n") {
            if line.hasPrefix("// ==== FILE: "), line.hasSuffix(" ====") {
                flush()
                currentPath = String(line.dropFirst("// ==== FILE: ".count).dropLast(" ====".count))
            } else {
                buffer.append(line)
            }
        }
        flush()
        return out
    }

    /// 词项：英文按单词，中文按 2 字滑窗（1.5B 对长句不敏感，短词命中更稳）
    static func terms(_ query: String) -> [String] {
        var out: [String] = []
        let latin = query.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 }
        out.append(contentsOf: latin)
        let cjk = query.filter { $0.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } }
        let chars = Array(cjk)
        if chars.count == 1 {
            out.append(String(chars))
        } else if chars.count >= 2 {
            for i in 0..<(chars.count - 1) { out.append(String(chars[i]) + String(chars[i + 1])) }
        }
        return Array(Set(out))
    }

    static func retrieve(index: String, query: String, fileLimit: Int = 3,
                         perFileBudget: Int = 1600, totalBudget: Int = 5200) -> String {
        let chunks = split(index)
        guard !chunks.isEmpty else { return "" }
        let ts = terms(query)
        guard !ts.isEmpty else { return "" }

        var scored: [(path: String, body: String, score: Int)] = []
        for c in chunks {
            let lowerBody = c.body.lowercased()
            var score = 0
            for t in ts {
                let n = lowerBody.components(separatedBy: t).count - 1
                score += min(n, 8)
                if c.path.lowercased().contains(t) { score += 6 }
            }
            if score > 0 { scored.append((c.path, c.body, score)) }
        }
        scored.sort { $0.score > $1.score }

        var out: [String] = []
        var used = 0
        for item in scored.prefix(fileLimit) {
            let body = item.body
            let lower = body.lowercased()
            var anchor: String.Index?
            for t in ts {
                if let r = lower.range(of: t) { anchor = r.lowerBound; break }
            }
            let start = anchor ?? body.startIndex
            let lowerBound = body.index(start, offsetBy: -500, limitedBy: body.startIndex) ?? body.startIndex
            let upperBound = body.index(start, offsetBy: perFileBudget, limitedBy: body.endIndex) ?? body.endIndex
            var excerpt = String(body[lowerBound..<upperBound])
            if lowerBound > body.startIndex { excerpt = "…\n" + excerpt }
            if upperBound < body.endIndex { excerpt += "\n…" }
            let block = "// ==== FILE: \(item.path) ====\n\(excerpt)"
            if used + block.count > totalBudget { break }
            out.append(block)
            used += block.count
        }
        return out.joined(separator: "\n\n")
    }
}
