import Foundation
import AVFoundation

/// 语音播报：把回复念出来。
///
/// 只做本地合成（AVSpeechSynthesizer），不出网、不依赖任何云服务。
/// 默认不抢注意力：只有用户打开「自动朗读」或者手动点喇叭才说话。
@MainActor
final class SpeechService: NSObject, ObservableObject {

    static let shared = SpeechService()

    @Published private(set) var speaking = false

    /// 语速 0.35–0.62 之间比较接近真人；存盘，下次沿用
    @Published var rate: Float = {
        let v = UserDefaults.standard.float(forKey: "speech.rate")
        return v > 0.1 ? v : 0.48
    }() {
        didSet { UserDefaults.standard.set(rate, forKey: "speech.rate") }
    }

    /// 选中的嗓音 identifier；空 = 自动挑中文最优嗓音
    @Published var voiceID: String = UserDefaults.standard.string(forKey: "speech.voice") ?? "" {
        didSet { UserDefaults.standard.set(voiceID, forKey: "speech.voice") }
    }

    private let synth = AVSpeechSynthesizer()
    private var current: String = ""

    override private init() {
        super.init()
        synth.delegate = self
    }

    // MARK: 可用嗓音

    struct VoiceOption: Identifiable {
        let id: String
        let name: String
        let lang: String
        let quality: Int
    }

    /// 只列中文和英文，按质量排序：premium/enhanced 在前
    var voices: [VoiceOption] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("zh") || $0.language.hasPrefix("en") }
            .map { VoiceOption(id: $0.identifier, name: $0.name, lang: $0.language, quality: $0.quality.rawValue) }
            .sorted {
                if $0.lang.hasPrefix("zh") != $1.lang.hasPrefix("zh") { return $0.lang.hasPrefix("zh") }
                if $0.quality != $1.quality { return $0.quality > $1.quality }
                return $0.name < $1.name
            }
    }

    private func resolvedVoice(text: String) -> AVSpeechSynthesisVoice? {
        if !voiceID.isEmpty, let v = AVSpeechSynthesisVoice(identifier: voiceID) { return v }
        // 中文内容优先中文嗓音，其余挑系统默认
        let chinese = text.range(of: "\\p{Han}", options: .regularExpression) != nil
        let lang = chinese ? "zh-CN" : "en-US"
        let candidates = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language == lang }
            .sorted { $0.quality.rawValue > $1.quality.rawValue }
        return candidates.first ?? AVSpeechSynthesisVoice(language: lang)
    }

    // MARK: 播报

    func speak(_ raw: String) {
        let text = SpeechService.plain(raw, stripTrailingPause: true)
        guard !text.isEmpty else { return }
        stop()
        // Kokoro 装好了就优先用它，音色比系统嗓音自然；用不了再退回系统嗓音
        let kokoro = KokoroService.shared
        if kokoro.enabled, kokoro.isReady,
           kokoro.speak(text, completion: { [weak self] in self?.speaking = false }) {
            current = text
            speaking = true
            return
        }
        current = text

        let utter = AVSpeechUtterance(string: text)
        utter.voice = resolvedVoice(text: text)
        utter.rate = rate
        utter.pitchMultiplier = 1.0
        // 句子之间留一点气口，别像报菜名
        utter.preUtteranceDelay = 0.02
        utter.postUtteranceDelay = 0.04

        let session = AVAudioSessionCompatibility.prepare()
        _ = session
        synth.speak(utter)
        speaking = true
    }

    func stop() {
        // 手点停止 / 重新念时，先把流式那一路也掐掉，别两路声音叠在一起
        StreamingSpeaker.shared.stop()
        KokoroService.shared.stop()
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        speaking = false
        current = ""
    }

    func toggle(_ text: String) {
        if speaking { stop() } else { speak(text) }
    }

    // MARK: 文本清洗

    /// 念出来的东西不能带 Markdown 符号、代码块和链接
    nonisolated static func plain(_ raw: String, stripTrailingPause: Bool = false) -> String {
        SpeechText.plain(raw, stripTrailingPause: stripTrailingPause)
    }
}

extension SpeechService: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.speaking = false
            self.current = ""
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.speaking = false
            self.current = ""
        }
    }
}


// MARK: - 边生成边念

/// AI 一边往屏幕上吐字，这边一边按句念。
///
/// 两条路：
/// - 内置 Kokoro 就绪时走「合成流水线」：第 N 句在播，第 N+1 句同时在合成，
///   播完立刻接上，句间没有空档，也是这次要的效果；
/// - Kokoro 没装好 / 手动关掉时退回系统嗓音，用 AVSpeechSynthesizer 的原生队列。
@MainActor
final class StreamingSpeaker {
    static let shared = StreamingSpeaker()

