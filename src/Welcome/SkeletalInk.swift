import AppKit
import CoreText

/// Macintosh Skeletal 的 `strk` 表：每个字形的「笔顺 + 逐点半径」。
/// 苹果把连接规则也放在这里（joinsForward/joinsBackward、target/tangency、
/// attachmentRadiusScale），而不是靠轮廓。CFF 里那串坐标只是所有笔画首尾
/// 直接连成的一条折线，按它描边会多出一条横跨字形的假连接线。
enum SkeletalInk {
    struct Stroke {
        var points: [CGPoint]      // em 单位，y 向上
        var radii: [CGFloat]       // em 单位
        var closed: Bool
    }

    /// strk 里的 radius 就是笔的半宽（em 单位）。对照官方 Hello/en.json：
    /// unitsPerEm 1000、每点半径 ~34 → 笔宽 68/1000，正好等于 capHeight 680 的 10%。
    static let radiusBoost: CGFloat = 1.0

    static let glyphOrder: [String] = {
        guard let root = json() else { return [] }
        return root["glyphOrder"] as? [String] ?? []
    }()

    static let strokes: [[Stroke]] = {
        guard let root = json(),
              let glyphs = root["glyphs"] as? [String: Any] else { return [] }
        let order = root["glyphOrder"] as? [String] ?? []
        return order.map { name in
            guard let g = glyphs[name] as? [String: Any],
                  let raw = g["strokes"] as? [[String: Any]] else { return [] }
            return raw.compactMap { s -> Stroke? in
                let type = s["type"] as? String ?? "Open"
                guard let pts = s["points"] as? [[Double]], !pts.isEmpty else { return nil }
                // Final Attachment Anchor 只是连向下一个字母的锚点，本身不落笔
                if type == "Final Attachment Anchor" { return nil }
                var xy: [CGPoint] = []
                var rr: [CGFloat] = []
                for p in pts {
                    xy.append(CGPoint(x: p[0], y: p[1]))
                    rr.append(CGFloat(p.count > 3 ? p[3] : 0.034))
                }
                return Stroke(points: xy, radii: rr, closed: type == "Closed")
            }
        }
    }()

    static func strokes(for glyph: CGGlyph) -> [Stroke] {
        let i = Int(glyph)
        guard i >= 0, i < strokes.count else { return [] }
        return strokes[i]
    }

    // MARK: - 读 OTF 里的 strk

    private static var cachedJSON: [String: Any]?
    private static func json() -> [String: Any]? {
        if let c = cachedJSON { return c }
        let path = "/System/Library/PrivateFrameworks/SetupAssistantSupportUI.framework/Versions/A/Resources/MacintoshSkeletal.otf"
        guard let d = FileManager.default.contents(atPath: path),
              let table = table("strk", in: d),
              let obj = try? JSONSerialization.jsonObject(with: table) as? [String: Any]
        else { return nil }
        cachedJSON = obj
        return obj
    }

    private static func table(_ tag: String, in d: Data) -> Data? {
        func be16(_ o: Int) -> Int { Int(d[o]) << 8 | Int(d[o + 1]) }
        func be32(_ o: Int) -> Int {
            Int(d[o]) << 24 | Int(d[o + 1]) << 16 | Int(d[o + 2]) << 8 | Int(d[o + 3])
        }
        guard d.count > 12 else { return nil }
        let n = be16(4)
        for i in 0..<n {
            let rec = 12 + 16 * i
            guard rec + 16 <= d.count else { break }
            let t = String(decoding: d[rec..<rec + 4], as: UTF8.self)
            if t == tag {
                let off = be32(rec + 8), len = be32(rec + 12)
                guard off + len <= d.count else { return nil }
                return d.subdata(in: off..<off + len)
            }
        }
        return nil
    }

    // MARK: - 几何：把中心线 + 半径变成一条真正的「管」

