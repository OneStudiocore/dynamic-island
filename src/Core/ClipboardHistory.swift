import Foundation

/// 剪贴板历史的纯规则：去重、截断、上限。
/// 放在 Core 里是为了能脱离 NSPasteboard 直接测——规则错了用户就会看到重复条目。
enum ClipboardHistory {

    static let snippetLimit = 400

    /// 新条目进来后得到的新列表
    static func merge(_ items: [String], new raw: String, maxCount: Int, dedupe: Bool) -> [String] {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return items }
        let snippet = String(text.prefix(snippetLimit))
        var list = items
        if dedupe {
            list.removeAll { $0 == snippet }
            if list.first != snippet { list.insert(snippet, at: 0) }
        } else {
            list.insert(snippet, at: 0)
        }
        let cap = max(1, maxCount)
        if list.count > cap { list.removeLast(list.count - cap) }
        return list
    }
}
