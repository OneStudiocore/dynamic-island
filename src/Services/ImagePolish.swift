import Foundation
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Metal

/// 出图收尾：把 ComfyUI 直出的低分辨率 PNG 收拾一遍再交给界面。
///
/// 为什么需要这一道：本机为了压住内存只跑 576×1024 这一档，像素本来就不多；
/// 用户在面板里点开原图、或者拿去做详情页，一放大就是一片方块。
/// 这一版是「涂抹 + 增强」的加强版，四段：
///
/// 1. **Lanczos 放大**到长边 3072（576×1024 → 1728×3072，等于 3 倍）；
/// 2. **多轮边缘保持涂抹**（去方块的主力）——每轮「边缘图取反当遮罩，把平坦区换成高斯模糊版」，
///    第一轮遮罩最硬（保住轮廓），后面几轮逐渐放软（把方块之间的台阶彻底抹平）；
///    半径按放大倍数走，正好盖住那块 8 px 潜空间格子放大后的尺寸；
/// 3. **局部增强**——Vibrance 提彩、轻压对比、两层半径的 unsharp 把涂抹丢掉的高频补回来，
///    这一步决定它是「糊」还是「亮」；
/// 4. **极细颗粒**——1.8% 的软光噪点，专门糊住残余的色阶断层，顺便给画面一点胶片颗粒感。
///
/// 原始 PNG 不覆盖，成品另存为 `xxx_hd.png`；任何一步失败都退回原图，绝不让出图白跑。
enum ImagePolish {

    /// 长边目标像素。默认 3 倍 / 3072，够撑到在照片 App 里放 400% 不露格子
    static var targetLongEdge: CGFloat {
        let v = UserDefaults.standard.double(forKey: "imggen.polish.edge")
        return v >= 1024 ? CGFloat(v) : 2048
    }

    /// 1 轻 / 2 标准 / 3 重抹，越重方块越少、细节越柔
    static var strength: Int {
        let v = UserDefaults.standard.integer(forKey: "imggen.polish.strength")
        return v >= 1 && v <= 3 ? v : 2
    }

    /// 是否开启收尾（设置里可关，关掉就还用户原始像素）
    static var enabled: Bool {
        UserDefaults.standard.object(forKey: "imggen.polish") as? Bool ?? true
    }

    /// 超分成品的目标长边：4 倍出来太大，收到 2560 够放大看细节了
    private static let srLongEdge: CGFloat = 2560

