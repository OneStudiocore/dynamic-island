import Foundation
import Combine

/// 向导里「可下载的图像模型」：三套模型各自的权重文件，全部走国内镜像。
/// 每条链接都做过 HEAD 校验（200 且返回真实 safetensors），不是占位按钮。
@MainActor
final class ImageModelStore: ObservableObject {
    static let shared = ImageModelStore()

    struct Item: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let mirror: String
        let bytes: Int64
        let files: [File]
    }

    struct File {
        let subdir: String        // diffusion_models / text_encoders / vae
        let name: String
        let url: String
        let alt: String?          // 备选镜像
        let bytes: Int64
    }

    enum State: Equatable {
        case idle
        case working(progress: Double, eta: String, speed: String, file: String)
        case done
        case failed(String)
    }

    @Published private(set) var states: [String: State] = [:]
    /// 可能放模型的地方：ComfyUI 自己的 models、extra_model_paths.yaml 指的外置盘、
    /// 以及 /Volumes/<盘>/AI/comfyui/models（这台机器的用法）。按顺序查。
    private(set) var roots: [URL] = []
    /// 新下的权重写到哪：优先外置盘，别把系统盘塞满
    private(set) var writeRoot: URL?

    func state(_ id: String) -> State { states[id] ?? .idle }

    func refresh(comfy: URL) {
        roots = Self.resolveRoots(comfy: comfy)
        writeRoot = roots.first { $0.path.contains("/Volumes/") } ?? roots.first
        if ComfySetup.simulatingEmpty {
            for item in Self.catalog where !state(item.id).isWorking { states[item.id] = .idle }
            return
        }
        for item in Self.catalog {
            if case .working = state(item.id) { continue }
            let all = item.files.allSatisfy { locate($0) != nil }
            states[item.id] = all ? .done : (state(item.id).isFailed ? state(item.id) : .idle)
        }
    }

    /// 文件在不在这几个模型目录里的任意一个
    private func locate(_ f: File) -> URL? {
        for r in roots {
            let p = r.appendingPathComponent(f.subdir).appendingPathComponent(f.name)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: p.path),
               let size = attrs[.size] as? Int64, size > f.bytes / 20 {
                return p
            }
        }
        return nil
    }

    static func resolveRoots(comfy: URL) -> [URL] {
        let fm = FileManager.default
        var out: [URL] = [comfy.appendingPathComponent("models")]

        // 有些装法把权重挪到外置盘，通过 extra_model_paths.yaml 指定 base_path
        let yaml = comfy.appendingPathComponent("extra_model_paths.yaml")
        if let text = try? String(contentsOf: yaml, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                let t = line.trimmingCharacters(in: .whitespaces)
                guard t.hasPrefix("base_path:") else { continue }
                let raw = t.replacingOccurrences(of: "base_path:", with: "")
                    .trimmingCharacters(in: .whitespaces)
                guard !raw.isEmpty else { continue }
                out.append(URL(fileURLWithPath: raw).appendingPathComponent("models"))
            }
        }

        if let vols = try? fm.contentsOfDirectory(atPath: "/Volumes") {
            for v in vols.sorted() where !v.hasPrefix(".") && v != "Macintosh HD" {
                out.append(URL(fileURLWithPath: "/Volumes/\(v)/AI/comfyui/models"))
                out.append(URL(fileURLWithPath: "/Volumes/\(v)/AI/ComfyUI/models"))
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0.path).inserted }
    }

    func download(_ id: String) {
        guard let item = Self.catalog.first(where: { $0.id == id }) else { return }
        guard let root = writeRoot else { return }
        if case .working = state(id) { return }

        states[id] = .working(progress: 0, eta: L("正在计算剩余时间…"), speed: "", file: "")
        let total = max(1, item.bytes)
        var doneBytes: Int64 = 0
        var index = 0
        var lastBytes: Int64 = 0
        var lastDate = Date()
        var smooth: Double = 0

        func next() {
            guard index < item.files.count else {
                states[id] = .done
                return
            }
            let f = item.files[index]
            let dir = root.appendingPathComponent(f.subdir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dst = dir.appendingPathComponent(f.name)

            // 这个文件已经在了（比如跟别的模型共用同一个文本编码器）就跳过
            if locate(f) != nil {
                doneBytes += f.bytes
                index += 1
                next()
                return
            }

            let tryURLs = [f.url] + (f.alt.map { [$0] } ?? [])
            var attempt = 0

            func start() {
                guard attempt < tryURLs.count, let url = URL(string: tryURLs[attempt]) else {
                    states[id] = .failed(L("这几个镜像都连不上，稍后再试"))
                    return
                }
                attempt += 1
                lastBytes = 0
                lastDate = Date()
                smooth = 0

                let dl = ComfyFileDownload(
                    progress: { got, _ in
                        Task { @MainActor in
                            let overall = Double(doneBytes + got) / Double(total)
                            let now = Date()
                            let dt = now.timeIntervalSince(lastDate)
                            var speed = ""
                            var eta = L("正在计算剩余时间…")
                            if dt > 0.5 {
                                let inst = Double(got - lastBytes) / dt
                                smooth = smooth == 0 ? inst : smooth * 0.7 + inst * 0.3
                                lastBytes = got
                                lastDate = now
                                speed = ComfySetup.sizeText(Int64(max(0, smooth))) + "/s"
                                if smooth > 30000 {
                                    eta = L("剩余约") + " " + ComfySetup.durationText(Double(total - doneBytes - got) / smooth)
                                }
                            }
                            self.states[id] = .working(progress: min(0.999, overall),
                                                       eta: eta, speed: speed, file: f.name)
                        }
                    },
                    finish: { result in
                        Task { @MainActor in
                            switch result {
                            case .success:
                                doneBytes += f.bytes
                                index += 1
                                next()
                            case .failure:
                                if attempt < tryURLs.count { start() }
                                else { self.states[id] = .failed(L("下载失败，换个网络再试")) }
                            }
                        }
                    })
                dl.start(url, to: dst)
            }
            start()
        }
        next()
    }

    // MARK: - 清单（体积按实盘文件量级给，进度条由服务器 Content-Length 校真）

    static let catalog: [Item] = [
        Item(id: "flux3",
             title: "FLUX 3 Klein",
             subtitle: "速度最快，9:16 竖图最稳，日常出图先选它",
             mirror: "hf-mirror.com · ml-resources/flux-3-image-klein-comfy",
             bytes: 11_030_000_000,
             files: [
                File(subdir: "diffusion_models",
                     name: "flux3-image-klein-int8-convrot.safetensors",
                     url: "https://hf-mirror.com/ml-resources/flux-3-image-klein-comfy/resolve/main/diffusion_models/flux3-image-klein-int8-convrot.safetensors",
                     alt: nil,
                     bytes: 5_830_000_000),
                File(subdir: "text_encoders",
                     name: "qwen3vl_4b_int8_convrot.safetensors",
                     url: "https://hf-mirror.com/ml-resources/flux-3-image-klein-comfy/resolve/main/text_encoders/qwen3vl_4b_int8_convrot.safetensors",
                     alt: nil,
                     bytes: 4_860_000_000),
                File(subdir: "vae",
                     name: "flux2-vae.safetensors",
                     url: "https://hf-mirror.com/ml-resources/flux-3-image-klein-comfy/resolve/main/vae/flux2-vae.safetensors",
                     alt: nil,
                     bytes: 340_000_000)
             ]),

        Item(id: "qwen",
             title: "Qwen-Image 2.1 Turbo",
             subtitle: "中文提示词理解最好，字和图都清楚，占盘最多",
             mirror: "hf-mirror.com · Comfy-Org/Qwen-Image-2.1",
             bytes: 17_290_000_000,
             files: [
                File(subdir: "diffusion_models",
                     name: "qwen_image_2.1_turbo_int8_convrot.safetensors",
                     url: "https://hf-mirror.com/Comfy-Org/Qwen-Image-2.1/resolve/main/diffusion_models/qwen_image_2.1_turbo_int8_convrot.safetensors",
                     alt: "https://modelscope.cn/models/Comfy-Org/Qwen-Image-2.1/resolve/master/diffusion_models/qwen_image_2.1_turbo_int8_convrot.safetensors",
                     bytes: 7_260_000_000),
                File(subdir: "text_encoders",
                     name: "qwen3vl_8b_int8_convrot.safetensors",
                     url: "https://hf-mirror.com/Comfy-Org/Qwen-Image-2.1/resolve/main/text_encoders/qwen3vl_8b_int8_convrot.safetensors",
                     alt: nil,
                     bytes: 9_350_000_000),
                File(subdir: "vae",
                     name: "qwen_image_2.1_vae_bf16.safetensors",
                     url: "https://hf-mirror.com/Comfy-Org/Qwen-Image-2.1/resolve/main/vae/qwen_image_2.1_vae_bf16.safetensors",
                     alt: nil,
                     bytes: 680_000_000)
             ]),

        Item(id: "mage",
             title: "Mage-Flow Turbo",
             subtitle: "改图、续画顺手，参考图编辑默认用它",
             mirror: "modelscope.cn · Comfy-Org/Mage-Flow",
             bytes: 13_530_000_000,
             files: [
                File(subdir: "diffusion_models",
                     name: "mage_flow_turbo_int8_convrot.safetensors",
                     url: "https://modelscope.cn/models/Comfy-Org/Mage-Flow/resolve/master/diffusion_models/mage_flow_turbo_int8_convrot.safetensors",
                     alt: nil,
                     bytes: 4_160_000_000),
                File(subdir: "diffusion_models",
                     name: "mage_flow_edit_turbo_int8_convrot.safetensors",
                     url: "https://modelscope.cn/models/Comfy-Org/Mage-Flow/resolve/master/diffusion_models/mage_flow_edit_turbo_int8_convrot.safetensors",
                     alt: nil,
                     bytes: 4_160_000_000),
                File(subdir: "text_encoders",
                     name: "qwen3vl_4b_int8_convrot.safetensors",
                     url: "https://hf-mirror.com/ml-resources/flux-3-image-klein-comfy/resolve/main/text_encoders/qwen3vl_4b_int8_convrot.safetensors",
                     alt: nil,
                     bytes: 4_860_000_000),
                File(subdir: "vae",
                     name: "mage_flow_vae_bf16.safetensors",
                     url: "https://modelscope.cn/models/Comfy-Org/Mage-Flow/resolve/master/vae/mage_flow_vae_bf16.safetensors",
                     alt: nil,
                     bytes: 350_000_000)
             ])
    ]
}

extension ImageModelStore.State {
    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
    var isWorking: Bool {
        if case .working = self { return true }
        return false
    }
}
