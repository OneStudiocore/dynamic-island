import AppKit
import SwiftUI

// MARK: - 数据

enum CodingSource: String, CaseIterable {
    case local, cloud, custom

    var title: String {
        switch self {
        case .local: return "本地"
        case .cloud: return "云端"
        case .custom: return "自定义"
        }
    }
}

struct CodingFolder: Identifiable, Hashable {
    var id: String { path }
    let name: String
    let path: String
}

struct CodingEntry: Identifiable, Equatable {
    enum Kind { case user, system, assistant, command, output, file, code, error }
    let id = UUID()
    let kind: Kind
    var text: String
    var code: CodingCodeBlock? = nil
    let time = Date()
    /// 真流式写入中：文字由 token 直接到达，不再套假打字动画。
    var streaming = false
}

/// 中间主对话里的一块真实代码改动。
struct CodingCodeBlock: Equatable {
    let path: String
    let action: String
    let before: String?
    let after: String

    var language: String {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "swift": return "swift"
        case "js", "ts", "tsx", "jsx": return ext
        case "py": return "python"
        case "sh", "zsh": return "shell"
        case "json": return "json"
        case "md": return "markdown"
        default: return ext.isEmpty ? "text" : ext
        }
    }

    var lineCount: Int {
        after.components(separatedBy: .newlines).count
    }
}

/// 左栏执行计划的一项。模型先在 thought 里给出计划，再按 step 逐项执行。
struct CodingPlanItem: Identifiable, Equatable {
    enum State: Equatable { case pending, running, done, failed, skipped }
    let id = UUID()
    var title: String
    var detail: String = ""
    var state: State = .pending
}

/// 左栏的一步执行过程。只记录真实发生的动作，不编造模型内心戏。
struct CodingStep: Identifiable, Equatable {
    enum State: Equatable { case running, done, failed }
    let id = UUID()
    let title: String
    var detail: String
    var state: State
    let time = Date()
}

/// 右栏项目文件树的一行。
struct CodingProjectFile: Identifiable, Equatable {
    var id: String { path }
    let path: String
    let name: String
    let depth: Int
    let isDir: Bool
}

/// 转圈：未执行慢速、执行中快速；用时间轴驱动，窗口失焦时也不停。
private struct CodingSpinner: View {
    let color: Color
    let size: CGFloat
    let lineWidth: CGFloat
    let running: Bool

    var body: some View {
        // 待命时降到 10fps：转的是 8pt 的小圈，肉眼看不出差别，但省下三分之二的刷新
        TimelineView(.animation(minimumInterval: running ? 1.0 / 30.0 : 1.0 / 10.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let period = running ? 0.72 : 1.9
            let phase = t.truncatingRemainder(dividingBy: period) / period
            ZStack {
                Circle()
                    .stroke(color.opacity(running ? 0.16 : 0.10), lineWidth: lineWidth)
                Circle()
                    .trim(from: 0.06, to: 0.72)
                    .stroke(
                        AngularGradient(colors: [color.opacity(0.12), color, color.opacity(0.16)],
                                        center: .center),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(phase * 360))
                    .shadow(color: running ? color.opacity(0.55) : .clear,
                            radius: running ? 2.2 : 0)
            }
            .frame(width: size, height: size)
        }
    }
}


/// 主对话里的文字按真实时间逐字显示；只有正在逐字出现时才保留呼吸点。
/// 用状态机而不是永久 TimelineView：写完后停止刷新，长对话不会越积越卡。
private final class CodingTypingState: ObservableObject {
    @Published var shown = 0
    @Published var pulse: Double = 0.5
}

private struct CodingTypingText: View {
    let text: String
    let startedAt: Date
    let s: CGFloat
    let font: Font
    let color: Color
    var lineSpacing: CGFloat = 0
    var live: Bool = false
    /// 主对话里的新回复从第 0 个字开始慢慢写，不按墙钟追赶；否则界面稍一卡顿就会整段蹦出来。
    var startsFromBeginning: Bool = false
    /// 主对话逐字时不再额外拼一个呼吸点，少一次文字重排。
    var showsPulse: Bool = true
    /// 思考区：模型吐多少显示多少，不再按墙钟慢放追赶。
    /// 慢放会让文字永远落后于真实输出，停下来时才瞬间补齐（就是"点到暂停一下全出来"）。
    var instant: Bool = false

    @StateObject private var state = CodingTypingState()

    private var bodyText: (String, String) {
        if instant {
            return (text, showsPulse ? " ●" : "")
        }
        let typing = state.shown < text.count
        let visible = String(text.prefix(state.shown))
        return (visible, typing && showsPulse ? " ●" : "")
    }

    var body: some View {
        let parts = bodyText
        // 两段合成一次 Text 插值：正文 + 呼吸圆点，避免用已被弃用的 `+` 拼接
        Text(verbatim: parts.0 + parts.1)
            .font(font).foregroundColor(color)
            .lineSpacing(lineSpacing)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .task(id: text) {
                if instant { return }
                let total = text.count
                guard total > 0 else { state.shown = 0; return }
                if startsFromBeginning {
                    // 不设“一次最多几行/几个字”的硬限制，只保证每个字都有出现过程。
                    // 每次刷新都回重排整段文字，长回复就 2~3 个字一跳：
                    // 观感速度不变（仍是 12ms/字），但重排次数少一半以上。
                    state.shown = 0
                    var index = 0
                    let step = total > 600 ? 3 : (total > 260 ? 2 : 1)
                    state.pulse = 0.7
                    while !Task.isCancelled, index < total {
                        index = min(total, index + step)
                        state.shown = index
                        if showsPulse {
                            state.pulse = 0.45 + 0.55 * (0.5 + 0.5 * sin(Date().timeIntervalSinceReferenceDate * 4.2))
                        }
                        if index >= total { break }
                        try? await Task.sleep(nanoseconds: UInt64(step) * 12_000_000)
                    }
                } else {
                    // 左栏思考可能分多次追加：按已有进度续写，避免每次追加都从头重打。
                    let duration = min(9.0, max(0.6, Double(total) / 160.0))
                    let initialElapsed = max(0, Date().timeIntervalSince(startedAt))
                    state.shown = min(total, Int(Double(total) * min(1, initialElapsed / duration)))
                    while !Task.isCancelled {
                        let elapsed = max(0, Date().timeIntervalSince(startedAt))
                        let next = min(total, Int(Double(total) * min(1, elapsed / duration)))
                        if next != state.shown { state.shown = next }
                        state.pulse = 0.45 + 0.55 * (0.5 + 0.5 * sin(Date().timeIntervalSinceReferenceDate * 4.2))
                        if next >= total { break }
                        try? await Task.sleep(nanoseconds: 33_000_000)
                    }
                }
            }
    }
}

/// 用户翻上去看历史时，右下角浮出的「回到最新」：一句话就能回来，不用自己找底。
private struct JumpToLatest: View {
    let s: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3 * s) {
                Image(systemName: "arrow.down")
                    .font(.system(size: 7.2 * s, weight: .bold))
                Text("最新")
                    .font(.system(size: 7.8 * s, weight: .semibold))
            }
            .foregroundColor(.white.opacity(0.8))
            .padding(.horizontal, 7 * s)
            .padding(.vertical, 4 * s)
            .background(
                Capsule().fill(Color.black.opacity(0.6))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
            )
        }
        .buttonStyle(.plain)
        .help("回到最新一行")
    }
}

/// 复制反馈：@State 在这个工程里不可用（swiftc 直编拿不到宏插件），沿用 @StateObject 这条路。
private final class CopyFlash: ObservableObject {
    @Published var done = false
    private var work: DispatchWorkItem?

    func flash() {
        done = true
        work?.cancel()
        let w = DispatchWorkItem { [weak self] in withAnimation(.easeOut(duration: 0.2)) { self?.done = false } }
        work = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: w)
    }
}

/// 主对话代码卡：模型吐多少行就显示多少行，不再逐行假写。
private struct CodingCodeCard: View {
    let block: CodingCodeBlock
    let s: CGFloat
    let live: Bool
    let startedAt: Date
    @StateObject private var flash = CopyFlash()

    private var tint: Color {
        block.action == "修改"
            ? Color(red: 0.78, green: 0.66, blue: 1.0)
            : Color(red: 0.45, green: 0.82, blue: 1.0)
    }

    /// 只显示前 400 行
    private var shown: [String] {
        Array(block.after.components(separatedBy: .newlines).prefix(400))
    }

    var body: some View {
        card(shown: shown)
        .background(
            RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
                .fill(Color(red: 0.045, green: 0.05, blue: 0.065))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
                .strokeBorder(tint.opacity(0.22), lineWidth: 0.6)
        )
        .overlay(alignment: .top) {
            LinearGradient(colors: [tint.opacity(0.55), .clear],
                           startPoint: .leading, endPoint: .trailing)
                .frame(height: 1.2 * s)
                .clipShape(RoundedRectangle(cornerRadius: 8 * s, style: .continuous))
        }
        .padding(.vertical, 2 * s)
    }

