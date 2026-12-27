import AppKit

/// 壁纸在「岛所在区域」有多亮。
///
/// 为什么要它：主页卡片的底是白 4.5% 的浅色玻璃，配的是白字。壁纸一旦是亮色或纯白，
/// 卡片底就被抬到接近白色，白字直接糊掉。这里量一下岛背后那块的亮度（0 暗 – 1 亮），
/// 只在这块够亮的时候让卡片压一层深色底，暗壁纸维持原样。
enum BackdropTone {
    private struct CacheEntry {
        let key: String
        let luma: Double
    }

    /// 缓存：同一张壁纸、同一块区域不重复解码。锁保护是因为首次解码放到后台队列。
    private static let lock = NSLock()
    private static var cache: CacheEntry?

    static func cacheKey(url: URL, screenFrame: CGRect, rect: CGRect) -> String {
        "\(url.path)|\(Int(screenFrame.width))x\(Int(screenFrame.height))|" +
        "\(Int(rect.width))x\(Int(rect.height))|\(Int(rect.minX)),\(Int(rect.minY))"
    }

    static func cachedLuma(forKey key: String) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        guard cache?.key == key else { return nil }
        return cache?.luma
    }

    /// 岛顶部居中那一块的亮度；取「屏幕宽 60% × 高 40%」的顶栏区域。
    /// 注意：调用方应在主线程读取 NSScreen / NSWorkspace，图片解码可走后台入口。
    static func luma(behind rect: CGRect, on screen: NSScreen) -> Double {
        if let debug = debugOverride() { return debug }
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return 0 }
        return luma(url: url, screenFrame: screen.frame, rect: rect)
    }

    /// 纯文件/几何计算，可在后台队列调用。
    static func luma(url: URL, screenFrame f: CGRect, rect: CGRect) -> Double {
        let key = cacheKey(url: url, screenFrame: f, rect: rect)
        if let cached = cachedLuma(forKey: key) { return cached }

        guard let image = NSImage(contentsOf: url),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            store(0, key: key)
            return 0
        }

        let iw = CGFloat(cg.width), ih = CGFloat(cg.height)
        guard iw > 0, ih > 0, f.width > 0, f.height > 0 else {
            store(0, key: key)
            return 0
        }

        // 壁纸按 aspectFill 铺满屏幕：先算像素/点比例，再按中心对齐反推像素坐标
        let scale = max(f.width / iw, f.height / ih)
        let drawnW = iw * scale, drawnH = ih * scale
        let originX = f.midX - drawnW / 2
        let originY = f.midY - drawnH / 2

        let px = (rect.minX - originX) / scale
        let pw = rect.width / scale
        let ph = rect.height / scale
        // CGImage 的原点在左上，屏幕坐标原点在左下
        let py = (f.maxY - rect.maxY - originY) / scale

        let crop = CGRect(x: px, y: py, width: pw, height: ph).intersection(CGRect(x: 0, y: 0, width: iw, height: ih))
        guard crop.width > 1, crop.height > 1, let part = cg.cropping(to: crop) else {
            store(0, key: key)
            return 0
        }

        let value = averageLuma(part)
        store(value, key: key)
        return value
    }

    static func debugOverride() -> Double? {
        // 测试用：--backdrop-luma=0.95 直接锁死亮度，方便在深色壁纸下验证浅色适配
        for a in ProcessInfo.processInfo.arguments where a.hasPrefix("--backdrop-luma=") {
            if let v = Double(a.dropFirst("--backdrop-luma=".count)) {
                return min(1, max(0, v))
            }
        }
        return nil
    }

    private static func store(_ value: Double, key: String) {
        lock.lock()
        cache = CacheEntry(key: key, luma: value)
        lock.unlock()
    }

    /// 缩到 1×1 取平均亮度（Rec.709 权重）
    private static func averageLuma(_ cg: CGImage) -> Double {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8,
                                  bytesPerRow: 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let r = Double(pixel[0]) / 255, g = Double(pixel[1]) / 255, b = Double(pixel[2]) / 255
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }
}
