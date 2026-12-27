import Foundation
import AppKit

/// 本机 ComfyUI 出图客户端：提交一张 9:16 竖图、沿采样过程回报真实进度、把成片取回本地。
///
/// 和 LlamaService 一样不引第三方依赖：HTTP 走 URLSession，进度的实时性靠 ComfyUI 的
/// `/ws`（每采样一步推一帧 `progress`，value / max 就是步数）。
final class ImageGenService {
    static let shared = ImageGenService()

    /// 一次出图的参数。默认 576×1024（正好 9:16）+ 10 步：
    /// M4 上 1024² / 16 步要 6 分多，缩到这个尺寸大约一分半，进度条走完就出片。
    struct Job {
        var prompt: String
        var width: Int = 576
        var height: Int = 1024
        var steps: Int = 10
        var seed: Int = Int.random(in: 0...Int(Int32.max))
        /// 成片收尾走哪条路：无 / 单图超分 / 生成式超分
        var detail: IslandModel.ImageDetail = .single
        /// 交给哪个模型：FLUX 3 / Qwen 2.1 / Mage-Flow
        var model: IslandModel.ImageModel = .flux3
        /// 参考图（本地路径）。有值就走「改这张图」的编辑链路，没有就是文生图
        var referencePath: String? = nil
    }

    enum GenError: LocalizedError {
        case offline
        case rejected(String)
        case emptyResult
        case badImage
        case timeout
        case cancelled

        var errorDescription: String? {
            switch self {
            case .offline: return "连不上本机图像服务（ComfyUI 8188 没开）"
            case .rejected(let m): return m
            case .emptyResult: return "服务没返回图片"
            case .badImage: return "取回的图片解不开"
            case .timeout: return "出图超时"
            case .cancelled: return "已停止出图"
            }
        }
    }

    /// 端点可在设置里改，默认本机 ComfyUI
    var endpoint: String {
        UserDefaults.standard.string(forKey: "imggen.endpoint") ?? AppEndpoints.comfyUIDefault
    }

    /// 当前跑着的任务：用来支持「停止」——先掐本地等待，再让服务端中断采样，别白烧 GPU
    private var runningPromptID: String?
    private var cancelled = false

    /// 换模型前先把上一个模型的权重从内存里请出去：
    /// Qwen 的文本编码器就 8.7G，两个模型的权重叠在一起立刻顶到 10G 以上
    private func unloadModels(base: URL) async {
        var req = URLRequest(url: base.appendingPathComponent("free"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 20
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "unload_models": true, "free_memory": true
        ])
        _ = try? await URLSession.shared.data(for: req)
        // 卸载不是瞬时的，给服务端一点时间把权重真的放掉
        try? await Task.sleep(nanoseconds: 800_000_000)
    }

    /// 上一次真正加载进显存的模型，用来判断要不要先卸载
    private var loadedModel: IslandModel.ImageModel?

    // MARK: - 探活

    /// 服务在不在：`/system_stats` 是 ComfyUI 最轻的一个接口
    func probe() async -> Bool {
        guard let base = URL(string: endpoint) else { return false }
        var req = URLRequest(url: base.appendingPathComponent("system_stats"))
        req.timeoutInterval = 2.5
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse else { return false }
        return http.statusCode == 200
    }

    // MARK: - 出图

