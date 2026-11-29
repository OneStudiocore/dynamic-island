import Foundation

// MARK: - 界面文案（中 / 英 / 日）

/// 以中文原文为 key，查当前语言的译法；查不到就原样返回中文，所以任何没翻译的地方
/// 也不会变成乱码或空字符串。
enum L10n {
    /// 当前界面语言代码：zh / en / ja ……（跟随向导里选的「语言」）
    static var lang: String =
        UserDefaults.standard.string(forKey: "locale.lang") ?? "zh"

    static func reload() {
        lang = UserDefaults.standard.string(forKey: "locale.lang") ?? "zh"
    }

    static func t(_ key: String) -> String {
        switch lang {
        case "zh": return key
        case "en": return en[key] ?? key
        case "ja": return ja[key] ?? key
        default: return key
        }
    }

    // 英文表
    static let en: [String: String] = Dictionary(L10nEN.table, uniquingKeysWith: { a, _ in a })
    // 日文表
    static let ja: [String: String] = Dictionary(L10nJA.table, uniquingKeysWith: { a, _ in a })

    /// 城市名映射（只收向导会自动设置的那几个）
    static let cityEN: [String: String] = [
        "沈阳": "Shenyang", "纽约": "New York", "东京": "Tokyo", "首尔": "Seoul",
        "伦敦": "London", "巴黎": "Paris", "柏林": "Berlin", "莫斯科": "Moscow",
        "马德里": "Madrid", "罗马": "Rome", "渥太华": "Ottawa", "悉尼": "Sydney",
        "圣保罗": "São Paulo", "新德里": "New Delhi", "新加坡": "Singapore",
        "曼谷": "Bangkok", "迪拜": "Dubai", "香港": "Hong Kong", "台北": "Taipei",
        "澳门": "Macau", "奥克兰": "Auckland", "墨西哥城": "Mexico City",
        "开罗": "Cairo", "约翰内斯堡": "Johannesburg"
    ]
    static let cityJA: [String: String] = [
        "沈阳": "瀋陽", "纽约": "ニューヨーク", "东京": "東京", "首尔": "ソウル",
        "伦敦": "ロンドン", "巴黎": "パリ", "柏林": "ベルリン", "莫斯科": "モスクワ",
        "马德里": "マドリード", "罗马": "ローマ", "渥太华": "オタワ", "悉尼": "シドニー",
        "圣保罗": "サンパウロ", "新德里": "ニューデリー", "新加坡": "シンガポール",
        "曼谷": "バンコク", "迪拜": "ドバイ", "香港": "香港", "台北": "台北",
        "澳门": "マカオ", "奥克兰": "オークランド", "墨西哥城": "メキシコシティ",
        "开罗": "カイロ", "约翰内斯堡": "ヨハネスブルグ"
    ]
    static func city(_ name: String) -> String {
        switch lang {
        case "en": return cityEN[name] ?? name
        case "ja": return cityJA[name] ?? name
        default: return name
        }
    }
}

/// 界面里所有需要翻译的文案都走这里：`Text(L("还没有待办"))`
func L(_ key: String) -> String { L10n.t(key) }
