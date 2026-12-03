import Foundation

/// 版本号比较：只认数字段，允许 v 前缀，缺失段按 0 补齐。
enum VersionCompare {

    static func parts(_ raw: String) -> [Int] {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        return s.split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
    }

    /// remote 比 current 新才算有更新
    static func isNewer(_ remote: String, than current: String) -> Bool {
        let a = parts(remote)
        let b = parts(current)
        let n = max(a.count, b.count)
        for i in 0..<n {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}