    /// 提交并等到成片落地。`onProgress` 给 0…1，主线程回调。
    func generate(_ job: Job,
                  onProgress: @escaping (Double) -> Void) async throws -> URL {
        guard let base = URL(string: endpoint) else { throw GenError.offline }
        guard await probe() else { throw GenError.offline }

        cancelled = false
        // 换人之前先清场：内存要一直待在 10G 以下，不能让两套权重同时挂着
        if let loaded = loadedModel, loaded != job.model {
            await unloadModels(base: base)
            loadedModel = nil
        }
        loadedModel = job.model
        let clientID = UUID().uuidString

        // 参考图得先躺进 ComfyUI 的 input 目录，LoadImage 才认
        var reference: String?
        if let path = job.referencePath {
            let url = URL(fileURLWithPath: path)
            guard let data = try? Data(contentsOf: url),
                  let uploaded = await upload(data, base: base) else {
                throw GenError.rejected("参考图读不出来")
            }
            reference = uploaded
        }

        // 收尾要占掉最后一段进度；选「无」时整条都给采样，否则进度走满了还得干等
        let samplingEnd = job.detail == .off ? 1.0 : 0.82
        // 先连 WS 再提交，免得第一步的进度帧丢在门外
        let socket = openProgressSocket(clientID: clientID) { p in
            onProgress(min(1, max(0, p)) * samplingEnd)
        }
        defer { socket?.cancel(with: .goingAway, reason: nil) }

        let promptID = try await submit(job, reference: reference, base: base, clientID: clientID)
        runningPromptID = promptID
        defer { runningPromptID = nil }

        let file = try await waitForImage(promptID: promptID, base: base)
        let raw = try await fetch(file, base: base)

        switch job.detail {
        case .off:
            onProgress(1)
            return raw

        case .single:
            // 超分 + 增强占 84%…100%，进度来自 ncnn 自己打的百分比
            return await polish(raw, destination: nil, from: 0.84, onProgress: onProgress) ?? raw

        case .generative:
            // 重绘占 84%…90%，放大占 90%…100%
            onProgress(0.84)
            let redrawn = await redraw(raw, prompt: job.prompt) { p in
                onProgress(0.84 + 0.06 * min(1, max(0, p)))
            }
            let target = redrawn ?? raw
            let hd = await polish(target, destination: Self.hdURL(beside: raw),
                                  from: 0.90, onProgress: onProgress)
            if let redrawn, redrawn != raw { try? FileManager.default.removeItem(at: redrawn) }
            return hd ?? target
        }
    }

    /// 收尾：模型放大 + 轻增强。`destination` 为空就落在源图旁边（xxx_hd.png）
    private func polish(_ source: URL, destination: URL?,
                        from start: Double,
                        onProgress: @escaping (Double) -> Void) async -> URL? {
        await Task.detached(priority: .utility, operation: {
            ImagePolish.run(source, destination: destination) { p in
                onProgress(start + (1 - start) * p)
            }
        }).value
    }

    /// 停止：本地立刻返回，服务端顺手 interrupt，省得它继续把这一步算完
    func stop() {
        cancelled = true
        guard let base = URL(string: endpoint),
              let id = runningPromptID else { return }
        var req = URLRequest(url: base.appendingPathComponent("interrupt"))
        req.httpMethod = "POST"
        Task.detached { try? await URLSession.shared.data(for: req) }
        _ = id
    }

    // MARK: - 提交工作流

    private func submit(_ job: Job, reference: String?, base: URL, clientID: String) async throws -> String {
        try await submitWorkflow(Self.workflow(job, reference: reference), base: base, clientID: clientID)
    }

