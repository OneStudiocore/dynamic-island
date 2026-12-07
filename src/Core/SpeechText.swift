import Foundation

/// 语音播报前的纯文本清洗；不依赖音频服务，便于独立测试。
enum SpeechText {
    static func plain(_ raw: String) -> String {
        var s = raw
        // 代码块整段跳过，包括模型中途断流造成的未闭合代码块。
        while let a = s.range(of: "```") {
            if let b = s.range(of: "```", range: a.upperBound..<s.endIndex) {
                s.removeSubrange(a.lowerBound..<b.upperBound)
            } else {
                s.removeSubrange(a.lowerBound..<s.endIndex)
            }
        }
        s = s.replacingOccurrences(of: "`", with: "")
        s = s.replacingOccurrences(of: "(?m)^#{1,6}\\s*", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?m)^\\s*[-*+]\\s+", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?m)^\\s*>\\s?", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\*\\*([^*]+)\\*\\*", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\*([^*]+)\\*", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "https?://\\S+", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n{2,}", with: "。", options: .regularExpression)
        s = s.replacingOccurrences(of: "\n", with: "，")
        s = s.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasSuffix("，") { s.removeLast() }
        if s.count > 800 {
            let cut = s.index(s.startIndex, offsetBy: 800)
            s = String(s[..<cut]) + "……后面还有，看屏幕吧。"
        }
        return s
    }
}

/// 本地记忆的关键词相关性与时间衰减计分。
enum MemoryRanker {
    static func inverseDocumentFrequency(documentCount: Int, postingCount: Int) -> Double {
        let n = Double(documentCount)
        let df = Double(postingCount)
        return log(1 + (n - df + 0.5) / (df + 0.5))
    }

    static func relevance(termFrequency: Int, documentLength: Int, tokenLength: Int,
                          inverseDocumentFrequency: Double) -> Double {
        let length = max(1, documentLength)
        let norm = Double(termFrequency) / (Double(length) + 1)
        let tokenWeight = tokenLength >= 2 ? 1.0 : 0.35
        return inverseDocumentFrequency * (0.4 + norm * 12) * tokenWeight
    }

    static func applyingRecency(to score: Double, ageInDays: Double) -> Double {
        let recency = max(0, 1 - ageInDays / 30)
        return score * (1 + 0.15 * recency)
    }
}
