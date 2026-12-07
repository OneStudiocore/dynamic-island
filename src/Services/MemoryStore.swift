import Foundation
import CryptoKit

/// 本地长期记忆：把聊过的问答、写过的笔记切成条目，
/// 每次提问先做一次关键词检索，把相关的几条塞回上下文。
///
/// 纯本地、纯字符串算法（中文按字二元组切），不需要向量库，
/// 也不依赖任何外部模型，装完就能用；量大到几万条再考虑上 embedding。
@MainActor
final class MemoryStore: ObservableObject {

    static let shared = MemoryStore()

    struct Doc: Codable {
        var id: String
        var text: String
        /// chat / note
        var source: String
        var date: Date
    }

    @Published private(set) var docs: [Doc] = []
    @Published private(set) var lastBuilt = Date.distantPast
    /// 设置页里试搜用的输入
    @Published var previewQuery: String = ""

    /// 总开关
    @Published var enabled: Bool = {
        let d = UserDefaults.standard.object(forKey: "memory.enabled") as? Bool
        return d ?? true
    }() {
        didSet { UserDefaults.standard.set(enabled, forKey: "memory.enabled") }
    }

    /// 每次带几条记忆进上下文
    @Published var topK: Int = {
        let v = UserDefaults.standard.integer(forKey: "memory.topK")
        return v > 0 ? v : 3
    }() {
        didSet { UserDefaults.standard.set(topK, forKey: "memory.topK") }
    }

    private var index: [String: [Int: Int]] = [:]   // token → (docIdx: tf)
    private var docLen: [Int] = []
    private var dirty = true
    private let cap = 6000