    private func submitWorkflow(_ wf: [String: Any], base: URL,
                                clientID: String) async throws -> String {
        let body: [String: Any] = ["prompt": wf, "client_id": clientID]

        var req = URLRequest(url: base.appendingPathComponent("prompt"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 20
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw GenError.offline }
        guard http.statusCode == 200 else {
            // ComfyUI 的报错长在 node_errors 里，挑第一条给用户看就够了
            let text = String(data: data, encoding: .utf8) ?? ""
            throw GenError.rejected(Self.shortError(text) ?? "提交失败 HTTP \(http.statusCode)")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["prompt_id"] as? String else {
            throw GenError.rejected("服务没给 prompt_id")
        }
        return id
    }

    private static func shortError(_ raw: String) -> String? {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let err = obj["error"] as? [String: Any] {
            if let msg = err["message"] as? String { return msg }
        }
        if let nodeErrors = obj["node_errors"] as? [String: Any],
           let first = nodeErrors.values.first as? [String: Any],
           let errors = first["errors"] as? [[String: Any]],
           let msg = errors.first?["message"] as? String {
            return msg
        }
        return raw.isEmpty ? nil : String(raw.prefix(120))
    }

    // MARK: - 进度

    private func openProgressSocket(clientID: String,
                                    onProgress: @escaping (Double) -> Void) -> URLSessionWebSocketTask? {
        var comps = URLComponents(string: endpoint.replacingOccurrences(of: "http", with: "ws") + "/ws")
        comps?.queryItems = [URLQueryItem(name: "clientId", value: clientID)]
        guard let url = comps?.url else { return nil }

        let task = URLSession.shared.webSocketTask(with: url)
        task.resume()
        onProgress(0.01)

        Task { [weak task] in
            while let task, task.state == .running {
                guard let msg = try? await task.receive() else { return }
                guard case .string(let text) = msg,
                      let data = text.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let type = obj["type"] as? String else { continue }

                if type == "progress",
                   let d = obj["data"] as? [String: Any],
                   let value = d["value"] as? Int,
                   let maxStep = d["max"] as? Int, maxStep > 0 {
                    let pct = min(1, max(0, Double(value) / Double(maxStep)))
                    await MainActor.run { onProgress(pct) }
                }
            }
        }
        return task
    }

    // MARK: - 等结果 / 取图

    private struct OutputFile { let filename: String; let subfolder: String; let type: String }

    private func waitForImage(promptID: String, base: URL) async throws -> OutputFile {
        let deadline = Date().addingTimeInterval(20 * 60)
        var req = URLRequest(url: base.appendingPathComponent("history/\(promptID)"))
        req.timeoutInterval = 5

        while Date() < deadline {
            if cancelled { throw GenError.cancelled }
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let entry = obj[promptID] as? [String: Any],
               let outputs = entry["outputs"] as? [String: Any] {
                for (_, node) in outputs {
                    guard let node = node as? [String: Any],
                          let images = node["images"] as? [[String: Any]],
                          let first = images.first,
                          let name = first["filename"] as? String else { continue }
                    return OutputFile(filename: name,
                                      subfolder: first["subfolder"] as? String ?? "",
                                      type: first["type"] as? String ?? "output")
                }
                // 有 outputs 但没图：这一单被服务端判失败了
                throw GenError.emptyResult
            }
            try? await Task.sleep(nanoseconds: 900_000_000)
        }
        throw GenError.timeout
    }

    /// 把成片取回本地落盘，不做任何收尾——收尾由调用方决定走哪条路
    private func fetch(_ file: OutputFile, base: URL,
                       prefix: String = "imggen") async throws -> URL {
        var comps = URLComponents(url: base.appendingPathComponent("view"),
                                  resolvingAgainstBaseURL: false)
        comps?.queryItems = [
            URLQueryItem(name: "filename", value: file.filename),
            URLQueryItem(name: "subfolder", value: file.subfolder),
            URLQueryItem(name: "type", value: file.type)
        ]
        guard let url = comps?.url else { throw GenError.emptyResult }

        let (data, _) = try await URLSession.shared.data(from: url)
        guard NSImage(data: data) != nil else { throw GenError.badImage }

        let dir = Self.imagesDir()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = Self.stampFormatter.string(from: Date())
        let dest = dir.appendingPathComponent("\(prefix)_\(stamp).png")
        try data.write(to: dest, options: .atomic)
        return dest
    }

    static func hdURL(beside raw: URL) -> URL {
        raw.deletingPathExtension().appendingPathExtension("hd.png")
    }

    // MARK: - 生成式超分

    /// 先把图丢回模型里低 denoise 重画一遍，再交给 Real-ESRGAN 放大。
    /// 重画这一步才是「算法涂抹并增强」——方块不是被抹平的，是被模型按提示词重新画过的。
    /// 失败就返回 nil，调用方退回单图超分，不至于连图都出不来。
    private func redraw(_ source: URL, prompt: String,
                        onProgress: @escaping (Double) -> Void) async -> URL? {
        guard let base = URL(string: endpoint) else { return nil }
        guard let shot = try? Data(contentsOf: source),
              let size = Self.pixelSize(source) else { return nil }
        guard let uploaded = await upload(shot, base: base) else { return nil }

        let clientID = UUID().uuidString
        let socket = openProgressSocket(clientID: clientID) { p in onProgress(p) }
        defer { socket?.cancel(with: .goingAway, reason: nil) }

        let wf = Self.redrawWorkflow(prompt: prompt, image: uploaded,
                                     width: size.width, height: size.height)
        guard let id = try? await submitWorkflow(wf, base: base, clientID: clientID),
              let file = try? await waitForImage(promptID: id, base: base),
              let out = try? await fetch(file, base: base, prefix: "redraw") else { return nil }
        return out
    }

    /// ComfyUI 的 /upload/image：图必须先躺进它的 input 目录，LoadImage 才认
    private func upload(_ data: Data, base: URL) async -> String? {
        let boundary = "----island\(UUID().uuidString)"
        var body = Data()
        func add(_ text: String) { body.append(Data(text.utf8)) }

        add("--\(boundary)\r\n")
        add("Content-Disposition: form-data; name=\"image\"; filename=\"island_src.png\"\r\n")
        add("Content-Type: image/png\r\n\r\n")
        body.append(data)
        add("\r\n--\(boundary)\r\n")
        add("Content-Disposition: form-data; name=\"overwrite\"\r\n\r\ntrue\r\n")
        add("--\(boundary)--\r\n")

        var req = URLRequest(url: base.appendingPathComponent("upload/image"))
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 30
        req.httpBody = body

        guard let (respData, _) = try? await URLSession.shared.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
              let name = obj["name"] as? String else { return nil }
        if let sub = obj["subfolder"] as? String, !sub.isEmpty { return "\(sub)/\(name)" }
        return name
    }

    private static func pixelSize(_ url: URL) -> (width: Int, height: Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    static func imagesDir() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                           in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("DynamicIsland/images", isDirectory: true)
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f
    }()

    // MARK: - 工作流

    /// 按模型分发：同一个 Job，FLUX 3 / Qwen 2.1 / Mage-Flow 各走各的图；
    /// 带参考图时再切到编辑变体（Qwen 是同一个模型，Mage 换成 edit 权重）
    static func workflow(_ job: Job, reference: String? = nil) -> [String: Any] {
        switch job.model {
        case .flux3:
            return reference.map { fluxEditWorkflow(job, image: $0) } ?? fluxWorkflow(job)
        case .qwen:
            return qwenWorkflow(job, image: reference)
        case .mage:
            return mageWorkflow(job, image: reference)
        }
    }

    /// FLUX 3 Klein 的 API 版图（和 ComfyUI 里那份官方 workflow 等价，只是摊平成 /prompt 认的结构）
    static func fluxWorkflow(_ job: Job) -> [String: Any] {
        func encode(_ text: String) -> [String: Any] {
            ["class_type": "CLIPTextEncode", "inputs": ["text": text, "clip": ["10", 0]]]
        }
        return [
            "3": [
                "class_type": "KSampler",
                "inputs": [
                    "seed": job.seed,
                    "steps": job.steps,
                    "cfg": 1.0,
                    "sampler_name": "euler",
                    "scheduler": "simple",
                    "denoise": 1.0,
                    "model": ["12", 0],
                    "positive": ["6", 0],
                    "negative": ["7", 0],
                    "latent_image": ["5", 0]
                ]
            ],
            "4": [
                "class_type": "UNETLoader",
                "inputs": [
                    "unet_name": "flux3-image-klein-int8-convrot.safetensors",
                    "weight_dtype": "default"
                ]
            ],
            "5": [
                "class_type": "EmptyFlux2LatentImage",
                "inputs": ["width": job.width, "height": job.height, "batch_size": 1]
            ],
            "6": encode(job.prompt),
            "7": encode(""),
            "8": [
                "class_type": "VAEDecode",
                "inputs": ["samples": ["3", 0], "vae": ["11", 0]]
            ],
            "9": [
                "class_type": "SaveImage",
                "inputs": ["filename_prefix": "island_imggen", "images": ["8", 0]]
            ],
            "10": [
                "class_type": "CLIPLoader",
                "inputs": [
                    "clip_name": "qwen3vl_4b_int8_convrot.safetensors",
                    "type": "flux3",
                    "device": "default"
                ]
            ],
            "11": [
                "class_type": "VAELoader",
                "inputs": ["vae_name": "flux2-vae.safetensors"]
            ],
            "12": [
                "class_type": "ModelSamplingFlux",
                "inputs": [
                    "max_shift": 2.77259,
                    "base_shift": 2.77259,
                    "width": job.width,
                    "height": job.height,
                    "model": ["4", 0]
                ]
            ]
        ]
    }

    /// 图生图：结构照抄原图，细节交给模型重画。
    /// 0.25 / 8 步是实测出来的平衡点——0.38 时姿势会飘（猫的前爪和尾巴都挪位），
    /// 0.25 时构图基本不动，毛发的走向明显变实。
    static func redrawWorkflow(prompt: String, image: String,
                               width: Int, height: Int,
                               steps: Int = 8, denoise: Double = 0.25) -> [String: Any] {
        func encode(_ text: String) -> [String: Any] {
            ["class_type": "CLIPTextEncode", "inputs": ["text": text, "clip": ["10", 0]]]
        }
        return [
            "1": ["class_type": "LoadImage", "inputs": ["image": image]],
            "2": ["class_type": "VAEEncode", "inputs": ["pixels": ["1", 0], "vae": ["11", 0]]],
            "3": [
                "class_type": "KSampler",
                "inputs": [
                    "seed": Int.random(in: 0...Int(Int32.max)),
                    "steps": steps,
                    "cfg": 1.0,
                    "sampler_name": "euler",
                    "scheduler": "simple",
                    "denoise": denoise,
                    "model": ["12", 0],
                    "positive": ["6", 0],
                    "negative": ["7", 0],
                    "latent_image": ["2", 0]
                ]
            ],
            "4": [
                "class_type": "UNETLoader",
                "inputs": [
                    "unet_name": "flux3-image-klein-int8-convrot.safetensors",
                    "weight_dtype": "default"
                ]
            ],
            "6": encode(prompt),
            "7": encode(""),
            "8": [
                "class_type": "VAEDecode",
                "inputs": ["samples": ["3", 0], "vae": ["11", 0]]
            ],
            "9": [
                "class_type": "SaveImage",
                "inputs": ["filename_prefix": "island_redraw", "images": ["8", 0]]
            ],
            "10": [
                "class_type": "CLIPLoader",
                "inputs": [
                    "clip_name": "qwen3vl_4b_int8_convrot.safetensors",
                    "type": "flux3",
                    "device": "default"
                ]
            ],
            "11": ["class_type": "VAELoader", "inputs": ["vae_name": "flux2-vae.safetensors"]],
            "12": [
                "class_type": "ModelSamplingFlux",
                "inputs": [
                    "max_shift": 2.77259,
                    "base_shift": 2.77259,
                    "width": width,
                    "height": height,
                    "model": ["4", 0]
                ]
            ]
        ]
    }

    /// FLUX 3 的编辑链路：没有专门的编辑权重，就用参考图做图生图，
    /// 0.62 的 denoise 是「照着原图改，但允许明显动结构」的档——改风格、改天色、换材质够用。
    static func fluxEditWorkflow(_ job: Job, image: String) -> [String: Any] {
        var wf = Self.fluxWorkflow(job)
        let size = Self.pixelSize(URL(fileURLWithPath: image))
        let w = size?.width ?? job.width
        let h = size?.height ?? job.height
        wf["1"] = ["class_type": "LoadImage", "inputs": ["image": image]]
        wf["2"] = ["class_type": "VAEEncode", "inputs": ["pixels": ["1", 0], "vae": ["11", 0]]]
        wf["3"] = [
            "class_type": "KSampler",
            "inputs": [
                "seed": job.seed,
                "steps": max(job.steps, 12),
                "cfg": 1.0,
                "sampler_name": "euler",
                "scheduler": "simple",
                "denoise": 0.62,
                "model": ["12", 0],
                "positive": ["6", 0],
                "negative": ["7", 0],
                "latent_image": ["2", 0]
            ]
        ]
        wf["5"] = ["class_type": "EmptyLatentImage",
                   "inputs": ["width": w, "height": h, "batch_size": 1]]
        return wf
    }

    /// Qwen Image 2.1 Turbo 的固定 8 步 sigma 表，抄错一位就出灰图
    static let qwenSigmas = "1.0, 0.978453, 0.95418, 0.926626, 0.89508, 0.845148, 0.704534, 0.414568, 0"

    /// Qwen 2.1 Turbo：生成和编辑是同一个模型，区别只在于给不给 TextEncode 塞参考图。
    /// 不给的时候 latent 走 EmptyLatentImage；给了就直接用编码节点吐出来的 latent。
    static func qwenWorkflow(_ job: Job, image: String?) -> [String: Any] {
        var encode: [String: Any] = [
            "clip": ["3", 0],
            "prompt": job.prompt,
            "negative_prompt": "",
            "resolution": 1024,
            "vae": ["4", 0]
        ]
        if image != nil { encode["images.image_1"] = ["14", 0] }

        var wf: [String: Any] = [
            "1": [
                "class_type": "UNETLoader",
                "inputs": [
                    "unet_name": "qwen_image_2.1_turbo_int8_convrot.safetensors",
                    "weight_dtype": "default"
                ]
            ],
            "2": [
                "class_type": "QwenImage21Cache",
                "inputs": ["model": ["1", 0], "device": "auto", "dtype": "default"]
            ],
            "3": [
                "class_type": "CLIPLoader",
                "inputs": [
                    "clip_name": "qwen3vl_8b_int8_convrot.safetensors",
                    "type": "qwen_image",
                    "device": "default"
                ]
            ],
            "4": ["class_type": "VAELoader",
                  "inputs": ["vae_name": "qwen_image_2.1_vae_bf16.safetensors"]],
            "5": ["class_type": "TextEncodeQwenImage21", "inputs": encode],
            "6": [
                "class_type": "CFGGuider",
                "inputs": ["model": ["2", 0], "positive": ["5", 0],
                           "negative": ["5", 1], "cfg": 1.0]
            ],
            "7": ["class_type": "RandomNoise", "inputs": ["noise_seed": job.seed]],
            "8": ["class_type": "KSamplerSelect", "inputs": ["sampler_name": "euler"]],
            "9": ["class_type": "ManualSigmas", "inputs": ["sigmas": Self.qwenSigmas]],
            "10": [
                "class_type": "SamplerCustomAdvanced",
                "inputs": [
                    "noise": ["7", 0],
                    "guider": ["6", 0],
                    "sampler": ["8", 0],
                    "sigmas": ["9", 0],
                    "latent_image": image == nil ? ["11", 0] : ["5", 2]
                ]
            ],
            "12": ["class_type": "VAEDecode",
                   "inputs": ["samples": ["10", 0], "vae": ["4", 0]]],
            "13": ["class_type": "SaveImage",
                   "inputs": ["filename_prefix": "island_imggen", "images": ["12", 0]]]
        ]
        if image != nil {
            wf["14"] = ["class_type": "LoadImage", "inputs": ["image": image!]]
        } else {
            wf["11"] = ["class_type": "EmptyLatentImage",
                        "inputs": ["width": job.width, "height": job.height, "batch_size": 1]]
        }
        return wf
    }

    /// Mage-Flow Turbo：4 步、cfg 1、simple 调度；文本编码器复用本机那份 Qwen3VL-4B。
    /// 带参考图时换成 edit 权重，尺寸跟参考图（宽高传 0 就是这个意思）。
    static func mageWorkflow(_ job: Job, image: String?) -> [String: Any] {
        let unet = image == nil
            ? "mage_flow_turbo_int8_convrot.safetensors"
            : "mage_flow_edit_turbo_int8_convrot.safetensors"

        var encode: [String: Any] = [
            "clip": ["3", 0],
            "prompt": job.prompt,
            "negative_prompt": "",
            "width": image == nil ? job.width : 0,
            "height": image == nil ? job.height : 0,
            "batch_size": 1
        ]
        if image != nil { encode["images.image_1"] = ["8", 0] }

        var wf: [String: Any] = [
            "1": [
                "class_type": "UNETLoader",
                "inputs": ["unet_name": unet, "weight_dtype": "default"]
            ],
            "3": [
                "class_type": "CLIPLoader",
                "inputs": [
                    "clip_name": "qwen3vl_4b_int8_convrot.safetensors",
                    "type": "mage",
                    "device": "default"
                ]
            ],
            "4": ["class_type": "VAELoader",
                  "inputs": ["vae_name": "mage_flow_vae_bf16.safetensors"]],
            "5": ["class_type": "TextEncodeMageFlowEdit", "inputs": encode],
            "6": [
                "class_type": "KSampler",
                "inputs": [
                    "seed": job.seed,
                    "steps": 4,
                    "cfg": 1.0,
                    "sampler_name": "euler",
                    "scheduler": "simple",
                    "denoise": 1.0,
                    "model": ["1", 0],
                    "positive": ["5", 0],
                    "negative": ["5", 1],
                    "latent_image": ["5", 2]
                ]
            ],
            "7": ["class_type": "VAEDecode",
                  "inputs": ["samples": ["6", 0], "vae": ["4", 0]]],
            "9": ["class_type": "SaveImage",
                  "inputs": ["filename_prefix": "island_imggen", "images": ["7", 0]]]
        ]
        if let image {
            wf["8"] = ["class_type": "LoadImage", "inputs": ["image": image]]
        }
        return wf
    }
}
