import SwiftUI
import AppKit
import CoreGraphics

/// AI 页里的「本地视觉操控」实验入口。
///
/// 这里不重新实现鼠标 / 键盘 Agent：只负责把任务、MiniCPM-V 模型选择和权限状态
/// 接到现有聊天工具循环。真正的截图、点击和输入仍走 AgentToolCenter 的审批与审计。
struct VisionPilotView: View {
    @ObservedObject var model: IslandModel
    let scale: CGFloat

    @State private var goal = ""
    @State private var notice: String?
    @State private var detailsOpen = false
    @State private var launching = false
    @StateObject private var voice = DictationService()
    @State private var accessibilityGranted = AXIsProcessTrusted()
    @State private var screenGranted = CGPreflightScreenCaptureAccess()

    private let preferredModel = "openbmb/minicpm-v4.7:1b"

    private let examples: [(title: String, prompt: String)] = [
        ("只观察当前屏幕", "先看当前屏幕，说出最前面的窗口和 3 个可操作元素；这一步只观察，不要点击。"),
        ("打开网页并逐步确认", "打开 Safari 并进入指定网页，每一步都先截图确认；遇到登录、验证码、支付或下载保存确认就停下。"),
        ("找到搜索框并输入", "在当前应用里找到搜索框，输入我接下来给出的关键词；真正输入前先等我批准。")
    ]

    private var targetModel: String? {
        // 单独配了视觉操控端点就不依赖 Ollama 的模型列表
        if model.guiEndpointActive { return model.guiModel }
        if model.llamaModels.contains(preferredModel) { return preferredModel }
        let both = model.llamaModels.filter {
            model.visionModels.contains($0) && model.toolModels.contains($0)
        }
        return both.first
    }

    private var canStart: Bool {
        targetModel != nil
            && !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !model.chatBusy
    }

    private var modelSummary: String {
        if model.guiEndpointActive { return "GUI Agent 专用端点已接" }
        guard let target = targetModel else { return "正在查找本地视觉模型…" }
        if target == preferredModel { return "MiniCPM-V 1B 已就绪" }
        return target.components(separatedBy: "/").last ?? target
    }

