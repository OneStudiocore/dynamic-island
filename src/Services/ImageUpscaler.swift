import Foundation
import AppKit

/// 真·超分：本机 Real-ESRGAN（ncnn + Vulkan）跑一遍，把方块换成模型「猜」出来的细节。
///
/// 为什么不纯用 Core Image：图像放大分两类做法——插值/滤波和生成式超分。
/// 前者只是在已知像素之间补过渡，方块能抹平但细节长不出来，抹得越狠越糊；
/// 后者靠模型按「猫毛应该长什么样」重建高频，这才是用户要的「涂抹 + 增强」。
/// 这台机器上 576×1024 跑 4 倍约 18 s，1360×768 约 45 s，出图本来就要两三分钟，收尾这点时间值。
///
/// 倍率固定 4：ncnn 版在 MoltenVK 上跑 `-s 2` / `-s 3` 时，分块+后端缩放会错位——
/// 成品里出现整块不同比例的画面拼接（实测确认），而 `-s 4` 原生路径分块是干净的。
/// 所以统一 4 倍出图，再由 Core Image 缩回目标尺寸，细节由降采样保住。
///
/// 工具放在 App 支持目录里，不进 bundle：装/换版本不用重签 App，缺了也能自动退回纯 Core Image 那条路。
enum ImageUpscaler {

    static let toolsDir = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("DynamicIsland/tools", isDirectory: true)

    static var binaryURL: URL? {
        guard let dir = toolsDir else { return nil }
        let url = dir.appendingPathComponent("realesrgan-ncnn-vulkan")
        guard FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url
    }

    static var isAvailable: Bool { binaryURL != nil }

    /// 是否允许超分（设置里可关）
    static var enabled: Bool {
        UserDefaults.standard.object(forKey: "imggen.upscale") as? Bool ?? true
    }

    /// 跑一遍超分，返回成品路径；不可用/失败返回 nil，调用方走降级路径。
    /// `onProgress` 给 0…1，来自 ncnn 自己打印的百分比，不是估算。
    static func upscale(_ source: URL, onProgress: ((Double) -> Void)? = nil) -> URL? {
        guard enabled, let bin = binaryURL, let dir = toolsDir else { return nil }
        guard imageSize(source) != nil else { return nil }

        let out = dir.appendingPathComponent("sr_\(UUID().uuidString).png")
        let proc = Process()
        proc.executableURL = bin
        proc.currentDirectoryURL = dir          // 让 -m models 的相对路径生效
        proc.arguments = [
            "-i", source.path,
            "-o", out.path,
            "-n", "realesrgan-x4plus",
            "-s", "4",
            "-t", "0",
            "-f", "png",
            "-v"
        ]

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        // ncnn 每处理完一块就打一行 "12.34%"，直接拿来当进度
        var buffer = ""
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            buffer += text
            while let idx = buffer.firstIndex(where: { $0 == "%" }) {
                let head = buffer[buffer.startIndex..<idx]
                let numberPart = head.split(whereSeparator: { !"0123456789.".contains($0) }).last.map(String.init)
                buffer = String(buffer[buffer.index(after: idx)...])
                if let n = numberPart, let v = Double(n) {
                    onProgress?(min(1, max(0, v / 100)))
                }
            }
            if buffer.count > 4096 { buffer = String(buffer.suffix(512)) }
        }

        do {
            try proc.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return nil
        }
        proc.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil

        guard proc.terminationStatus == 0,
              FileManager.default.fileExists(atPath: out.path) else {
            try? FileManager.default.removeItem(at: out)
            return nil
        }
        onProgress?(1)
        return out
    }

    private static func imageSize(_ url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: w, height: h)
    }
}
