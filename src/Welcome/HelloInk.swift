import Foundation

/// 官方开机 Hello 动画的逐语言数据：`SetupAssistantSupportUI.framework/Resources/Hello/<code>.json`。
/// 每个语言一个字：strokes → 若干笔 → 每笔若干段三次贝塞尔（p0…p3），
/// 每个控制点第四个数是半径（unitsPerEm 1000，即半径 0.034 em 就是半宽）。
/// 这些笔画在数据里就已经接好了（英文整个 hello 只有 2 笔），所以没有接缝，
/// 比按字形逐笔拼更接近开机动画本体。
enum HelloInk {
    struct Stroke {
        var points: [CGPoint]   // em 单位
        var radii: [CGFloat]    // em 单位
    }

    private static let dir = "/System/Library/PrivateFrameworks/SetupAssistantSupportUI.framework/Versions/A/Resources/Hello"
    private static var cache: [String: [Stroke]] = [:]

    static func strokes(code: String) -> [Stroke]? {
        if let hit = cache[code] { return hit.isEmpty ? nil : hit }
        let url = URL(fileURLWithPath: "\(dir)/\(code).json")
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = root["strokes"] as? [[[String: Any]]]
        else {
            cache[code] = []
            return nil
        }
        var out: [Stroke] = []
        for stroke in raw {
            var pts: [CGPoint] = []
            var rs: [CGFloat] = []
            for seg in stroke {
                guard let p0 = seg["p0"] as? [Double],
                      let p1 = seg["p1"] as? [Double],
                      let p2 = seg["p2"] as? [Double],
                      let p3 = seg["p3"] as? [Double] else { continue }
                let len = hypot(p3[0] - p0[0], p3[1] - p0[1])
                    + hypot(p1[0] - p0[0], p1[1] - p0[1])
                    + hypot(p2[0] - p1[0], p2[1] - p1[1])
                    + hypot(p3[0] - p2[0], p3[1] - p2[1])
                let steps = max(2, Int(len / 18))   // 每 18 个单位一点，够圆滑
                for k in (pts.isEmpty ? 0 : 1)...steps {
                    let t = CGFloat(k) / CGFloat(steps)
                    let mt = 1 - t
                    let w0 = mt * mt * mt, w1 = 3 * mt * mt * t, w2 = 3 * mt * t * t, w3 = t * t * t
                    let x = w0 * CGFloat(p0[0]) + w1 * CGFloat(p1[0]) + w2 * CGFloat(p2[0]) + w3 * CGFloat(p3[0])
                    let y = w0 * CGFloat(p0[1]) + w1 * CGFloat(p1[1]) + w2 * CGFloat(p2[1]) + w3 * CGFloat(p3[1])
                    let r = w0 * CGFloat(p0[3]) + w1 * CGFloat(p1[3]) + w2 * CGFloat(p2[3]) + w3 * CGFloat(p3[3])
                    pts.append(CGPoint(x: x / 1000, y: y / 1000))
                    rs.append(r / 1000)
                }
            }
            guard pts.count > 1 else { continue }
            out.append(Stroke(points: pts, radii: rs))
        }
        cache[code] = out
        return out.isEmpty ? nil : out
    }

    /// 文本 → 官方 JSON 语言代码；没有对应文件的返回 nil，退回字体逐字形渲染
    static func code(for text: String) -> String? {
        switch text {
        case "你好": return "zh_CN"
        case "こんにちは": return "ja"
        case "안녕하세요": return "ko"
        case "Bonjour": return "fr"
        case "Hallo": return "de"
        case "Hola": return "es"
        case "Ciao": return "it"
        case "Olá": return "pt_PT"
        case "Привет": return "ru"
        case "Привіт": return "uk"
        case "Γειά": return "el"
        case "Merhaba": return "tr"
        case "Hej": return "sv"
        case "Cześć": return "pl"
        case "Ahoj": return "cs"
        case "Bok": return "hr"
        case "Szia": return "hu"
        case "Halo": return "id"
        case "สวัสดี": return "th"
        case "שלום": return "he"
        case "नमस्ते": return "hi"
        case "Xin chào": return "vi"
        default: return nil
        }
    }
}
