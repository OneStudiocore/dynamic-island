import SwiftUI
import AppKit

/// 设置 · 「AI 增强」：把 MCP 工具、屏幕感知、语音播报、长期记忆收在一页。
/// 这四项都属于「让 AI 更贴手」的能力，跟模型本身无关，所以单列一页。
struct EnhancePage: View {
    @ObservedObject var model: IslandModel
    @ObservedObject private var hub = MCPHub.shared
    @ObservedObject private var memory = MemoryStore.shared
    @ObservedObject private var speech = SpeechService.shared
    @ObservedObject private var kokoro = KokoroService.shared


    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            mcpCard
            screenCard
            speechCard
            memoryCard
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(Tokens.Control.settingsAccent)
    }

    // MARK: MCP

    private var mcpCard: some View {
        SettingsCard(title: "外部工具 · MCP", anchor: "ai.mcp") {
            ToggleRow(label: "启用 MCP 工具",
                      hint: "接上文件、GitHub、数据库这些现成的 MCP 服务，AI 就能真的动手",
                      isOn: hub.enabled) { hub.enabled = $0 }

            if hub.enabled {
                ToggleRow(label: "让 AI 自动调用",
                          hint: "明确的只读工具直接调用；写文件、执行命令和陌生工具都会先弹审批卡",
                          isOn: hub.autoCall) { hub.autoCall = $0 }

                HStack(spacing: 8) {
                    Text("已加载 \(hub.tools.count) 个工具")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.55))
                    if hub.loading {
                        ProgressView().controlSize(.mini)
                    }
                    Spacer()
                    ExtensionButton(title: "重新加载") { hub.reload() }
                    ExtensionButton(title: "打开配置") { hub.openConfigFolder() }
                }

                if let err = hub.lastError {
                    Text(err)
                        .font(.system(size: 10))
                        .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.42))
                }

                ForEach(hub.statuses) { s in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(s.running ? Color(red: 0.35, green: 0.85, blue: 0.55)
                                            : Color.white.opacity(0.2))
                            .frame(width: 6, height: 6)
                        Text(s.id)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.white.opacity(0.8))
                        Text(s.running ? "\(s.toolCount) 个工具" : (s.error ?? "未启动"))
                            .font(.system(size: 10))
                            .foregroundColor(.white.opacity(0.4))
                            .lineLimit(1)
                        Spacer()
                    }
                }

                if hub.enabled, hub.statuses.isEmpty, !hub.loading {
                    Text("还没有配置服务。点「打开配置」，往 mcp.json 里加一项就行（同目录有示例说明）。")
                        .font(.system(size: 10.5))
                        .foregroundColor(.white.opacity(0.42))
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !hub.tools.isEmpty {
                    DisclosureGroup("看看这些工具能干什么") {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(hub.tools.prefix(40)) { t in
                                Text("· \(t.id) — \(t.shortDescription)")
                                    .font(.system(size: 10))
                                    .foregroundColor(.white.opacity(0.5))
                            }
                        }
                        .padding(.top, 4)
                    }
                    .font(.system(size: 10.5))
                    .foregroundColor(.white.opacity(0.5))
                }
            }
        }
    }

    // MARK: 屏幕感知

    private var screenCard: some View {
        SettingsCard(title: "屏幕感知") {
            Text("抓取窗口后，选中文字和 OCR 在本机处理；发送消息时，截图与屏幕文字会随这一轮对话交给当前模型端点。用云端模型时会离开本机，发完即清除屏幕附件。")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                ExtensionButton(title: "申请辅助功能权限") {
                    _ = ScreenContext.ensureAccessibility(prompt: true)
                }
                ExtensionButton(title: "抓一份看看") {
                    model.attachScreenContext()
                }
                ExtensionButton(title: "打开屏幕录制设置") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Spacer()
            }

            if model.screenCapturing {
                Text("正在读屏幕…").font(.system(size: 10)).foregroundColor(.white.opacity(0.45))
            } else if let snap = model.screenSnapshot {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(snap.appName) · \(snap.windowTitle.isEmpty ? "无标题窗口" : snap.windowTitle)")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.7))
                    Text(snap.selectedText.isEmpty
                         ? "没读到选中文字，OCR \(snap.ocrText.count) 字"
                         : "选中 \(snap.selectedText.count) 字，OCR \(snap.ocrText.count) 字")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.42))
                    if snap.image == nil {
                        Text("没抓到画面：去「系统设置 › 隐私与安全性 › 屏幕录制」勾上「灵动岛」，再抓一次就有 OCR 了。")
                            .font(.system(size: 10))
                            .foregroundColor(.orange.opacity(0.75))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: 语音

    private var speechCard: some View {
        SettingsCard(title: "语音播报", anchor: "ai.voice") {
            ToggleRow(label: "回复自动朗读",
                      hint: "回复完直接念出来；聊天栏右上角也有个喇叭可以随时点",
                      isOn: model.autoSpeak) { model.autoSpeak = $0 }

            ToggleRow(label: "用 Kokoro-82M 朗读",
                      hint: "内置的本机朗读引擎，声音比系统嗓音自然；没装好时会自动退回系统嗓音",
                      isOn: kokoro.enabled) { on in
                kokoro.enabled = on
                if on { kokoro.prepareIfNeeded() }
            }

            if kokoro.enabled {
                kokoroStatus
                if kokoro.isReady {
                    SettingRow(label: "声线") {
                        Picker("", selection: Binding(get: { kokoro.voice },
                                                      set: { kokoro.voice = $0 })) {
                            ForEach(KokoroService.voices, id: \.id) { v in
                                Text(v.name).tag(v.id)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(maxWidth: 200)
                    }
                    HStack(spacing: 10) {
                        Text("语速")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(.white.opacity(Tokens.A.primary))
                        SettingsSlider(value: Binding(get: { kokoro.speed },
                                              set: { kokoro.speed = $0 }),
                               range: 0.7...1.3)
                        Text(String(format: "%.2f×", kokoro.speed))
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundColor(.white.opacity(0.84))
                            .frame(width: 42, alignment: .trailing)
                        ExtensionButton(title: kokoro.playing ? "停" : "试听") {
                            if kokoro.playing {
                                kokoro.stop()
                            } else {
                                _ = kokoro.speak("你好，我是灵动岛。以后我可以用 Kokoro 把回答念给你听。")
                            }
                        }
                    }
                }
            }

            SettingRow(label: "系统嗓音") {
                Picker("", selection: Binding(get: { speech.voiceID },
                                              set: { speech.voiceID = $0 })) {
                    Text("自动选").tag("")
                    ForEach(speech.voices) { v in
                        Text("\(v.name) · \(v.lang)").tag(v.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 240)
            }

            HStack(spacing: 10) {
                Text("语速")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.white.opacity(Tokens.A.primary))
                SettingsSlider(value: Binding(get: { Double(speech.rate) },
                                      set: { speech.rate = Float($0) }),
                       range: 0.32...0.62)
                Text(String(format: "%.2f", speech.rate))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundColor(.white.opacity(0.84))
                    .frame(width: 34, alignment: .trailing)
                ExtensionButton(title: speech.speaking ? "停" : "试听") {
                    if speech.speaking {
                        speech.stop()
                    } else {
                        speech.speak("你好，我是灵动岛。以后我可以把回答念给你听。")
                    }
                }
            }
        }
    }

    /// Kokoro 的安装状态：就绪显示绿点 + 体积，缺文件给一个安装按钮，安装中显示进度
    private var kokoroStatus: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(kokoro.isReady ? Color(red: 0.35, green: 0.85, blue: 0.55)
                                     : (kokoro.phase == .failed ? Color(red: 1.0, green: 0.45, blue: 0.42)
                                                                : Color(red: 0.95, green: 0.7, blue: 0.2)))
                .frame(width: 6, height: 6)
            Text(kokoro.isReady ? L("Kokoro-82M · 已就绪（310 MB 模型，本机推理）")
                                : (kokoro.status.isEmpty ? L("还没内置 Kokoro-82M") : kokoro.status))
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            if kokoro.isBusy {
                ProgressView().controlSize(.mini).scaleEffect(0.7)
                Text("\(Int(kokoro.progress * 100))%")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.white.opacity(0.4))
            } else if !kokoro.isReady {
                ExtensionButton(title: kokoro.phase == .failed ? "重试" : "一键内置") {
                    kokoro.install()
                }
            }
            if !kokoro.detail.isEmpty, !kokoro.isReady {
                Text(kokoro.detail)
                    .font(.system(size: 9.5))
                    .foregroundColor(.white.opacity(0.28))
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: 记忆

    private var memoryCard: some View {
        SettingsCard(title: "长期记忆") {
            ToggleRow(label: "记住聊过的内容",
                      hint: "每次提问前，先从历史对话和笔记里翻出相关的几条当参考",
                      isOn: memory.enabled) { memory.enabled = $0 }

            if memory.enabled {
                HStack(spacing: 10) {
                    Text(memory.summary)
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.55))
                    Spacer()
                    Text("每次带 \(memory.topK) 条")
                        .font(.system(size: 10.5))
                        .foregroundColor(.white.opacity(0.42))
                    Stepper("", value: Binding(get: { memory.topK },
                                               set: { memory.topK = $0 }),
                            in: 1...8)
                        .labelsHidden()
                        .controlSize(.mini)
                }

                TextField("试试搜一句，看能翻出什么", text: $memory.previewQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .padding(7)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Tokens.S.sunken))
                if !memory.previewQuery.isEmpty {
                    let hits = memory.search(memory.previewQuery)
                    if hits.isEmpty {
                        Text("没找到相关记忆").font(.system(size: 10)).foregroundColor(.white.opacity(0.35))
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(hits.enumerated()), id: \.offset) { _, h in
                                Text("· " + String(h.doc.text.prefix(120)).replacingOccurrences(of: "\n", with: " "))
                                    .font(.system(size: 10))
                                    .foregroundColor(.white.opacity(0.5))
                                    .lineLimit(2)
                            }
                        }
                    }
                }

                HStack {
                    Spacer()
                    ExtensionButton(title: "清空记忆") {
                        memory.forgetAll()
                        memory.previewQuery = ""
                    }
                }
            }
        }
    }
}
