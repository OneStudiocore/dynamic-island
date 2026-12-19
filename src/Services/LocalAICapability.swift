import Foundation

/// 本机跑本地大模型的内存能力档。
/// Apple Silicon 是统一内存，可用上限基本由机型物理内存决定，
/// 这里按物理内存分档，用来在欢迎页推荐合适规模的模型。
enum LocalAITier: Equatable {
    /// 小于 8GB：本地模型基本跑不动，直接提示 AI 能力不可用（可走云端）
    case unsupported
    /// 8GB：只适合 3B/4B 轻量模型，8B 会频繁换页
    case light
    /// 16GB：8B 级模型的舒适下限
    case standard
    /// 24GB：8B–12B 都能比较稳地跑
    case high
    /// 32GB 及以上：可以尝试更大参数量
    case ultra
}

struct LocalAICapability: Equatable {
    /// 物理内存（GB，按 1024^3 换算并四舍五入到整机规格）
    let memoryGB: Int
    let tier: LocalAITier

    /// 内存是否够跑本地模型；false 时欢迎页不再引导安装 Ollama/下载模型
    var localSupported: Bool { tier != .unsupported }

    /// 各档位给用户的一句建议（中文为 key，走 L10n）
    var adviceKey: String {
        switch tier {
        case .unsupported:
            return "内存过小，无法在本机运行大模型。"
        case .light:
            return "内存偏小，推荐 4B 轻量模型；更大的模型可能会卡顿或频繁读写磁盘。"
        case .standard:
            return "推荐 8B 级模型，速度和回答质量比较均衡。"
        case .high:
            return "内存充足，8B–12B 模型都能比较流畅地运行。"
        case .ultra:
            return "内存很大，可以尝试参数量更大的模型。"
        }
    }

    /// 当前机型能力；进程生命周期内不变，读一次即可。
    /// 自检可用环境变量 `ISLAND_FAKE_MEMORY_GB=4` 模拟小内存机型。
    static let current = LocalAICapability(
        memoryGB: ProcessInfo.processInfo.environment["ISLAND_FAKE_MEMORY_GB"]
            .flatMap(Int.init)
            ?? Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0).rounded())
    )

    init(memoryBytes: UInt64) {
        self.init(memoryGB: Int((Double(memoryBytes) / 1_073_741_824.0).rounded()))
    }

    init(memoryGB: Int) {
        let gb = max(memoryGB, 1)
        self.memoryGB = gb
        switch gb {
        case ..<8:  tier = .unsupported
        case 8..<16: tier = .light
        case 16..<24: tier = .standard
        case 24..<32: tier = .high
        default:     tier = .ultra
        }
    }

    /// 达到「舒适内存」要求、值得推荐下载的模型（按目录顺序返回）。
    /// 已经装过的模型由界面另行展示，不受这里过滤影响。
    func recommendedModels(from catalog: [ModelPullService.CatalogModel]) -> [ModelPullService.CatalogModel] {
        guard localSupported else { return [] }
        let comfortable = catalog.filter { $0.recommendedMemoryGB <= memoryGB }
        if !comfortable.isEmpty { return comfortable }
        // 兜底：某档没有「舒适」项时，退回能启动的最低要求项
        return catalog.filter { $0.minimumMemoryGB <= memoryGB }
    }

    /// 最推荐的一个模型：在舒适项里取参数量最大的；同档保持目录靠前的。
    func bestModelName(from catalog: [ModelPullService.CatalogModel]) -> String? {
        let pool = recommendedModels(from: catalog)
        guard let maxRank = pool.map(\.rank).max() else { return nil }
        return pool.first(where: { $0.rank == maxRank })?.name
    }
}
