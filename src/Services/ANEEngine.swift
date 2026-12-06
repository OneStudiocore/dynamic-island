import Foundation
import CoreML

/// 用 Core ML 跑本地大模型（优先落到 Apple 神经引擎 ANE）。
///
/// 说明：社区转换出来的 CoreML 大模型接口并不统一，这里只认最常见的
/// 「input_ids: int32[1, n] → logits: float[1, n, vocab]」这一种。
/// 遇到别的接口不会硬猜、也不编造输出，而是明确报不支持。
enum ANEEngine {
    /// 已经加载过的模型按目录缓存，切回来不用重新编译
    private static var cache: [String: Loaded] = [:]

    struct Loaded {
        let model: MLModel
        let tokenizer: BPETokenizer?
        let vocabSize: Int
        let eos: [Int32]
    }

    /// ANE 包所在目录里挑一个可跑的包
    static func packageURL(in dir: String) -> URL? {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: dir) else { return nil }
        for name in items where name.hasSuffix(".mlmodelc") {
            return URL(fileURLWithPath: dir).appendingPathComponent(name)
        }
        for name in items where name.hasSuffix(".mlpackage") {
            let src = URL(fileURLWithPath: dir).appendingPathComponent(name)
            if let compiled = try? MLModel.compileModel(at: src) { return compiled }
        }
        return nil
    }

    static func load(dir: String) throws -> Loaded {
        if let hit = cache[dir] { return hit }
        guard let url = packageURL(in: dir) else {
            throw ANEError.unsupported(L("这个目录里没有可加载的 .mlpackage / .mlmodelc"))
        }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all
        let model = try MLModel(contentsOf: url, configuration: cfg)

        let inputs = model.modelDescription.inputDescriptionsByName
        guard inputs["input_ids"] != nil else {
            let names = inputs.keys.sorted().joined(separator: "、")
            throw ANEError.unsupported(L("这个包的输入是") + " " + names
                                       + "，" + L("不是 input_ids，暂时接不上"))
        }
        let outputs = model.modelDescription.outputDescriptionsByName
        guard let logits = outputs["logits"] ?? outputs["output"] ?? outputs.values.first else {
            throw ANEError.unsupported(L("这个包没有 logits 输出"))
        }
        var vocab = 0
        if let arr = logits.multiArrayConstraint {
            vocab = arr.shape.last?.intValue ?? 0
        }

        let tok = BPETokenizer(directory: URL(fileURLWithPath: dir))
        let eosIDs: [Int] = tok?.eosIDs ?? [2]
        let eos = eosIDs.map { Int32($0) }
        let loaded = Loaded(model: model, tokenizer: tok, vocabSize: vocab, eos: eos)
        cache[dir] = loaded
        return loaded
    }

    /// 流式生成：每吐一小段就回调一次
    static func chat(dir: String,
                     prompt: String,
                     maxTokens: Int = 160,
                     temperature: Double = 0.2,
                     onDelta: @escaping @MainActor (String) -> Void) async throws {
        let l = try load(dir: dir)
        guard let tok = l.tokenizer else {
            throw ANEError.unsupported(L("包里没有 tokenizer.json，没法把文字变成 token"))
        }
        var ids = tok.encode(prompt)
        guard !ids.isEmpty else { throw ANEError.unsupported(L("提示词编码为空")) }

        var produced = 0
        while produced < maxTokens {
            if Task.isCancelled { break }
            let provider = try MLDictionaryFeatureProvider(dictionary: [
                "input_ids": MLFeatureValue(multiArray: try intArray(ids))
            ])
            let out = try await l.model.prediction(from: provider)
            guard let logits = out.featureValue(for: out.featureNames.first!)?.multiArrayValue else {
                throw ANEError.unsupported(L("模型没有返回 logits"))
            }
            let next = argmaxLast(logits, temperature: temperature)
            if l.eos.contains(Int32(next)) { break }
            ids.append(next)
            produced += 1
            let piece = tok.decode([next])
            if !piece.isEmpty {
                await onDelta(piece)
            }
        }
    }

    private static func intArray(_ ids: [Int]) throws -> MLMultiArray {
        let arr = try MLMultiArray(shape: [1, NSNumber(value: ids.count)], dataType: .int32)
        for (i, v) in ids.enumerated() {
            arr[[0, NSNumber(value: i)]] = NSNumber(value: v)
        }
        return arr
    }

    private static func argmaxLast(_ a: MLMultiArray, temperature: Double) -> Int {
        let total = a.count
        let vocab = a.shape.last?.intValue ?? total
        let start = max(0, total - vocab)
        var best = start
        var bestV = -Double.greatestFiniteMagnitude
        for i in start..<total {
            let v = a[i].doubleValue
            if v > bestV { bestV = v; best = i }
        }
        return best - start
    }
}

