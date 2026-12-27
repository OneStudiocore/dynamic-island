import Foundation
import AVFoundation
import Speech
import Combine

/// 岛内语音听写：按一下说，再按一下停。
///
/// 不录音存档，只把识别到的文字实时回填输入框；优先用本机识别，
/// 中文模型没下好时退回系统在线识别。
final class DictationService: ObservableObject {

    @Published private(set) var recording = false
    @Published private(set) var level: Double = 0
    @Published private(set) var transcript = ""
    @Published private(set) var message: String?

    /// 每次有新的识别结果就回调，参数是当前整段文字（不是增量）
    var onText: ((String) -> Void)?

    /// 语音视觉任务使用：检测到一段有效文字后，停顿一段时间自动结束。
    var autoStopOnSilence = false
    var silenceInterval: TimeInterval = 1.5
    var onAutoFinalized: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var wantsOnDevice = true
    private var session = UUID()
    private var startToken = UUID()
    private var levelTick = 0
    private var tapInstalled = false
    private var silenceWorkItem: DispatchWorkItem?
    private var autoFinalized = false

    var isAvailable: Bool {
        SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))?.isAvailable == true
    }

    func toggle() {
        if recording { stop() } else { start() }
    }

    func start() {
        guard !recording else { return }
        message = nil
        transcript = ""
        level = 0
        autoFinalized = false
        silenceWorkItem?.cancel()
        let token = UUID()
        startToken = token

        ensureAuthorized { [weak self] allowed, reason in
            guard let self, self.startToken == token else { return }
            guard allowed else {
                self.message = reason ?? "没有麦克风或语音识别权限"
                return
            }
            DispatchQueue.main.async {
                guard self.startToken == token else { return }
                self.beginSession(token: token)
            }
        }
    }

    func stop() {
        startToken = UUID()
        silenceWorkItem?.cancel()
        silenceWorkItem = nil
        guard recording else { return }
        session = UUID()
        recording = false
        level = 0
        teardown()
    }

    private func scheduleSilenceCheck() {
        guard autoStopOnSilence, recording, !autoFinalized else { return }
        silenceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.finishBySilence()
        }
        silenceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + silenceInterval, execute: work)
    }

    private func finishBySilence() {
        guard autoStopOnSilence, recording, !autoFinalized else { return }
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        autoFinalized = true
        silenceWorkItem?.cancel()
        silenceWorkItem = nil
        onAutoFinalized?(text)
        stop()
    }

    // MARK: - 权限

    private func ensureAuthorized(_ done: @escaping (Bool, String?) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            guard status == .authorized else {
                let text: String
                switch status {
                case .denied: text = "语音识别被拒绝了，去系统设置里打开"
                case .restricted: text = "这台机器限制了语音识别"
                case .notDetermined: text = "还没拿到语音识别权限"
                default: text = "语音识别不可用"
                }
                done(false, text)
                return
            }

            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized:
                done(true, nil)
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    done(granted, granted ? nil : "麦克风被拒绝了，去系统设置里打开")
                }
            default:
                done(false, "麦克风被拒绝了，去系统设置里打开")
            }
        }
    }

    // MARK: - 识别

    private func beginSession(token: UUID) {
        guard startToken == token, !recording else { return }
        message = nil

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")),
              recognizer.isAvailable else {
            message = "中文语音识别暂时不可用"
            return
        }
        self.recognizer = recognizer

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            message = "没有找到可用的麦克风"
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        // 先试本机：不联网、延迟低；系统说支持但中文包没下时，下一轮自动退回在线
        if wantsOnDevice, recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        self.request = request

        let current = UUID()
        session = current

        if tapInstalled {
            input.removeTap(onBus: 0)
            tapInstalled = false
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            request.append(buffer)
            guard let self else { return }
            self.levelTick += 1
            guard self.levelTick % 3 == 0 else { return }
            let value = Self.rms(buffer)
            DispatchQueue.main.async {
                guard self.session == current else { return }
                // 讲话大概 0.02~0.25，压到 0~1 给波形用
                self.level = min(1, max(0, (value - 0.008) * 9))
                if self.level > 0.08 { self.scheduleSilenceCheck() }
            }
        }
        tapInstalled = true

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            DispatchQueue.main.async {
                guard self.session == current else { return }

                if let result {
                    let text = result.bestTranscription.formattedString
                    self.transcript = text
                    self.onText?(text)
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.scheduleSilenceCheck()
                    }
                    if result.isFinal {
                        self.stop()
                    }
                }

                if let error, self.recording {
                    let ns = error as NSError
                    // 1110 = 没听到话；用户自己按停也会走到这里，不必报错
                    if ns.code != 1110 {
                        if ns.code == 1101 || ns.code == 1107 {
                            self.wantsOnDevice = false
                            self.message = "本机中文语音包没准备好，再按一次会走在线识别"
                        } else {
                            self.message = "听写中断：\(error.localizedDescription)"
                        }
                    }
                    self.stop()
                }
            }
        }

        do {
            engine.prepare()
            recording = true
            try engine.start()
        } catch {
            recording = false
            message = "麦克风启动失败：\(error.localizedDescription)"
            teardown()
        }
    }

    private func teardown() {
        if engine.isRunning { engine.stop() }
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        request?.endAudio()
        task?.finish()
        request = nil
        task = nil
    }

    private static func rms(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let data = buffer.floatChannelData?[0] else { return 0 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<count {
            let v = data[i]
            sum += v * v
        }
        return Double(sqrt(sum / Float(count)))
    }
}