    private var permissionSummary: String {
        switch (accessibilityGranted, screenGranted) {
        case (true, true):
            return "截图、鼠标和键盘权限已就绪"
        case (false, false):
            return "需要辅助功能和屏幕录制权限"
        case (false, true):
            return "还需要辅助功能权限"
        case (true, false):
            return "还需要屏幕录制权限"
        }
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 8 * scale) {
                taskCard
                statusCard
                if detailsOpen {
                    modelCard
                    permissionCard
                }
                safetyRow
            }
            .padding(.trailing, 4 * scale)
            .padding(.bottom, 4 * scale)
        }
        .onAppear {
            refreshPermissions()
            if !accessibilityGranted || !screenGranted { detailsOpen = true }
            voice.autoStopOnSilence = true
            voice.silenceInterval = 1.5
            voice.onText = { goal = $0 }
            voice.onAutoFinalized = { requestStart($0) }
            if model.llamaModels.isEmpty { model.refreshLlamaModels() }
            Task { await model.ensureVisionCaps(force: false) }
        }
        .onDisappear {
            voice.autoStopOnSilence = false
            voice.onAutoFinalized = nil
            voice.stop()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissions()
        }
    }

    private var taskCard: some View {
        card {
            VisionCloudStage(scale: scale,
                             listening: voice.recording,
                             launching: launching,
                             level: voice.level)

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8 * scale, style: .continuous)
                    .fill(Color.white.opacity(0.055))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8 * scale, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 0.6 * scale)
                    )

                if goal.isEmpty {
                    Text("让它先看屏幕，再决定下一步；点击和输入前会请求批准。")
                        .font(.system(size: 7.4 * scale))
                        .foregroundColor(.white.opacity(0.28))
                        .padding(8 * scale)
                        .allowsHitTesting(false)
                }

                TextEditor(text: $goal)
                    .font(.system(size: 7.6 * scale))
                    .foregroundColor(.white.opacity(0.9))
                    .scrollContentBackground(.hidden)
                    .background(Color.clear)
                    .padding(5 * scale)
                    .frame(minHeight: 66 * scale)
            }

            if let voiceMessage = voice.message {
                Text(voiceMessage)
                    .font(.system(size: 6.8 * scale))
                    .foregroundColor(.white.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 7 * scale) {
                exampleMenu
                voiceButton
                Spacer(minLength: 0)
                Button(action: { requestStart() }) {
                    HStack(spacing: 5 * scale) {
                        Image(systemName: launching ? "cursorarrow.motionlines" : "play.fill")
                            .font(.system(size: 7 * scale, weight: .bold))
                        Text(launching ? "正在出发…" : (model.chatBusy ? "正在执行…" : "开始"))
                            .font(.system(size: 8.2 * scale, weight: .semibold))
                    }
                    .foregroundColor(canStart && !launching ? Color.black : Color.white.opacity(0.32))
                    .padding(.horizontal, 14 * scale)
                    .padding(.vertical, 7 * scale)
                    .background(RoundedRectangle(cornerRadius: 8 * scale, style: .continuous)
                        .fill(canStart && !launching ? Color.white : Color.white.opacity(0.10)))
                }
                .buttonStyle(.plain)
                .disabled(!canStart || launching)
            }
        }
    }

    private var voiceButton: some View {
        Button {
            if voice.recording {
                voice.stop()
            } else {
                voice.start()
            }
        } label: {
            HStack(spacing: 4 * scale) {
                Image(systemName: voice.recording ? "mic.fill" : "mic")
                    .font(.system(size: 7 * scale, weight: .semibold))
                Text(voice.recording ? "停止" : "语音")
                    .font(.system(size: 7.2 * scale, weight: .medium))
            }
            .foregroundColor(voice.recording ? Color.black : Color.white.opacity(0.62))
            .padding(.horizontal, 8 * scale)
            .padding(.vertical, 6 * scale)
            .background(RoundedRectangle(cornerRadius: 7 * scale, style: .continuous)
                .fill(voice.recording ? Color.white : Color.white.opacity(0.055)))
        }
        .buttonStyle(.plain)
    }

    private var exampleMenu: some View {
        Menu {
            ForEach(examples.indices, id: \.self) { index in
                Button(examples[index].title) {
                    goal = examples[index].prompt
                }
            }
        } label: {
            HStack(spacing: 4 * scale) {
                Image(systemName: "sparkles")
                    .font(.system(size: 7 * scale, weight: .semibold))
                Text("示例")
                    .font(.system(size: 7.2 * scale, weight: .medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 5.8 * scale, weight: .semibold))
            }
            .foregroundColor(.white.opacity(0.58))
            .padding(.horizontal, 8 * scale)
            .padding(.vertical, 6 * scale)
            .background(RoundedRectangle(cornerRadius: 7 * scale, style: .continuous)
                .fill(Color.white.opacity(0.055)))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var statusCard: some View {
        HStack(alignment: .center, spacing: 7 * scale) {
            Circle()
                .fill(targetModel == nil ? Color.white.opacity(0.28) : Color.white)
                .frame(width: 6 * scale, height: 6 * scale)

            VStack(alignment: .leading, spacing: 2 * scale) {
                Text(modelSummary)
                    .font(.system(size: 7.7 * scale, weight: .semibold))
                    .foregroundColor(.white.opacity(0.84))
                    .lineLimit(1)
                Text(permissionSummary)
                    .font(.system(size: 6.9 * scale))
                    .foregroundColor(.white.opacity(needsPermission ? 0.58 : 0.36))
                    .lineLimit(1)
            }

            Spacer(minLength: 4 * scale)
            smallButton(detailsOpen ? "收起" : "模型与权限") {
                withAnimation(IslandModel.quick) { detailsOpen.toggle() }
            }
        }
        .padding(9 * scale)
        .background(RoundedRectangle(cornerRadius: 9 * scale, style: .continuous)
            .fill(Color.white.opacity(0.04)))
        .overlay(
            RoundedRectangle(cornerRadius: 9 * scale, style: .continuous)
                .stroke(Color.white.opacity(0.06), lineWidth: 0.6 * scale)
        )
    }

    private var modelCard: some View {
        card(symbol: "eye.circle", title: "视觉模型") {
            HStack(spacing: 6 * scale) {
                Text(targetModel ?? "等待 Ollama 返回模型列表")
                    .font(.system(size: 7.4 * scale, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.72))
                    .lineLimit(1)
                Spacer(minLength: 0)
                smallButton("刷新") {
                    model.refreshLlamaModels()
                    Task { await model.ensureVisionCaps(force: true) }
                }
            }

            VStack(alignment: .leading, spacing: 4 * scale) {
                Text("视觉操控专用端点（留空就走上面的 Ollama，两边互不抢占）")
                    .font(.system(size: 6.9 * scale))
                    .foregroundColor(.white.opacity(0.4))
                TextField("http://127.0.0.1:8099", text: guiEndpointField)
                    .textFieldStyle(.plain)
                    .font(.system(size: 7.1 * scale, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.86))
                    .padding(.horizontal, 7 * scale)
                    .padding(.vertical, 5 * scale)
                    .background(RoundedRectangle(cornerRadius: 6 * scale)
                        .fill(Color.white.opacity(model.guiEndpointActive ? 0.09 : 0.05)))
                TextField("模型名，如 models/MiniCPM-V-4.7-1B", text: guiModelField)
                    .textFieldStyle(.plain)
                    .font(.system(size: 7.1 * scale, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.86))
                    .padding(.horizontal, 7 * scale)
                    .padding(.vertical, 5 * scale)
                    .background(RoundedRectangle(cornerRadius: 6 * scale)
                        .fill(Color.white.opacity(model.guiEndpointActive ? 0.09 : 0.05)))
            }

            Text("优先使用 \(preferredModel)。复杂网页的坐标判断仍可能失败，建议先从只观察的小任务开始。")
                .font(.system(size: 6.9 * scale))
                .foregroundColor(.white.opacity(0.34))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var guiEndpointField: Binding<String> {
        Binding(get: { model.guiEndpoint }, set: { model.saveGuiEndpoint($0) })
    }

    private var guiModelField: Binding<String> {
        Binding(get: { model.guiModel }, set: { model.saveGuiModel($0) })
    }

    private var permissionCard: some View {
        card(symbol: "hand.raised", title: "系统权限") {
            permissionRow(
                title: "辅助功能",
                detail: accessibilityGranted ? "可投递鼠标和键盘事件" : "允许后才能点击和输入",
                granted: accessibilityGranted,
                actionTitle: "打开设置"
            ) {
                GUIControl.openAccessibilitySettings()
            }

            permissionRow(
                title: "屏幕录制",
                detail: screenGranted ? "可截图回读当前界面" : "允许后模型才能看到屏幕",
                granted: screenGranted,
                actionTitle: screenGranted ? "系统设置" : "请求授权"
            ) {
                if screenGranted {
                    GUIControl.openScreenRecordingSettings()
                } else {
                    _ = CGRequestScreenCaptureAccess()
                    notice = "如果系统弹出授权，请允许后回到本页。"
                    Task {
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                        refreshPermissions()
                    }
                }
            }

            if let notice {
                Text(notice)
                    .font(.system(size: 6.9 * scale))
                    .foregroundColor(.white.opacity(0.58))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var safetyRow: some View {
        HStack(alignment: .top, spacing: 5 * scale) {
            Image(systemName: "checkmark.shield")
                .font(.system(size: 7.4 * scale, weight: .semibold))
                .foregroundColor(.white.opacity(0.38))
                .padding(.top, 1 * scale)
            Text("点击、输入和打开网页仍会进入批准卡；密码、支付、验证码、系统权限和最终保存确认会交给你。")
                .font(.system(size: 6.8 * scale))
                .foregroundColor(.white.opacity(0.34))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 2 * scale)
    }

    private var needsPermission: Bool {
        !accessibilityGranted || !screenGranted
    }

    private func refreshPermissions() {
        accessibilityGranted = AXIsProcessTrusted()
        screenGranted = CGPreflightScreenCaptureAccess()
    }

    private func card<Content: View>(symbol: String? = nil,
                                    title: String? = nil,
                                    @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7 * scale) {
            if let title {
                HStack(spacing: 5 * scale) {
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 8.5 * scale, weight: .semibold))
                            .foregroundColor(.white.opacity(0.72))
                    }
                    Text(title)
                        .font(.system(size: 8.6 * scale, weight: .semibold))
                        .foregroundColor(.white.opacity(0.9))
                    Spacer(minLength: 0)
                }
            }
            content()
        }
        .padding(9 * scale)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9 * scale, style: .continuous)
            .fill(Color.white.opacity(0.045)))
        .overlay(
            RoundedRectangle(cornerRadius: 9 * scale, style: .continuous)
                .stroke(Color.white.opacity(0.07), lineWidth: 0.6 * scale)
        )
    }

    private func permissionRow(title: String, detail: String, granted: Bool,
                               actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 6 * scale) {
            Circle()
                .fill(granted ? Color.white : Color.white.opacity(0.24))
                .frame(width: 5.5 * scale, height: 5.5 * scale)
                .padding(.top, 3 * scale)

            VStack(alignment: .leading, spacing: 2 * scale) {
                Text(title)
                    .font(.system(size: 7.7 * scale, weight: .semibold))
                    .foregroundColor(.white.opacity(0.84))
                Text(detail)
                    .font(.system(size: 6.8 * scale))
                    .foregroundColor(.white.opacity(0.36))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4 * scale)
            smallButton(actionTitle, action: action)
        }
    }

    private func smallButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 6.9 * scale, weight: .semibold))
                .foregroundColor(.white.opacity(0.78))
                .padding(.horizontal, 7 * scale)
                .padding(.vertical, 4 * scale)
                .background(RoundedRectangle(cornerRadius: 6 * scale, style: .continuous)
                    .fill(Color.white.opacity(0.08)))
                .overlay(
                    RoundedRectangle(cornerRadius: 6 * scale, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 0.5 * scale)
                )
        }
        .buttonStyle(.plain)
    }

    private func requestStart(_ spokenTask: String? = nil) {
        guard !launching, !model.chatBusy else { return }
        guard let target = targetModel else {
            notice = "还没找到可用的视觉模型，请确认 Ollama 已启动并已安装 \(preferredModel)。"
            detailsOpen = true
            return
        }

        let task = (spokenTask ?? goal).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty else { return }
        goal = task
        launching = true

        Task { @MainActor in
            // 给“鼠标从云里出发”的动画留出很短的播放时间，再进入对话审批流。
            try? await Task.sleep(nanoseconds: 850_000_000)
            beginAgent(task: task, targetModel: target)
        }
    }

    private func beginAgent(task: String, targetModel target: String) {
        // 专用端点只在这一轮生效，不动对话用的 Ollama 模型选择
        model.markVisionRun(needsScreenVision: ComputerControl.needsScreenVision(task))
        if !model.guiEndpointActive, model.llamaModel != target {
            model.chooseModel(target)
        }

        model.chatDraft = """
        请使用视觉操控工具完成任务：\(task)

        执行要求：
        1. 先调用 local.gui_screenshot 观察当前屏幕，返回结果里同时带有编号候选控件清单；已有最新截图时不要重复截取。
        2. 能在清单里找到目标时，用 local.mouse_action 传 index 点击（编号比估坐标准）；清单里确实没有目标时，才用 x/y 归一化坐标点，或先打开应用、滚动、搜索再重新截图。
        3. 要点的东西不在当前界面（比如另一个应用、网页地址栏），先切过去或打开应用，再重新截图找编号，不要凭记忆点。
        4. 每轮只推进一个最必要动作；需要点击、输入、快捷键或打开应用/网址时，等待批准后再执行。
        5. 动作后重新截图确认；如果页面没变化，最多换一种方法重试，不要连续乱点。
        6. 遇到密码、支付、验证码、系统权限、最终保存位置或大文件下载确认，立即停止并交给我。
        7. 完成后用简短中文说明做了什么、卡在哪里、下一步需要我做什么。
        """

        withAnimation(IslandModel.quick) {
            model.workHubMode = nil
            model.panel = .chat
        }
        model.sendChat()
    }
}