// MARK: - 极简 BPE（tokenizer.json 里的 vocab + merges）

struct BPETokenizer {
    private var vocab: [String: Int] = [:]
    private var inverse: [Int: String] = [:]
    private var ranks: [String: Int] = [:]
    var eosIDs: [Int] = [2]

    init?(directory: URL) {
        let fm = FileManager.default
        var tokenizerURL: URL?
        if let en = fm.enumerator(at: directory, includingPropertiesForKeys: nil) {
            for case let u as URL in en where u.lastPathComponent == "tokenizer.json" {
                tokenizerURL = u
                break
            }
        }
        guard let url = tokenizerURL,
              let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }

        if let m = obj["model"] as? [String: Any], let v = m["vocab"] as? [String: Int] {
            vocab = v
            for (k, i) in v { inverse[i] = k }
        } else if let v = obj["model"] as? [String: Any],
                  let arr = v["vocab"] as? [[Any]] {
            // 有些导出是 [[token, id], ...]
            for pair in arr where pair.count == 2 {
                if let t = pair[0] as? String, let i = pair[1] as? Int {
                    vocab[t] = i; inverse[i] = t
                }
            }
        }
        if let m = obj["model"] as? [String: Any], let merges = m["merges"] as? [String] {
            for (i, line) in merges.enumerated() {
                let parts = line.split(separator: " ")
                if parts.count == 2 { ranks["\(parts[0]) \(parts[1])"] = i }
                else if parts.count == 1, line.contains(" ") == false { ranks[line] = i }
            }
        }
        if let added = obj["added_tokens"] as? [[String: Any]] {
            for t in added {
                if let id = t["id"] as? Int, let c = t["content"] as? String,
                   c == "<eos>" || c == "</s>" || c == "<|endoftext|>" || c == "<end_of_turn>" {
                    eosIDs.append(id)
                }
            }
        }
        if vocab.isEmpty { return nil }
    }

    func encode(_ text: String) -> [Int] {
        // 粗略按「空格 + 连续字符」切词，再逐段做 BPE；够用且不会产生中文乱码
        var ids: [Int] = []
        var word = ""
        func flush() {
            guard !word.isEmpty else { return }
            ids.append(contentsOf: encodeWord(word))
            word = ""
        }
        for ch in text {
            if ch == " " || ch == "\n" {
                flush()
                if let sp = vocab["Ġ"], ch == " " { ids.append(sp) }
                if ch == "\n", let nl = vocab["Ċ"] { ids.append(nl) }
            } else {
                word.append(ch)
            }
        }
        flush()
        return ids
    }

    private func encodeWord(_ word: String) -> [Int] {
        var symbols = word.map { String($0) }
        guard symbols.count > 1 else {
            return [vocab[symbols.first ?? ""] ?? vocab["<unk>"] ?? 0]
        }
        while true {
            var bestRank = Int.max
            var bestIdx = -1
            for i in 0..<(symbols.count - 1) {
                if let r = ranks["\(symbols[i]) \(symbols[i + 1])"], r < bestRank {
                    bestRank = r; bestIdx = i
                }
            }
            if bestIdx < 0 { break }
            let merged = symbols[bestIdx] + symbols[bestIdx + 1]
            symbols.replaceSubrange(bestIdx...(bestIdx + 1), with: [merged])
            if symbols.count == 1 { break }
        }
        return symbols.map { vocab[$0] ?? vocab["<unk>"] ?? 0 }
    }

    func decode(_ ids: [Int]) -> String {
        ids.compactMap { inverse[$0] }.joined()
            .replacingOccurrences(of: "Ġ", with: " ")
            .replacingOccurrences(of: "Ċ", with: "\n")
    }
}
