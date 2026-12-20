import SwiftUI
import AppKit

// MARK: - 通用卡片

private struct HomeCardChromeKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var homeCardChrome: Bool {
        get { self[HomeCardChromeKey.self] }
        set { self[HomeCardChromeKey.self] = newValue }
    }
}

/// 亮壁纸下卡片底要压多深；0 = 不压，暗壁纸保持原来的样子
private struct HomeCardScrimKey: EnvironmentKey {
    static let defaultValue: Double = 0
}

extension EnvironmentValues {
    var homeCardScrim: Double {
        get { self[HomeCardScrimKey.self] }
        set { self[HomeCardScrimKey.self] = newValue }
    }
}

struct HomeCard<Content: View>: View {
    var scale: CGFloat
    var padding: CGFloat = 9
    @Environment(\.homeCardChrome) private var chrome
    @Environment(\.homeCardScrim) private var scrim
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding * scale)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                if chrome {
                    ZStack {
                        // 亮壁纸才有的深色底：把卡面压下去，白字才有对比
                        RoundedRectangle(cornerRadius: 16 * scale, style: .continuous)
                            .fill(Color.black.opacity(scrim))
                        RoundedRectangle(cornerRadius: 16 * scale, style: .continuous)
                            .fill(Color.white.opacity(0.045))
                    }
                }
            }
    }
}

/// 把三个小组件并成一块连续表面：只留一层底，组件之间用细线分隔。
struct HomeGroup<Content: View>: View {
    var scale: CGFloat
    @Environment(\.homeCardScrim) private var scrim
    @ViewBuilder var content: Content

    var body: some View {
        content
            .environment(\.homeCardChrome, false)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 16 * scale, style: .continuous)
                        .fill(Color.black.opacity(scrim))
                    RoundedRectangle(cornerRadius: 16 * scale, style: .continuous)
                        .fill(Color.white.opacity(0.04))
                }
            )
    }
}

// MARK: - 主页

struct HomePanel: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    private var homeDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.055))
            .frame(width: 0.6 * s)
            .padding(.vertical, 12 * s)
    }

    private var homeRowDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.055))
            .frame(height: 0.6 * s)
            .padding(.horizontal, 12 * s)
    }

    /// 38.54 GB → 38.5G，腾出一点横向空间
    static func shortDisk(_ raw: String) -> String {
        let trimmed = raw
            .replacingOccurrences(of: " GB", with: "G")
            .replacingOccurrences(of: " TB", with: "T")
            .replacingOccurrences(of: " MB", with: "M")
        if let g = trimmed.firstIndex(of: "G"), trimmed.contains(".") {
            let head = trimmed[trimmed.startIndex..<g]
            if let v = Double(head) { return String(format: "%.1fG", v) }
        }
        return trimmed
    }

    /// 五个工具格等宽：宽度齐了，一排放下来才像一套，而不是「有的大有的小」
    private func miniWidth(_ total: CGFloat) -> CGFloat {
        max(0, (total - 4 * s) / 5)
    }

    private var systemOverview: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                StatChip(symbol: "cpu", value: "\(Int((model.cpu * 100).rounded()))%",
                         label: "CPU", scale: s)
                homeDivider
                StatChip(symbol: "memorychip", value: "\(Int((model.memory * 100).rounded()))%",
                         label: L("内存"), scale: s)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            homeRowDivider
            HStack(spacing: 0) {
                StatChip(symbol: "internaldrive", value: Self.shortDisk(model.diskFree),
                         label: L("磁盘"), scale: s)
                homeDivider
                NetChip(down: model.netDown, up: model.netUp, scale: s)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
        VStack(spacing: 8 * s) {
            // 第一排：环境、专注与机器状态。天气横着拉长当主角，番茄钟收窄，状态区跟天气后面的余量
            GeometryReader { geo in
                let gap = 10 * s
                let usable = max(0, geo.size.width - 2 * gap)
                let wWeather = (usable * 0.40).rounded()
                let wTimer = (usable * 0.27).rounded()
                HStack(spacing: gap) {
                    WeatherCard(model: model)
                        .frame(width: wWeather, height: 124 * s)

                    PomodoroCard(model: model)
                        .frame(width: wTimer, height: 124 * s)

                    HomeGroup(scale: s) {
                        VStack(spacing: 0) {
                            NoteCard(model: model)
                                .frame(height: 38 * s)
                            homeRowDivider
                            systemOverview
                        }
                    }
                    .frame(width: max(0, usable - wWeather - wTimer), height: 124 * s)
                }
            }
            .frame(height: 124 * s)

            // 第二排：五个直接可用的工具，等宽等距
            HomeGroup(scale: s) {
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        TodoMiniWidget(model: model)
                            .frame(width: miniWidth(geo.size.width), height: 100 * s)
                        homeDivider
                        ClipboardMiniWidget(model: model)
                            .frame(width: miniWidth(geo.size.width), height: 100 * s)
                        homeDivider
                        FilesMiniWidget(model: model)
                            .frame(width: miniWidth(geo.size.width), height: 100 * s)
                        homeDivider
                        MusicMiniWidget(model: model)
                            .frame(width: miniWidth(geo.size.width), height: 100 * s)
                        homeDivider
                        LauncherMiniWidget(model: model)
                            .frame(width: miniWidth(geo.size.width), height: 100 * s)
                    }
                }
            }
            .frame(height: 100 * s)
        }

        if model.pomodoroSheet {
            Color.black.opacity(0.42)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                        model.pomodoroSheet = false
                    }
                }
                .transition(.opacity)

            PomoDialSheet(model: model)
                .padding(.top, 6 * s)
                .transition(.scale(scale: 0.42, anchor: .topTrailing).combined(with: .opacity))
        }
        }
        .environment(\.homeCardScrim, model.homeCardScrim)
        .onAppear {
            model.startBackdropWatch()
            NetworkStats.shared.prime()
            model.refreshStatsIfVisible(force: true)
            if ProcessInfo.processInfo.arguments.contains("--pomo-sheet") {
                model.pomodoroSheet = true
            }
        }
        .onDisappear { model.stopBackdropWatch() }
    }
}