    /// 一句话最长多少字还没等到标点就先念（防止一口气憋着不出声）
    private let softLimit = 96
    /// 第一块尽量短，让声音快点出来
    private let firstChunkMin = 14
    /// 之后每块至少攒这么多字再合成：块够长，句内语调才连得住
    private let chunkMin = 36
    /// 单块字数的硬上限，超过就不再等下一句
    private let chunkMax = 120

    // 系统嗓音
    private let synth = AVSpeechSynthesizer()
    private var rate: Float = 0.48
    private var voiceID = ""

    // 公共状态
    private var buffer = ""
    /// 已经按句切出来、还在等攒够字数的文本
    private var pending = ""
    /// 本轮已经送出去的块数，用来判断第一块要不要快点出
    private var emittedChunks = 0
    private var active = false
    private var finished = false

    // Kokoro 流水线
    private var useKokoro = false
    private var textQueue: [String] = []
    private var audioQueue: [URL] = []
    private var pumping = false
    /// 每次 begin / stop 递增，用来丢弃上一轮迟到的合成结果
    private var generation = 0

    private init() {}

    var isSpeaking: Bool { useKokoro ? pumping || synth.isSpeaking : synth.isSpeaking }

    /// 新一轮回答开始
    func begin(rate: Float, voice: String) {
        stop()
        buffer = ""
        pending = ""
        emittedChunks = 0
        finished = false
        active = true
        self.rate = rate
        self.voiceID = voice
        // Kokoro 默认就是首选，没就绪时才退回系统嗓音
        let kokoro = KokoroService.shared
        if kokoro.enabled {
            kokoro.prepareIfNeeded()
        }
        useKokoro = kokoro.enabled && kokoro.isReady
    }

    /// 流式增量进来
    func append(_ delta: String) {
        guard active else { return }
        buffer += delta
        flushReady(force: false)
    }

    /// 回答结束（或被截断）：前面攒的句子仍然会念完
    func finish() {
        guard active else { return }
        flushReady(force: true)
        active = false
        finished = true
        if !useKokoro { return }
        startPumpIfNeeded()
    }

    func stop() {
        generation += 1
        buffer = ""
        pending = ""
        emittedChunks = 0
        active = false
        finished = true
        textQueue.removeAll()
        let leftovers = audioQueue
        audioQueue.removeAll()
        pumping = false
        leftovers.forEach { try? FileManager.default.removeItem(at: $0) }
        if useKokoro { KokoroService.shared.stopStreamPlayback() }
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        useKokoro = false
    }

    // MARK: 切句

    /// 按标点切出完整句子，攒够了再交给合成，剩下的留在 buffer 里继续等
    ///
    /// 以前是每句单独合成，每块语调重新起头，块缝处一边不顿一边顿得死板；
    /// Kokoro 官方中文示例也是把同段句子连成一条合成，段落之间才留静音。
    private func flushReady(force: Bool) {
        let cleaned = buffer
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "(?m)^#{1,6}\\s*", with: "", options: .regularExpression)

        var rest = cleaned

        // 只要是完整的句子就切出来，先攒进 pending
        while let cut = Self.sentenceEnd(in: rest) {
            let head = String(rest[..<cut])
            rest = String(rest[cut...])
            let piece = SpeechService.plain(head)
            if !piece.isEmpty { pending += piece }
            emitPendingIfReady(final: false)
        }

        // 攒很长还没句号：按逗号或硬切，别让用户干等
        if let hard = Self.softCut(in: rest, limit: softLimit) {
            let head = String(rest[..<hard])
            rest = String(rest[hard...])
            var piece = SpeechService.plain(head)
            if !piece.isEmpty {
                // 硬切可能落在词中间，补个逗号让引擎停一下
                if let last = piece.last, !"。！？!?；;，、,…".contains(last) {
                    piece.append("，")
                }
                pending += piece
                emitPendingIfReady(final: false)
            }
        }

