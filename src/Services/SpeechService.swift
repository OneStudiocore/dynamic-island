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
        let text = SpeechService.plain(raw)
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
    nonisolated static func plain(_ raw: String) -> String {
        var s = raw
        // 代码块整段跳过：念代码没人听得懂
        while let a = s.range(of: "```") {
            if let b = s.range(of: "```", range: a.upperBound..<s.endIndex) {
                s.removeSubrange(a.lowerBound..<b.upperBound)
            } else {
                s.removeSubrange(a.lowerBound..<s.endIndex)
            }
        }
        s = s.replacingOccurrences(of: "`", with: "")
        // 标题 / 引用 / 列表前缀
        s = s.replacingOccurrences(of: "(?m)^#{1,6}\\s*", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?m)^\\s*[-*+]\\s+", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?m)^\\s*>\\s?", with: "", options: .regularExpression)
        // 粗斜体与链接
        s = s.replacingOccurrences(of: "\\*\\*([^*]+)\\*\\*", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\*([^*]+)\\*", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "https?://\\S+", with: "", options: .regularExpression)
        // 连续空行合成一个停顿
        s = s.replacingOccurrences(of: "\\n{2,}", with: "。", options: .regularExpression)
        s = s.replacingOccurrences(of: "\n", with: "，")
        s = s.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        // 太长就念前 800 字，剩下的人自己看
        if s.count > 800 {
            let cut = s.index(s.startIndex, offsetBy: 800)
            s = String(s[..<cut]) + "……后面还有，看屏幕吧。"
        }
        return s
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
    private let softLimit = 48
    /// 太短的片段不念（「好。」这种）
    private let minChars = 4

    // 系统嗓音
    private let synth = AVSpeechSynthesizer()
    private var rate: Float = 0.48
    private var voiceID = ""

    // 公共状态
    private var buffer = ""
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

    /// 按标点切出能念的句子，剩下的留在 buffer 里继续攒
    private func flushReady(force: Bool) {
        let cleaned = buffer
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "(?m)^#{1,6}\\s*", with: "", options: .regularExpression)

        guard force else {
            var rest = cleaned
            while true {
                guard let cut = Self.sentenceEnd(in: rest) else { break }
                let head = String(rest[..<cut])
                rest = String(rest[cut...])
                let piece = SpeechService.plain(head)
                if piece.count >= minChars { enqueue(piece) }
            }
            // 攒太长还没标点：按逗号或硬切，先让声音出来
            if let hard = Self.softCut(in: rest, limit: softLimit) {
                let head = String(rest[..<hard])
                rest = String(rest[hard...])
                let piece = SpeechService.plain(head)
                if piece.count >= minChars { enqueue(piece) }
            }
            buffer = rest
            return
        }

        let piece = SpeechService.plain(cleaned)
        if !piece.isEmpty { enqueue(piece) }
        buffer = ""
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
        utter.postUtteranceDelay = 0.02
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