    private var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DynamicIsland", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("memory.json")
    }

    private init() { load() }

    // MARK: 存取

    func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([Doc].self, from: data) else { return }
        docs = list
        dirty = true
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(docs) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: 写入

    /// 稳定 id：Swift 的 String.hashValue 每次进程启动都换种子，不能用来去重
    nonisolated static func stableID(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// 只有「真的说了点什么」的回复才值得记：整段标点/空白的不算
    nonisolated static func meaningful(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || ($0.value >= 0x4E00 && $0.value <= 0x9FFF)
        }
        return letters.count >= 6
    }

    func remember(question: String, answer: String) {
        guard enabled else { return }
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let a = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 4, a.count >= 8, !a.hasPrefix("（"), Self.meaningful(a) else { return }
        let text = "问：\(q)\n答：\(String(a.prefix(600)))"
        add(Doc(id: "chat-" + Self.stableID(text), text: text, source: "chat", date: Date()))
    }

    func rememberNote(_ text: String, id: String) {
        guard enabled else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 6 else { return }
        let docID = "note-" + id
        if let i = docs.firstIndex(where: { $0.id == docID }) {
            docs[i].text = t
            docs[i].date = Date()
        } else {
            add(Doc(id: docID, text: t, source: "note", date: Date()))
        }
    }

    private func add(_ doc: Doc) {
        if let i = docs.firstIndex(where: { $0.id == doc.id }) {
            docs[i] = doc
        } else {
            docs.append(doc)
        }
        if docs.count > cap {
            // 砍最老的，但保留笔记（笔记是用户主动写的）
            let overflow = docs.count - cap
            var removed = 0
            docs.removeAll { d in
                guard removed < overflow, d.source == "chat" else { return false }
                removed += 1
                return true
            }
        }
        dirty = true
        save()
    }

    func forgetAll() {
        docs = []
        index = [:]
        docLen = []
        dirty = true
        save()
    }

    var summary: String {
        let chats = docs.filter { $0.source == "chat" }.count
        let notes = docs.filter { $0.source == "note" }.count
        return "\(chats) 条对话 · \(notes) 条笔记"
    }

    // MARK: 检索

    /// 中文按「单字 + 相邻二元组」切；英文按词
    nonisolated static func tokens(_ text: String) -> [String] {
        let lower = text.lowercased()
        var out: [String] = []
        var latin = ""
        var hanRun: [Character] = []

        func flushLatin() {
            if latin.count >= 2 { out.append(latin) }
            latin = ""
        }
        func flushHan() {
            if !hanRun.isEmpty {
                for c in hanRun { out.append(String(c)) }
                if hanRun.count >= 2 {
                    for i in 0..<(hanRun.count - 1) {
                        out.append(String(hanRun[i]) + String(hanRun[i + 1]))
                    }
                }
                hanRun.removeAll()
            }
        }

        for ch in lower {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                flushHan()
                latin.append(ch)
            } else if ch.unicodeScalars.first.map({ $0.value >= 0x4E00 && $0.value <= 0x9FFF }) == true {
                flushLatin()
                hanRun.append(ch)
            } else {
                flushLatin()
                flushHan()
            }
        }
        flushLatin()
        flushHan()
        return out
    }

    private func rebuildIndexIfNeeded() {
        guard dirty else { return }
        index.removeAll(keepingCapacity: true)
        docLen = Array(repeating: 1, count: docs.count)
        for (i, doc) in docs.enumerated() {
            let ts = Self.tokens(doc.text)
            docLen[i] = max(1, ts.count)
            var tf: [String: Int] = [:]
            for t in ts { tf[t, default: 0] += 1 }
            for (t, n) in tf { index[t, default: [:]][i] = n }
        }
        dirty = false
        lastBuilt = Date()
    }

    struct Hit {
        let doc: Doc
        let score: Double
    }

    func search(_ query: String, topK: Int? = nil) -> [Hit] {
        guard enabled, !docs.isEmpty else { return [] }
        rebuildIndexIfNeeded()
        let limit = topK ?? self.topK
        let qTokens = Array(Set(Self.tokens(query))).filter { $0.count > 0 }
        guard !qTokens.isEmpty else { return [] }

        var scores: [Int: Double] = [:]
        for t in qTokens {
            guard let posting = index[t] else { continue }
            let idf = MemoryRanker.inverseDocumentFrequency(documentCount: docs.count,
                                                            postingCount: posting.count)
            // 单字权重低一些，二元组更准
            for (i, tf) in posting {
                scores[i, default: 0] += MemoryRanker.relevance(
                    termFrequency: tf,
                    documentLength: docLen[i],
                    tokenLength: t.count,
                    inverseDocumentFrequency: idf
                )
            }
        }
        guard !scores.isEmpty else { return [] }

        // 时间近的稍微靠前：30 天内线性加分，最多 +15%
        let now = Date()
        let hits = scores.map { (i, s) -> Hit in
            let days = now.timeIntervalSince(docs[i].date) / 86400
            return Hit(doc: docs[i], score: MemoryRanker.applyingRecency(to: s, ageInDays: days))
        }
        return hits.sorted { $0.score > $1.score }.prefix(limit).map { $0 }
    }

    /// 检索结果拼成一段可注入的文字
    func contextBlock(for query: String, charLimit: Int = 900) -> String {
        let hits = search(query)
        guard !hits.isEmpty else { return "" }
        var parts: [String] = ["【你记得的相关旧事（来自用户自己的历史，仅供参考，别硬套）】"]
        var used = 0
        for h in hits {
            let snippet = h.doc.text.replacingOccurrences(of: "\n", with: " ")
            let piece = "· " + (snippet.count > 220 ? String(snippet.prefix(220)) + "…" : snippet)
            if used + piece.count > charLimit { break }
            parts.append(piece)
            used += piece.count
        }
        guard parts.count > 1 else { return "" }
        return parts.joined(separator: "\n")
    }

    /// 启动时把历史会话和笔记灌一遍（幂等，同 id 覆盖）
    func backfill(sessions: [[(q: String, a: String)]], notes: [(id: String, text: String)]) {
        guard enabled else { return }
        for pair in sessions.joined() {
            let q = pair.q.trimmingCharacters(in: .whitespacesAndNewlines)
            let a = pair.a.trimmingCharacters(in: .whitespacesAndNewlines)
            guard q.count >= 4, a.count >= 8, !a.hasPrefix("（"), Self.meaningful(a) else { continue }
            let docID = "chat-" + Self.stableID("问：\(q)\n答：\(String(a.prefix(600)))")
            if !docs.contains(where: { $0.id == docID }) {
                docs.append(Doc(id: docID,
                                text: "问：\(q)\n答：\(String(a.prefix(600)))",
                                source: "chat", date: Date()))
            }
        }
        for n in notes { rememberNote(n.text, id: n.id) }
        dirty = true
        save()
    }
}