        buffer = rest
        if force { emitPendingIfReady(final: true) }
    }

    /// pending 够长就送出：第一块短一些求快，之后每块够长求语调连贯
    private func emitPendingIfReady(final: Bool) {
        let text = pending
        guard !text.isEmpty else { return }
        let need = emittedChunks == 0 ? firstChunkMin : chunkMin
        guard final || text.count >= need || text.count >= chunkMax else { return }

        pending = ""
        emittedChunks += 1
        let piece = final ? SpeechText.plain(text, stripTrailingPause: true) : text
        if !piece.isEmpty { enqueue(piece) }
    }

    /// 返回第一个句末标点之后的位置
    private static func sentenceEnd(in s: String) -> String.Index? {
        for (i, ch) in s.enumerated() {
            if "。！？!?；;".contains(ch) {
                // 句号后面还有引号的情况一起吞掉
                var idx = s.index(s.startIndex, offsetBy: i + 1)
                while idx < s.endIndex, "”\"」』）)".contains(s[idx]) {
                    idx = s.index(after: idx)
                }
                return idx
            }
            if ch == "\n" {
                return s.index(s.startIndex, offsetBy: i + 1)
            }
        }
        return nil
    }

    private static func softCut(in s: String, limit: Int) -> String.Index? {
        guard s.count > limit else { return nil }
        // 优先在逗号处断，让语气自然
        var lastComma: String.Index?
        for (i, ch) in s.enumerated() where i < limit {
            if "，、, ".contains(ch) {
                lastComma = s.index(s.startIndex, offsetBy: i + 1)
            }
        }
        if let c = lastComma, s.distance(from: s.startIndex, to: c) >= limit / 2 { return c }
        return s.index(s.startIndex, offsetBy: limit)
    }

    // MARK: 出声

    private func enqueue(_ text: String) {
        if useKokoro {
            textQueue.append(text)
            startPumpIfNeeded()
        } else {
            speakWithSystemVoice(text)
        }
    }

    private func speakWithSystemVoice(_ text: String) {
        let utter = AVSpeechUtterance(string: text)
        if !voiceID.isEmpty, let v = AVSpeechSynthesisVoice(identifier: voiceID) {
            utter.voice = v
        } else {
            let chinese = text.range(of: "\\p{Han}", options: .regularExpression) != nil
            let lang = chinese ? "zh-CN" : "en-US"
            let best = AVSpeechSynthesisVoice.speechVoices()
                .filter { $0.language == lang }
                .max { $0.quality.rawValue < $1.quality.rawValue }
            utter.voice = best ?? AVSpeechSynthesisVoice(language: lang)
        }
        utter.rate = rate
        utter.preUtteranceDelay = 0.0
        // 每句是独立 utterance，系统嗓音默认几乎不留缝，
        // 0.02 秒听感上就是"上一句尾巴咬住下一句开头"，这里放到 0.14 秒。
        utter.postUtteranceDelay = 0.08
        synth.speak(utter)
    }

    // MARK: Kokoro 流水线

    private func startPumpIfNeeded() {
        guard useKokoro, !pumping else { return }
        pumping = true
        let gen = generation
        Task { @MainActor [weak self] in
            await self?.runPump(gen: gen)
        }
    }

    /// 主循环：缺音频就合成，手上有音频就播，播的时候把下一句先合成好
    private func runPump(gen: Int) async {
        defer { if gen == generation { pumping = false } }
        while gen == generation {
            if audioQueue.isEmpty {
                if textQueue.isEmpty {
                    if finished { return }
                    // 模型还在吐字，等一等再来看有没有新句子
                    try? await Task.sleep(nanoseconds: 40_000_000)
                    continue
                }
                let text = textQueue.removeFirst()
                if let url = await KokoroService.shared.synthesizeForStream(text), gen == generation {
                    audioQueue.append(url)
                }
                continue
            }

            let url = audioQueue.removeFirst()
            // 一边播这一句，一边把下一句合成出来，播完能立刻接上
            var next: Task<URL?, Never>?
            if !textQueue.isEmpty {
                let t = textQueue.removeFirst()
                next = Task { await KokoroService.shared.synthesizeForStream(t) }
            }
            await KokoroService.shared.playForStream(url)
            try? FileManager.default.removeItem(at: url)
            if gen == generation {
                // 块尾是句号，Kokoro 自己会留一点静音，这里只补 60ms，
                // 别让词间听出机器的顿挫感。
                try? await Task.sleep(nanoseconds: 60_000_000)
            }
            if let u = await next?.value, gen == generation {
                audioQueue.append(u)
            }
        }
    }
}

/// macOS 上 AVAudioSession 不存在（那是 iOS API），这里留一层空壳，
/// 将来要接耳机检测之类再往里加，调用点不用改。
private enum AVAudioSessionCompatibility {
    @MainActor static func prepare() -> Bool { true }
}