    private func card(shown: [String]) -> some View {
        let writing = live && !shown.isEmpty
        let totalLines = max(shown.count, block.lineCount)
        // 代码区高度按已经收到的行数给，流式追加时只往下长，不会先缩再弹
        let lineH = 9.6 * s
        let reservedHeight = min(252 * s, max(3, CGFloat(min(totalLines, 400))) * lineH + 14 * s)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4.5 * s) {
                Image(systemName: block.action == "修改" ? "pencil.line" : "doc.badge.plus")
                    .font(.system(size: 7.6 * s, weight: .semibold))
                    .foregroundColor(tint)
                Text(block.path)
                    .font(.system(size: 8.4 * s, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.82))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(block.action)
                    .font(.system(size: 6.6 * s, weight: .semibold))
                    .foregroundColor(tint)
                    .padding(.horizontal, 4 * s)
                    .padding(.vertical, 1.3 * s)
                    .background(Capsule().fill(tint.opacity(0.12)))
                Spacer(minLength: 2 * s)
                Text("\(totalLines) 行")
                    .font(.system(size: 6.6 * s, design: .monospaced))
                    .foregroundColor(.white.opacity(0.28))
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(block.after, forType: .string)
                    flash.flash()
                } label: {
                    HStack(spacing: 2.4 * s) {
                        Image(systemName: flash.done ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 6.6 * s, weight: .semibold))
                        if flash.done {
                            Text("已复制")
                                .font(.system(size: 6.6 * s, weight: .semibold))
                                .transition(.opacity)
                        }
                    }
                    .foregroundColor(flash.done ? Color(red: 0.42, green: 0.84, blue: 0.58)
                                     : .white.opacity(0.42))
                    .padding(.horizontal, 4.5 * s)
                    .padding(.vertical, 1.6 * s)
                    .background(Capsule().fill(Color.white.opacity(0.05)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("复制这份代码")
                if writing {
                    Circle()
                        .fill(tint.opacity(0.75))
                        .frame(width: 3.2 * s, height: 3.2 * s)
                } else {
                    Circle()
                        .fill(Color(red: 0.42, green: 0.84, blue: 0.58))
                        .frame(width: 3.5 * s, height: 3.5 * s)
                }
            }
            .padding(.horizontal, 8 * s)
            .padding(.vertical, 6 * s)

            Rectangle().fill(tint.opacity(0.16)).frame(height: 0.6 * s)

            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { pair in
                        HStack(alignment: .top, spacing: 6 * s) {
                            Text(String(format: "%03d", pair.offset + 1))
                                .font(.system(size: 6.4 * s, weight: .medium, design: .monospaced))
                                .foregroundColor(.white.opacity(0.18))
                                .frame(width: 18 * s, alignment: .trailing)
                            Text(codeAttributed(pair.element.isEmpty ? " " : pair.element))
                                .font(.system(size: 7.3 * s, design: .monospaced))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 0.8 * s)
                    }
                    if writing {
                        HStack(spacing: 4 * s) {
                            Circle()
                                .fill(tint.opacity(0.7))
                                .frame(width: 3.2 * s, height: 3.2 * s)
                            Text("正在写入…")
                                .font(.system(size: 7 * s))
                                .foregroundColor(.white.opacity(0.3))
                        }
                        .padding(.vertical, 4 * s)
                    }
                    if block.after.components(separatedBy: .newlines).count > shown.count {
                        Text("只显示前 400 行；完整文件已经写入磁盘。")
                            .font(.system(size: 7 * s))
                            .foregroundColor(.white.opacity(0.3))
                            .padding(.vertical, 4 * s)
                    }
                    Color.clear.frame(height: 1)
                        .background(ScrollStickyBottom(enabled: writing))
                }
                .padding(.horizontal, 7 * s)
                .padding(.vertical, 5 * s)
            }
            .frame(height: reservedHeight)
        }
    }

    private static let codeKeywords: Set<String> = [
        "import", "func", "struct", "class", "enum", "protocol", "extension",
        "let", "var", "if", "else", "guard", "return", "for", "while", "repeat",
        "switch", "case", "default", "break", "continue", "defer", "do", "catch",
        "try", "throw", "throws", "async", "await", "actor", "init", "deinit",
        "self", "super", "nil", "true", "false", "where", "in", "as", "is",
        "some", "any", "public", "private", "fileprivate", "internal", "open",
        "static", "mutating", "override", "final", "lazy", "weak", "unowned",
        "typealias", "associatedtype", "subscript", "willSet", "didSet", "get", "set",
        "function", "const", "new", "this", "def", "elif", "from", "pass",
        "lambda", "yield", "None", "True", "False", "and", "or", "not", "with",
        "global", "nonlocal", "assert", "raise", "except", "finally"
    ]

    private func codeAttributed(_ line: String) -> AttributedString {
        let chars = Array(line)
        var out = AttributedString()
        var i = 0

        func add(_ text: String, _ color: Color) {
            guard !text.isEmpty else { return }
            var piece = AttributedString(text)
            piece.foregroundColor = color
            out += piece
        }

        let plain = Color(red: 0.80, green: 0.86, blue: 0.95)
        let keyword = Color(red: 0.98, green: 0.44, blue: 0.66)
        let string = Color(red: 0.98, green: 0.76, blue: 0.44)
        let number = Color(red: 0.83, green: 0.68, blue: 0.99)
        let type = Color(red: 0.45, green: 0.85, blue: 0.98)
        let function = Color(red: 0.56, green: 0.78, blue: 1.0)
        let attribute = Color(red: 0.97, green: 0.72, blue: 0.42)
        let comment = Color.white.opacity(0.30)
        let hashIsComment = ["python", "shell", "sh", "zsh", "yaml", "toml"]
            .contains(block.language)

        while i < chars.count {
            let c = chars[i]

            if c == "/", i + 1 < chars.count, chars[i + 1] == "/" {
                add(String(chars[i...]), comment)
                break
            }
            if c == "/", i + 1 < chars.count, chars[i + 1] == "*" {
                var j = i + 2
                while j < chars.count {
                    if chars[j] == "*", j + 1 < chars.count, chars[j + 1] == "/" {
                        j += 2
                        break
                    }
                    j += 1
                }
                add(String(chars[i..<j]), comment)
                i = j
                continue
            }
            if c == "#", hashIsComment {
                add(String(chars[i...]), comment)
                break
            }
            if c == "\"" || c == "'" || c == "`" {
                let quote = c
                var j = i + 1
                while j < chars.count {
                    if chars[j] == "\\" {
                        j = min(chars.count, j + 2)
                        continue
                    }
                    if chars[j] == quote {
                        j += 1
                        break
                    }
                    j += 1
                }
                add(String(chars[i..<j]), string)
                i = j
                continue
            }
            if c.isNumber {
                var j = i + 1
                while j < chars.count, chars[j].isNumber || chars[j] == "."
                    || chars[j] == "x" || chars[j] == "X"
                    || ("a"..."f").contains(String(chars[j]).lowercased()) {
                    j += 1
                }
                add(String(chars[i..<j]), number)
                i = j
                continue
            }
            if c.isLetter || c == "_" || c == "@" || c == "$" {
                var j = i
                if c == "@" || c == "$" { j += 1 }
                while j < chars.count, chars[j].isLetter || chars[j].isNumber || chars[j] == "_" {
                    j += 1
                }
                let word = String(chars[i..<j])
                var next = j
                while next < chars.count, chars[next].isWhitespace { next += 1 }
                let isCall = next < chars.count && chars[next] == "("
                let color: Color
                if word.hasPrefix("@") {
                    color = attribute
                } else if Self.codeKeywords.contains(word) {
                    color = keyword
                } else if word.first?.isUppercase == true {
                    color = type
                } else if isCall {
                    color = function
                } else {
                    color = plain
                }
                add(word, color)
                i = j
                continue
            }

            add(String(c), plain)
            i += 1
        }
        return out
    }
}

// MARK: - 代码控制台