/// 主页固定几个常用入口
enum QuickApps {
    struct Entry { let path: String; let name: String }
    static let list: [Entry] = [
        .init(path: "/System/Applications/Utilities/Terminal.app", name: "终端"),
        .init(path: "/Applications/Safari.app", name: "Safari"),
    ]
}

// MARK: - 天气卡

struct WeatherCard: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    /// 18 点后到次日 6 点按夜间天空配色
    private var nightNow: Bool {
        if ProcessInfo.processInfo.arguments.contains("--day") { return false }
        if ProcessInfo.processInfo.arguments.contains("--night") { return true }
        let h = Calendar.current.component(.hour, from: Date())
        return h < 6 || h >= 18
    }

    /// `--moon=<0..27>` 锁死月相格，用于逐相验证
    private var debugMoonIndex: Int? {
        for a in ProcessInfo.processInfo.arguments where a.hasPrefix("--moon=") {
            if let v = Int(a.dropFirst("--moon=".count)) { return min(27, max(0, v)) }
        }
        return nil
    }

    /// `--weather=<WMO 码>` 强制某种天气形态，用于逐套验证动画
    private var effectiveCode: Int {
        for a in ProcessInfo.processInfo.arguments where a.hasPrefix("--weather=") {
            if let v = Int(a.dropFirst("--weather=".count)) { return v }
        }
        return model.weather?.code ?? 0
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            WeatherBackdrop(code: effectiveCode, night: nightNow, moonIndexOverride: debugMoonIndex,
                            paused: model.morphing)
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(nightNow ? 0.40 : 0.22), location: 0),
                    .init(color: .black.opacity(0.05), location: 0.42),
                    .init(color: .black.opacity(0.08), location: 0.60),
                    .init(color: .black.opacity(nightNow ? 0.34 : 0.26), location: 1)
                ],
                startPoint: .top, endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 3 * s) {
                HStack(spacing: 5 * s) {
                    let wdesc = WeatherCode.describe(model.weather?.code ?? 0)
                    Image(systemName: nightNow && wdesc.symbol == "sun.max.fill"
                          ? "moon.stars.fill" : wdesc.symbol)
                        .font(.system(size: 10.5 * s, weight: .semibold))
                        .foregroundColor(wdesc.symbol.contains("sun") && !nightNow
                                         ? Color(red: 1, green: 0.78, blue: 0.35)
                                         : .white.opacity(0.82))
                    Text(model.cityText)
                        .font(.system(size: 10 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.72))
                    Text(WeatherCode.text(model.weather?.code ?? 0))
                        .font(.system(size: 9 * s))
                        .foregroundColor(.white.opacity(0.36))
                    Spacer()
                    if model.weatherLoading {
                        ProgressView().controlSize(.mini).scaleEffect(0.6 * s)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 2 * s) {
                    if let w = model.weather {
                        Text(model.tempValue(w.temp))
                            .font(.system(size: 27 * s, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .tracking(-0.5 * s)
                            .foregroundColor(.white)
                        Text(model.tempUnitSymbol)
                            .font(.system(size: 16 * s, weight: .semibold))
                            .foregroundColor(.white.opacity(0.55))
                        Spacer()
                        Text(L("最高") + " \(model.tempValue(w.high))°  " + L("最低") + " \(model.tempValue(w.low))°")
                            .font(.system(size: 8.5 * s))
                            .foregroundColor(.white.opacity(0.34))
                    } else {
                        Text("—\(model.tempUnitSymbol)")
                            .font(.system(size: 27 * s, weight: .semibold, design: .rounded))
                            .foregroundColor(.white.opacity(0.5))
                        Spacer()
                        Text(L("正在获取天气"))
                            .font(.system(size: 8.5 * s))
                            .foregroundColor(.white.opacity(0.3))
                    }
                }

                if let w = model.weather, !w.hours.isEmpty {
                    HStack(spacing: 0) {
                        ForEach(Array(w.hours.enumerated()), id: \.offset) { _, hour in
                            VStack(spacing: 2 * s) {
                                Text(model.hourText(hour.label))
                                    .font(.system(size: 8 * s))
                                    .foregroundColor(.white.opacity(0.35))
                                let hSymbol = WeatherCode.describe(hour.code).symbol
                                let hHour = Int(hour.label.replacingOccurrences(of: "时", with: "")) ?? 12
                                Image(systemName: hSymbol == "sun.max.fill" && (hHour >= 18 || hHour < 6)
                                      ? "moon.stars.fill" : hSymbol)
                                    .font(.system(size: 8.5 * s))
                                    .foregroundColor(.white.opacity(0.55))
                                Text("\(model.tempValue(hour.temp))°")
                                    .font(.system(size: 8.5 * s, weight: .medium))
                                    .foregroundColor(.white.opacity(0.62))
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.top, 1 * s)
                }
            }
            .padding(9 * s)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16 * s, style: .continuous))
        .onAppear { model.refreshWeatherIfNeeded() }
        .onTapGesture { model.refreshWeather() }
        .help("点一下刷新天气")
    }
}

// MARK: - 番茄钟卡

struct PomodoroCard: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    private let focusTint = Color(red: 1, green: 0.62, blue: 0.30)

    private var isActive: Bool {
        model.timer.running
            || (model.timer.remaining < model.timer.total && model.timer.remaining > 0)
    }

    private var remaining: TimeInterval {
        // 正在跑，或有一段未走完的剩余时间，就显示真实剩余；否则展示默认专注时长
        isActive ? model.timer.remaining : model.pomodoroDefaultMinutes * 60
    }

    private var progress: Double {
        model.timer.running ? model.timer.progress : 0
    }

    var body: some View {
        HomeCard(scale: s, padding: 7) {
            VStack(alignment: .leading, spacing: 6 * s) {
                // 顶行只留身份与状态，不跟时间抢注意力
                HStack(spacing: 4 * s) {
                    Image(systemName: "timer")
                        .font(.system(size: 8 * s, weight: .semibold))
                        .foregroundColor(focusTint.opacity(0.9))
                    Text(L("番茄钟"))
                        .font(.system(size: 8.5 * s, weight: .semibold))
                        .foregroundColor(.white.opacity(0.42))
                    Spacer(minLength: 0)
                    Circle()
                        .fill(model.timer.running ? focusTint : Color.white.opacity(0.18))
                        .frame(width: 4 * s, height: 4 * s)
                    Text(model.timer.running ? L("专注中") : L("待开始"))
                        .font(.system(size: 7.5 * s, weight: .medium))
                        .foregroundColor(.white.opacity(model.timer.running ? 0.55 : 0.30))
                }

                // 卡高被第一排锁死，上下各留一点弹性，内容才会在卡里垂直居中而不是贴顶
                Spacer(minLength: 0)

                HStack(spacing: 9 * s) {
                    ZStack {
                        Circle()
                            .stroke(Color.white.opacity(0.07), lineWidth: 3.5 * s)
                        Circle()
                            .trim(from: 0, to: max(0.001, progress))
                            .stroke(focusTint,
                                    style: StrokeStyle(lineWidth: 3.5 * s, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .shadow(color: focusTint.opacity(progress > 0.004 ? 0.45 : 0),
                                    radius: 5 * s)
                            .opacity(progress > 0.004 ? 1 : 0)
                        VStack(spacing: 0) {
                            Text(Self.fmt(remaining))
                                .font(.system(size: 16 * s, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .tracking(-0.4 * s)
                                .foregroundColor(.white)
                            Text(isActive ? L("剩余") : L("准备"))
                                .font(.system(size: 7 * s, weight: .medium))
                                .foregroundColor(.white.opacity(0.34))
                        }
                    }
                    .frame(width: 60 * s, height: 60 * s)
                    .contentShape(Circle())
                    .onTapGesture {
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                            model.pomodoroSheet = true
                        }
                    }
                    .help(L("点圆环调整专注与休息时长"))

                    VStack(alignment: .leading, spacing: 4 * s) {
                        Text(model.timer.running ? L("保持专注") : L("准备一轮"))
                            .font(.system(size: 10 * s, weight: .semibold))
                            .foregroundColor(.white.opacity(0.86))
                            .lineLimit(1)

                        Text(model.timer.running
                             ? L("结束后休息") + " \(Int(model.pomodoroBreakMinutes)) " + L("分")
                             : L("默认") + " \(Int(model.pomodoroDefaultMinutes)) " + L("分钟"))
                            .font(.system(size: 7.5 * s))
                            .foregroundColor(.white.opacity(0.32))
                            .lineLimit(1)

                        HStack(spacing: 4 * s) {
                            PomodoroButton(text: "\(Int(model.pomodoroDefaultMinutes)) " + L("分"),
                                           scale: s,
                                           active: !model.timer.running,
                                           tint: focusTint) {
                                if model.timer.running {
                                    model.toggleTimer()
                                } else {
                                    model.startTimer(minutes: model.pomodoroDefaultMinutes)
                                }
                            }
                            PomodoroButton(text: "\(Int(model.pomodoroBreakMinutes)) " + L("分"),
                                           scale: s,
                                           tint: focusTint) {
                                model.startTimer(minutes: model.pomodoroBreakMinutes)
                            }
                        }

                        Button {
                            model.timer.running ? model.toggleTimer()
                                                   : model.startTimer(minutes: model.pomodoroDefaultMinutes)
                        } label: {
                            HStack(spacing: 4 * s) {
                                Image(systemName: model.timer.running ? "pause.fill" : "play.fill")
                                    .font(.system(size: 7.5 * s, weight: .bold))
                                Text(model.timer.running ? L("暂停") : L("开始"))
                                    .font(.system(size: 9 * s, weight: .semibold))
                                Spacer(minLength: 0)
                            }
                            .foregroundColor(.white.opacity(0.92))
                            .padding(.horizontal, 7 * s)
                            .frame(height: 21 * s)
                            .background(
                                Capsule().fill(focusTint.opacity(model.timer.running ? 0.24 : 0.30))
                            )
                            .contentShape(Capsule())
                        }
                        .buttonStyle(IslandPressStyle(scale: 0.95))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Spacer(minLength: 0)
            }
        }
    }

    static func fmt(_ t: TimeInterval) -> String {
        let total = Int(t.rounded())
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

struct PomodoroButton: View {
    var text: String
    var scale: CGFloat
    var active = false
    var tint: Color = Color(red: 1, green: 0.62, blue: 0.30)
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 8 * scale, weight: .semibold))
                .foregroundColor(active ? tint.opacity(0.95) : .white.opacity(0.66))
                .padding(.horizontal, 6 * scale)
                .frame(height: 18 * scale)
                .background(
                    Capsule().fill(active ? tint.opacity(0.16) : Color.white.opacity(0.06))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(IslandPressStyle(scale: 0.94))
    }
}

// MARK: - 快速笔记卡

struct NoteCard: View {
    @ObservedObject var model: IslandModel
    @Environment(\.homeCardChrome) private var chrome
    private var s: CGFloat { model.screenScale }

    var body: some View {
        HStack(spacing: 6 * s) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 9.5 * s, weight: .semibold))
                .foregroundColor(.white.opacity(0.42))

            TextField(L("记下此刻想到的一点…"), text: Binding(
                get: { model.noteDraft },
                set: { model.noteDraft = $0 }
            ))
            .textFieldStyle(.plain)
            .font(.system(size: 10.5 * s))
            .foregroundColor(.white)
            .onSubmit { model.addNote() }

            if chrome, let latest = model.notes.first {
                Text(latest.text)
                    .font(.system(size: 9 * s))
                    .foregroundColor(.white.opacity(0.28))
                    .lineLimit(1)
                    .frame(maxWidth: 96 * s, alignment: .trailing)
            }

            Button { model.addNote() } label: {
                Image(systemName: "arrow.turn.down.left")
                    .font(.system(size: 9 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(model.noteDraft.isEmpty ? 0.2 : 0.8))
                    .frame(width: 22 * s, height: 22 * s)
                    .background(Circle().fill(Color.white.opacity(0.07)))
            }
            .buttonStyle(IslandPressStyle())
            .disabled(model.noteDraft.isEmpty)
        }
        .padding(.horizontal, 9 * s)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if chrome {
                RoundedRectangle(cornerRadius: 12 * s, style: .continuous)
                    .fill(Color.white.opacity(0.04))
            }
        }
    }
}

// MARK: - 主页小组件：直接可用，不是入口按钮

/// 小组件通用的标题行
struct WidgetHead: View {
    var symbol: String
    var title: String
    var scale: CGFloat

    var body: some View {
        HStack(spacing: 5 * scale) {
            Image(systemName: symbol)
                .font(.system(size: 9.5 * scale, weight: .medium))
                .foregroundColor(.white.opacity(0.42))
            Text(title)
                .font(.system(size: 9.5 * scale, weight: .medium))
                .foregroundColor(.white.opacity(0.5))
            Spacer(minLength: 0)
        }
    }
}

/// 小组件里的圆形小按钮
struct MiniButton: View {
    var symbol: String
    var scale: CGFloat
    var size: CGFloat = 20
    var active: Bool = false
    /// 读屏用的中文说明；不给就用 SF Symbol 名（不理想，所以调用处尽量给）
    var spoken: String? = nil
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 8.5 * scale, weight: .semibold))
                .foregroundColor(.white.opacity(active ? 0.9 : 0.55))
                .frame(width: size * scale, height: size * scale)
                .background(Circle().fill(Color.white.opacity(active ? 0.16 : 0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(spoken ?? symbol))
    }
}

/// 待办：直接勾选
struct TodoMiniWidget: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    private var open: [TodoItem] { model.todos.filter { !$0.done } }

    var body: some View {
        HomeCard(scale: s, padding: 10) {
            VStack(alignment: .leading, spacing: 5 * s) {
                HStack(spacing: 5 * s) {
                    Image(systemName: "checklist")
                        .font(.system(size: 9.5 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.42))
                    Text(L("待办"))
                        .font(.system(size: 9.5 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                    Spacer(minLength: 0)
                    Text("\(open.count) " + L("项"))
                        .font(.system(size: 8.5 * s))
                        .foregroundColor(.white.opacity(0.32))
                }

                if open.isEmpty {
                    VStack(spacing: 5 * s) {
                        Image(systemName: "checklist")
                            .font(.system(size: 13 * s, weight: .light))
                            .foregroundColor(.white.opacity(0.22))
                        Text(L("还没有待办"))
                            .font(.system(size: 9.5 * s))
                            .foregroundColor(.white.opacity(0.38))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ForEach(Array(open.prefix(model.todoVisibleCount))) { item in
                        Button { model.toggleTodo(item) } label: {
                            HStack(spacing: 6 * s) {
                                Circle()
                                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.9 * s)
                                    .frame(width: 10 * s, height: 10 * s)
                                Text(item.title)
                                    .font(.system(size: 9.5 * s))
                                    .foregroundColor(.white.opacity(0.82))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    if open.count > model.todoVisibleCount {
                        Text(L("还有") + " \(open.count - model.todoVisibleCount) " + L("项"))
                            .font(.system(size: 8 * s))
                            .foregroundColor(.white.opacity(0.28))
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

/// 剪贴板：显示最新一条，一键再复制回去
struct ClipboardMiniWidget: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    var body: some View {
        HomeCard(scale: s, padding: 10) {
            VStack(alignment: .leading, spacing: 5 * s) {
                HStack(spacing: 5 * s) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 9.5 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.42))
                    Text(L("剪贴板"))
                        .font(.system(size: 9.5 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                    Spacer(minLength: 0)
                    if let text = model.clipboardItems.first {
                        Button {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(text, forType: .string)
                        } label: {
                            Text(L("复制"))
                                .font(.system(size: 8.5 * s))
                                .foregroundColor(.white.opacity(0.6))
                                .padding(.horizontal, 7 * s)
                                .padding(.vertical, 2.5 * s)
                                .background(
                                    Capsule().fill(Color.white.opacity(0.09))
                                )
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }

                if let text = model.clipboardItems.first {
                    Text(text)
                        .font(.system(size: 9.5 * s))
                        .foregroundColor(.white.opacity(0.75))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text("最近 \(model.clipboardItems.count) 条历史")
                        .font(.system(size: 7.5 * s))
                        .foregroundColor(.white.opacity(0.26))
                } else {
                    VStack(spacing: 5 * s) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 13 * s, weight: .light))
                            .foregroundColor(.white.opacity(0.22))
                    Text(L("复制后显示在这里"))
                            .font(.system(size: 9.5 * s))
                            .foregroundColor(.white.opacity(0.38))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}

/// 正在播放：直接切歌、暂停
struct MusicMiniWidget: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    var body: some View {
        HomeCard(scale: s, padding: 10) {
            VStack(alignment: .leading, spacing: 3 * s) {
                HStack(spacing: 5 * s) {
                    Image(systemName: "music.note")
                        .font(.system(size: 9.5 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.42))
                    Text(L("正在播放"))
                        .font(.system(size: 9.5 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                    Spacer(minLength: 0)
                }

                if let np = model.nowPlaying {
                    Text(np.title)
                        .font(.system(size: 10.5 * s, weight: .semibold))
                        .foregroundColor(.white.opacity(0.92))
                        .lineLimit(1)
                    Text(np.artist.isEmpty ? "未知艺术家" : np.artist)
                        .font(.system(size: 8 * s))
                        .foregroundColor(.white.opacity(0.4))
                        .lineLimit(1)
                    HStack(spacing: 7 * s) {
                        MiniButton(symbol: "backward.end.fill", scale: s, spoken: L("上一首")) { model.previousTrack() }
                        MiniButton(symbol: np.isPlaying ? "pause.fill" : "play.fill",
                                   scale: s, size: 22, active: np.isPlaying,
                                   spoken: np.isPlaying ? L("暂停") : L("播放")) { model.togglePlayPause() }
                        MiniButton(symbol: "forward.end.fill", scale: s, spoken: L("下一首")) { model.nextTrack() }
                    }
                    .padding(.top, 1 * s)
                } else {
                    Text(L("没有在播放"))
                        .font(.system(size: 9 * s))
                        .foregroundColor(.white.opacity(0.3))
                        .padding(.top, 8 * s)
                    Button {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Music.app"))
                    } label: {
                        Text(L("打开音乐"))
                            .font(.system(size: 8.5 * s))
                            .foregroundColor(.white.opacity(0.55))
                            .padding(.horizontal, 8 * s)
                            .padding(.vertical, 3 * s)
                            .background(Capsule().fill(Color.white.opacity(0.08)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 3 * s)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

/// 计时器：直接开始、暂停、归零
struct TimerMiniWidget: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    private var clock: String {
        let total = Int(ceil(model.timer.remaining))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    var body: some View {
        HomeCard(scale: s, padding: 9) {
            HStack(spacing: 8 * s) {
                ZStack {
                    Circle()
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1.4 * s)
                    Circle()
                        .trim(from: 0, to: CGFloat(model.timer.progress))
                        .stroke(Color.white.opacity(0.42), style: StrokeStyle(lineWidth: 1.4 * s))
                        .rotationEffect(.degrees(-90))
                    Text(clock)
                        .font(.system(size: 11.5 * s, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.9))
                        .monospacedDigit()
                }
                .frame(width: 46 * s, height: 46 * s)

                VStack(alignment: .leading, spacing: 5 * s) {
                    Text(L("计时器"))
                        .font(.system(size: 9.5 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                    HStack(spacing: 6 * s) {
                        MiniButton(symbol: model.timer.running ? "pause.fill" : "play.fill",
                                   scale: s, size: 20, active: model.timer.running,
                                   spoken: model.timer.running ? L("暂停计时") : L("开始计时")) { model.toggleTimer() }
                        MiniButton(symbol: "arrow.counterclockwise", scale: s, size: 20, spoken: L("重置计时")) { model.resetTimer() }
                    }
                    Text(model.timer.running ? "进行中"
                         : (model.timer.remaining <= 0 ? L("已结束") : L("待开始")))
                        .font(.system(size: 7.5 * s))
                        .foregroundColor(.white.opacity(0.3))
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct RecentNotesCard: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    private static let clockFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    var body: some View {
        HomeCard(scale: s, padding: 8) {
            VStack(alignment: .leading, spacing: 4 * s) {
                HStack(spacing: 5 * s) {
                    Image(systemName: "text.alignleft")
                        .font(.system(size: 8.5 * s, weight: .semibold))
                        .foregroundColor(.white.opacity(0.45))
                    Text(L("最近笔记"))
                        .font(.system(size: 9 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                    Spacer()
                    if !model.notes.isEmpty {
                        Button { model.clearNotes() } label: {
                            Text(L("清空"))
                                .font(.system(size: 8 * s))
                                .foregroundColor(.white.opacity(0.28))
                        }
                        .buttonStyle(.plain)
                    }
                }

                if model.notes.isEmpty {
                    VStack(spacing: 4 * s) {
                        Image(systemName: "text.alignleft")
                            .font(.system(size: 12 * s, weight: .light))
                            .foregroundColor(.white.opacity(0.20))
                        Text(L("写下的笔记会排在这"))
                            .font(.system(size: 9.5 * s))
                            .foregroundColor(.white.opacity(0.36))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ForEach(model.notes.prefix(model.noteVisibleCount)) { note in
                        HStack(spacing: 6 * s) {
                            Text(note.text)
                                .font(.system(size: 9.5 * s))
                                .foregroundColor(.white.opacity(0.68))
                                .lineLimit(1)
                            Spacer(minLength: 4 * s)
                            Text(Self.clockFormat.string(from: note.date))
                                .font(.system(size: 8 * s, design: .monospaced))
                                .foregroundColor(.white.opacity(0.22))
                        }
                    }
                }

                Spacer(minLength: 0)
            }
        }
    }
}


/// 文件暂存：显示最近存进来的文件，点名字直接打开
struct FilesMiniWidget: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    var body: some View {
        HomeCard(scale: s, padding: 10) {
            VStack(alignment: .leading, spacing: 4 * s) {
                HStack(spacing: 5 * s) {
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: 9.5 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.42))
                    Text(L("暂存"))
                        .font(.system(size: 9.5 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                    Spacer(minLength: 0)
                    Text("\(model.stashedFiles.count) " + L("个"))
                        .font(.system(size: 8.5 * s))
                        .foregroundColor(.white.opacity(0.32))
                }

                if model.stashedFiles.isEmpty {
                    VStack(spacing: 4 * s) {
                        Image(systemName: "tray.and.arrow.down.fill")
                            .font(.system(size: 12 * s, weight: .light))
                            .foregroundColor(.white.opacity(0.20))
                        Text(L("拖文件进岛就存这"))
                            .font(.system(size: 9.5 * s))
                            .foregroundColor(.white.opacity(0.36))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ForEach(Array(model.stashedFiles.prefix(model.fileVisibleCount))) { file in
                        Button {
                            NSWorkspace.shared.open(file.url)
                        } label: {
                            HStack(spacing: 5 * s) {
                                Image(systemName: "doc.fill")
                                    .font(.system(size: 8.5 * s))
                                    .foregroundColor(.white.opacity(0.35))
                                Text(file.name)
                                    .font(.system(size: 9.5 * s))
                                    .foregroundColor(.white.opacity(file.exists ? 0.8 : 0.35))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if model.stashedFiles.count > model.fileVisibleCount {
                        Text(L("还有") + " \(model.stashedFiles.count - model.fileVisibleCount) " + L("个"))
                            .font(.system(size: 8 * s))
                            .foregroundColor(.white.opacity(0.28))
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

/// 启动台：四个常用 App，点图标直接启动
struct LauncherMiniWidget: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    static let apps: [(name: String, path: String)] = [
        ("终端", "/System/Applications/Utilities/Terminal.app"),
        ("Safari", "/Applications/Safari.app"),
        ("音乐", "/System/Applications/Music.app"),
        ("计算器", "/System/Applications/Calculator.app")
    ]

    var body: some View {
        HomeCard(scale: s, padding: 10) {
            VStack(alignment: .leading, spacing: 6 * s) {
                HStack(spacing: 5 * s) {
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.system(size: 9.5 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.42))
                    Text(L("启动台"))
                        .font(.system(size: 9.5 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                    Spacer(minLength: 0)
                }

                HStack(spacing: 6 * s) {
                    ForEach(Self.apps, id: \.path) { app in
                        AppShortcut(path: app.path, name: app.name,
                                    size: 19 * s, scale: s) { path in
                            model.openApp(path: path)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 1 * s)
                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: - 状态读数

struct StatChip: View {
    var symbol: String
    var value: String
    var label: String
    var scale: CGFloat
    @Environment(\.homeCardChrome) private var chrome

    var body: some View {
        HStack(spacing: 5 * scale) {
            Image(systemName: symbol)
                .font(.system(size: 10 * scale, weight: .medium))
                .foregroundColor(.white.opacity(0.42))
            VStack(alignment: .leading, spacing: 0) {
                Text(value)
                    .font(.system(size: 10.5 * scale, weight: .semibold, design: .rounded))
                    .foregroundColor(.white.opacity(0.86))
                Text(label)
                    .font(.system(size: 7.5 * scale))
                    .foregroundColor(.white.opacity(0.3))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8 * scale)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 5 * scale)
        .background {
            if chrome {
                RoundedRectangle(cornerRadius: 9 * scale, style: .continuous)
                    .fill(Color.white.opacity(0.05))
            }
        }
        .overlay {
            if chrome {
                RoundedRectangle(cornerRadius: 9 * scale, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.6)
            }
        }
    }
}

struct NetChip: View {
    var down: String
    var up: String
    var scale: CGFloat
    @Environment(\.homeCardChrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 1 * scale) {
            HStack(spacing: 2 * scale) {
                Image(systemName: "arrow.down")
                    .font(.system(size: 7.5 * scale, weight: .bold))
                    .foregroundColor(.white.opacity(0.38))
                Text(down)
                    .font(.system(size: 9.5 * scale, weight: .semibold, design: .rounded))
                    .foregroundColor(.white.opacity(0.86))
            }
            HStack(spacing: 2 * scale) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 7.5 * scale, weight: .bold))
                    .foregroundColor(.white.opacity(0.38))
                Text(up)
                    .font(.system(size: 9.5 * scale, weight: .semibold, design: .rounded))
                    .foregroundColor(.white.opacity(0.62))
            }
        }
        .padding(.horizontal, 8 * scale)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 5 * scale)
        .background {
            if chrome {
                RoundedRectangle(cornerRadius: 9 * scale, style: .continuous)
                    .fill(Color.white.opacity(0.05))
            }
        }
        .overlay {
            if chrome {
                RoundedRectangle(cornerRadius: 9 * scale, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.6)
            }
        }
        .help("实时网速（↓ 下载 ↑ 上传）")
    }
}