/// 视觉操控入口的云包鼠标动画：发送后鼠标离开云心，留下鼠标形状的空域。
private struct VisionCloudStage: View {
    let scale: CGFloat
    let listening: Bool
    let launching: Bool
    let level: Double

    @State private var floating = false

    var body: some View {
        HStack(spacing: 9 * scale) {
            ZStack {
                ForEach(0..<2, id: \.self) { index in
                    Circle()
                        .stroke(Color.white.opacity(listening ? 0.16 : 0.07), lineWidth: 0.7 * scale)
                        .frame(width: (42 + CGFloat(index) * 10) * scale,
                               height: (42 + CGFloat(index) * 10) * scale)
                        .scaleEffect(listening ? 1 + level * 0.12 + CGFloat(index) * 0.03 : 1)
                        .opacity(listening ? 0.9 : 0.5)
                }

                Image(systemName: "cloud.fill")
                    .font(.system(size: 39 * scale, weight: .medium))
                    .foregroundColor(.white.opacity(0.92))
                    .overlay(
                        VisionArrowCursor()
                            .frame(width: 8.4 * scale, height: 12.6 * scale)
                            .blendMode(.destinationOut)
                    )
                    .compositingGroup()
                    .offset(y: floating ? -1.4 * scale : 1.4 * scale)

                VisionArrowCursor()
                    .frame(width: 8.4 * scale, height: 12.6 * scale)
                    .shadow(color: .white.opacity(launching ? 0.28 : 0),
                            radius: 1.1 * scale, x: 0, y: 0)
                    .offset(x: launching ? 20 * scale : 0,
                            y: launching ? -17 * scale : 0)
                    .scaleEffect(launching ? 0.72 : 1)
                    .opacity(launching ? 0.95 : 1)
            }
            .frame(width: 64 * scale, height: 52 * scale)

            VStack(alignment: .leading, spacing: 3 * scale) {
                Text(title)
                    .font(.system(size: 8.4 * scale, weight: .semibold))
                    .foregroundColor(.white.opacity(0.88))
                Text(detail)
                    .font(.system(size: 6.9 * scale))
                    .foregroundColor(.white.opacity(0.38))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
                floating = true
            }
        }
        .animation(.spring(response: 0.42, dampingFraction: 0.72), value: launching)
        .animation(.easeOut(duration: 0.12), value: level)
    }

