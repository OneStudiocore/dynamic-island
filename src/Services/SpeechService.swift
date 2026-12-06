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

/// macOS 上 AVAudioSession 不存在（那是 iOS API），这里留一层空壳，
/// 将来要接耳机检测之类再往里加，调用点不用改。
private enum AVAudioSessionCompatibility {
    @MainActor static func prepare() -> Bool { true }
}