struct CodingConsoleView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject private var tools = ProjectToolkit.shared
    @FocusState private var inputFocused: Bool
    /// 思考/写代码时自动贴着底部滚；滚动条只在用户自己滚时才露
    @StateObject private var scrollUI = ConsoleScrollState()
    private var s: CGFloat { model.screenScale }

    private var draft: Binding<String> {
        Binding(get: { model.codingDraft }, set: { model.codingDraft = $0 })
    }

    private var projectName: String {
        let name = URL(fileURLWithPath: model.codexWorkspace).lastPathComponent
        return name.isEmpty ? "项目" : name
    }

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                header
                Rectangle().fill(Color.white.opacity(0.14)).frame(height: 0.7 * s)
                HStack(alignment: .top, spacing: 7 * s) {
                    progressColumn
                        .frame(width: 218 * s)
                    conversationColumn
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    projectColumn
                        .frame(width: 246 * s)
                }
                .padding(.top, 7 * s)
                .padding(.bottom, 2 * s)
            }

            if model.codingModelMenu { modelMenu }
            if model.codingKeyEditor { keyEditor }
            if model.showReasoningPanel { reasoningOverlay }
        }
        .onAppear { grabKeyboard(after: 0.35) }
        .onChange(of: model.chatBusy) { _, busy in
            if !busy { grabKeyboard(after: 0.05) }
        }
    }

    /// 控制台自己的推理强度浮层：贴在输入胶囊上方、靠中间栏右缘，和 AI 面板同一套组件
    private var reasoningOverlay: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(IslandModel.menuSpring) { model.showReasoningPanel = false }
                }

            ReasoningPanel(model: model, scale: s)
                .islandCard(scale: s)
                // 卡片水平居中在圆球正上方：球心距整窗右缘 = 右栏 246 + 间距 7 + 半个球 17
                .padding(.trailing, (246 + 7 + 17 - 108) * s)
                .padding(.bottom, (34 + 1) * s)
                .transition(.asymmetric(
                    insertion: .scale(scale: 0.94, anchor: .bottomTrailing)
                        .combined(with: .opacity)
                        .combined(with: .offset(y: 5 * s)),
                    removal: .scale(scale: 0.98, anchor: .bottomTrailing).combined(with: .opacity)
                ))
        }
        .zIndex(5)
    }

    /// 输入胶囊右边单独分出去一颗球：外弧 = 上下文占用、正中 = 百分比、底部四点 = 推理强度
    private var reasoningOrb: some View {
        Button {
            withAnimation(IslandModel.menuSpring) { model.showReasoningPanel.toggle() }
        } label: {
            ContextOrb(usedTokens: model.codingContextTokens,
                       limitTokens: Double(model.aiNumCtx),
                       level: model.reasoningIndex,
                       busy: model.chatBusy,
                       scale: s * 0.86)
                .frame(width: 34 * s, height: 34 * s)
                .background(Circle().fill(Color.black))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("上下文 \(ContextMeter.percent(tokens: model.codingContextTokens, limit: Double(model.aiNumCtx)))% · 推理强度 \(IslandModel.reasoningNames[min(model.reasoningIndex, 4)])")
        .accessibilityLabel(L("推理强度") + " · " + IslandModel.reasoningNames[min(model.reasoningIndex, 4)])
    }

    private var conversationColumn: some View {
        VStack(spacing: 0) {
            log
            HStack(alignment: .center, spacing: 7 * s) {
                inputBar
                reasoningOrb
            }
            .padding(.top, 6 * s)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 左右辅助栏

    private var progressColumn: some View {
        auxCard {
            HStack(spacing: 4 * s) {
                Text("执行计划")
                    .font(.system(size: 8.6 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.64))
                Spacer(minLength: 2 * s)
                if !model.codingPlan.isEmpty {
                    Text("\(planDoneCount)/\(model.codingPlan.count)")
                        .font(.system(size: 7.2 * s, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.34))
                } else if !model.codingSteps.isEmpty {
                    Text("\(doneStepCount)/\(model.codingSteps.count)")
                        .font(.system(size: 7.2 * s, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.3))
                } else {
                    Text("待命")
                        .font(.system(size: 7.2 * s))
                        .foregroundColor(.white.opacity(0.28))
                }
            }
            .padding(.bottom, 5 * s)

            planProgressBar
                .padding(.bottom, 7 * s)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !model.codingPlan.isEmpty {
                        ForEach(Array(model.codingPlan.enumerated()), id: \.element.id) { pair in
                            planRow(pair.element, index: pair.offset + 1)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    } else if model.codingSteps.isEmpty {
                        Text("开始任务后，模型会先把计划写进思考过程，再一步步执行。")
                            .font(.system(size: 8.2 * s))
                            .foregroundColor(.white.opacity(0.3))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 3 * s)
                    } else {
                        ForEach(Array(model.codingSteps.enumerated()), id: \.element.id) { pair in
                            stepRow(pair.element, last: pair.offset == model.codingSteps.count - 1)
                        }
                    }
                }
                .padding(.bottom, 3 * s)
                .animation(.spring(response: 0.36, dampingFraction: 0.82), value: model.codingPlan)
            }
            .frame(maxHeight: .infinity)
            .layoutPriority(1)

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.6 * s)
                .padding(.vertical, 8 * s)

            HStack(spacing: 4 * s) {
                Image(systemName: "brain.head.profile")
                    .font(.system(size: 8 * s, weight: .semibold))
                    .foregroundColor(model.effectiveAccent.opacity(0.8))
                Text("思考过程")
                    .font(.system(size: 8.4 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.64))
                Spacer(minLength: 2 * s)
            }
            .padding(.bottom, 5 * s)

            ScrollView(.vertical, showsIndicators: false) {
                CodingTypingText(text: thoughtText,
                                 startedAt: model.codingThoughtStartedAt,
                                 s: s,
                                 font: .system(size: 7.9 * s),
                                 color: .white.opacity(0.55),
                                 lineSpacing: 2 * s,
                                 live: false,
                                 showsPulse: false,
                                 instant: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(7 * s)
                    .background(
                        RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
                            .fill(Color.white.opacity(0.035))
                    )
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(model.effectiveAccent.opacity(model.chatBusy ? 0.8 : 0.25))
                            .frame(width: 1.4 * s)
                            .padding(.vertical, 6 * s)
                            .padding(.leading, 0.8 * s)
                    }
                Color.clear.frame(height: 1).id("thought-bottom")
            }
            .scrollEdgeProbe(column: "thought", state: scrollUI)
            .overlay(alignment: .trailing) {
                ScrollMiniBar(state: scrollUI, column: "thought", s: s)
                    .padding(.vertical, 6 * s)
            }
            .overlay(alignment: .bottomTrailing) {
                if scrollUI.thoughtAway {
                    JumpToLatest(s: s) { scrollUI.jumpToLatest("thought") }
                        .padding(.trailing, 8 * s)
                        .padding(.bottom, 8 * s)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .animation(.easeOut(duration: 0.18), value: scrollUI.thoughtAway)
            .onChange(of: model.codingThought) { _, _ in
                guard scrollUI.thoughtFollows else { return }
                scrollUI.stickBottom("thought")
                DispatchQueue.main.async { scrollUI.stickBottom("thought") }
            }
            .frame(height: 300 * s)

            if !model.codingThought.isEmpty && model.codingThoughtDone {
                let interrupted = model.codingStatus == "出错了" || model.codingStatus == "已停止"
                HStack(spacing: 4 * s) {
                    Circle()
                        .fill(interrupted
                              ? Color(red: 1, green: 0.62, blue: 0.32)
                              : Color(red: 0.42, green: 0.84, blue: 0.58))
                        .frame(width: 4.2 * s, height: 4.2 * s)
                    Text(interrupted ? "思考已结束" : "思考完成")
                        .font(.system(size: 7.4 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.38))
                }
                .padding(.top, 6 * s)
            }
        }
    }

    private var planProgressBar: some View {
        GeometryReader { geo in
            let total = max(model.codingPlan.count, model.codingSteps.count, 1)
            let done = model.codingPlan.isEmpty ? doneStepCount : planDoneCount
            let fraction = min(1, CGFloat(done) / CGFloat(total))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.06))
                Capsule()
                    .fill(LinearGradient(colors: [model.effectiveAccent.opacity(0.55),
                                                  model.effectiveAccent],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(0, geo.size.width * fraction))
                    .overlay(alignment: .trailing) {
                        if done > 0 {
                            Circle()
                                .fill(Color.white.opacity(0.9))
                                .frame(width: 3.2 * s, height: 3.2 * s)
                                .shadow(color: model.effectiveAccent.opacity(0.8), radius: 3 * s)
                        }
                    }
                    .animation(.spring(response: 0.5, dampingFraction: 0.78), value: fraction)
            }
        }
        .frame(height: 2.6 * s)
    }

    private var planDoneCount: Int {
        model.codingPlan.filter { $0.state == .done }.count
    }

    private func planRow(_ item: CodingPlanItem, index: Int) -> some View {
        HStack(alignment: .top, spacing: 6 * s) {
            planIcon(item.state)
                .frame(width: 11 * s, height: 11 * s)

            VStack(alignment: .leading, spacing: 1.5 * s) {
                HStack(spacing: 3 * s) {
                    Text(String(format: "%02d", index))
                        .font(.system(size: 6.6 * s, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.2))
                    Text(item.title)
                        .font(.system(size: 8.6 * s, weight: .medium))
                        .foregroundColor(item.state == .running ? .white.opacity(0.95)
                                         : item.state == .pending ? .white.opacity(0.62)
                                         : .white.opacity(0.75))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(planStatus(item.state))
                    .font(.system(size: 7.2 * s))
                    .foregroundColor(item.state == .running
                                     ? model.effectiveAccent.opacity(0.8)
                                     : .white.opacity(0.3))
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 5 * s)
        .background(
            RoundedRectangle(cornerRadius: 6 * s, style: .continuous)
                .fill(item.state == .running ? model.effectiveAccent.opacity(0.055) : .clear)
        )
    }

    private func planStatus(_ state: CodingPlanItem.State) -> String {
        switch state {
        case .pending: return "等待执行"
        case .running: return "正在执行"
        case .done: return "已完成"
        case .failed: return "失败"
        case .skipped: return "未执行"
        }
    }

    @ViewBuilder
    private func planIcon(_ state: CodingPlanItem.State) -> some View {
        switch state {
        case .pending:
            CodingSpinner(color: .white.opacity(0.35), size: 8 * s,
                          lineWidth: 1.1 * s, running: false)
        case .running:
            CodingSpinner(color: model.effectiveAccent, size: 9 * s,
                          lineWidth: 1.4 * s, running: true)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 8.4 * s))
                .foregroundColor(Color(red: 0.42, green: 0.84, blue: 0.58))
                .symbolEffect(.bounce, value: state)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 8.4 * s))
                .foregroundColor(Color(red: 1, green: 0.48, blue: 0.45))
        case .skipped:
            Image(systemName: "circle.dashed")
                .font(.system(size: 8 * s))
                .foregroundColor(.white.opacity(0.22))
        }
    }

    private var doneStepCount: Int {
        model.codingSteps.filter { $0.state == .done }.count
    }

    private var thoughtText: String {
        if !model.codingThought.isEmpty { return model.codingThought }
        if model.chatBusy { return "模型正在生成思考…" }
        return "这个模型没有返回思考内容。"
    }

    private func stepRow(_ step: CodingStep, last: Bool) -> some View {
        HStack(alignment: .top, spacing: 6 * s) {
            VStack(spacing: 2 * s) {
                stepIcon(step.state)
                if !last {
                    Rectangle()
                        .fill(Color.white.opacity(0.1))
                        .frame(width: 1 * s)
                        .frame(maxHeight: .infinity)
                }
            }
            .frame(width: 11 * s)

            VStack(alignment: .leading, spacing: 1.5 * s) {
                Text(step.title)
                    .font(.system(size: 8.7 * s, weight: .medium))
                    .foregroundColor(step.state == .running
                                     ? .white.opacity(0.9) : .white.opacity(0.68))
                    .lineLimit(1)
                if !step.detail.isEmpty {
                    Text(step.detail)
                        .font(.system(size: 7.5 * s))
                        .foregroundColor(.white.opacity(0.34))
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, last ? 0 : 7 * s)

            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func stepIcon(_ state: CodingStep.State) -> some View {
        switch state {
        case .running:
            Circle()
                .fill(model.effectiveAccent)
                .frame(width: 6 * s, height: 6 * s)
                .overlay(
                    Circle()
                        .stroke(model.effectiveAccent.opacity(0.35), lineWidth: 2 * s)
                        .scaleEffect(1.8)
                )
                .padding(.top, 2 * s)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 8 * s))
                .foregroundColor(Color(red: 0.42, green: 0.84, blue: 0.58))
                .padding(.top, 0.5 * s)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 8 * s))
                .foregroundColor(Color(red: 1, green: 0.48, blue: 0.45))
                .padding(.top, 0.5 * s)
        }
    }

    private var projectColumn: some View {
        VStack(spacing: 7 * s) {
            filesCard
                .frame(maxHeight: .infinity)
            runCard
                .frame(height: 184 * s)
        }
    }

    /// 右栏上半块：三页切换（项目文件 / Git / 端口），共用一张卡
    private var filesCard: some View {
        auxCard {
            HStack(spacing: 9 * s) {
                ForEach(0..<3, id: \.self) { index in
                    Button {
                        withAnimation(IslandModel.quick) { model.codingRightTab = index }
                        switch index {
                        case 1: tools.refreshGit()
                        case 2: tools.refreshPorts()
                        default: break
                        }
                    } label: {
                        Text(rightTabTitle(index))
                            .font(.system(size: 8.6 * s,
                                          weight: model.codingRightTab == index ? .semibold : .regular))
                            .foregroundColor(.white.opacity(model.codingRightTab == index ? 0.8 : 0.32))
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 2 * s)
                if model.codingRightTab == 0, !model.codingChangedFiles.isEmpty {
                    Text(verbatim: "\(model.codingChangedFiles.count) 改动")
                        .font(.system(size: 6.8 * s, weight: .semibold))
                        .foregroundColor(Color(red: 0.45, green: 0.82, blue: 1.0))
                        .padding(.horizontal, 4 * s)
                        .padding(.vertical, 1.5 * s)
                        .background(Capsule().fill(Color(red: 0.35, green: 0.7, blue: 1.0).opacity(0.12)))
                }
                Button {
                    switch model.codingRightTab {
                    case 1: tools.refreshGit()
                    case 2: tools.refreshPorts()
                    default: model.refreshCodingFiles()
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 7.5 * s, weight: .semibold))
                        .foregroundColor(.white.opacity(0.34))
                }
                .buttonStyle(.plain)
                .help("刷新")
            }
            .padding(.bottom, 5 * s)

            Group {
                switch model.codingRightTab {
                case 1: gitBody
                case 2: portsBody
                default: filesBody
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onAppear {
                switch model.codingRightTab {
                case 1: tools.refreshGit()
                case 2: tools.refreshPorts()
                default: break
                }
            }
        }
    }

    private func rightTabTitle(_ index: Int) -> String {
        switch index {
        case 1: return "Git"
        case 2: return "端口"
        default: return "文件"
        }
    }

    private var filesBody: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1 * s) {
                if model.codingProjectFiles.isEmpty {
                    Text("项目里还没有文件，或者这个目录读不了。")
                        .font(.system(size: 8 * s))
                        .foregroundColor(.white.opacity(0.3))
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(model.codingProjectFiles) { file in
                    fileRow(file)
                }
            }
            .padding(.bottom, 2 * s)
        }
    }

    // MARK: Git

    private var commitDraft: Binding<String> {
        Binding(get: { model.codingCommitDraft }, set: { model.codingCommitDraft = $0 })
    }

    private var gitBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !tools.gitIsRepo {
                Text("这个目录还不是 git 仓库。初始化之后，改动、提交、推送都能在这里直接做。")
                    .font(.system(size: 8.2 * s))
                    .foregroundColor(.white.opacity(0.32))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 6 * s)
                miniCapsule("git init", tint: Color(red: 0.55, green: 0.9, blue: 0.66)) {
                    tools.initRepo()
                }
            } else {
                HStack(spacing: 4 * s) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 8 * s, weight: .semibold))
                        .foregroundColor(model.effectiveAccent.opacity(0.85))
                    Text(tools.gitBranch.isEmpty ? "…" : tools.gitBranch)
                        .font(.system(size: 8.4 * s, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.8))
                        .lineLimit(1)
                    if tools.gitAhead > 0 {
                        Text("↑\(tools.gitAhead)")
                            .font(.system(size: 7.2 * s, weight: .semibold, design: .monospaced))
                            .foregroundColor(Color(red: 0.55, green: 0.9, blue: 0.66))
                    }
                    if tools.gitBehind > 0 {
                        Text("↓\(tools.gitBehind)")
                            .font(.system(size: 7.2 * s, weight: .semibold, design: .monospaced))
                            .foregroundColor(Color(red: 1.0, green: 0.66, blue: 0.28))
                    }
                    Spacer(minLength: 2 * s)
                    Text(tools.gitChanges.isEmpty ? "干净" : "\(tools.gitChanges.count) 改动")
                        .font(.system(size: 7 * s, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.32))
                }
                .padding(.bottom, 5 * s)

                Rectangle()
                    .fill(Color.white.opacity(0.06))
                    .frame(height: 0.6 * s)
                    .padding(.bottom, 4 * s)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if tools.gitChanges.isEmpty {
                            Text("工作区没有未提交的改动。")
                                .font(.system(size: 8 * s))
                                .foregroundColor(.white.opacity(0.28))
                                .padding(.vertical, 2 * s)
                        }
                        ForEach(tools.gitChanges) { change in
                            gitChangeRow(change)
                        }
                        if !tools.gitCommits.isEmpty {
                            Text("最近提交")
                                .font(.system(size: 7.4 * s, weight: .semibold))
                                .foregroundColor(.white.opacity(0.28))
                                .padding(.top, 8 * s)
                                .padding(.bottom, 3 * s)
                            ForEach(tools.gitCommits) { commit in
                                HStack(spacing: 4 * s) {
                                    Text(commit.short)
                                        .font(.system(size: 7 * s, design: .monospaced))
                                        .foregroundColor(model.effectiveAccent.opacity(0.6))
                                    Text(commit.subject)
                                        .font(.system(size: 7.6 * s))
                                        .foregroundColor(.white.opacity(0.5))
                                        .lineLimit(1)
                                    Spacer(minLength: 2 * s)
                                    Text(commit.relative)
                                        .font(.system(size: 6.6 * s))
                                        .foregroundColor(.white.opacity(0.24))
                                        .lineLimit(1)
                                }
                                .frame(height: 15 * s)
                            }
                        }
                    }
                    .padding(.bottom, 3 * s)
                }
                .frame(maxHeight: .infinity)

                commitBar
            }
        }
    }

    private func gitChangeRow(_ change: GitChange) -> some View {
        HStack(spacing: 4 * s) {
            Text(change.displayCode)
                .font(.system(size: 6.6 * s, weight: .bold))
                .foregroundColor(change.isNew ? Color(red: 0.55, green: 0.9, blue: 0.66)
                                 : change.isDeleted ? Color(red: 1.0, green: 0.5, blue: 0.48)
                                 : change.isStaged ? Color(red: 0.55, green: 0.9, blue: 0.66)
                                 : Color(red: 0.45, green: 0.82, blue: 1.0))
                .frame(width: 11 * s, height: 11 * s)
                .background(
                    RoundedRectangle(cornerRadius: 3 * s, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                )
            Text(change.path)
                .font(.system(size: 7.6 * s, design: .monospaced))
                .foregroundColor(.white.opacity(0.56))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .frame(height: 16 * s)
    }

    private var commitBar: some View {
        VStack(alignment: .leading, spacing: 4 * s) {
            if model.codingCommitEditing {
                HStack(spacing: 4 * s) {
                    TextField("提交信息", text: commitDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 8 * s))
                        .foregroundColor(.white.opacity(0.85))
                        .onSubmit { commitNow() }
                    Button { commitNow() } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 11 * s))
                            .foregroundColor(model.codingCommitDraft.isEmpty
                                             ? .white.opacity(0.2)
                                             : model.effectiveAccent)
                    }
                    .buttonStyle(.plain)
                    .disabled(model.codingCommitDraft.isEmpty)
                }
                .padding(.horizontal, 6 * s)
                .frame(height: 20 * s)
                .background(
                    RoundedRectangle(cornerRadius: 7 * s, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                )
            }

            if !tools.gitNote.isEmpty {
                Text(tools.gitNote)
                    .font(.system(size: 7.2 * s))
                    .foregroundColor(.white.opacity(0.42))
                    .lineLimit(2)
            }

            HStack(spacing: 5 * s) {
                miniCapsule("暂存", disabled: tools.gitChanges.isEmpty || tools.gitBusy) {
                    tools.stageAll()
                }
                miniCapsule("提交", disabled: tools.gitChanges.isEmpty || tools.gitBusy) {
                    if model.codingCommitEditing {
                        commitNow()
                    } else {
                        withAnimation(IslandModel.quick) {
                            model.codingCommitEditing = true
                            model.codingCommitDraft = ""
                        }
                    }
                }
                miniCapsule(tools.gitAhead > 0 ? "推送 ↑\(tools.gitAhead)" : "推送",
                            disabled: tools.gitAhead == 0 || tools.gitBusy) {
                    tools.push()
                }
                Spacer(minLength: 0)
                if tools.gitBusy {
                    ProgressView().controlSize(.mini).scaleEffect(0.7)
                }
            }
        }
        .padding(.top, 5 * s)
    }

    private func commitNow() {
        let text = model.codingCommitDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        withAnimation(IslandModel.quick) {
            model.codingCommitEditing = false
            model.codingCommitDraft = ""
        }
        tools.commitAll(text)
    }

    // MARK: 端口

    private var portsBody: some View {
        Group {
            if tools.ports.isEmpty {
                Text(tools.portsBusy ? "正在扫描监听端口…" : "没有检测到正在监听的 TCP 端口。")
                    .font(.system(size: 8 * s))
                    .foregroundColor(.white.opacity(0.3))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(tools.ports) { row in
                            HStack(spacing: 5 * s) {
                                Text(verbatim: ":\(row.port)")
                                    .font(.system(size: 8 * s, weight: .semibold, design: .monospaced))
                                    .foregroundColor(Color(red: 0.55, green: 0.9, blue: 0.66))
                                    .frame(width: 44 * s, alignment: .leading)
                                Text(row.process)
                                    .font(.system(size: 7.6 * s, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.56))
                                    .lineLimit(1)
                                if let pid = row.pid {
                                    Text(verbatim: "pid \(pid)")
                                        .font(.system(size: 6.6 * s, design: .monospaced))
                                        .foregroundColor(.white.opacity(0.26))
                                }
                                Spacer(minLength: 0)
                                if row.pid != nil {
                                    Button { tools.killPort(row) } label: {
                                        Image(systemName: "xmark.circle")
                                            .font(.system(size: 8 * s))
                                            .foregroundColor(.white.opacity(0.28))
                                    }
                                    .buttonStyle(.plain)
                                    .help("结束这个进程")
                                }
                                Button {
                                    NSWorkspace.shared.open(URL(string: "http://localhost:\(row.port)")!)
                                } label: {
                                    Image(systemName: "arrow.up.forward.app")
                                        .font(.system(size: 8 * s))
                                        .foregroundColor(.white.opacity(0.28))
                                }
                                .buttonStyle(.plain)
                                .help("在浏览器打开")
                            }
                            .frame(height: 18 * s)
                        }
                    }
                }
            }
        }
        .onAppear { tools.refreshPorts() }
    }

    private func miniCapsule(_ title: String,
                             tint: Color? = nil,
                             disabled: Bool = false,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 7.4 * s, weight: .semibold))
                .foregroundColor((tint ?? .white).opacity(disabled ? 0.24 : 0.72))
                .padding(.horizontal, 6 * s)
                .padding(.vertical, 3 * s)
                .background(
                    Capsule().fill((tint ?? .white).opacity(disabled ? 0.03 : 0.09))
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func fileRow(_ file: CodingProjectFile) -> some View {
        let changed = model.codingChangedFiles.contains(file.path)
        return HStack(spacing: 3.5 * s) {
            Image(systemName: file.isDir ? "folder.fill" : fileIcon(file.name))
                .font(.system(size: 7.4 * s))
                .foregroundColor(file.isDir
                                 ? model.effectiveAccent.opacity(0.6)
                                 : .white.opacity(0.3))
                .frame(width: 10 * s)
            Text(file.name)
                .font(.system(size: 7.9 * s))
                .foregroundColor(changed ? Color(red: 0.55, green: 0.86, blue: 1.0)
                                 : .white.opacity(0.58))
                .lineLimit(1)
            Spacer(minLength: 0)
            if changed {
                Circle()
                    .fill(Color(red: 0.42, green: 0.8, blue: 1.0))
                    .frame(width: 3.5 * s, height: 3.5 * s)
            }
        }
        .padding(.leading, CGFloat(file.depth) * 8 * s)
        .frame(height: 17 * s)
        .contentShape(Rectangle())
    }

    private func fileIcon(_ name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "swift": return "chevron.left.forwardslash.chevron.right"
        case "md", "txt": return "doc.text"
        case "json", "yml", "yaml", "toml": return "curlybraces"
        case "sh", "zsh": return "terminal"
        case "png", "jpg", "jpeg", "gif", "webp": return "photo"
        default: return "doc"
        }
    }

    private var runCard: some View {
        auxCard {
            HStack(spacing: 4 * s) {
                Text("运行")
                    .font(.system(size: 8.6 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.64))
                if model.codingRunActive {
                    Circle()
                        .fill(model.effectiveAccent)
                        .frame(width: 4.5 * s, height: 4.5 * s)
                }
                Spacer(minLength: 2 * s)
                Text(model.codingRunActive ? "进行中" : "命令输出")
                    .font(.system(size: 6.8 * s))
                    .foregroundColor(.white.opacity(0.25))
            }
            .padding(.bottom, 5 * s)

            if model.codingLastCommand.isEmpty {
                Text("模型跑构建或测试时，命令和实时输出会出现在这里。")
                    .font(.system(size: 8 * s))
                    .foregroundColor(.white.opacity(0.3))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("$ \(model.codingLastCommand)")
                    .font(.system(size: 7.9 * s, design: .monospaced))
                    .foregroundColor(Color(red: 0.55, green: 0.9, blue: 0.66))
                    .lineLimit(2)
                    .padding(.bottom, 4 * s)

                ScrollView {
                    Text(model.codingLastRunOutput.isEmpty
                         ? (model.codingRunActive ? "等待输出…" : "(no output)")
                         : String(model.codingLastRunOutput.prefix(3000)))
                        .font(.system(size: 7.3 * s, design: .monospaced))
                        .foregroundColor(.white.opacity(0.42))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func auxCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .padding(8 * s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                .fill(Tokens.S.sunken)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                .strokeBorder(Tokens.S.stroke, lineWidth: 0.6)
        )
    }

    /// 非激活悬浮面板里，第一次点输入框经常只激活窗口、不落光标。
    /// 进控制台、任务结束后主动把窗口设成 key，再把 FocusState 打到输入框。
    private func grabKeyboard(after delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            NSApp.activate(ignoringOtherApps: true)
            if let w = NSApp.windows.first(where: { $0 is IslandWindow }) {
                w.makeKeyAndOrderFront(nil)
            }
            inputFocused = true
        }
    }

    // MARK: 顶栏

    private var header: some View {
        HStack(spacing: 7 * s) {
            Button {
                model.changeCodingProject()
            } label: {
                HStack(spacing: 5 * s) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 10 * s, weight: .semibold))
                        .foregroundColor(model.effectiveAccent)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(projectName)
                            .font(.system(size: 11 * s, weight: .semibold))
                            .foregroundColor(.white.opacity(0.92))
                            .lineLimit(1)
                        Text(model.codexWorkspace)
                            .font(.system(size: 7.2 * s))
                            .foregroundColor(.white.opacity(0.34))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 6.5 * s, weight: .bold))
                        .foregroundColor(.white.opacity(0.35))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("换一个项目文件夹")

            Spacer(minLength: 4 * s)

            if !model.codingStatus.isEmpty {
                HStack(spacing: 3 * s) {
                    if model.chatBusy {
                        Circle()
                            .fill(model.effectiveAccent.opacity(0.8))
                            .frame(width: 4 * s, height: 4 * s)
                    } else {
                        Circle()
                            .fill(Color.white.opacity(0.3))
                            .frame(width: 4.5 * s, height: 4.5 * s)
                    }
                    Text(model.codingStatus)
                        .font(.system(size: 8 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }

            modelChip

            if model.codingNeedsKey {
                Button {
                    model.codingKeyDraft = ""
                    withAnimation(IslandModel.quick) { model.codingKeyEditor = true }
                } label: {
                    Image(systemName: "key.slash")
                        .font(.system(size: 9 * s, weight: .semibold))
                        .foregroundColor(Color(red: 1, green: 0.66, blue: 0.28))
                        .frame(width: 20 * s, height: 20 * s)
                        .background(Circle().fill(Color(red: 1, green: 0.66, blue: 0.28).opacity(0.14)))
                }
                .buttonStyle(.plain)
                .help("填 API Key")
            }

            if model.chatBusy {
                Button { model.stopChat() } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 7.5 * s, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 20 * s, height: 20 * s)
                        .background(Circle().fill(Color(red: 1, green: 0.36, blue: 0.34).opacity(0.8)))
                }
                .buttonStyle(.plain)
                .help("停止")
            }

            Button { model.closeCodingConsole() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8 * s, weight: .bold))
                    .foregroundColor(.white.opacity(0.45))
                    .frame(width: 20 * s, height: 20 * s)
                    .background(Circle().fill(Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .help("收起控制台")
        }
        .padding(.horizontal, 8 * s)
        .frame(height: 38 * s)
    }

    private var modelChip: some View {
        Button {
            withAnimation(IslandModel.menuSpring) { model.codingModelMenu.toggle() }
        } label: {
            HStack(spacing: 3.5 * s) {
                Image(systemName: model.codingSource == .local ? "desktopcomputer" : "cloud.fill")
                    .font(.system(size: 8 * s, weight: .semibold))
                Text(model.codingModelLabel)
                    .font(.system(size: 8.5 * s, weight: .medium))
                    .lineLimit(1)
                    .frame(maxWidth: 150 * s, alignment: .leading)
                Image(systemName: model.codingModelMenu ? "chevron.up" : "chevron.down")
                    .font(.system(size: 6 * s, weight: .bold))
                    .foregroundColor(.white.opacity(0.35))
            }
            .foregroundColor(.white.opacity(0.78))
            .padding(.horizontal, 7 * s)
            .frame(height: 20 * s)
            .background(Capsule().fill(Color.white.opacity(0.075)))
            .overlay(Capsule().strokeBorder(Tokens.S.stroke, lineWidth: 0.6))
        }
        .buttonStyle(.plain)
        .help("选择编码模型")
    }

    // MARK: 日志

    private var showsCenterLiveRow: Bool {
        guard model.chatBusy, let last = model.codingTurns.last else { return false }
        switch last.kind {
        case .assistant, .code: return false
        default: return true
        }
    }

    private var log: some View {
        ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 5 * s) {
                    if model.codingTurns.isEmpty { emptyState }
                    ForEach(Array(model.codingTurns.enumerated()), id: \.element.id) { pair in
                        entryRow(pair.element,
                                 live: model.chatBusy && pair.offset == model.codingTurns.count - 1)
                            .id(pair.element.id)
                    }
                    if showsCenterLiveRow {
                        HStack(spacing: 4 * s) {
                            Circle()
                                .fill(model.effectiveAccent.opacity(0.75))
                                .frame(width: 3.2 * s, height: 3.2 * s)
                            Text("模型正在生成，尚未完成…")
                                .font(.system(size: 8.2 * s, weight: .medium))
                                .foregroundColor(.white.opacity(0.38))
                        }
                        .padding(.vertical, 2 * s)
                    }
                    Color.clear.frame(height: 1).id("coding-bottom")
                }
                .padding(.horizontal, 9 * s)
                .padding(.vertical, 8 * s)
                .scrollEdgeProbe(column: "log", state: scrollUI)
            }
            .overlay(alignment: .trailing) {
                ScrollMiniBar(state: scrollUI, column: "log", s: s)
                    .padding(.vertical, 8 * s)
            }
            .overlay(alignment: .bottomTrailing) {
                if scrollUI.logAway {
                    JumpToLatest(s: s) { scrollUI.jumpToLatest("log") }
                        .padding(.trailing, 12 * s)
                        .padding(.bottom, 10 * s)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .animation(.easeOut(duration: 0.18), value: scrollUI.logAway)
            // 流式吐字、代码草稿追加都会改到 codingTurns，这里每次变化都跟到最新一行
            .onChange(of: model.codingTurns) { _, _ in
                guard scrollUI.logFollows else { return }
                scrollUI.stickBottom("log")
                DispatchQueue.main.async { scrollUI.stickBottom("log") }
            }
            .onChange(of: model.chatBusy) { _, busy in
                if busy { scrollUI.followAgain() }
                guard scrollUI.logFollows else { return }
                scrollUI.stickBottom("log")
                DispatchQueue.main.async { scrollUI.stickBottom("log") }
            }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                .fill(Tokens.S.sunken)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                .strokeBorder(Tokens.S.stroke, lineWidth: 0.6)
        )
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6 * s) {
            HStack(spacing: 5 * s) {
                Image(systemName: "terminal")
                    .font(.system(size: 11 * s, weight: .semibold))
                    .foregroundColor(model.effectiveAccent)
                Text("代码控制台")
                    .font(.system(size: 10.5 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
            }
            Text("模型会在「\(projectName)」里读文件、改代码、跑构建。先在上方选模型，再在下面描述任务。")
                .font(.system(size: 8.5 * s))
                .foregroundColor(.white.opacity(0.42))
                .fixedSize(horizontal: false, vertical: true)
            Text("不绑定单一厂商：本机 Ollama、云端 OpenAI 兼容模型、自定义 API 都能用。")
                .font(.system(size: 8 * s))
                .foregroundColor(.white.opacity(0.3))
        }
        .padding(4 * s)
    }

    @ViewBuilder
    private func entryRow(_ entry: CodingEntry, live: Bool = false) -> some View {
        switch entry.kind {
        case .user:
            HStack {
                Spacer(minLength: 40 * s)
                Text(entry.text)
                    .font(.system(size: 9.5 * s, weight: .medium))
                    .foregroundColor(.white.opacity(0.92))
                    .padding(.horizontal, 8 * s)
                    .padding(.vertical, 5 * s)
                    .background(
                        RoundedRectangle(cornerRadius: 9 * s, style: .continuous)
                            .fill(model.effectiveAccent.opacity(0.28))
                    )
            }
        case .assistant:
            if entry.streaming {
                Text(entry.text)
                    .font(.system(size: 9.5 * s))
                    .foregroundColor(.white.opacity(0.84))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                CodingTypingText(text: entry.text,
                                 startedAt: entry.time,
                                 s: s,
                                 font: .system(size: 9.5 * s),
                                 color: .white.opacity(0.84),
                                 lineSpacing: 0,
                                 live: live,
                                 startsFromBeginning: true,
                                 showsPulse: false)
            }
        case .system:
            HStack(spacing: 3 * s) {
                Text(entry.text)
                    .font(.system(size: 7.8 * s, weight: .medium))
                    .foregroundColor(.white.opacity(0.3))
                    .textSelection(.enabled)
                if live {
                    Circle()
                        .fill(model.effectiveAccent.opacity(0.7))
                        .frame(width: 3 * s, height: 3 * s)
                }
            }
        case .command:
            Text(entry.text)
                .font(.system(size: 9 * s, design: .monospaced))
                .foregroundColor(Color(red: 0.55, green: 0.9, blue: 0.66))
                .textSelection(.enabled)
                .padding(.horizontal, 7 * s)
                .padding(.vertical, 4 * s)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6 * s, style: .continuous)
                        .fill(Color(red: 0.18, green: 0.75, blue: 0.45).opacity(0.07))
                )
        case .output:
            Text(String(entry.text.prefix(6000)))
                .font(.system(size: 8.2 * s, design: .monospaced))
                .foregroundColor(.white.opacity(0.5))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 3 * s)
        case .file:
            HStack(spacing: 4 * s) {
                Image(systemName: "doc.badge.gearshape")
                    .font(.system(size: 8 * s, weight: .semibold))
                Text(entry.text)
                    .font(.system(size: 8.5 * s, weight: .medium))
                    .textSelection(.enabled)
            }
            .foregroundColor(Color(red: 0.45, green: 0.82, blue: 1.0))
            .padding(.horizontal, 7 * s)
            .padding(.vertical, 3 * s)
            .background(
                Capsule().fill(Color(red: 0.35, green: 0.7, blue: 1.0).opacity(0.10))
            )
        case .code:
            if let block = entry.code {
                CodingCodeCard(block: block, s: s, live: live, startedAt: entry.time)
            }
        case .error:
            CodingTypingText(text: entry.text,
                             startedAt: entry.time,
                             s: s,
                             font: .system(size: 8.8 * s, weight: .medium),
                             color: Color(red: 1.0, green: 0.52, blue: 0.5),
                             live: live)
        }
    }

    // MARK: 输入

    private var inputBar: some View {
        HStack(spacing: 6 * s) {
            Text("›")
                .font(.system(size: 14 * s, weight: .semibold, design: .monospaced))
                .foregroundColor(model.effectiveAccent.opacity(0.8))
                .padding(.leading, 4 * s)

            TextField("", text: draft)
                .textFieldStyle(.plain)
                .font(.system(size: 10 * s, design: .monospaced))
                .foregroundColor(.white.opacity(0.9))
                .focused($inputFocused)
                .padding(.vertical, 6 * s)
                .overlay(alignment: .leading) {
                    if model.codingDraft.isEmpty {
                        Text(emptyInputHint)
                            .font(.system(size: 9 * s))
                            .foregroundColor(.white.opacity(0.26))
                            .allowsHitTesting(false)
                    }
                }
                .onSubmit {
                    model.sendCodingConsolePrompt()
                    grabKeyboard(after: 0.05)
                }
                .simultaneousGesture(TapGesture().onEnded { grabKeyboard(after: 0) })
                .help("描述要改什么；模型会在当前项目里执行")

            Button {
                model.sendCodingConsolePrompt()
                grabKeyboard(after: 0.05)
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 9.5 * s, weight: .bold))
                    .foregroundColor(.white.opacity(canSend ? 1 : 0.3))
                    .frame(width: 22 * s, height: 22 * s)
                    .background(Circle().fill(canSend ? model.effectiveAccent : Color.white.opacity(0.07)))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .help("发送")
        }
        .padding(.horizontal, 5 * s)
        .frame(height: 34 * s)
        .background(Capsule().fill(Tokens.S.sunken))
        .overlay(Capsule().strokeBorder(
            model.chatBusy ? model.effectiveAccent.opacity(0.4) : Tokens.S.stroke,
            lineWidth: 0.6
        ))
    }

    private var emptyInputHint: String {
        if model.codingNeedsKey { return "先填 API Key…" }
        if model.codingConfig == nil { return "先选一个模型…" }
        return "例如：读一下这个项目，把首页标题改成…"
    }

    private var canSend: Bool {
        !model.codingDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.chatBusy
    }

    /// 菜单按内容收高，模型多时才滚到 310；不要空撑一块。
    private var modelMenuHeight: CGFloat {
        let clouds = model.cloudProviders.filter(\.enabled).count
        let rows = model.llamaModels.count + clouds + 1
        return min(max(126 * s, CGFloat(rows) * 28 * s + 82 * s), 310 * s)
    }

    // MARK: 模型下拉

    private var modelMenu: some View {
        ZStack(alignment: .topTrailing) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(IslandModel.menuSpring) { model.codingModelMenu = false }
                }

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                menuTitle("本地 Ollama", trailing: {
                    Button { model.refreshLlamaModels() } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 8 * s, weight: .semibold))
                            .foregroundColor(.white.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                    .help("刷新本地模型")
                })

                if model.llamaModels.isEmpty {
                    Text("还没拉到本地模型")
                        .font(.system(size: 8.5 * s))
                        .foregroundColor(.white.opacity(0.3))
                        .padding(.horizontal, 8 * s)
                        .frame(height: 24 * s)
                } else {
                    ForEach(model.llamaModels, id: \.self) { name in
                        menuRow(title: name,
                                detail: "本机",
                                selected: model.codingSource == .local && model.codingLocalModel == name,
                                icon: "desktopcomputer") {
                            model.selectCodingLocal(name)
                        }
                    }
                }

                divider

                menuTitle("云端 API", trailing: {
                    Button { model.openSettings() } label: {
                        Text("管理")
                            .font(.system(size: 8 * s, weight: .medium))
                            .foregroundColor(.white.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                })

                if model.cloudProviders.isEmpty {
                    Text("还没配置云端服务商")
                        .font(.system(size: 8.5 * s))
                        .foregroundColor(.white.opacity(0.3))
                        .padding(.horizontal, 8 * s)
                        .frame(height: 24 * s)
                } else {
                    ForEach(model.cloudProviders.filter(\.enabled)) { p in
                        menuRow(title: p.name,
                                detail: p.model.isEmpty ? "没选模型" : p.model,
                                selected: model.codingSource == .cloud && model.codingCloudID == p.id,
                                icon: p.apiKey.isEmpty ? "key.slash" : "cloud.fill") {
                            model.selectCodingCloud(p)
                        }
                    }
                }

                divider

                menuRow(title: "自定义 API…",
                        detail: "Base URL + Key + 模型",
                        selected: model.codingSource == .custom,
                        icon: "slider.horizontal.3") {
                    model.selectCodingCustom()
                }
                }
                .padding(4 * s)
            }
            .frame(width: 300 * s, height: modelMenuHeight, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: Tokens.R.sheet * s, style: .continuous)
                    .fill(Tokens.S.floating)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Tokens.R.sheet * s, style: .continuous)
                    .strokeBorder(Tokens.S.stroke, lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.45), radius: 16 * s, y: 8 * s)
            .padding(.top, 42 * s)
            .padding(.trailing, 8 * s)
        }
        .zIndex(4)
    }

    private var divider: some View {
        Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.6).padding(.vertical, 3 * s)
    }

    private func menuTitle<T: View>(_ text: String, @ViewBuilder trailing: () -> T) -> some View {
        HStack {
            Text(text.uppercased())
                .font(.system(size: 7.2 * s, weight: .semibold))
                .foregroundColor(.white.opacity(0.28))
            Spacer()
            trailing()
        }
        .padding(.horizontal, 8 * s)
        .frame(height: 20 * s)
    }

    private func menuRow(title: String, detail: String, selected: Bool,
                         icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6 * s) {
                Image(systemName: icon)
                    .font(.system(size: 8.5 * s, weight: .semibold))
                    .frame(width: 12 * s)
                    .foregroundColor(selected ? model.effectiveAccent : .white.opacity(0.45))
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(.system(size: 9 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.82))
                        .lineLimit(1)
                    Text(detail)
                        .font(.system(size: 7.2 * s))
                        .foregroundColor(.white.opacity(0.3))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 7.5 * s, weight: .bold))
                        .foregroundColor(model.effectiveAccent)
                }
            }
            .padding(.horizontal, 8 * s)
            .frame(height: 28 * s)
            .background(
                RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
                    .fill(selected ? Color.white.opacity(0.08) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Key / 自定义 API

    private var keyEditor: some View {
        ZStack {
            Color.black.opacity(0.38)
                .contentShape(Rectangle())
                .onTapGesture { dismissKeyEditor() }

            VStack(alignment: .leading, spacing: 8 * s) {
                HStack {
                    Text(model.codingSource == .custom ? "自定义 API" : "API Key")
                        .font(.system(size: 11 * s, weight: .semibold))
                        .foregroundColor(.white.opacity(0.9))
                    Spacer()
                    Button { dismissKeyEditor() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 7.5 * s, weight: .bold))
                            .foregroundColor(.white.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                }

                if model.codingSource == .custom {
                    field("接口地址", text: $model.codingCustomBase, placeholder: "https://api.example.com/v1")
                    field("模型名", text: $model.codingCustomModel, placeholder: "model-id")
                } else {
                    Text(model.codingConfig?.providerName ?? "云端服务商")
                        .font(.system(size: 8.5 * s))
                        .foregroundColor(.white.opacity(0.4))
                }

                SecureField("API Key", text: $model.codingKeyDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 9 * s, design: .monospaced))
                    .foregroundColor(.white.opacity(0.86))
                    .padding(.horizontal, 8 * s)
                    .frame(height: 26 * s)
                    .background(Capsule().fill(Tokens.S.sunken))
                    .overlay(Capsule().strokeBorder(Tokens.S.stroke, lineWidth: 0.6))

                HStack {
                    Text("Key 只存在本机 UserDefaults。")
                        .font(.system(size: 7.2 * s))
                        .foregroundColor(.white.opacity(0.28))
                    Spacer()
                    Button {
                        model.saveCodingCustomEndpoint()
                        model.saveCodingKey()
                    } label: {
                        Text("保存")
                            .font(.system(size: 8.5 * s, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12 * s)
                            .frame(height: 24 * s)
                            .background(Capsule().fill(model.effectiveAccent.opacity(0.8)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(11 * s)
            .frame(width: 330 * s)
            .background(
                RoundedRectangle(cornerRadius: Tokens.R.sheet * s, style: .continuous)
                    .fill(Tokens.S.floating)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Tokens.R.sheet * s, style: .continuous)
                    .strokeBorder(Tokens.S.stroke, lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.5), radius: 18 * s, y: 10 * s)
        }
        .zIndex(5)
    }

    private func field(_ title: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 3 * s) {
            Text(title)
                .font(.system(size: 7.2 * s, weight: .medium))
                .foregroundColor(.white.opacity(0.32))
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 8.5 * s, design: .monospaced))
                .foregroundColor(.white.opacity(0.86))
                .padding(.horizontal, 8 * s)
                .frame(height: 24 * s)
                .background(Capsule().fill(Tokens.S.sunken))
                .overlay(Capsule().strokeBorder(Tokens.S.stroke, lineWidth: 0.6))
        }
    }

    private func dismissKeyEditor() {
        withAnimation(IslandModel.quick) { model.codingKeyEditor = false }
    }
}

// MARK: - 岛内选文件夹

struct CodingSetupView: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    private var roots: [(String, String)] {
        var out: [(String, String)] = [("家目录", NSHomeDirectory())]
        let fm = FileManager.default
        if let d = fm.urls(for: .desktopDirectory, in: .userDomainMask).first {
            out.append(("桌面", d.path))
        }
        if let d = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            out.append(("文稿", d.path))
        }
        if let d = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            out.append(("下载", d.path))
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7 * s) {
            HStack(spacing: 6 * s) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 11 * s, weight: .semibold))
                    .foregroundColor(model.effectiveAccent)
                Text("编码控制台")
                    .font(.system(size: 11.5 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))
                Spacer()
                Button { model.codingSetup = false } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8 * s, weight: .bold))
                        .foregroundColor(.white.opacity(0.4))
                }
                .buttonStyle(.plain)
            }

            Text("选一个项目文件夹。选完岛体会立刻展开成代码控制台。")
                .font(.system(size: 8.3 * s))
                .foregroundColor(.white.opacity(0.38))

            HStack(spacing: 4 * s) {
                Button { model.codingBrowseUp() } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 8 * s, weight: .bold))
                        .foregroundColor(.white.opacity(0.45))
                        .frame(width: 22 * s, height: 24 * s)
                        .background(Capsule().fill(Color.white.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .help("上一级")

                TextField("", text: $model.codingSetupPath)
                    .textFieldStyle(.plain)
                    .font(.system(size: 9 * s, design: .monospaced))
                    .foregroundColor(.white.opacity(0.82))
                    .padding(.horizontal, 8 * s)
                    .frame(height: 24 * s)
                    .background(Capsule().fill(Tokens.S.sunken))
                    .overlay(Capsule().strokeBorder(Tokens.S.stroke, lineWidth: 0.6))
                    .onSubmit { model.setCodingBrowse(model.codingSetupPath) }

                Button { model.chooseCodexWorkspace() } label: {
                    Text("系统…")
                        .font(.system(size: 8 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.55))
                        .padding(.horizontal, 8 * s)
                        .frame(height: 24 * s)
                        .background(Capsule().fill(Color.white.opacity(0.06)))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 4 * s) {
                ForEach(Array(roots.enumerated()), id: \.offset) { pair in
                    Button { model.setCodingBrowse(pair.element.1) } label: {
                        Text(pair.element.0)
                            .font(.system(size: 7.8 * s, weight: .medium))
                            .foregroundColor(.white.opacity(0.48))
                            .padding(.horizontal, 7 * s)
                            .frame(height: 19 * s)
                            .background(Capsule().fill(Color.white.opacity(0.05)))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }

            ScrollView {
                LazyVStack(spacing: 1 * s) {
                    if model.codingSetupFolders.isEmpty {
                        Text("这个文件夹下面没有子文件夹")
                            .font(.system(size: 8.2 * s))
                            .foregroundColor(.white.opacity(0.28))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 10 * s)
                    }
                    ForEach(model.codingSetupFolders) { folder in
                        HStack(spacing: 6 * s) {
                            Button { model.codingBrowseInto(folder) } label: {
                                HStack(spacing: 6 * s) {
                                    Image(systemName: "folder.fill")
                                        .font(.system(size: 8.5 * s))
                                        .foregroundColor(model.effectiveAccent.opacity(0.75))
                                    Text(folder.name)
                                        .font(.system(size: 9 * s))
                                        .foregroundColor(.white.opacity(0.78))
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button { model.enterCodingConsole(path: folder.path) } label: {
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 7.5 * s, weight: .bold))
                                    .foregroundColor(.white.opacity(0.34))
                                    .frame(width: 20 * s, height: 19 * s)
                                    .background(Circle().fill(Color.white.opacity(0.05)))
                            }
                            .buttonStyle(.plain)
                            .help("直接打开这个文件夹")
                        }
                        .padding(.horizontal, 6 * s)
                        .frame(height: 23 * s)
                        .background(
                            RoundedRectangle(cornerRadius: 7 * s, style: .continuous)
                                .fill(Color.white.opacity(0.02))
                        )
                    }
                }
            }
            .frame(maxHeight: .infinity)

            if let error = model.codingSetupError {
                Text(error)
                    .font(.system(size: 8 * s, weight: .medium))
                    .foregroundColor(Color(red: 1, green: 0.5, blue: 0.48))
                    .lineLimit(1)
            }

            Spacer(minLength: 2 * s)

            HStack(spacing: 6 * s) {
                Text(model.codingSetupPath)
                    .font(.system(size: 7.4 * s))
                    .foregroundColor(.white.opacity(0.3))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4 * s)
                Button { model.enterCodingConsole() } label: {
                    HStack(spacing: 4 * s) {
                        Text("打开这个文件夹")
                        Image(systemName: "arrow.right")
                            .font(.system(size: 7.5 * s, weight: .bold))
                    }
                    .font(.system(size: 8.8 * s, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 11 * s)
                    .frame(height: 25 * s)
                    .background(Capsule().fill(model.effectiveAccent.opacity(0.82)))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(11 * s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: Tokens.R.sheet * s, style: .continuous)
                .fill(Tokens.S.floating)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.R.sheet * s, style: .continuous)
                .strokeBorder(Tokens.S.stroke, lineWidth: 0.9)
        )
        // 圆角填充已经是不透明底色；不能再在阴影后垫一层矩形 floating，
        // 否则外层窗口未裁切时会在卡片四角外露出“超绝直角边”。
        .clipShape(RoundedRectangle(cornerRadius: Tokens.R.sheet * s, style: .continuous))
        .shadow(color: .black.opacity(0.5), radius: 20 * s, y: 10 * s)
    }
}