    private var title: String {
        if launching { return "鼠标正在出发" }
        if listening { return "正在听你说" }
        return "语音视觉操控"
    }

    private var detail: String {
        if launching { return "停顿自动发送后，MiniCPM 会先看屏幕再操作。" }
        if listening { return "说完停一下会自动发送；敏感操作仍会请你批准。" }
        return "点麦克风直接说任务，也可以在下面输入。"
    }
}

/// macOS 风格箭头光标；云动画里只使用纯黑填充，不用实体鼠标图标。
private struct VisionArrowCursor: View {
    var color: Color = .black

    var body: some View {
        VisionArrowShape()
            .fill(color)
    }
}

private struct VisionArrowShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()
        path.move(to: CGPoint(x: 0.02 * w, y: 0.01 * h))
        path.addLine(to: CGPoint(x: 0.02 * w, y: 0.88 * h))
        path.addLine(to: CGPoint(x: 0.29 * w, y: 0.69 * h))
        path.addLine(to: CGPoint(x: 0.48 * w, y: 0.99 * h))
        path.addLine(to: CGPoint(x: 0.64 * w, y: 0.91 * h))
        path.addLine(to: CGPoint(x: 0.45 * w, y: 0.61 * h))
        path.addLine(to: CGPoint(x: 0.94 * w, y: 0.61 * h))
        path.closeSubpath()
        return path
    }
}

