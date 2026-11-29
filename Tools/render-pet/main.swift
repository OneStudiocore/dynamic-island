import AppKit
import Foundation

// 离线预览桌宠：把 PetBuilder 的产物按运行时同样的几何画出来，
// 用来核对挂绳、部件位置、摆动姿态，不用等真机截图。

let args = CommandLine.arguments
guard args.count > 2 else {
    print("usage: render-pet <petDir> <out.png> [style]")
    exit(1)
}
let dir = URL(fileURLWithPath: args[1])
let out = args[2]
let styleArg = args.count > 3 ? args[3] : "normal"

func loadPNG(_ path: String) -> CGImage? {
    guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)),
          let rep = NSBitmapImageRep(data: d) else { return nil }
    return rep.cgImage
}

guard let data = try? Data(contentsOf: dir.appendingPathComponent("asset.json")),
      let asset = try? JSONDecoder().decode(PetAsset.self, from: data) else {
    print("no asset.json at \(dir.path)"); exit(1)
}

let petH: CGFloat = 132
let rope: CGFloat = 84
let petW = petH * CGFloat(asset.aspect)
let canvasW: CGFloat = 360, canvasH: CGFloat = 32 + rope + petH + 40

func draw(_ theta: Double) -> NSImage {
    let img = NSImage(size: NSSize(width: canvasW, height: canvasH))
    img.lockFocus()
    let ctx = NSGraphicsContext.current!.cgContext

    // 玻璃桌面示意：浅灰底 + 岛体胶囊
    ctx.setFillColor(NSColor(white: 0.93, alpha: 1).cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))
    let pill = CGRect(x: canvasW/2 - 90, y: canvasH - 32, width: 180, height: 32)
    ctx.setFillColor(NSColor.black.cgColor)
    let pillPath = CGPath(roundedRect: pill, cornerWidth: 16, cornerHeight: 16, transform: nil)
    ctx.addPath(pillPath); ctx.fillPath()

    ctx.saveGState()
    ctx.translateBy(x: canvasW/2, y: canvasH - 32)
    ctx.rotate(by: -theta)

    // 绳
    let ropeColor = NSColor(red: 0.42, green: 0.25, blue: 0.12, alpha: 1)
    ropeColor.setStroke()
    let line = NSBezierPath()
    line.move(to: NSPoint(x: 0, y: 0))
    line.line(to: NSPoint(x: 0, y: -rope - 8))
    line.lineWidth = 3.9
    line.lineCapStyle = .round
    line.stroke()

    // 顶端结
    NSColor(red: 0.33, green: 0.19, blue: 0.09, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: -3.4, y: -1.8, width: 6.8, height: 7.2)).fill()

    // 宠物
    let petBottom = -rope - petH
    let petRect = CGRect(x: -petW/2, y: petBottom, width: petW, height: petH)

    if let single = asset.single, let cg = loadPNG(dir.appendingPathComponent(single).path) {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: -rope)
        ctx.rotate(by: -theta * 0.35)
        ctx.interpolationQuality = .none
        NSGraphicsContext.current?.imageInterpolation = .none
        ctx.draw(cg, in: CGRect(x: -petW/2, y: -petH, width: petW, height: petH))
        ctx.restoreGState()
    } else {
        for part in asset.parts.sorted(by: { $0.z < $1.z }) {
            guard let cg = loadPNG(dir.appendingPathComponent(part.file).path) else { continue }
            // 归一化 rect 是左上原点，翻转成绘制坐标
            let r = CGRect(x: petRect.minX + CGFloat(part.rect.minX) * petW,
                           y: petRect.maxY - CGFloat(part.rect.minY + part.rect.height) * petH,
                           width: CGFloat(part.rect.width) * petW,
                           height: CGFloat(part.rect.height) * petH)
            let pivot = CGPoint(x: petRect.minX + CGFloat(part.pivot.x) * petW,
                                y: petRect.maxY - CGFloat(part.pivot.y) * petH)
            ctx.saveGState()
            ctx.translateBy(x: pivot.x, y: pivot.y)
            ctx.rotate(by: -.pi * (theta * 0.22) * CGFloat(part.depth))
            ctx.draw(cg, in: CGRect(x: r.minX - pivot.x, y: r.minY - pivot.y,
                                    width: r.width, height: r.height))
            ctx.restoreGState()
        }
    }
    ctx.restoreGState()
    img.unlockFocus()
    return img
}

// 四帧：静止、左右各摆一档、大幅甩开
let sheet = NSImage(size: NSSize(width: canvasW * 4, height: canvasH))
sheet.lockFocus()
NSColor(white: 0.93, alpha: 1).setFill()
NSRect(x: 0, y: 0, width: canvasW * 4, height: canvasH).fill()
for (i, theta) in [0.0, 0.16, -0.16, 0.34].enumerated() {
    let frame = draw(theta)
    frame.draw(in: NSRect(x: CGFloat(i) * canvasW, y: 0, width: canvasW, height: canvasH))
}
sheet.unlockFocus()

guard let tiff = sheet.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else { exit(2) }
try png.write(to: URL(fileURLWithPath: out))
print("saved \(out)")