    /// Catmull-Rom 加密，点与半径一起插值；闭合笔画按环处理
    static func densify(_ s: Stroke, sub: Int = 10) -> Stroke {
        let n = s.points.count
        guard n > 2 else { return s }
        let closed = s.closed
        var outP: [CGPoint] = []
        var outR: [CGFloat] = []
        let segs = closed ? n : n - 1
        for i in 0..<segs {
            let i0 = closed ? (i - 1 + n) % n : max(0, i - 1)
            let i3 = closed ? (i + 2) % n : min(n - 1, i + 2)
            let p0 = s.points[i0], p1 = s.points[i], p2 = s.points[(i + 1) % n], p3 = s.points[i3]
            let r0 = s.radii[i0], r1 = s.radii[i], r2 = s.radii[(i + 1) % n], r3 = s.radii[i3]
            if i == 0 { outP.append(p1); outR.append(r1) }
            for k in 1...sub {
                let t = CGFloat(k) / CGFloat(sub)
                let t2 = t * t, t3 = t2 * t
                func cr(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ e: CGFloat) -> CGFloat {
                    0.5 * ((2 * b) + (-a + c) * t + (2 * a - 5 * b + 4 * c - e) * t2 + (-a + 3 * b - 3 * c + e) * t3)
                }
                outP.append(CGPoint(x: cr(p0.x, p1.x, p2.x, p3.x), y: cr(p0.y, p1.y, p2.y, p3.y)))
                outR.append(cr(r0, r1, r2, r3))
            }
        }
        if closed, let first = outP.first, let fr = outR.first {
            outP.append(first); outR.append(fr)
        }
        return Stroke(points: outP, radii: outR, closed: closed)
    }

    /// 按长度截断（写到一半）
    static func truncate(_ s: Stroke, fraction: CGFloat) -> Stroke {
        guard fraction < 0.999, s.points.count > 1 else { return s }
        var lens: [CGFloat] = []
        var total: CGFloat = 0
        for i in 1..<s.points.count {
            let l = hypot(s.points[i].x - s.points[i-1].x, s.points[i].y - s.points[i-1].y)
            lens.append(l); total += l
        }
        let target = total * max(0, fraction)
        var acc: CGFloat = 0
        var pts = [s.points[0]]
        var rs = [s.radii[0]]
        for i in 1..<s.points.count {
            let l = lens[i-1]
            if acc + l >= target {
                let f = l > 0 ? (target - acc) / l : 0
                let a = s.points[i-1], b = s.points[i]
                pts.append(CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f))
                rs.append(s.radii[i-1] + (s.radii[i] - s.radii[i-1]) * f)
                break
            }
            acc += l
            pts.append(s.points[i]); rs.append(s.radii[i])
        }
        return Stroke(points: pts, radii: rs, closed: false)
    }

    /// 单点（Dot）画圆
    static func dot(_ p: CGPoint, r: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        return path
    }

    /// 一笔 = 一条中心线 + 一个笔宽（strk 里该笔各点半径的均值）。
    /// 圆头圆角由 CoreGraphics 描边负责，边缘是连续的曲线，不会出现盖章式圆锯齿；
    /// 同一字形里相邻两笔靠圆头咬合，连接处也顺。
    static func centerline(_ s: Stroke, offset: CGPoint, unit: CGFloat) -> (CGPath, CGFloat) {
        let path = CGMutablePath()
        guard let first = s.points.first else { return (path, 0) }
        let avgR = s.radii.reduce(0, +) / CGFloat(max(1, s.radii.count)) * unit * radiusBoost
        if s.points.count == 1 {
            addDot(path, at: CGPoint(x: offset.x + first.x * unit, y: offset.y + first.y * unit), radius: avgR)
            return (path, 0)
        }
        path.move(to: CGPoint(x: offset.x + first.x * unit, y: offset.y + first.y * unit))
        for p in s.points.dropFirst() {
            path.addLine(to: CGPoint(x: offset.x + p.x * unit, y: offset.y + p.y * unit))
        }
        return (path, avgR * 2)
    }

    private static func addDot(_ path: CGMutablePath, at p: CGPoint, radius r: CGFloat) {
        path.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
    }
}