/// 视觉操控的紧凑语音云：药丸收回后向下展开的中等云 + 状态条 + 动态回答条。
struct VoicePilotCompactView: View {
    @ObservedObject var model: IslandModel
    @StateObject private var voice = DictationService()
    @State private var draft = ""
    @State private var didAutoStart = false
    @State private var wasBusy = false
    @State private var cursorFlight = false
    @State private var cursorTrail = false
    @State private var lastEscAt = Date.distantPast
    @State private var escMonitor: Any?
    @State private var shouldResumeListening = true
    @FocusState private var inputFocused: Bool

    private var answer: String { model.voicePilotAnswer }

    private var statusText: String {
        if voice.recording { return "正在听…" }
        if !model.pendingApproval.isEmpty { return "需要你确认操作" }
        if model.pendingAgentQuestion != nil { return "需要你回答" }
        if model.chatBusy {
            if !answer.isEmpty { return "正在回答…" }
            return model.voicePilotControlHint ? "正在操控…" : "正在思考…"
        }
        if let message = voice.message, !message.isEmpty { return message }
        return answer.isEmpty ? "点麦克风继续说" : "回答完成"
    }

    var body: some View {
        VStack(spacing: 8) {
            inputBar
            statusBar

            if !answer.isEmpty {
                Text(answer)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundColor(.white.opacity(0.92))
                    .multilineTextAlignment(.leading)
                    .lineLimit(4)
                    .textSelection(.enabled)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(white: 0.075))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            installDoubleEscMonitor()
            voice.autoStopOnSilence = true
            voice.silenceInterval = 1.5
            voice.onText = { draft = $0 }
            voice.onAutoFinalized = { text in
                shouldResumeListening = true
                Task { @MainActor in submit(text) }
            }
            guard !didAutoStart else { return }
            didAutoStart = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { @MainActor in
                guard model.voicePilotActive else { return }
                voice.start()
            }
        }
        .onDisappear {
            removeDoubleEscMonitor()
            voice.stop()
        }
        .onReceive(model.$pendingApproval) { items in
            // 写操作/命令审批必须使用既有完整审批卡，紧凑云不替代授权链路。
            if !items.isEmpty { model.exitVoicePilotToChat() }
        }
        .onReceive(model.$pendingAgentQuestion) { question in
            if question != nil { model.exitVoicePilotToChat() }
        }
        .onReceive(model.$chatBusy) { busy in
            let previous = wasBusy
            wasBusy = busy
            guard previous, !busy, model.voicePilotActive,
                  shouldResumeListening,
                  draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !inputFocused,
                  model.pendingApproval.isEmpty,
                  model.pendingAgentQuestion == nil else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { @MainActor in
                guard model.voicePilotActive, !model.chatBusy,
                      shouldResumeListening,
                      draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !inputFocused,
                      model.pendingApproval.isEmpty,
                      model.pendingAgentQuestion == nil else { return }
                withAnimation(.easeOut(duration: 0.28)) {
                    cursorFlight = false
                    cursorTrail = false
                }
                voice.start()
            }
        }
    }

