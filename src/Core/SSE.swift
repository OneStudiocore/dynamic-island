import Foundation

/// OpenAI 兼容 SSE 的最小解析器。
///
/// 只认 `data:` 行：`data: [DONE]` 是结束，其余当作 JSON。空行和注释行
/// （`:` 开头的心跳）都忽略。解析出错时返回 nil 而不是抛异常——流里混进
/// 半行被切断的 JSON 是常态，跳过它继续往下读才是对的。
enum SSE {

    enum Piece: Equatable {
        case json(String)
        case done
        case ignore
    }

    static func parse(_ line: String) -> Piece {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:") else { return .ignore }
        let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return .done }
        if payload.isEmpty { return .ignore }
        return .json(payload)
    }

    /// 从一段 chat.completion.chunk 里取正文增量；换行符要保留（代码块靠它）
    static func delta(inJSON json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let first = choices.first,
              let delta = first["delta"] as? [String: Any],
              let content = delta["content"] as? String,
              !content.isEmpty else { return nil }
        return content
    }
}
