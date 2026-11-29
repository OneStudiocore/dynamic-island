import Foundation
import SwiftUI
import AppKit

@MainActor
func render(_ code: Int, _ night: Bool, _ out: String) {
    let content = ZStack(alignment: .topLeading) {
        WeatherBackdrop(code: code, night: night)
        LinearGradient(
            stops: [
                .init(color: .black.opacity(night ? 0.40 : 0.22), location: 0),
                .init(color: .black.opacity(0.05), location: 0.42),
                .init(color: .black.opacity(0.08), location: 0.60),
                .init(color: .black.opacity(night ? 0.34 : 0.26), location: 1)
            ],
            startPoint: .top, endPoint: .bottom
        )
    }
    .frame(width: 280, height: 120)
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

    let r = ImageRenderer(content: content)
    r.scale = 2
    guard let cg = r.cgImage else {
        FileHandle.standardError.write("render nil \(out)\n".data(using: .utf8)!)
        return
    }
    guard let dest = CGImageDestinationCreateWithURL(
        URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(dest, cg, nil)
    CGImageDestinationFinalize(dest)
    print("wrote \(out) \(cg.width)x\(cg.height)")
}

@MainActor
func renderPhase(_ phase: CGFloat, _ out: String) {
    let content = ZStack(alignment: .topLeading) {
        WeatherBackdrop(code: 0, night: true, phaseOverride: phase)
        LinearGradient(
            stops: [
                .init(color: .black.opacity(0.40), location: 0),
                .init(color: .black.opacity(0.05), location: 0.42),
                .init(color: .black.opacity(0.08), location: 0.60),
                .init(color: .black.opacity(0.34), location: 1)
            ],
            startPoint: .top, endPoint: .bottom
        )
    }
    .frame(width: 280, height: 120)
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    let r = ImageRenderer(content: content)
    r.scale = 2
    guard let cg = r.cgImage else {
        FileHandle.standardError.write("nil \(out)\n".data(using: .utf8)!)
        return
    }
    guard let dest = CGImageDestinationCreateWithURL(
            URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(dest, cg, nil)
    CGImageDestinationFinalize(dest)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

FileHandle.standardError.write("argv=\(CommandLine.arguments)\n".data(using: .utf8)!)
let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/wshot"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

MainActor.assumeIsolated {
    let cases: [(String, Int, Bool)] = [
        ("晴_白天", 0, false), ("多云_白天", 2, false), ("阴_白天", 3, false),
        ("雨_白天", 61, false), ("雪_白天", 71, false), ("雷_白天", 95, false),
        ("雾_白天", 45, false), ("晴_夜", 0, true), ("多云_夜", 2, true),
        ("雨_夜", 61, true), ("雷_夜", 95, true)
    ]
    for (name, code, night) in cases {
        render(code, night, outDir + "/" + name + ".png")
    }
    FileHandle.standardError.write("scan? count=\(CommandLine.arguments.count)\n".data(using: .utf8)!)
    if CommandLine.arguments.count > 2 {
        for n in 0..<80 {
            FileHandle.standardError.write("pf \(n)\n".data(using: .utf8)!)
            renderPhase(CGFloat(n) * 0.5 + 0.02, outDir + "/pf_\(n).png")
        }
    }
}
exit(0)