    private var inputBar: some View {
        HStack(spacing: 9) {
            Button {
                if voice.recording {
                    shouldResumeListening = false
                    voice.stop()
                } else {
                    shouldResumeListening = true
                    voice.start()
                }
            } label: {
                Image(systemName: voice.recording ? "waveform" : "mic.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(voice.recording ? .black : .white.opacity(0.72))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(voice.recording ? Color.white : Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .keyboardShortcut("d", modifiers: .command)
            .help(voice.recording ? "停止听写（⌘D）" : "开始语音输入（⌘D）")

            TextField("输入指令，或直接说…", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white.opacity(0.94))
                .focused($inputFocused)
                .onSubmit(sendDraft)
                .onChange(of: inputFocused) { _, focused in
                    guard focused else { return }
                    shouldResumeListening = false
                    if voice.recording { voice.stop() }
                }

            if model.chatBusy {
                Button(action: userInitiatedStop) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.black)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.white))
                }
                .buttonStyle(.plain)
                .help("停止当前任务")
            } else if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button(action: sendDraft) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.black)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.white))
                }
                .buttonStyle(.plain)
                .help("发送")
            }

            compactButton("arrow.up.left.and.arrow.down.right", help: "展开完整对话") {
                model.exitVoicePilotToChat()
            }
            compactButton("xmark", help: "收起操控条") {
                model.closeVoicePilot()
            }
        }
        .padding(.horizontal, 12)
        .frame(height: PanelMetrics.Content.voicePilotInput)
        .background(
            RoundedRectangle(cornerRadius: 23, style: .continuous)
                .fill(Color(white: 0.075))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 23, style: .continuous)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            if model.chatBusy {
                ProgressView()
                    .controlSize(.mini)
                    .tint(.white.opacity(0.82))
                    .frame(width: 14, height: 14)
            } else {
                Circle()
                    .fill(Color.white.opacity(voice.recording ? 0.92 : 0.34))
                    .frame(width: 7, height: 7)
            }

            Text(statusText)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(.white.opacity(0.72))
                .lineLimit(1)

            Spacer(minLength: 4)

            if model.chatBusy {
                Text("双击 Esc 停止")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.38))
                    .lineLimit(1)
            } else if voice.recording {
                CompactVoiceLevel(level: voice.level)
            } else {
                Text("⌘D 语音")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.34))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 13)
        .frame(height: PanelMetrics.Content.voicePilotStatus)
        .background(Capsule().fill(Color.white.opacity(0.055)))
        .overlay(Capsule().stroke(Color.white.opacity(0.07), lineWidth: 1))
    }

    private func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        shouldResumeListening = false
        submit(text)
    }

    private func userInitiatedStop() {
        // 用户明确停止后，不要在 chatBusy 收尾时把语音听写重新拉起来。
        shouldResumeListening = false
        if voice.recording { voice.stop() }
        cursorFlight = false
        cursorTrail = false
        model.stopChat()
    }

    private func installDoubleEscMonitor() {
        guard escMonitor == nil else { return }
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53,
                  model.voicePilotActive,
                  model.chatBusy,
                  model.pendingApproval.isEmpty,
                  model.pendingAgentQuestion == nil else {
                return event
            }

            // 输入框聚焦时，Esc 可能用于取消草稿；此时不拦截，停止请点按钮。
            if let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
               editor.isEditable {
                return event
            }

            let now = Date()
            if now.timeIntervalSince(lastEscAt) <= 1.0 {
                lastEscAt = .distantPast
                userInitiatedStop()
                return nil
            }
            lastEscAt = now
            return event
        }
    }

    private func removeDoubleEscMonitor() {
        if let monitor = escMonitor {
            NSEvent.removeMonitor(monitor)
            escMonitor = nil
        }
    }

    private var cloudStage: some View {
        ZStack {
            VoiceCloudShape()
                .fill(Color.white)
                .scaleEffect(1 + CGFloat(voice.level) * 0.018)
                .animation(.easeOut(duration: 0.12), value: voice.level)
                .shadow(color: .black.opacity(0.22), radius: 12, x: 0, y: 6)

            ForEach(0..<4, id: \.self) { index in
                VisionArrowCursor(color: .black.opacity(0.10 + Double(3 - index) * 0.035))
                    .frame(width: 15 - CGFloat(index) * 0.7,
                           height: 15 - CGFloat(index) * 0.7)
                    .offset(x: cursorFlight ? CGFloat(9 + index * 9) : 0,
                            y: cursorFlight ? CGFloat(-4 - index * 5) : 0)
                    .opacity(cursorTrail ? 1 : 0)
                    .animation(
                        .timingCurve(0.42, 0, 0.2, 1, duration: 0.72)
                            .delay(0.055 * Double(index)),
                        value: cursorFlight
                    )
            }

            VisionArrowCursor(color: .black)
                .frame(width: 19, height: 19)
                .offset(x: cursorFlight ? 54 : 0, y: cursorFlight ? -27 : 0)
                .opacity(cursorFlight ? 0 : 1)
                .animation(.easeIn(duration: 0.78), value: cursorFlight)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(VoiceCloudShape())
    }

    private func compactButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(.white.opacity(0.58))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }



