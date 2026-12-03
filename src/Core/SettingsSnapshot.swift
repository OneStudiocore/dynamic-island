import Foundation

/// 设置的导出 / 恢复。
///
/// 只认这几个前缀下的键，其他（比如最近一次窗口位置、内部标记）不带走，
/// 这样「恢复设置」不会顺手把别人的使用记录也灌回来。
/// 值只接受 JSON 能表示的类型，其余一律丢弃——UserDefaults 里偶尔会混进
/// NSFont 之类的对象，导出时必须挡掉，否则整个包都坏了。
enum SettingsSnapshot {

    static let prefixes = ["ui.", "tune.", "ai.", "hud.", "live.", "hotkey.",
                           "dnd.", "weather.", "locale.", "extensions.", "chat."]

    static func isSettingKey(_ key: String) -> Bool {
        prefixes.contains { key.hasPrefix($0) }
    }

    static func export(from defaults: UserDefaults) -> [String: Any] {
        var out: [String: Any] = [:]
        for (key, value) in defaults.dictionaryRepresentation() where isSettingKey(key) {
            if let clean = jsonSafe(value) { out[key] = clean }
        }
        return out
    }

    static func encode(_ values: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: values,
                                    options: [.prettyPrinted, .sortedKeys])
    }

    static func decode(_ data: Data) -> [String: Any]? {
        guard let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else { return nil }
        return dict
    }

    @discardableResult
    static func write(_ values: [String: Any], to defaults: UserDefaults) -> Int {
        var count = 0
        for (key, value) in values where isSettingKey(key) {
            guard let clean = jsonSafe(value) else { continue }
            defaults.set(clean, forKey: key)
            count += 1
        }
        return count
    }

    /// UserDefaults 的数组可能是 [Any]，递归清一遍；不认识的类型返回 nil
    static func jsonSafe(_ value: Any) -> Any? {
        switch value {
        case let v as String: return v
        case let v as Bool: return v
        case let v as Int: return v
        case let v as Double: return v
        case let v as [Any]:
            let cleaned = v.compactMap { jsonSafe($0) }
            return cleaned.count == v.count ? cleaned : nil
        case let v as [String: Any]:
            var out: [String: Any] = [:]
            for (k, raw) in v {
                guard let clean = jsonSafe(raw) else { return nil }
                out[k] = clean
            }
            return out
        default:
            return nil
        }
    }
}