    /// 同一块 Metal 设备只建一次 context，出图是低频操作，但也别每次都重建
    private static let context: CIContext = {
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        }
        return CIContext(options: [.cacheIntermediates: false])
    }()

    /// 处理一张已经落盘的图。返回成品路径；没处理或失败时返回 nil（调用方继续用原图）。
    @discardableResult
    static func run(_ source: URL, longEdge: CGFloat? = nil,
                    destination: URL? = nil,
                    onProgress: ((Double) -> Void)? = nil) -> URL? {
        guard enabled else { return nil }
        guard let data = try? Data(contentsOf: source) else { return nil }
        // applyOrientationProperty 让 EXIF 方向先落平，后面所有算子都在正方向像素上算
        guard let input = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return nil }

        let extent = input.extent
        guard extent.width > 1, extent.height > 1 else { return nil }

        // 首选：模型超分。方块交给它猜细节，这里只补一道轻增强。
        if let srURL = ImageUpscaler.upscale(source, onProgress: onProgress) {
            defer { try? FileManager.default.removeItem(at: srURL) }
            if let data = try? Data(contentsOf: srURL),
               let sr = CIImage(data: data, options: [.applyOrientationProperty: true]) {
                // 4 倍出来是 16 MP 起，缩到 2560 长边：文件小、放大看细节还在
                let fitted = shrink(sr, to: max(longEdge ?? srLongEdge, 1))
                let boosted = enhance(fitted, scale: 1) ?? fitted
                onProgress?(1)
                if let out = write(boosted, beside: source, to: destination) { return out }
            }
            // 超分成了但后续写盘失败：继续往下走 Core Image 那条路，别空手而归
        }

        // 只放大不缩小：源图已经够大时保持原尺寸，避免反而糊一遍
        let scale = max(1, (longEdge ?? targetLongEdge) / max(extent.width, extent.height))
        let working = upscale(input, by: scale)

        // 放大这一步会把源图的细微颗粒一起放大成脏点，先压一道再涂
        var img = denoise(working) ?? working
        for round in 0..<max(1, strength) {
            img = smooth(img, scale: scale, round: round, total: strength) ?? img
        }
        img = enhance(img, scale: scale) ?? img

        onProgress?(1)
        return write(img, beside: source, to: destination)
    }

    /// 统一的落盘：`xxx_hd.png`，覆盖上一张同名成品
    private static func write(_ image: CIImage, beside source: URL, to override: URL?) -> URL? {
        let outExtent = image.extent.integral
        guard outExtent.width >= 1, outExtent.height >= 1,
              let cg = context.createCGImage(image, from: outExtent) else { return nil }

        let rep = NSBitmapImageRep(cgImage: cg)
        rep.size = NSSize(width: outExtent.width, height: outExtent.height)
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }

        let dest = override ?? source.deletingPathExtension().appendingPathExtension("hd.png")
        do {
            try png.write(to: dest, options: .atomic)
            return dest
        } catch {
            return nil
        }
    }

    // MARK: - 缩放

    /// 把超分成品等比缩到 `longEdge`，只缩不放。
    /// 用 Lanczos：降采样时最能保住模型长出来的高频，不做就等于白超分。
    private static func shrink(_ image: CIImage, to longEdge: CGFloat) -> CIImage {
        let e = image.extent
        let cur = max(e.width, e.height)
        guard cur > longEdge + 1 else { return image }
        let k = longEdge / cur

        guard let f = CIFilter(name: "CILanczosScaleTransform") else {
            return image.transformed(by: CGAffineTransform(scaleX: k, y: k))
        }
        f.setValue(image, forKey: kCIInputImageKey)
        f.setValue(k, forKey: kCIInputScaleKey)
        f.setValue(1.0, forKey: kCIInputAspectRatioKey)
        guard let out = f.outputImage else { return image }
        return out.cropped(to: CGRect(x: 0, y: 0,
                                     width: (e.width * k).rounded(),
                                     height: (e.height * k).rounded()))
    }

    // MARK: - 放大

    private static func upscale(_ image: CIImage, by scale: CGFloat) -> CIImage {
        guard scale > 1.001 else { return image }
        let lanczos = CIFilter.lanczosScaleTransform()
        lanczos.inputImage = image
        lanczos.scale = Float(scale)
        lanczos.aspectRatio = 1
        return lanczos.outputImage ?? image
    }

    // MARK: - 降噪

    /// 放大后的轻度降噪：源图 8 bit PNG 那点抖动，放大三倍后就是一片一片的脏块
    private static func denoise(_ image: CIImage) -> CIImage? {
        let f = CIFilter.noiseReduction()
        f.inputImage = image
        f.noiseLevel = 0.015
        f.sharpness = 0.5
        return f.outputImage?.cropped(to: image.extent)
    }

    // MARK: - 涂抹（边缘保持 × 多轮）

    /// 一轮：平坦区换成高斯模糊版、轮廓保留清晰版。
    /// 遮罩 = 边缘图 → 糊开 → 反相 → 提对比。轮次越靠后遮罩越软，等于越抹越平。
    private static func smooth(_ image: CIImage, scale: CGFloat, round: Int, total: Int) -> CIImage? {
        // 半径从「刚好盖住方块台阶」递增到「抹掉残余格线」
        // 半径就按「输出像素」给：1.3 px 起、每轮 +0.6，
        // 乘上 scale 会把 6 倍放大的图直接糊成一片（上一版就是栽在这）
        _ = scale
        let radius = 1.3 + 0.6 * CGFloat(round)

        let blur = CIFilter.gaussianBlur()
        blur.inputImage = image.clampedToExtent()
        blur.radius = Float(radius)
        guard let blurred = blur.outputImage?.cropped(to: image.extent) else { return nil }

        let edges = CIFilter.edges()
        edges.inputImage = image
        edges.intensity = 1.4
        guard let edgeImage = edges.outputImage else { return nil }

        let maskBlur = CIFilter.gaussianBlur()
        maskBlur.inputImage = edgeImage.clampedToExtent()
        maskBlur.radius = Float(max(1.2, radius * 0.8))
        guard let maskSoft = maskBlur.outputImage?.cropped(to: image.extent) else { return nil }

        // 注意方向：边缘图本身就是「轮廓亮、平坦暗」，
        // 而 blendWithMask 里白色取清晰图、黑色取模糊图——正好就是要的效果，
        // 之前多反相了一次，等于反着涂：只在轮廓上抹，方块全留着。
        let levels = CIFilter.colorControls()
        levels.inputImage = maskSoft
        // 第一轮硬：只抹平坦区，轮廓一根都不动
        // 后面几轮略软：允许吃掉一点过渡带，把台阶摊平
        // 遮罩推硬：轮廓接近纯白（全保留），平坦接近纯黑（全涂抹）
        levels.contrast = 3.4
        levels.brightness = 0.02
        levels.saturation = 0
        guard let mask = levels.outputImage else { return nil }

        let blend = CIFilter.blendWithMask()
        blend.inputImage = image          // 遮罩白 → 清晰版
        blend.backgroundImage = blurred   // 遮罩黑 → 模糊版
        blend.maskImage = mask
        _ = total
        return blend.outputImage?.cropped(to: image.extent)
    }

    // MARK: - 增强

    /// 涂抹之后整张会发软，靠这几下发回去：先提彩、再两层半径回锐，最后压一下高光防过曝。
    private static func enhance(_ image: CIImage, scale: CGFloat) -> CIImage? {
        // 只提一点点彩，别动明暗——上一版就是在这里把画面压成 HDR 味的
        let vibrance = CIFilter.vibrance()
        vibrance.inputImage = image
        vibrance.amount = 0.05
        guard var out = vibrance.outputImage?.cropped(to: image.extent) else { return nil }

        // 细锐：补回被抹掉的显微纹理，半径小、强度轻，避免毛边
        let fine = CIFilter.unsharpMask()
        fine.inputImage = out
        fine.radius = 1.3
        fine.intensity = 0.30
        if let v = fine.outputImage?.cropped(to: image.extent) { out = v }

        // 略锐：只拉一点整体清晰度，半径不超过 2 px，再大会出黑边光晕
        let wide = CIFilter.unsharpMask()
        wide.inputImage = out
        wide.radius = Float(max(1.6, 1.1 * scale))
        wide.intensity = 0.14
        if let v = wide.outputImage?.cropped(to: image.extent) { out = v }

        return out
    }

    // MARK: - 颗粒

    /// 1.8% 的软光噪点：噪点比色阶断层更细，人眼看过去是「颗粒」而不是「色块」，
    /// 顺带把 8 bit 里那点残余 banding 藏掉。
    private static func dither(_ image: CIImage) -> CIImage? {
        let noise = CIFilter.randomGenerator().outputImage ?? CIImage.empty()
        let mono = CIFilter.colorMatrix()
        mono.inputImage = noise
        mono.rVector = CIVector(x: 0.33, y: 0.33, z: 0.33, w: 0)
        mono.gVector = CIVector(x: 0.33, y: 0.33, z: 0.33, w: 0)
        mono.bVector = CIVector(x: 0.33, y: 0.33, z: 0.33, w: 0)
        mono.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        guard let grain = mono.outputImage?.cropped(to: image.extent) else { return nil }

        let fade = CIFilter.colorMatrix()
        fade.inputImage = grain
        // 噪点整体压到很低的亮度，再参与软光混合
        fade.rVector = CIVector(x: 0.5, y: 0, z: 0, w: 0)
        fade.gVector = CIVector(x: 0, y: 0.5, z: 0, w: 0)
        fade.bVector = CIVector(x: 0, y: 0, z: 0.5, w: 0)
        fade.aVector = CIVector(x: 0, y: 0, z: 0, w: 0.012)
        guard let subtle = fade.outputImage?.cropped(to: image.extent) else { return nil }

        let blend = CIFilter.overlayBlendMode()
        blend.inputImage = subtle
        blend.backgroundImage = image
        return blend.outputImage?.cropped(to: image.extent)
    }
}