/// 记住「上一个不是灵动岛自己的前台应用」：视觉流程要点它时，得先把它扶回前台，
/// 否则候选清单全是灵动岛自己的按钮（实际踩过：点地址栏结果点到了岛里的输入框）。
final class VisionTargetApp {
    static let shared = VisionTargetApp()
    private(set) var lastOther: NSRunningApplication?
    private var observing = false

    func startObserving() {
        guard !observing else { return }
        observing = true
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                           object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier,
                  app.activationPolicy == .regular
            else { return }
            self?.lastOther = app
        }
    }

    /// 屏幕上最前面那个「不是灵动岛」的普通应用窗口所属进程。
    /// 用窗口层级找，不用抢焦点：抢焦点会把用户的 Safari 顶到最前，反而打断他看的东西。
    func targetPid() -> pid_t? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                   kCGNullWindowID) as? [[String: Any]]
        else { return lastOther?.processIdentifier }
        let mine = getpid()
        for info in list {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != mine,
                  let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let w = bounds["Width"] as? Double, w > 240
            else { continue }
            return pid
        }
        return lastOther?.processIdentifier
    }

    /// 灵动岛自己当前是前台时，把上一个真实应用扶回前台，再抓清单。
    func ensureRealAppFrontmost() {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Bundle.main.bundleIdentifier,
              let target = lastOther, !target.isTerminated
        else { return }
        target.activate(options: [])
        usleep(280_000)
    }
}

    /// 专用模型是按「任务 + 整屏截图 + 候选清单 → 只回 JSON」训练的，
    /// 所以这一步自己先把截图和清单塞进去，别指望 1B 记得先调工具。
    func visionPickerPrompt(for task: String) -> (prompt: String, shot: String?) {
        VisionTargetApp.shared.startObserving()
        let target = VisionTargetApp.shared.targetPid()
        let snap = GUICandidates.snapshot(forceRefresh: true, preferring: target, focus: task)
        let shot = try? GUIControl.screenshotDataURL()
        let prompt = """
        你是 macOS 桌面操控助手。用户会给出任务、当前整屏截图，以及本屏的候选控件清单。
        清单每行一个控件，格式为「编号 类型「名称」」。
        你的工作是：从清单中挑出与任务最匹配的那一个控件，只输出 JSON，不要解释，不要加代码块。
        格式：{"name":"gui.control","arguments":{"action":"click","index":编号}}
        如果候选清单里没有任务需要的东西，改用：{"name":"open_app","arguments":{"name":"应用名"}}
        或者 {"name":"ask_user","arguments":{"question":"要问的话"}}。

        任务：\(task)

        候选控件：
        \(snap.text)
        """
        return (prompt, shot)
    }

    @MainActor
    private func submit(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !model.chatBusy else { return }
        draft = ""
        let verdict = ComputerControl.ruleJudge(text)
        model.voicePilotControlHint = verdict.isControl
        model.voicePilotStartTurnIndex = model.chatTurns.count
        // 紧凑条也走视觉操控链路，同样要切到专用端点
        let needsVision = ComputerControl.needsScreenVision(text)
        model.markVisionRun(needsScreenVision: needsVision)
        if needsVision, model.guiEndpointActive {
            let pick = visionPickerPrompt(for: text)
            if let shot = pick.shot { model.pendingImages = [shot] }
            model.chatDraft = pick.prompt
        } else {
            model.chatDraft = text
        }
        model.workHubMode = nil
        runCursorFlight()
        model.sendChat()
    }

    private func runCursorFlight() {
        cursorFlight = false
        cursorTrail = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { @MainActor in
            withAnimation(.timingCurve(0.42, 0, 0.2, 1, duration: 0.82)) {
                cursorFlight = true
            }
        }
    }
}

private struct CompactVoiceLevel: View {
    let level: Double

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                Capsule()
                    .fill(Color.white.opacity(0.72))
                    .frame(width: 2, height: barHeight(index))
            }
        }
        .frame(height: 18)
        .animation(.easeOut(duration: 0.10), value: level)
    }

    private func barHeight(_ index: Int) -> CGFloat {
        let phase = sin(Double(index) * 0.9 + level * 5.0)
        return 5 + CGFloat(level) * 11 + CGFloat(abs(phase)) * 2
    }
}

/// 紧凑语音模式的云朵外轮廓：顶部三个圆弧 + 圆润底座，窗口内容直接按这个形状裁剪。
struct VoiceCloudShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()

        let baseH = h * 0.36
        let baseY = h * 0.47
        path.addRoundedRect(
            in: CGRect(x: w * 0.06, y: baseY, width: w * 0.88, height: baseH + h * 0.10),
            cornerSize: CGSize(width: baseH * 0.52, height: baseH * 0.52)
        )
        path.addEllipse(in: CGRect(x: w * 0.15, y: h * 0.30, width: w * 0.34, height: w * 0.34))
        path.addEllipse(in: CGRect(x: w * 0.35, y: h * 0.08, width: w * 0.41, height: w * 0.41))
        path.addEllipse(in: CGRect(x: w * 0.57, y: h * 0.29, width: w * 0.29, height: w * 0.29))
        return path
    }
}
