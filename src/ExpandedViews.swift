import SwiftUI
import UniformTypeIdentifiers

/// 旧聊天气泡在流式输出时会随父视图反复 body 重算；按原文缓存 inline Markdown 解析结果。
private final class ChatRichTextCache {
    static let shared = ChatRichTextCache()
    private let cache = NSCache<NSString, Box>()

    final class Box {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    private init() { cache.countLimit = 80 }

    func value(for raw: String) -> AttributedString? {
        cache.object(forKey: raw as NSString)?.value
    }

    func store(_ value: AttributedString, for raw: String) {
        cache.setObject(Box(value), forKey: raw as NSString)
    }
}

// MARK: - 展开容器

struct ExpandedView: View {
    @ObservedObject var model: IslandModel
    @ObservedObject private var hover = HoverState.shared
    let geo: IslandGeometry

    private var s: CGFloat { model.screenScale }
    private var contentTopPad: CGFloat {
        (!model.codingMode && model.panel == .home) ? PanelMetrics.homeTopPad : PanelMetrics.topPad
    }
    private var contentBottomPad: CGFloat {
        (!model.codingMode && model.panel == .home) ? PanelMetrics.homeBottomPad : PanelMetrics.bottomPad
    }

    var body: some View {
        // 之前用 GeometryReader 读 frame(in: .global) 当 hoverBox：
        // 展开时这块 frame 每一帧都在插值变大，环境值一变，整棵内容树就得每帧重布局，
        // 20 多张卡片一起重排就是那种"明显卡掉"的顿挫。
        // 内容尺寸本来就是固定的目标几何，hoverBox 也应固定在目标位置上。
        content(model.hitRect)
            // 点按钮后 macOS 会画一圈蓝色焦点环，看着像"小蓝圈"，整个面板直接关掉焦点效果
            .focusEffectDisabled()
    }

    /// AI 面板最底部的红色拖拽条：向下拖把面板拉高，向上拖收回。
    private var chatResizeHandle: some View {
        ZStack {
            Capsule()
                // 纯白高亮：它是整块面板里唯一的纯白元素
                .fill(Color.white)
                .frame(width: 40 * s, height: 3.6 * s)
                .shadow(color: Color.white.opacity(0.9), radius: 6 * s)
                .shadow(color: Color.white.opacity(0.4), radius: 13 * s)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 12 * s)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { NSCursor.resizeUpDown.set() } else { NSCursor.arrow.set() }
        }
        // SwiftUI 手势只负责「按下」这一下；真正的跟手交给窗口级
        // mouseDragged 监听，用屏幕坐标算增量。这样面板边变高边拖动时，
        // 手势不会被不断重建，读数也就不会来回抖。
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    model.beginChatResize()
                }
                .onEnded { _ in
                    model.endChatResize()
                }
        )
        .help(L("拖动扩展 AI 面板"))
    }

    private func content(_ box: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            // 这里的每一个数都来自 PanelMetrics：面板高度是「内容 + 外壳」算出来的，
            // 外壳要是再手写一遍，两边就会各走各的，主页被切那次就是这么来的
            VStack(spacing: PanelMetrics.gap * s) {
                // 代码控制台自己有一套项目 / 模型 / 关闭，别再顶一层全局导航
                if !model.codingMode {
                    header
                    Rectangle()
                        .fill(Color.white.opacity(0.08))
                        .frame(height: PanelMetrics.divider * s)
                        .padding(.horizontal, -18 * s)
                }
                panel
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // 切页时外壳高度在动，顶栏不能被上一页的布局帧插值带下去：
            // geometryGroup 把这块单独成组，位置只认最终值，动画只发生在岛的外缘。
            .geometryGroup()
            .padding(.horizontal, 18 * s)
            .padding(.top, contentTopPad * s + model.notchClearance)
            .padding(.bottom, contentBottomPad * s)

            if !model.codingMode && model.panel == .chat {
                chatResizeHandle
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, PanelMetrics.chatResizeHandleBottomPad * s)
            }

            if model.headerMenu != .none {
                // 点菜单以外的区域直接收起菜单
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(IslandModel.menuSpring) { model.headerMenu = .none }
                    }
                    .zIndex(1)

                menuOverlay
                    .padding(.top, 12 * s + model.notchClearance + 26 * s)
                    .padding(.leading, model.headerMenu == .tabs
                             ? 18 * s + CGFloat(model.primaryPanels.count) * 32 * s : 0)
                    .padding(.trailing, model.headerMenu == .actions ? 18 * s : 0)
                    .frame(maxWidth: .infinity,
                           alignment: model.headerMenu == .actions ? .trailing : .leading)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.94,
                                          anchor: model.headerMenu == .actions ? .topTrailing : .topLeading)
                            .combined(with: .opacity)
                            .combined(with: .offset(y: -4 * s)),
                        removal: .opacity
                    ))
                    .zIndex(3)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.hoverBox, box)
    }

    private var header: some View {
        HStack(spacing: 4 * s) {
            // 只有少数几个常驻主标签，其余收进右侧「更多」
            ForEach(model.primaryPanels) { p in tabButton(p) }

            Spacer(minLength: 4 * s)

            if model.showHeaderDate {
                Text(model.dateText())
                    .font(.system(size: Tokens.FS.micro * s, weight: .medium))
                    .foregroundColor(.white.opacity(Tokens.A.tertiary))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.trailing, 2 * s)
            }

            iconButton(symbol: "camera", help: L("摄像头镜子")) {
                model.headerMenu = .none
                model.openCameraMirror()
            }
            iconButton(symbol: "gearshape", help: L("设置")) {
                model.headerMenu = .none
                model.openSettings()
            }
            iconButton(symbol: "xmark", help: L("收起")) {
                model.headerMenu = .none
                model.collapse()
            }
        }
        .frame(height: PanelMetrics.header * s)
    }

    private func toggleMenu(_ kind: HeaderMenuKind) {
        model.pinned = true                    // 看菜单时别被鼠标移出收起来
        withAnimation(IslandModel.menuSpring) {
            model.headerMenu = (model.headerMenu == kind) ? .none : kind
        }
    }

    // MARK: 顶部浮层菜单

    private var menuOverlay: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch model.headerMenu {
            case .tabs:
                ForEach(model.overflowPanels) { p in
                    menuRow(symbol: p.symbol, title: p.title, selected: model.panel == p) {
                        model.select(p)
                    }
                }
            case .actions:
                menuRow(symbol: "camera", title: L("摄像头镜子")) {
                    model.headerMenu = .none
                    model.openCameraMirror()
                }
                menuRow(symbol: "gearshape", title: L("设置")) {
                    model.headerMenu = .none
                    model.openSettings()
                }
                menuRow(symbol: "power", title: L("退出灵动岛"), danger: true) {
                    model.quit()
                }
            case .none:
                EmptyView()
            }
        }
        .padding(4 * s)
        .frame(width: 178 * s, alignment: .leading)
        .islandCard(scale: s)
    }

    private func menuRow(symbol: String, title: String, selected: Bool = false,
                         danger: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8 * s) {
                Image(systemName: symbol)
                    .font(.system(size: 10 * s, weight: .semibold))
                    .frame(width: 14 * s)
                Text(title)
                    .font(.system(size: 10.5 * s, weight: .medium))
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8.5 * s, weight: .bold))
                }
            }
            .foregroundColor(danger ? Color(red: 1, green: 0.45, blue: 0.42)
                                    : .white.opacity(selected ? 0.95 : 0.68))
            .padding(.horizontal, 8 * s)
            .frame(height: 27 * s)
            .background(
                RoundedRectangle(cornerRadius: 9 * s, style: .continuous)
                    .fill(Color.white.opacity(selected ? 0.10 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func iconButton(symbol: String, active: Bool = false, help: String,
                            action: @escaping () -> Void) -> some View {
        let key = "hdr-icon-" + symbol
        let hot = hover.key == key
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: (hot ? 11.5 : 10) * s, weight: .semibold))
                .foregroundColor(.white.opacity(hot ? 0.95 : (active ? 0.88 : 0.52)))
                .frame(width: 26 * s, height: 24 * s)
                .background(
                    Capsule().fill(Color.white.opacity(hot ? 0.18 : (active ? 0.12 : 0)))
                )
                .shadow(color: hot ? Color.white.opacity(0.30) : .clear, radius: hot ? 9 * s : 0)
                .scaleEffect(hot ? 1.10 : 1)
                .offset(y: hot ? -1.5 * s : 0)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .hoverBoost(key, scale: 1, lift: 0, glow: 0)
        .animation(.easeOut(duration: 0.15), value: hot)
        .help(help)
        .accessibilityLabel(help)
    }

    private func tabButton(_ p: IslandPanel) -> some View {
        let key = "hdr-tab-" + p.rawValue
        let hot = hover.key == key
        let on = model.panel == p
        return Button {
            model.select(p)
        } label: {
            Image(systemName: p.symbol)
                .font(.system(size: (hot ? 12 : 10.5) * s, weight: .semibold))
                .foregroundColor(hot ? .white : Color.white.opacity(on ? 0.95 : 0.34))
                .frame(width: 27 * s, height: 24 * s)
                .background(
                    Capsule().fill(Color.white.opacity(hot ? 0.20 : 0))
                )
                .overlay(alignment: .bottom) {
                    if on && !hot {
                        Circle()
                            .fill(model.effectiveAccent.opacity(0.85))
                            .frame(width: 3 * s, height: 3 * s)
                            .offset(y: 2 * s)
                    }
                }
                .shadow(color: hot ? Color.white.opacity(0.24) : .clear, radius: hot ? 8 * s : 0)
                .scaleEffect(hot ? 1.08 : 1)
                .offset(y: hot ? -1.5 * s : 0)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .hoverBoost(key, scale: 1, lift: 0, glow: 0)
        .animation(.easeOut(duration: 0.15), value: hot)
        .help(p.title)
        .accessibilityLabel(p.title)
        .accessibilityAddTraits(model.panel == p ? [.isSelected] : [])
    }

    @ViewBuilder
    private var panel: some View {
        // 代码控制台是独立整块面板，不再要求 panel 必须停在 .chat。
        if model.codingMode {
            CodingConsoleView(model: model)
        } else {
            switch model.panel {
            case .home: HomePanel(model: model)
            case .launcher: LauncherPanel(model: model)
            case .files: FilesPanel(model: model)
            case .music: MusicPanel(model: model)
            case .timer: TimerPanel(model: model)
            case .clipboard: ClipboardPanel(model: model)
            case .chat: LlamaPanel(model: model, dictation: model.dictation)
            case .todo: TodoPanel(model: model)
            case .notes: NotesPanel(model: model)
            }
        }
    }
}

// MARK: - 音乐面板（三列：播放卡 / 歌词 / 播放列表）

struct MusicPanel: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    private var np: NowPlaying? { model.nowPlaying }

    var body: some View {
        HStack(alignment: .top, spacing: 11 * s) {
            playerColumn
                .frame(width: 148 * s, alignment: .topLeading)
            centerColumn
                .frame(maxWidth: .infinity, alignment: .topLeading)
            playlistColumn
                .frame(width: 176 * s, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { model.pollNowPlaying() }
    }

    // MARK: 第一列 · 歌名 / 封面 / 作者

    @ViewBuilder
    private var playerColumn: some View {
        if let np {
            VStack(alignment: .leading, spacing: 7 * s) {
                ArtworkView(image: np.artwork,
                            size: 108 * s,
                            radius: 16 * s,
                            accent: model.effectiveAccent,
                            showShadow: true)
                    .frame(maxWidth: .infinity, alignment: .center)
                Text(np.title.isEmpty ? L("未知曲目") : np.title)
                    .font(.system(size: 12.5 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.95))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(np.artist.isEmpty ? L("未知艺术家") : np.artist)
                    .font(.system(size: 10 * s))
                    .foregroundColor(.white.opacity(0.45))
                    .lineLimit(1)
                Text(np.platformName)
                    .font(.system(size: 8.5 * s, weight: .medium))
                    .foregroundColor(model.effectiveAccent.opacity(0.75))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        } else {
            VStack(alignment: .leading, spacing: 8 * s) {
                Text(L("没有正在播放的内容"))
                    .font(.system(size: 12 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
                ArtworkView(image: nil, size: 108 * s, radius: 16 * s, accent: model.effectiveAccent)
                    .frame(maxWidth: .infinity, alignment: .center)
                Text(L("Apple Music 或 QuickTime 播放后自动接管"))
                    .font(.system(size: 8.5 * s))
                    .foregroundColor(.white.opacity(0.35))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 5 * s) {
                    ForEach(Array(Self.appCandidates.enumerated()), id: \.offset) { _, app in
                        Button {
                            NSWorkspace.shared.openApplication(
                                at: app.url,
                                configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
                        } label: {
                            Text(app.name)
                                .font(.system(size: 8.5 * s, weight: .medium))
                                .foregroundColor(.white.opacity(0.7))
                                .padding(.horizontal, 8 * s)
                                .padding(.vertical, 4 * s)
                                .background(Capsule().fill(Color.white.opacity(0.08)))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    /// 音量：拖动即改系统输出音量
    private var volumeRow: some View {
        HStack(spacing: 6 * s) {
            Image(systemName: model.volume <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 9 * s))
                .foregroundColor(.white.opacity(0.4))
                .frame(width: 12 * s)
            Slider(value: Binding(get: { model.volume },
                                  set: { (v: Double) in model.setVolume(v) }), in: 0...1)
                .controlSize(.mini)
                .tint(model.effectiveAccent)
            Text("\(Int(model.volume * 100))")
                .font(.system(size: 8.5 * s, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundColor(.white.opacity(0.35))
                .frame(width: 20 * s, alignment: .trailing)
        }
    }

    // MARK: 第二列 · 歌词 / 播放条 / 控制 / 音量

    @ViewBuilder
    private var centerColumn: some View {
        VStack(alignment: .leading, spacing: 6 * s) {
            if let np {
                lyricsBox(np: np)
                ThinProgress(fraction: np.duration > 0 ? min(max(np.liveElapsed / np.duration, 0), 1) : 0,
                             height: 2.5 * s,
                             tint: model.effectiveAccent)
                HStack {
                    Text(Self.time(np.liveElapsed))
                    Spacer()
                    Text("-" + Self.time(max(0, np.duration - np.liveElapsed)))
                }
                .font(.system(size: 8.5 * s, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundColor(.white.opacity(0.3))

                HStack(spacing: 14 * s) {
                    Spacer(minLength: 0)
                    IslandIconButton(symbol: "backward.fill", size: 24 * s, scale: s) { model.previousTrack() }
                        .help(L("上一首"))
                    IslandIconButton(symbol: np.isPlaying ? "pause.fill" : "play.fill",
                                     size: 34 * s,
                                     scale: s,
                                     tint: model.effectiveAccent,
                                     filled: true) { model.togglePlayPause() }
                        .help(np.isPlaying ? L("暂停") : L("播放"))
                    IslandIconButton(symbol: "forward.fill", size: 24 * s, scale: s) { model.nextTrack() }
                        .help(L("下一首"))
                    Spacer(minLength: 0)
                }
                .padding(.top, 1 * s)

                volumeRow
                Spacer(minLength: 0)
            } else {
                Text(L("放首歌，这里会跟着走"))
                    .font(.system(size: 10 * s))
                    .foregroundColor(.white.opacity(0.28))
                    .padding(.top, 6 * s)
                Spacer(minLength: 0)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func lyricsBox(np: NowPlaying) -> some View {
        if model.lyricLines.isEmpty {
            Text(L("这首没有歌词"))
                .font(.system(size: 10 * s))
                .foregroundColor(.white.opacity(0.28))
                .padding(.top, 4 * s)
                .frame(maxWidth: .infinity, minHeight: 96 * s, alignment: .topLeading)
        } else {
            let idx = activeLyricIndex
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 6 * s) {
                        ForEach(Array(model.lyricLines.enumerated()), id: \.offset) { i, line in
                            Text(line.text)
                                .font(.system(size: (i == idx ? 11.5 : 10) * s,
                                              weight: i == idx ? .semibold : .regular))
                                .foregroundColor(.white.opacity(i == idx ? 0.96 : 0.4))
                                .fixedSize(horizontal: false, vertical: true)
                                .id(i)
                        }
                    }
                    .padding(.vertical, 2 * s)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 100 * s)
                .clipped()
                .onAppear { if let idx { proxy.scrollTo(idx, anchor: .center) } }
                .onChange(of: idx) { _, new in
                    guard let new else { return }
                    withAnimation(.easeOut(duration: 0.22)) {
                        proxy.scrollTo(new, anchor: .center)
                    }
                }
            }
        }
    }

    /// 有时间轴就按当前播放进度找当前行；纯文本歌词不高亮
    private var activeLyricIndex: Int? {
        guard let np, !model.lyricLines.isEmpty else { return nil }
        let t = np.liveElapsed
        guard model.lyricLines.contains(where: { $0.time >= 0 }) else { return nil }
        var lo = 0, hi = model.lyricLines.count - 1
        var ans: Int?
        while lo <= hi {
            let mid = (lo + hi) / 2
            if model.lyricLines[mid].time <= t {
                ans = mid; lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return ans
    }

    // MARK: 第三列 · 播放列表

    @ViewBuilder
    private var playlistColumn: some View {
        VStack(alignment: .leading, spacing: 5 * s) {
            sectionHeader(L("播放列表"), trailing: model.recentTracks.isEmpty ? nil : "\(model.recentTracks.count)")
            if model.recentTracks.isEmpty {
                Text(L("听过的歌会记在这里"))
                    .font(.system(size: 9.5 * s))
                    .foregroundColor(.white.opacity(0.26))
                    .padding(.top, 6 * s)
                Spacer(minLength: 0)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 2 * s) {
                        ForEach(model.recentTracks) { t in
                            let isCurrent = np?.title == t.title && np?.artist == t.artist
                            HStack(spacing: 6 * s) {
                                ArtworkView(image: t.artwork,
                                            size: 18 * s,
                                            radius: 4.5 * s,
                                            accent: model.effectiveAccent)
                                VStack(alignment: .leading, spacing: 0.5 * s) {
                                    Text(t.title)
                                        .font(.system(size: 9.5 * s, weight: isCurrent ? .semibold : .regular))
                                        .foregroundColor(.white.opacity(isCurrent ? 0.95 : 0.66))
                                        .lineLimit(1)
                                    Text(t.artist.isEmpty ? t.platform : t.artist)
                                        .font(.system(size: 8 * s))
                                        .foregroundColor(.white.opacity(isCurrent ? 0.42 : 0.3))
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                if isCurrent {
                                    Image(systemName: "waveform")
                                        .font(.system(size: 8 * s))
                                        .foregroundColor(model.effectiveAccent)
                                }
                            }
                            .padding(.vertical, 3 * s)
                            .padding(.horizontal, 5 * s)
                            .background(
                                RoundedRectangle(cornerRadius: 6 * s, style: .continuous)
                                    .fill(Color.white.opacity(isCurrent ? 0.06 : 0))
                            )
                        }
                    }
                    .padding(.vertical, 1 * s)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func sectionHeader(_ title: String, trailing: String? = nil) -> some View {
        HStack(spacing: 4 * s) {
            Text(title)
                .font(.system(size: 9 * s, weight: .medium))
                .foregroundColor(.white.opacity(0.45))
            Spacer(minLength: 0)
            if let trailing {
                Text(trailing)
                    .font(.system(size: 8 * s))
                    .foregroundColor(.white.opacity(0.24))
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(height: 0.5 * s)
                .offset(y: 3 * s)
        }
        .padding(.bottom, 3 * s)
    }

    private static func time(_ v: Double) -> String {
        guard v.isFinite, v > 0 else { return "0:00" }
        let total = Int(v.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// 没在播放时给几个常用平台的入口：用 bundle id 查，App 装在外置盘也能找到
    private static var appCandidates: [(name: String, url: URL)] {
        let ids: [(String, String)] = [
            ("Apple Music", "com.apple.Music"),
            ("QuickTime", "com.apple.QuickTimePlayerX")
        ]
        return ids.compactMap { name, id in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
            return (name, url)
        }
    }
}

// MARK: - 计时器面板

struct TimerPanel: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    private let presets: [Double] = [1, 5, 10, 25]

    private var endTimeText: String {
        if model.timer.running {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm"
            let end = Date().addingTimeInterval(model.timer.remaining)
            return "结束于 \(formatter.string(from: end))"
        }
        if model.timer.remaining > 0 {
            return "已暂停 · 剩余 \(timeString(model.timer.remaining))"
        }
        return "选一个时长开始"
    }

    var body: some View {
        HStack(spacing: 16 * s) {
            Spacer(minLength: 0)

            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.08), lineWidth: 6 * s)
                Circle()
                    .trim(from: 0, to: max(0.003, model.timer.progress))
                    .stroke(model.effectiveAccent, style: StrokeStyle(lineWidth: 6 * s, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: model.effectiveAccent.opacity(0.5), radius: 8 * s)

                VStack(spacing: 1 * s) {
                    Text(timeString(model.timer.remaining))
                        .font(.system(size: 21 * s, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundColor(.white)
                    Text(model.timer.running ? L("计时中") : L("已暂停"))
                        .font(.system(size: 8.5 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.34))
                }
            }
            .frame(width: 88 * s, height: 88 * s)

            VStack(alignment: .leading, spacing: 8 * s) {
                Text(L("快捷计时"))
                    .font(.system(size: 9.5 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.3))

                HStack(spacing: 5 * s) {
                    ForEach(presets, id: \.self) { minutes in
                        PillTag(text: "\(Int(minutes)) 分",
                                scale: s,
                                active: abs(model.timer.total - minutes * 60) < 1 && model.timer.remaining > 0,
                                tint: model.effectiveAccent) {
                            model.startTimer(minutes: minutes)
                        }
                    }
                }

                HStack(spacing: 8 * s) {
                    Button {
                        model.toggleTimer()
                    } label: {
                        HStack(spacing: 5 * s) {
                            Image(systemName: model.timer.running ? "pause.fill" : "play.fill")
                                .font(.system(size: 9.5 * s, weight: .semibold))
                            Text(model.timer.running ? L("暂停") : L("开始"))
                                .font(.system(size: 10.5 * s, weight: .semibold))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 12 * s)
                        .padding(.vertical, 6 * s)
                        .background(Capsule().fill(model.effectiveAccent.opacity(0.3)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)

                    Button {
                        model.resetTimer()
                    } label: {
                        Text(L("重置"))
                            .font(.system(size: 10.5 * s, weight: .medium))
                            .foregroundColor(.white.opacity(0.6))
                            .padding(.horizontal, 10 * s)
                            .padding(.vertical, 6 * s)
                            .background(Capsule().fill(Color.white.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                }

                Text(endTimeText)
                    .font(.system(size: 9 * s, weight: .medium))
                    .foregroundColor(.white.opacity(0.28))

                Spacer(minLength: 0)
            }
            .frame(maxWidth: 230 * s, alignment: .leading)

            Spacer(minLength: 0)

            timerInfoCard
                .frame(width: 188 * s)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 宽出来之后右侧不再空着：把「这次计时会怎么提醒我」讲清楚。
    private var timerInfoCard: some View {
        VStack(alignment: .leading, spacing: 6 * s) {
            Text(L("专注状态"))
                .font(.system(size: 8.5 * s, weight: .semibold))
                .foregroundColor(.white.opacity(0.34))

            HStack(spacing: 5 * s) {
                Circle()
                    .fill(model.timer.running ? model.effectiveAccent : Color.white.opacity(0.22))
                    .frame(width: 6 * s, height: 6 * s)
                Text(model.timer.running ? L("计时进行中") : (model.timer.remaining > 0 ? L("已暂停") : L("等待开始")))
                    .font(.system(size: 10 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.78))
            }

            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(height: 0.5 * s)

            timerInfoLine(L("结束提醒"), model.timerSoundEnabled ? "\(model.timerSoundName)" : L("已关闭"))
            timerInfoLine(L("结束浮窗"), model.showTimerHUD ? L("开启") : L("关闭"))
            timerInfoLine(L("当前时长"), model.timer.total > 0 ? timeString(model.timer.total) : L("未选择"))

            Text(L("收起岛不会中断计时"))
                .font(.system(size: 8 * s))
                .foregroundColor(.white.opacity(0.24))
                .lineLimit(1)
        }
        .padding(.horizontal, 9 * s)
        .padding(.vertical, 8 * s)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                .fill(Color.white.opacity(0.024))
        )
    }

    private func timerInfoLine(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4 * s) {
            Text(label)
                .font(.system(size: 8.5 * s))
                .foregroundColor(.white.opacity(0.3))
            Spacer(minLength: 0)
            Text(value)
                .font(.system(size: 8.5 * s, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.58))
                .lineLimit(1)
        }
    }
}

// MARK: - 剪贴板面板

struct ClipboardPanel: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    var body: some View {
        VStack(alignment: .leading, spacing: 4 * s) {
            if model.clipboardItems.isEmpty {
                HStack(spacing: 7 * s) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 12 * s))
                        .foregroundColor(.white.opacity(0.25))
                    Text(L("复制任意文本，这里会保留最近 6 条记录"))
                        .font(.system(size: 10.5 * s))
                        .foregroundColor(.white.opacity(0.3))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ForEach(Array(model.clipboardItems.prefix(4).enumerated()), id: \.offset) { _, item in
                    Button {
                        model.copyToPasteboard(item)
                    } label: {
                        HStack(spacing: 8 * s) {
                            Image(systemName: "text.quote")
                                .font(.system(size: 9 * s))
                                .foregroundColor(model.effectiveAccent.opacity(0.8))
                                .frame(width: 12 * s)
                            Text(item)
                                .font(.system(size: 10 * s))
                                .foregroundColor(.white.opacity(0.62))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 4 * s)
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 9 * s))
                                .foregroundColor(.white.opacity(0.22))
                        }
                        .padding(.vertical, 5 * s)
                        .padding(.horizontal, 8 * s)
                        .background(
                            RoundedRectangle(cornerRadius: 7 * s, style: .continuous)
                                .fill(Color.white.opacity(0.045))
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Text(L("点击任一条目即可重新复制 · 自动保留最近 6 条"))
                    .font(.system(size: 8.5 * s, weight: .medium))
                    .foregroundColor(.white.opacity(0.22))
                    .padding(.top, 3 * s)

                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}


// MARK: - 本地 AI（Ollama / llama 后端）

/// AI 右侧栏的操作行：图标 + 文字，比顶栏那排纯图标更好点。
private struct AIRailAction: View {
    let symbol: String
    let title: String
    let scale: CGFloat
    var tint: Color = .white
    var badge = false
    var active = false
    var trailingSymbol: String? = nil
    let action: () -> Void

    @ObservedObject private var hover = HoverState.shared

    var body: some View {
        let key = "ai-rail-" + symbol
        let hot = hover.key == key
        return Button(action: action) {
            HStack(spacing: 6 * scale) {
                Image(systemName: symbol)
                    .font(.system(size: 9 * scale, weight: .semibold))
                    .frame(width: 14 * scale)
                Text(title)
                    .font(.system(size: 9.5 * scale, weight: active ? .semibold : .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let trailingSymbol {
                    Image(systemName: trailingSymbol)
                        .font(.system(size: 6.5 * scale, weight: .semibold))
                        .foregroundColor(.white.opacity(0.38))
                }
            }
            .foregroundColor(tint.opacity(active ? 0.96 : (hot ? 0.9 : 0.64)))
            .padding(.horizontal, 7 * scale)
            .frame(height: 23 * scale)
            .background(
                RoundedRectangle(cornerRadius: 7 * scale, style: .continuous)
                    .fill(Color.white.opacity(active ? 0.11 : (hot ? 0.07 : 0)))
            )
            .overlay(alignment: .topTrailing) {
                if badge {
                    Circle()
                        .fill(Color(red: 1.0, green: 0.27, blue: 0.27))
                        .frame(width: 5 * scale, height: 5 * scale)
                        .offset(x: -4 * scale, y: 4 * scale)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverBoost(key, scale: 1, lift: 0, glow: 0)
        .animation(.easeOut(duration: 0.14), value: hot)
    }
}

/// AI 侧栏自己的两个小状态（@State 在这个工程里拿不到宏，沿用 ObservableObject）
final class AirSidebarState: ObservableObject {
    @Published var sortDesc = true
    @Published var automationOpen = false
    @Published var controlOpen = false
    @Published var moreOpen = false

    /// 列表右侧的相对时间：1 分钟 / 20 天 / 1 个月 这种
    func timeLabel(_ date: Date) -> String {
        let secs = max(0, Date().timeIntervalSince(date))
        if secs < 60 { return L("刚刚") }
        let mins = Int(secs / 60)
        if mins < 60 { return "\(mins)" + L("分钟") }
        let hours = mins / 60
        if hours < 24 { return "\(hours)" + L("小时") }
        let days = hours / 24
        if days < 30 { return "\(days)" + L("天") }
        let months = days / 30
        if months < 12 { return "\(months)" + L("个月") }
        return "\(months / 12)" + L("年")
    }
}

struct LlamaPanel: View {
    @ObservedObject var model: IslandModel
    /// 听写服务单独观察一下：它的录音/电平变化不经过 IslandModel
    @ObservedObject var dictation: DictationService
    @ObservedObject private var hover = HoverState.shared
    @ObservedObject private var speech = SpeechService.shared
    @ObservedObject private var ane = ANEModelStore.shared
    @ObservedObject private var mcpHub = MCPHub.shared
    @ObservedObject private var tasks: TaskEngine
    @StateObject private var railState = AirSidebarState()

    init(model: IslandModel, dictation: DictationService) {
        self.model = model
        self.dictation = dictation
        _tasks = ObservedObject(wrappedValue: model.taskEngine)
    }

    /// 流式 token 很高频，滚动跟随最多 10Hz，避免每个字都启动一次滚动动画。
    private static var lastStreamFollow: TimeInterval = 0

    private var s: CGFloat { model.screenScale }

    private var draftBinding: Binding<String> {
        Binding(get: { model.chatDraft }, set: { model.chatDraft = $0 })
    }
    private var endpointBinding: Binding<String> {
        Binding(get: { model.llamaEndpoint }, set: { model.llamaEndpoint = $0 })
    }

    /// 状态灯旁的实时文字：在线给毫秒，离线写「离线」，还没探过写「检测中」
    private var healthLabel: String {
        if model.spaceDictating || dictation.recording { return "听写中" }
        // 图片模式直接报图片服务，别混进文字模型那套「生成中」
        if model.imageMode { return L("图像") }
        if model.usingCloudChat { return model.chatBusy ? L("生成中") : L("云端") }
        if model.chatBusy { return "生成中" }
        if !model.llamaHealthChecked { return "检测中" }
        return model.llamaConnected ? "\(model.llamaLatencyMs)ms" : "离线"
    }

    private var dictationTint: Color { Color(red: 1.0, green: 0.40, blue: 0.40) }

    private var statusColor: Color {
        if model.spaceDictating || dictation.recording { return dictationTint }
        if model.imageMode { return model.effectiveAccent }
        if model.chatBusy { return model.effectiveAccent }
        if model.usingCloudChat { return model.effectiveAccent.opacity(0.85) }
        return model.llamaConnected ? Color(red: 0.30, green: 0.85, blue: 0.55) : Color(red: 1.0, green: 0.62, blue: 0.25)
    }

    var body: some View {
        ZStack {
            HStack(alignment: .top, spacing: 10 * s) {
                chatSidebar
                    .frame(width: 210 * s)

                VStack(spacing: 7 * s) {
                    topRow

                    if model.editingEndpoint { endpointRow }

                    if let note = model.visionNotice { noticeRow(note) }

                    if model.imageMode {
                        imageConversation
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else if model.videoMode {
                        videoConversation
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else {
                        conversation
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }

                    if model.showAttachMenu && !model.imageMode && !model.videoMode { attachMenuRow }

                    if !model.pendingImages.isEmpty && !model.imageMode && !model.videoMode { pendingImagesRow }

                    if !model.imageMode && !model.videoMode {
                        if !model.followUps.isEmpty && !model.chatBusy {
                            followUpRow
                        } else if model.followUpsLoading && !model.chatBusy {
                            followUpsLoadingRow
                        }
                    }

                    if model.imageMode && model.imageRefPath != nil { imageRefRow }

                    if let question = model.pendingAgentQuestion,
                       !model.imageMode && !model.videoMode {
                        agentQuestionBar(question)
                    }

                    if !model.pendingApproval.isEmpty && !model.imageMode && !model.videoMode { approvalBar }

                    inputRow
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    if let hub = model.workHubMode {
                        workHubView(hub)
                            .transition(.opacity)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if model.showModelPicker {
                // 用 GeometryReader 拿面板实际尺寸：下拉必须整个待在岛内，
                // 否则滚到最下面几项时鼠标已经在岛外，会直接触发收起
                GeometryReader { g in
                    modelPickerPopover(size: g.size)
                }
            }

            if model.showReasoningPanel {
                reasoningOverlay
            }

            if model.showTaskShelf {
                TaskShelf(engine: model.taskEngine, s: s, accent: .white) {
                    withAnimation(IslandModel.quick) { model.showTaskShelf = false }
                }
                .transition(.opacity)
                .zIndex(4)
            }

            if model.codingSetup {
                CodingSetupView(model: model)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .top)),
                        removal: .opacity
                    ))
                    .zIndex(8)
            }
        }
        .coordinateSpace(name: "chatPanel")
        .coordinateSpace(name: "islandPanel")
        .onPreferenceChange(ModelAnchorKey.self) { rect in
            MainActor.assumeIsolated {
                if model.pickerAnchor != rect { model.pickerAnchor = rect }
            }
        }
        .overlayPreferenceValue(ChipAnchorKey.self) { anchors in
            GeometryReader { g in
                if let menu = model.imageMenu {
                    imageMenuPopover(menu, anchor: anchors[menu], size: g.size)
                }
            }
            .allowsHitTesting(model.imageMenu != nil)
        }
        .onAppear {
            installSpaceMonitor()
            Task { await model.probeLlamaHealth() }
        }
        .onDisappear {
            removeSpaceMonitor()
            model.cancelSpaceDictation()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            model.cancelSpaceDictation()
        }
    }

    // MARK: 工作扩展页

    @ViewBuilder
    private func workHubView(_ mode: WorkHubMode) -> some View {
        VStack(alignment: .leading, spacing: 8 * s) {
            HStack(alignment: .top, spacing: 8 * s) {
                VStack(alignment: .leading, spacing: 2 * s) {
                    Text(hubTitle(mode))
                        .font(.system(size: 12 * s, weight: .semibold))
                        .foregroundColor(.white.opacity(0.92))
                    Text(hubSubtitle(mode))
                        .font(.system(size: 7.5 * s))
                        .foregroundColor(.white.opacity(0.34))
                }
                Spacer(minLength: 0)
                Button {
                    withAnimation(IslandModel.quick) { model.workHubMode = nil }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8 * s, weight: .bold))
                        .foregroundColor(.white.opacity(0.42))
                        .frame(width: 22 * s, height: 22 * s)
                        .background(Circle().fill(Color.white.opacity(0.055)))
                }
                .buttonStyle(.plain)
                .help(L("关闭"))
            }

            switch mode {
            case .skills: skillStore
            case .scheduled: scheduleStore
            case .external: externalSessionsView
            case .agent: AgentCenterView(scale: s, accent: .white)
            case .health: EnvironmentHealthView(model: model, scale: s, accent: model.effectiveAccent)
            case .samples: GuidedSamplesView(model: model, scale: s, accent: model.effectiveAccent)
            case .recipes: RecipeCenterView(model: model, scale: s, accent: .white)
            case .visionPilot: VisionPilotView(model: model, scale: s)
            }
        }
        .padding(10 * s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                .fill(Color(red: 0.045, green: 0.045, blue: 0.052).opacity(0.985))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                .stroke(Color.white.opacity(0.07), lineWidth: 0.6 * s)
        )
    }

    private func hubTitle(_ mode: WorkHubMode) -> String {
        switch mode {
        case .skills: return L("插件 · 技能 · 伙伴")
        case .scheduled: return L("定时任务")
        case .external: return L("外部会话")
        case .agent: return L("Agent 操作中心")
        case .health: return L("权限与运行体检")
        case .samples: return L("三分钟体验")
        case .recipes: return L("自动化配方")
        case .visionPilot: return L("本地视觉操控")
        }
    }

    private func hubSubtitle(_ mode: WorkHubMode) -> String {
        switch mode {
        case .skills: return L("管理内置能力、本地扩展和 MCP 配置")
        case .scheduled: return L("查看任务、运行记录和待确认操作")
        case .external: return L("打开本机终端或编辑器里的项目")
        case .agent: return L("授权、备份和操作记录")
        case .health: return L("权限、本地模型和磁盘状态")
        case .samples: return L("框选、工作台和 Agent 的安全示例")
        case .recipes: return L("执行前预览，文件移动保留备份和撤销记录")
        case .visionPilot: return L("MiniCPM-V 看屏，鼠标键盘操作仍需批准")
        }
    }

    /// 外部 CLI 会话：只看哪个项目、什么时候动过，点一下就跳回终端 / 编辑器
    private var externalSessionsView: some View {
        VStack(alignment: .leading, spacing: 6 * s) {
            HStack {
                Text(L("最近会话"))
                    .font(.system(size: 7.5 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.30))
                Spacer()
                Button {
                    model.refreshExternalSessions()
                } label: {
                    HStack(spacing: 3 * s) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 7 * s, weight: .bold))
                        Text(L("重扫"))
                            .font(.system(size: 7 * s, weight: .semibold))
                    }
                    .foregroundColor(.white.opacity(0.72))
                    .padding(.horizontal, 6 * s)
                    .frame(height: 19 * s)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
            }

            if model.externalSessionsLoading && model.externalSessions.isEmpty {
                HStack(spacing: 6 * s) {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.55)
                        .frame(width: 10 * s, height: 10 * s)
                    Text(L("正在扫本机会话…"))
                        .font(.system(size: 8 * s))
                        .foregroundColor(.white.opacity(0.28))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8 * s)
                .frame(height: 30 * s)
            } else if model.externalSessions.isEmpty {
                HStack(spacing: 6 * s) {
                    Image(systemName: "terminal")
                        .font(.system(size: 10 * s, weight: .light))
                        .foregroundColor(.white.opacity(0.20))
                    Text(L("没找到本机 AI 编码代理的会话"))
                        .font(.system(size: 8 * s))
                        .foregroundColor(.white.opacity(0.28))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8 * s)
                .frame(height: 30 * s)
                .background(RoundedRectangle(cornerRadius: 7 * s, style: .continuous)
                    .fill(Color.white.opacity(0.022)))
            } else {
                ScrollView {
                    VStack(spacing: 4 * s) {
                        ForEach(model.externalSessions) { session in
                            externalSessionRow(session)
                        }
                    }
                    .padding(.trailing, 2 * s)
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func externalSessionRow(_ session: ExternalSession) -> some View {
        HStack(spacing: 6 * s) {
            Circle()
                .fill(session.running ? Color(red: 0.35, green: 0.85, blue: 0.55) : Color.white.opacity(0.16))
                .frame(width: 5 * s, height: 5 * s)
            VStack(alignment: .leading, spacing: 1 * s) {
                HStack(spacing: 4 * s) {
                    Text(session.tool)
                        .font(.system(size: 8.5 * s, weight: .semibold))
                        .foregroundColor(.white.opacity(0.84))
                        .lineLimit(1)
                    Text(session.relTime)
                        .font(.system(size: 7 * s))
                        .foregroundColor(.white.opacity(0.26))
                }
                Text(session.projectName)
                    .font(.system(size: 7.5 * s, design: .monospaced))
                    .foregroundColor(.white.opacity(0.38))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            Button {
                ExternalSessions.openTerminal(session.projectPath)
            } label: {
                Text(L("终端"))
                    .font(.system(size: 7.5 * s, weight: .medium))
                    .foregroundColor(.white.opacity(0.62))
                    .padding(.horizontal, 5 * s)
                    .frame(height: 18 * s)
                    .background(Capsule().fill(Color.white.opacity(0.07)))
            }
            .buttonStyle(.plain)
            Button {
                ExternalSessions.openEditor(session.projectPath)
            } label: {
                Text(L("打开"))
                    .font(.system(size: 7.5 * s, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 6 * s)
                    .frame(height: 18 * s)
                    .background(Capsule().fill(Color.white.opacity(0.18)))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 7 * s)
        .frame(height: 34 * s)
        .background(RoundedRectangle(cornerRadius: 7 * s, style: .continuous)
            .fill(Color.white.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 7 * s, style: .continuous)
            .stroke(Color.white.opacity(0.05), lineWidth: 0.5 * s))
    }

    private var skillStore: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9 * s) {
                hubSectionTitle("自动化")
                VStack(spacing: 5 * s) {
                    hubNavigationRow(symbol: "clock",
                                     title: "定时任务",
                                     detail: tasks.tasks.isEmpty ? "还没有任务" : "\(tasks.tasks.count) 个任务",
                                     key: "skills-scheduled") {
                        openHubItem("scheduled")
                    }
                    hubNavigationRow(symbol: "wand.and.stars",
                                     title: "快捷配方",
                                     detail: "整理、压缩、转换和剪贴板动作",
                                     key: "skills-recipes") {
                        withAnimation(IslandModel.quick) { model.workHubMode = .recipes }
                    }
                    hubNavigationRow(symbol: "checkmark.shield",
                                     title: "Agent 操作",
                                     detail: "授权、备份和审计记录",
                                     key: "skills-agent") {
                        withAnimation(IslandModel.quick) { model.workHubMode = .agent }
                    }
                }

                hubSectionTitle("扩展与配置")
                VStack(spacing: 5 * s) {
                    extensionConfigRow
                    mcpConfigRow
                }

                hubSectionTitle("其他能力")
                VStack(spacing: 5 * s) {
                    hubNavigationRow(symbol: "tray.full",
                                     title: "文件工作台",
                                     detail: "暂存、压缩、转换和拖出文件",
                                     key: "skills-files") {
                        openHubItem("files")
                    }
                    hubNavigationRow(symbol: "terminal",
                                     title: "外部会话",
                                     detail: "打开终端或编辑器里的项目",
                                     key: "skills-external") {
                        openHubItem("external")
                    }
                    hubNavigationRow(symbol: "chevron.left.forwardslash.chevron.right",
                                     title: "代码控制台",
                                     detail: "项目、终端和编码代理",
                                     key: "skills-coding") {
                        openHubItem("coding")
                    }
                }
            }
            .padding(.trailing, 2 * s)
            .padding(.bottom, 4 * s)
        }
        .frame(maxHeight: .infinity)
    }

    private func hubSectionTitle(_ text: String) -> some View {
        Text(L(text))
            .font(.system(size: 7.5 * s, weight: .semibold))
            .foregroundColor(.white.opacity(0.38))
            .padding(.leading, 2 * s)
    }

    private func hubNavigationRow(symbol: String,
                                  title: String,
                                  detail: String,
                                  key: String,
                                  action: @escaping () -> Void) -> some View {
        let hot = hover.key == key
        return Button(action: action) {
            HStack(spacing: 7 * s) {
                Image(systemName: symbol)
                    .font(.system(size: 9.5 * s, weight: .medium))
                    .foregroundColor(.white.opacity(hot ? 0.88 : 0.62))
                    .frame(width: 18 * s)
                VStack(alignment: .leading, spacing: 2 * s) {
                    Text(L(title))
                        .font(.system(size: 8.8 * s, weight: .semibold))
                        .foregroundColor(.white.opacity(0.88))
                    Text(L(detail))
                        .font(.system(size: 7.1 * s))
                        .foregroundColor(.white.opacity(0.40))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 6.5 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(hot ? 0.58 : 0.30))
            }
            .padding(.horizontal, 8 * s)
            .frame(height: 38 * s)
            .background(RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
                .fill(Color.white.opacity(hot ? 0.065 : 0.035)))
            .overlay(RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
                .stroke(Color.white.opacity(hot ? 0.11 : 0.055), lineWidth: 0.6 * s))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverBoost(key, scale: 1, lift: 0, glow: 0)
    }

    private var extensionConfigRow: some View {
        let enabledCount = model.extensions.filter {
            !model.disabledExtensions.contains($0.id) && $0.problem == nil
        }.count
        let status: String = {
            if !model.extensionsOn { return "总开关已关闭" }
            if model.extensions.isEmpty { return "未安装本地扩展" }
            let problemCount = model.extensions.filter { $0.problem != nil }.count
            return problemCount == 0 ? "\(enabledCount)/\(model.extensions.count) 个已启用"
                                     : "\(problemCount) 个扩展需要检查"
        }()
        return hubConfigRow(symbol: "puzzlepiece.extension",
                            title: "本地扩展",
                            detail: status,
                            primaryTitle: "扩展文件夹") {
            model.openExtensionsFolder()
        } secondaryAction: {
            hubSmallButton("设置") {
                model.openSettings(section: .general, anchor: "g.ext")
            }
        }
    }

    private var mcpConfigRow: some View {
        let status: String = {
            if !mcpHub.enabled { return "未启用；可先打开配置查看示例" }
            if mcpHub.loading { return "正在连接 MCP 服务" }
            if let error = mcpHub.lastError { return error }
            return mcpHub.tools.isEmpty ? "已启用，尚未配置服务" : "\(mcpHub.tools.count) 个工具可用"
        }()
        return hubConfigRow(symbol: "app.connected.to.app.below.fill",
                            title: "MCP 工具",
                            detail: status,
                            primaryTitle: "mcp.json") {
            mcpHub.openConfigFolder()
        } secondaryAction: {
            hubSmallButton("设置") {
                model.openSettings(section: .enhance, anchor: "ai.mcp")
            }
        }
    }

    private func hubConfigRow<Accessory: View>(symbol: String,
                                               title: String,
                                               detail: String,
                                               primaryTitle: String,
                                               primaryAction: @escaping () -> Void,
                                               @ViewBuilder secondaryAction: () -> Accessory) -> some View {
        HStack(spacing: 7 * s) {
            Image(systemName: symbol)
                .font(.system(size: 9.5 * s, weight: .medium))
                .foregroundColor(.white.opacity(0.62))
                .frame(width: 18 * s)
            VStack(alignment: .leading, spacing: 2 * s) {
                Text(L(title))
                    .font(.system(size: 8.8 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.88))
                Text(L(detail))
                    .font(.system(size: 7.1 * s))
                    .foregroundColor(.white.opacity(0.40))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4 * s)
            hubSmallButton(primaryTitle, action: primaryAction)
            secondaryAction()
        }
        .padding(.horizontal, 8 * s)
        .frame(minHeight: 38 * s)
        .background(RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
            .fill(Color.white.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
            .stroke(Color.white.opacity(0.055), lineWidth: 0.6 * s))
    }

    private func hubSmallButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(L(title))
                .font(.system(size: 7.4 * s, weight: .semibold))
                .foregroundColor(.white.opacity(0.82))
                .padding(.horizontal, 7 * s)
                .frame(height: 21 * s)
                .background(Capsule().fill(Color.white.opacity(0.11)))
                .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.6 * s))
        }
        .buttonStyle(.plain)
    }

    private func openHubItem(_ id: String) {
        withAnimation(IslandModel.quick) {
            switch id {
            case "files":
                model.workHubMode = nil
                model.panel = .files
            case "scheduled":
                model.workHubMode = .scheduled
            case "image":
                model.workHubMode = nil
                model.imageMode = true
            case "coding":
                model.workHubMode = nil
                model.openCodingSetup()
            case "external":
                model.workHubMode = .external
                model.refreshExternalSessions()
            case "feishu", "github":
                model.workHubMode = nil
                model.onOpenSettings?()
            case "analyst":
                model.workHubMode = nil
                model.startNewChat()
                model.chatDraft = L("请作为数据分析师，帮我拆解这份数据：先看趋势和异常，再给出结论和下一步建议。")
            case "writer":
                model.workHubMode = nil
                model.startNewChat()
                model.chatDraft = L("请作为撰稿人，帮我把下面这段材料改写成一篇结构清楚、语气自然的长文：")
            default:
                break
            }
        }
    }

    private let scheduleExamples = [
        "每天 09:00 整理下载文件夹",
        "每 30 分钟列出下载文件夹",
        "每天 18:00 列出下载文件夹的文件"
    ]

    private var scheduleStore: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8 * s) {
                HStack(spacing: 6 * s) {
                    Text(L(tasks.tasks.isEmpty
                          ? "还没有定时任务"
                          : "\(tasks.tasks.count) 个任务，\(tasks.tasks.filter(\.enabled).count) 个启用"))
                        .font(.system(size: 7.6 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.42))
                    Spacer(minLength: 0)
                    hubSmallButton("新建") { openTaskShelf(.compose) }
                    hubSmallButton("完整面板") { openTaskShelf(.list) }
                }

                if !tasks.pending.isEmpty {
                    Button {
                        openTaskShelf(.asks)
                    } label: {
                        HStack(spacing: 6 * s) {
                            Image(systemName: "exclamationmark.bubble")
                                .font(.system(size: 9 * s, weight: .semibold))
                            Text(L("\(tasks.pending.count) 个操作等待确认"))
                                .font(.system(size: 8 * s, weight: .semibold))
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 6.5 * s, weight: .semibold))
                        }
                        .foregroundColor(Color(red: 1, green: 0.76, blue: 0.42))
                        .padding(.horizontal, 8 * s)
                        .frame(height: 30 * s)
                        .background(RoundedRectangle(cornerRadius: 8 * s)
                            .fill(Color(red: 1, green: 0.72, blue: 0.36).opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                }

                if tasks.tasks.isEmpty {
                    VStack(alignment: .leading, spacing: 7 * s) {
                        HStack(spacing: 7 * s) {
                            Image(systemName: "clock")
                                .font(.system(size: 12 * s, weight: .regular))
                                .foregroundColor(.white.opacity(0.34))
                            VStack(alignment: .leading, spacing: 2 * s) {
                                Text(L("用一句话创建本机任务"))
                                    .font(.system(size: 8.8 * s, weight: .semibold))
                                    .foregroundColor(.white.opacity(0.84))
                                Text(L("整理、列文件等操作会经过规则检查和授权；不确定时会先问你。"))
                                    .font(.system(size: 7.1 * s))
                                    .foregroundColor(.white.opacity(0.40))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        VStack(spacing: 5 * s) {
                            ForEach(scheduleExamples, id: \.self) { phrase in
                                Button {
                                    openTaskShelf(.compose, draft: phrase)
                                } label: {
                                    HStack {
                                        Text(phrase)
                                            .font(.system(size: 7.6 * s))
                                            .foregroundColor(.white.opacity(0.72))
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                        Image(systemName: "arrow.up.left")
                                            .font(.system(size: 6.5 * s, weight: .semibold))
                                            .foregroundColor(.white.opacity(0.32))
                                    }
                                    .padding(.horizontal, 8 * s)
                                    .frame(height: 27 * s)
                                    .background(RoundedRectangle(cornerRadius: 7 * s)
                                        .fill(Color.white.opacity(0.04)))
                                    .overlay(RoundedRectangle(cornerRadius: 7 * s)
                                        .stroke(Color.white.opacity(0.055), lineWidth: 0.6 * s))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(9 * s)
                    .background(RoundedRectangle(cornerRadius: 9 * s)
                        .fill(Color.white.opacity(0.032)))
                    .overlay(RoundedRectangle(cornerRadius: 9 * s)
                        .stroke(Color.white.opacity(0.055), lineWidth: 0.6 * s))
                } else {
                    VStack(spacing: 5 * s) {
                        ForEach(tasks.tasks.prefix(5)) { task in
                            HStack(spacing: 7 * s) {
                                VStack(alignment: .leading, spacing: 2 * s) {
                                    Text(task.title)
                                        .font(.system(size: 8.4 * s, weight: .semibold))
                                        .foregroundColor(task.enabled ? .white.opacity(0.86) : .white.opacity(0.42))
                                        .lineLimit(1)
                                    Text(task.triggerText)
                                        .font(.system(size: 7 * s, design: .monospaced))
                                        .foregroundColor(.white.opacity(task.enabled ? 0.52 : 0.28))
                                }
                                Spacer(minLength: 4 * s)
                                Toggle("", isOn: Binding(
                                    get: { task.enabled },
                                    set: { _ in tasks.toggle(task.id) }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .tint(.white.opacity(0.72))
                            }
                            .padding(.horizontal, 8 * s)
                            .frame(minHeight: 34 * s)
                            .background(RoundedRectangle(cornerRadius: 8 * s)
                                .fill(Color.white.opacity(task.enabled ? 0.038 : 0.022)))
                        }
                    }

                    if tasks.tasks.count > 5 {
                        hubSmallButton("查看全部 \(tasks.tasks.count) 个任务") {
                            openTaskShelf(.list)
                        }
                    }
                }
            }
            .padding(.trailing, 2 * s)
            .padding(.bottom, 4 * s)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func openTaskShelf(_ tab: ShelfTab, draft: String? = nil) {
        if let draft {
            tasks.draft = draft
        }
        tasks.shelfTab = tab
        model.workHubMode = nil
        withAnimation(IslandModel.quick) {
            model.showTaskShelf = true
        }
    }

    // MARK: 左右侧栏

    /// 左侧：参照「豆包工作」桌面端的侧栏结构。
    /// 品牌 + 搜索 → 功能导航 → 项目 → 最近会话 → 底部账户。
    private var brandMark: NSImage? {
        let url = Bundle.main.url(forResource: "island-mark", withExtension: "png", subdirectory: "logos")
            ?? Bundle.main.url(forResource: "island-mark", withExtension: "png")
        return url.flatMap { NSImage(contentsOf: $0) }
    }

    private var searchBinding: Binding<String> {
        Binding(get: { model.chatSearchText }, set: { model.chatSearchText = $0 })
    }

    private var chatSidebar: some View {
        VStack(alignment: .leading, spacing: 5 * s) {
            sidebarBrand
            newChatButton
            sidebarNav
            sidebarWorkspaceHeader
            if model.chatSearchVisible { sidebarSearchField }
            workspaceRow
            sessionList
        }
        .padding(EdgeInsets(top: 5 * s, leading: 9 * s, bottom: 9 * s, trailing: 9 * s))
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                .fill(Color.white.opacity(0.026))
        )
    }

    /// 品牌行：字标 + 版本徽标，右侧不再放搜索（搜索归到「工作区」那一排图标里）
    private var sidebarBrand: some View {
        HStack(spacing: 6 * s) {
            if let mark = brandMark {
                Image(nsImage: mark)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 17 * s, height: 22 * s)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4 * s) {
                Text(L("灵动岛"))
                    .font(.system(size: 12 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))
                Text("INTELLIGENCE")
                    .font(.system(size: 5.4 * s, weight: .bold, design: .rounded))
                    .tracking(0.4 * s)
                    .foregroundColor(.white.opacity(0.62))
                    .padding(.horizontal, 3.5 * s)
                    .padding(.vertical, 1.6 * s)
                    .background(
                        RoundedRectangle(cornerRadius: 3 * s, style: .continuous)
                            .fill(Color.white.opacity(0.12))
                    )
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 1 * s)
        .padding(.bottom, 1 * s)
    }

    /// 新会话：整宽的一枚浅色胶囊，和 deepseek 那种「一眼就知道从哪开始」一样
    private var newChatButton: some View {
        let hot = hover.key == "ai-new-chat"
        return Button {
            withAnimation(IslandModel.quick) { model.startNewChat() }
        } label: {
            HStack(spacing: 5 * s) {
                Image(systemName: "plus.circle")
                    .font(.system(size: 10 * s, weight: .semibold))
                Text(L("新会话"))
                    .font(.system(size: 9.6 * s, weight: .semibold))
            }
            .foregroundColor(.white.opacity(hot ? 0.95 : 0.86))
            .frame(maxWidth: .infinity)
            .frame(height: 27 * s)
            .background(
                RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
                    .fill(Color.white.opacity(hot ? 0.14 : 0.095))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
                    .strokeBorder(Color.white.opacity(hot ? 0.14 : 0.07), lineWidth: 0.6 * s)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverBoost("ai-new-chat", scale: 1, lift: 0, glow: 0)
        .padding(.bottom, 2 * s)
    }

    /// 主导航只保留高频分组；低频入口收进「更多」，避免 AI 侧栏堆满按钮。
    private var sidebarNav: some View {
        let automationActive = model.workHubMode == .scheduled || model.workHubMode == .recipes
        let controlActive = model.workHubMode == .agent || model.workHubMode == .visionPilot
        let automationExpanded = railState.automationOpen || automationActive
        let controlExpanded = railState.controlOpen || controlActive

        return VStack(spacing: 0) {
            AIRailAction(symbol: "puzzlepiece.extension",
                         title: L("插件"),
                         scale: s,
                         active: model.workHubMode == .skills) {
                withAnimation(IslandModel.quick) { model.workHubMode = .skills }
            }

            AIRailAction(symbol: "bolt",
                         title: L("自动化"),
                         scale: s,
                         active: automationActive,
                         trailingSymbol: automationExpanded ? "chevron.down" : "chevron.right") {
                withAnimation(IslandModel.quick) { railState.automationOpen.toggle() }
            }
            if automationExpanded {
                VStack(spacing: 0) {
                    AIRailAction(symbol: "clock",
                                 title: L("定时任务"),
                                 scale: s,
                                 active: model.workHubMode == .scheduled) {
                        withAnimation(IslandModel.quick) { model.workHubMode = .scheduled }
                    }
                    AIRailAction(symbol: "wand.and.stars",
                                 title: L("快捷配方"),
                                 scale: s,
                                 active: model.workHubMode == .recipes) {
                        withAnimation(IslandModel.quick) { model.workHubMode = .recipes }
                    }
                }
                .padding(.leading, 9 * s)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            AIRailAction(symbol: "cursorarrow",
                         title: L("电脑操控"),
                         scale: s,
                         active: controlActive,
                         trailingSymbol: controlExpanded ? "chevron.down" : "chevron.right") {
                withAnimation(IslandModel.quick) { railState.controlOpen.toggle() }
            }
            if controlExpanded {
                VStack(spacing: 0) {
                    AIRailAction(symbol: "checkmark.shield",
                                 title: L("Agent 操作"),
                                 scale: s,
                                 active: model.workHubMode == .agent) {
                        withAnimation(IslandModel.quick) { model.workHubMode = .agent }
                    }
                    AIRailAction(symbol: "eye",
                                 title: L("视觉操控"),
                                 scale: s,
                                 active: model.workHubMode == .visionPilot || model.voicePilotActive) {
                        model.enterVoicePilot()
                    }
                }
                .padding(.leading, 9 * s)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            AIRailAction(symbol: "ellipsis.circle",
                         title: L("更多"),
                         scale: s,
                         active: model.workHubMode == .samples || model.workHubMode == .health,
                         trailingSymbol: railState.moreOpen ? "chevron.down" : "chevron.right") {
                withAnimation(IslandModel.quick) { railState.moreOpen.toggle() }
            }
            if railState.moreOpen {
                VStack(spacing: 0) {
                    AIRailAction(symbol: "sparkles.rectangle.stack",
                                 title: L("三分钟体验"),
                                 scale: s,
                                 active: model.workHubMode == .samples) {
                        withAnimation(IslandModel.quick) { model.workHubMode = .samples }
                    }
                    AIRailAction(symbol: "square.grid.2x2", title: L("工作台"), scale: s) {
                        model.panel = .home
                    }
                    AIRailAction(symbol: "tray.full", title: L("资料库"), scale: s) {
                        model.panel = .files
                    }
                    AIRailAction(symbol: "stethoscope",
                                 title: L("权限体检"),
                                 scale: s,
                                 active: model.workHubMode == .health) {
                        withAnimation(IslandModel.quick) { model.workHubMode = .health }
                    }
                    AIRailAction(symbol: "gearshape", title: L("设置"), scale: s) {
                        model.openSettings()
                    }
                }
                .padding(.leading, 9 * s)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    /// 工作区：标题 + 搜索 / 排序 / 选目录三个小图标
    private var sidebarWorkspaceHeader: some View {
        HStack(spacing: 1 * s) {
            railTitle(L("工作区"))
            Spacer(minLength: 0)
            sidebarIcon("magnifyingglass", active: model.chatSearchVisible, help: L("搜索会话")) {
                withAnimation(IslandModel.menuSpring) {
                    model.chatSearchVisible.toggle()
                    if !model.chatSearchVisible { model.chatSearchText = "" }
                }
            }
            sidebarIcon("arrow.up.arrow.down",
                        active: !railState.sortDesc,
                        help: railState.sortDesc ? L("最新在前") : L("最早在前")) {
                withAnimation(IslandModel.quick) { railState.sortDesc.toggle() }
            }
            sidebarIcon("folder.badge.plus", active: false, help: L("选择工作区")) {
                model.openCodingSetup()
            }
        }
        .padding(.top, 3 * s)
        .padding(.trailing, 1 * s)
    }

    private func sidebarIcon(_ symbol: String, active: Bool, help: String,
                             action: @escaping () -> Void) -> some View {
        let key = "ai-rail-icon-" + symbol
        let hot = hover.key == key
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 8 * s, weight: .semibold))
                .foregroundColor(.white.opacity(active ? 0.85 : (hot ? 0.75 : 0.35)))
                .frame(width: 18 * s, height: 18 * s)
                .background(
                    RoundedRectangle(cornerRadius: 5 * s, style: .continuous)
                        .fill(Color.white.opacity(hot ? 0.08 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverBoost(key, scale: 1, lift: 0, glow: 0)
        .help(help)
    }

    private var sidebarSearchField: some View {
        HStack(spacing: 4 * s) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 7.5 * s, weight: .medium))
                .foregroundColor(.white.opacity(0.3))
            TextField(L("搜索会话"), text: searchBinding)
                .textFieldStyle(.plain)
                .font(.system(size: 9 * s))
            if !model.chatSearchText.isEmpty {
                Button {
                    model.chatSearchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 8 * s))
                        .foregroundColor(.white.opacity(0.3))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 6 * s)
        .frame(height: 22 * s)
        .background(
            RoundedRectangle(cornerRadius: 6 * s, style: .continuous)
                .fill(Color.white.opacity(0.055))
        )
        .transition(.opacity)
    }

    /// 当前工作区：点一下换目录
    private var workspaceRow: some View {
        let hot = hover.key == "ai-workspace-row"
        let title = model.codexWorkspaceIsValid ? model.codexWorkspaceName : L("默认工作区")
        return Button {
            model.openCodingSetup()
        } label: {
            HStack(spacing: 5 * s) {
                Image(systemName: model.codexWorkspaceIsValid ? "folder.fill" : "folder")
                    .font(.system(size: 8.6 * s, weight: .medium))
                    .foregroundColor(model.codexWorkspaceIsValid
                                     ? model.effectiveAccent.opacity(0.85)
                                     : .white.opacity(0.45))
                Text(title)
                    .font(.system(size: 9.2 * s, weight: .medium))
                    .foregroundColor(.white.opacity(hot ? 0.92 : 0.72))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6 * s)
            .frame(height: 22 * s)
            .background(
                RoundedRectangle(cornerRadius: 6 * s, style: .continuous)
                    .fill(Color.white.opacity(hot ? 0.05 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverBoost("ai-workspace-row", scale: 1, lift: 0, glow: 0)
        .help(model.codexWorkspace.isEmpty ? L("选一个工作区目录") : model.codexWorkspace)
    }

    /// 会话列表：平铺，标题在左、相对时间在右（悬停时让位给归档按钮）
    private var sidebarSessions: [IslandModel.ChatSession] {
        let q = model.chatSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = model.chatSessions.filter {
            !$0.archived && (q.isEmpty || $0.title.localizedCaseInsensitiveContains(q))
        }
        return base.sorted {
            railState.sortDesc ? $0.updatedAt > $1.updatedAt : $0.updatedAt < $1.updatedAt
        }
    }

    private var sidebarArchived: [IslandModel.ChatSession] {
        let q = model.chatSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.chatSessions.filter {
            $0.archived && (q.isEmpty || $0.title.localizedCaseInsensitiveContains(q))
        }
        .sorted { $0.updatedAt > $1.updatedAt }
    }

    private var sessionList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1 * s) {
                if model.imageMode {
                    railNote(L("主体"), L("先说清楚画面里有什么"))
                    railNote(L("光线"), L("自然光、夜景、棚拍都可以"))
                    railNote(L("构图"), L("近景、俯拍、留白直接写"))
                } else if sidebarSessions.isEmpty && sidebarArchived.isEmpty {
                    if model.chatSessions.isEmpty {
                        ForEach(Array(model.quickPrompts.prefix(3)), id: \.self) { prompt in
                            Button {
                                model.runQuickPrompt(prompt)
                            } label: {
                                HStack(alignment: .top, spacing: 5 * s) {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 7.5 * s, weight: .semibold))
                                        .foregroundColor(model.effectiveAccent.opacity(0.75))
                                        .padding(.top, 1 * s)
                                    Text(Self.chipTitle(prompt))
                                        .font(.system(size: 9.5 * s, weight: .medium))
                                        .foregroundColor(.white.opacity(model.chatBusy ? 0.35 : 0.70))
                                        .multilineTextAlignment(.leading)
                                        .lineLimit(2)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 7 * s)
                                .padding(.vertical, 5 * s)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: Tokens.R.chip * s, style: .continuous)
                                        .fill(Color.white.opacity(0.035))
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(model.chatBusy)
                            .help(prompt)
                        }
                    } else {
                        Text(L("没有匹配的会话"))
                            .font(.system(size: 8 * s))
                            .foregroundColor(.white.opacity(0.26))
                            .padding(.leading, 2 * s)
                            .padding(.top, 4 * s)
                    }
                } else {
                    ForEach(sidebarSessions) { session in
                        chatSessionRow(session)
                    }
                    if !sidebarArchived.isEmpty {
                        railTitle(L("已归档"))
                            .padding(.top, 6 * s)
                            .padding(.bottom, 1 * s)
                        ForEach(sidebarArchived) { session in
                            chatSessionRow(session)
                        }
                    }
                }
            }
            .padding(.trailing, 1 * s)
        }
        .frame(maxHeight: .infinity)
    }

    private func chatSessionRow(_ session: IslandModel.ChatSession) -> some View {
        let active = model.currentChatID == session.id
        let key = "chat-session-" + session.id.uuidString
        let hot = hover.key == key
        return HStack(spacing: 3 * s) {
            Button {
                withAnimation(IslandModel.quick) { model.selectChat(session.id) }
            } label: {
                Text(session.title)
                    .font(.system(size: 9.2 * s, weight: active ? .semibold : .regular))
                    .foregroundColor(.white.opacity(active ? 0.92 : 0.66))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(session.title)

            if hot || session.archived {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { model.toggleChatArchive(session.id) }
                } label: {
                    Image(systemName: session.archived ? "arrow.uturn.backward" : "archivebox")
                        .font(.system(size: 7 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                        .frame(width: 16 * s, height: 22 * s)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(session.archived ? L("取消归档") : L("归档"))
            } else {
                Text(railState.timeLabel(session.updatedAt))
                    .font(.system(size: 7.2 * s))
                    .foregroundColor(.white.opacity(0.26))
                    .lineLimit(1)
            }
        }
        .padding(.leading, 7 * s)
        .padding(.trailing, 6 * s)
        .frame(height: 23 * s)
        .background(
            RoundedRectangle(cornerRadius: 6 * s, style: .continuous)
                .fill(Color.white.opacity(active ? 0.075 : (hot ? 0.045 : 0)))
        )
        .overlay(alignment: .leading) {
            if active {
                Capsule()
                    .fill(model.effectiveAccent.opacity(0.85))
                    .frame(width: 2 * s, height: 11 * s)
                    .padding(.leading, 1 * s)
            }
        }
        .hoverBoost(key, scale: 1, lift: 0, glow: 0)
        .contextMenu {
            Button(session.archived ? L("取消归档") : L("归档")) {
                model.toggleChatArchive(session.id)
            }
            Divider()
            Button(role: .destructive) {
                model.deleteChat(session.id)
            } label: {
                Text(L("删除"))
            }
        }
    }

    private var contextProgress: Double {
        let limit = Double(max(256, model.aiNumCtx))
        return max(0, min(1, model.chatContextTokens / limit))
    }

    private func railTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 8.5 * s, weight: .semibold))
            .foregroundColor(.white.opacity(0.34))
            .textCase(.uppercase)
            .padding(.leading, 1 * s)
    }

    private func railNote(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1 * s) {
            Text(title)
                .font(.system(size: 9 * s, weight: .semibold))
                .foregroundColor(.white.opacity(0.62))
            Text(detail)
                .font(.system(size: 8 * s))
                .foregroundColor(.white.opacity(0.3))
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 7 * s)
        .padding(.vertical, 5 * s)
        .background(
            RoundedRectangle(cornerRadius: Tokens.R.chip * s, style: .continuous)
                .fill(Color.white.opacity(0.035))
        )
    }

    // MARK: 空格长按听写

    /// 只在岛自己的聊天面板里接管空格：轻点补空格，按住 0.32s 开麦，松手停。
    private func installSpaceMonitor() {
        guard SpaceKeyMonitor.token == nil else { return }
        SpaceKeyMonitor.token = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            guard event.keyCode == 49 else { return event }
            guard NSApp.keyWindow is IslandWindow else { return event }
            guard !model.chatBusy, !model.editingEndpoint, !model.showModelPicker,
                  !model.showTaskShelf, !model.showReasoningPanel,
                  !model.showAttachMenu, !model.chatSearchVisible,
                  model.imageMenu == nil else { return event }
            let blocked = event.modifierFlags.intersection([.command, .control, .option])
            guard blocked.isEmpty else { return event }

            switch event.type {
            case .keyDown:
                // 系统的按键重复会连续塞空格，这里全部吃掉；松手时再按轻点补一个
                if event.isARepeat { return nil }
                model.spaceDown()
                return nil
            case .keyUp:
                if model.spaceUp() { insertSpaceAtCursor() }
                return nil
            default:
                return event
            }
        }
    }

    private func removeSpaceMonitor() {
        if let monitor = SpaceKeyMonitor.token {
            NSEvent.removeMonitor(monitor)
            SpaceKeyMonitor.token = nil
        }
    }

    private func insertSpaceAtCursor() {
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
            editor.insertText(" ", replacementRange: editor.selectedRange())
        } else {
            model.chatDraft += " "
        }
    }

    /// 推理强度浮层：贴在输入行上方、右对齐，整块都在岛内，
    /// 滑到 Max 时鼠标仍留在岛里，不会被判成「离开」而收起
    private var reasoningOverlay: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(IslandModel.menuSpring) { model.showReasoningPanel = false }
                }

            ReasoningPanel(model: model, scale: s)
                .islandCard(scale: s)
                .padding(.trailing, 14 * s)
                .padding(.bottom, 46 * s)
                .transition(.asymmetric(
                    insertion: .scale(scale: 0.94, anchor: .bottomTrailing)
                        .combined(with: .opacity)
                        .combined(with: .offset(y: 5 * s)),
                    removal: .scale(scale: 0.98, anchor: .bottomTrailing).combined(with: .opacity)
                ))
        }
        .zIndex(5)
    }

    // 空对话时给三个快捷指令，一键把指令（连同剪贴板内容）直接发出去
    private var quickPromptRow: some View {
        HStack(spacing: 5 * s) {
            ForEach(Array(model.quickPrompts.prefix(3)), id: \.self) { p in
                Button {
                    model.runQuickPrompt(p)
                } label: {
                    HStack(spacing: 3.5 * s) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 8 * s, weight: .semibold))
                            .foregroundColor(model.effectiveAccent.opacity(0.75))
                        Text(Self.chipTitle(p))
                            .font(.system(size: Tokens.FS.body * s, weight: .medium))
                            .foregroundColor(.white.opacity(Tokens.A.secondary))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8 * s)
                    .frame(height: 24 * s)
                    .background(
                        RoundedRectangle(cornerRadius: Tokens.R.chip * s, style: .continuous)
                            .fill(Color.white.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7 * s, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.075), lineWidth: 0.5)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(p)
            }
            Spacer(minLength: 0)
        }
    }

    /// 指令太长的部分截掉，chips 只留关键词
    private static func chipTitle(_ prompt: String) -> String {
        var head = prompt
        for sep in ["：", "「"] {
            if let r = head.range(of: sep) { head = String(head[head.startIndex..<r.lowerBound]) }
        }
        head = head.replacingOccurrences(of: "{clip}", with: "")
            .trimmingCharacters(in: .whitespaces)
        return head.count > 9 ? String(head.prefix(9)) : head
    }

    // 第一行：状态灯 + 模型选择 + 工具按钮
    private var topRow: some View {
        HStack(spacing: 7 * s) {
            // 真探活出来的状态：绿点 + 实时往返延迟，Ollama 一退出这里立刻变橙并写「离线」
            HStack(spacing: 4 * s) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6 * s, height: 6 * s)
                    .shadow(color: statusColor.opacity(0.8), radius: 3 * s)

                Text(healthLabel)
                    .font(.system(size: 8 * s, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(model.chatBusy ? 0.42 : 0.62))
            }
            .help(model.usingCloudChat
                  ? "云端对话：\(model.activeCloudProvider?.name ?? "")"
                  : "本机 Ollama \(model.llamaEndpoint) · \(healthLabel)")

            if model.spaceDictating || dictation.recording {
                DictationBars(level: dictation.level, tint: dictationTint, scale: s)
                    .transition(.opacity)
            }

            if model.imageMode { imageChip } else if !model.videoMode { modelSelector }

            if !model.imageMode && !model.videoMode && !model.usingCloudChat
                && ane.aneAvailable(for: model.llamaModel) {
                aneChip
            }

            imageToggle

            videoToggle

            if model.videoMode {
                videoBackendChip
                videoRatioChip
                videoTierChip
            }

            if !model.imageMode && !model.videoMode { codexChip }

            if model.imageMode {
                imageRatioChip
                imageTierChip
                imageDetailChip
            }

            if model.chatBusy && !model.imageMode {
                Text(model.codingMode
                     ? (model.codingStatus.isEmpty ? L("编码中") : model.codingStatus)
                     : L("生成中"))
                    .font(.system(size: 8.5 * s, weight: .medium))
                    .foregroundColor(model.effectiveAccent.opacity(0.8))
                    .lineLimit(1)
            }

            Spacer(minLength: 2 * s)
        }
        .animation(IslandModel.quick, value: model.imageMode)
        .animation(IslandModel.menuSpring, value: model.imageModel)
        .animation(IslandModel.menuSpring, value: model.imageRatio)
        .animation(IslandModel.menuSpring, value: model.imageTier)
        .animation(IslandModel.menuSpring, value: model.imageDetail)
    }

    // 自绘模型选择器：点击展开自绘下拉
    private var modelSelector: some View {
        Button {
            withAnimation(IslandModel.menuSpring) { model.showModelPicker.toggle() }
        } label: {
            HStack(spacing: 4 * s) {
                if model.usingCloudChat {
                    Image(systemName: "cloud.fill")
                        .font(.system(size: 9 * s))
                        .foregroundColor(.white.opacity(0.55))
                }
                Text(currentModelTitle)
                    .font(.system(size: 11.5 * s, weight: .medium))
                    .foregroundColor(.white.opacity(0.86))
                    .lineLimit(1)
                Image(systemName: model.showModelPicker ? "chevron.up" : "chevron.down")
                    .font(.system(size: 7 * s, weight: .bold))
                    .foregroundColor(.white.opacity(0.42))
            }
            .padding(.horizontal, 8 * s)
            .padding(.vertical, 3 * s)
            .background(Capsule().fill(Color.white.opacity(0.09)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.6))
        }
        .buttonStyle(IslandPressStyle(scale: 0.96))
        .fixedSize()
        .background(
            GeometryReader { g in
                Color.clear.preference(key: ModelAnchorKey.self,
                                       value: g.frame(in: .named("islandPanel")))
            }
        )
    }

    private var currentModelTitle: String {
        if let cloud = model.activeCloudProvider {
            return cloud.model.isEmpty ? cloud.name : cloud.model
        }
        return model.llamaModel.isEmpty ? "选择模型" : model.llamaModel
    }

    /// 神经引擎开关：只有真的检测到对应参数的苹果格式模型才出现。
    /// 空心 = 还能用 GGUF；点亮变实心 = 这次对话改走 CoreML / ANE。
    private var aneChip: some View {
        let on = model.anePreferred.contains(model.llamaModel)
        let hot = HoverState.shared.key == "chat-ane"
        return Button {
            model.toggleANE()
        } label: {
            Image(systemName: on ? "bolt.fill" : "bolt")
                .font(.system(size: (hot ? 10.5 : 9.5) * s, weight: .bold))
                .foregroundColor(on ? Color(red: 0.62, green: 0.84, blue: 1).opacity(0.98)
                                    : .white.opacity(hot ? 0.9 : 0.5))
                .frame(width: 22 * s, height: 20 * s)
                .background(
                    Capsule().fill(on ? Color(red: 0.35, green: 0.65, blue: 1).opacity(0.28)
                                      : Color.white.opacity(hot ? 0.16 : 0)))
                .overlay(
                    Capsule().strokeBorder(on ? Color(red: 0.62, green: 0.84, blue: 1).opacity(0.55)
                                              : .white.opacity(0.12),
                                           lineWidth: 0.7)
                )
                .shadow(color: on ? Color(red: 0.35, green: 0.65, blue: 1).opacity(0.45) : .clear,
                        radius: on ? 6 * s : 0)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .hoverBoost("chat-ane", scale: 1.06, lift: 0, glow: 0.2)
        .animation(.spring(response: 0.24, dampingFraction: 0.7), value: on)
        .help(on ? L("正在用神经引擎版模型，点一下回到 GGUF")
                 : L("改用神经引擎（ANE）版模型"))
        .accessibilityLabel(L("神经引擎加速"))
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    /// 图片开关：点亮之后这个输入框就不再跟文字模型说话，而是直接喂给本机出图的那个模型。
    /// 就挨着模型名字放——同一处标签，从「聊天的模型」切成「出图的模型」，不用另开面板找。
    private var imageToggle: some View {
        let on = model.imageMode
        let hot = HoverState.shared.key == "chat-image"
        return Button {
            model.toggleImageMode()
        } label: {
            Image(systemName: on ? "photo.stack.fill" : "photo.stack")
                .font(.system(size: (hot ? 11 : 10) * s, weight: .semibold))
                .foregroundColor(on ? .white.opacity(0.95) : .white.opacity(hot ? 0.9 : 0.45))
                .frame(width: 24 * s, height: 20 * s)
                .background(
                    Capsule().fill(on ? model.effectiveAccent.opacity(0.26)
                                      : Color.white.opacity(hot ? 0.16 : 0))
                )
                .overlay(
                    Capsule().strokeBorder(on ? model.effectiveAccent.opacity(0.55) : .clear,
                                           lineWidth: 0.7)
                )
                .shadow(color: on ? model.effectiveAccent.opacity(0.35) : .clear,
                        radius: on ? 6 * s : 0)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .hoverBoost("chat-image", scale: 1.06, lift: 0, glow: 0.15)
        .animation(.spring(response: 0.24, dampingFraction: 0.7), value: on)
        .help(on ? L("回到文字对话") : L("跟图片模型对话"))
        .accessibilityLabel(L("图片生成"))
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    /// 视频开关：点亮之后这一句话交给外置盘上的本机视频模型去出片。
    /// 放在图片开关右边——同一排都是「这一次产什么」，图片挨着视频最顺。
    /// 图标用场记板：一眼看出是片子，不会跟拍照的图片键混。
    private var videoToggle: some View {
        let on = model.videoMode
        let hot = HoverState.shared.key == "chat-video"
        return Button {
            model.toggleVideoMode()
        } label: {
            Image(systemName: on ? "movieclapper.fill" : "movieclapper")
                .font(.system(size: (hot ? 11 : 10) * s, weight: .semibold))
                .foregroundColor(on ? .white.opacity(0.95) : .white.opacity(hot ? 0.9 : 0.45))
                .frame(width: 24 * s, height: 20 * s)
                .background(
                    Capsule().fill(on ? model.effectiveAccent.opacity(0.26)
                                      : Color.white.opacity(hot ? 0.16 : 0))
                )
                .overlay(
                    Capsule().strokeBorder(on ? model.effectiveAccent.opacity(0.55) : .clear,
                                           lineWidth: 0.7)
                )
                .shadow(color: on ? model.effectiveAccent.opacity(0.35) : .clear,
                        radius: on ? 6 * s : 0)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .hoverBoost("chat-video", scale: 1.06, lift: 0, glow: 0.15)
        .animation(.spring(response: 0.24, dampingFraction: 0.7), value: on)
        .help(on ? L("回到文字对话") : L("跟视频模型对话，本机出片"))
        .accessibilityLabel(L("视频生成"))
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    /// 代码入口：收进顶栏，跟模型、图片开关同一排。
    /// 点一下先在岛内选项目文件夹，选完整个岛展开成代码控制台。
    private var codexChip: some View {
        let on = model.codingMode
        let hot = HoverState.shared.key == "chat-codex"
        return Button {
            model.toggleCodingMode()
        } label: {
            HStack(spacing: 3.5 * s) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 9 * s, weight: .semibold))
                if on || model.codingSetup {
                    Text("代码")
                        .font(.system(size: 9.5 * s, weight: .medium))
                        .lineLimit(1)
                }
            }
            .foregroundColor(on ? .white.opacity(0.95) : .white.opacity(hot ? 0.9 : 0.45))
            .padding(.horizontal, on ? 7 * s : 5 * s)
            .frame(height: 20 * s)
            .background(
                Capsule().fill(on ? model.effectiveAccent.opacity(0.26)
                                  : Color.white.opacity(hot ? 0.16 : 0))
            )
            .overlay(
                Capsule().strokeBorder(on ? model.effectiveAccent.opacity(0.55) : .clear,
                                       lineWidth: 0.7)
            )
            .shadow(color: on ? model.effectiveAccent.opacity(0.35) : .clear,
                    radius: on ? 6 * s : 0)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .hoverBoost("chat-codex", scale: 1.06, lift: 0, glow: 0.15)
        .animation(.spring(response: 0.24, dampingFraction: 0.7), value: on)
        .help(model.codingSetup
              ? "正在选项目文件夹"
              : "打开代码控制台：先在岛内选项目文件夹")
        .accessibilityLabel(L("代码控制台"))
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .contextMenu {
            Button(L("选择项目文件夹…")) { model.chooseCodexWorkspace() }
            if on {
                Button(L("关闭代码控制台")) { model.closeCodingConsole() }
            }
        }
    }

    /// 图片模式下多出来的三项：画幅、档位、精细程度。
    /// 每个都点开一个贴在下方的下拉——地方小，但选项一多轮转就不好找了。
    private var imageRatioChip: some View {
        imageOptionChip("crop", text: model.imageRatio.rawValue,
                        help: "\(L("画幅")) \(model.imageRatio.rawValue)",
                        key: "chat-ratio", menu: .ratio) {
            model.toggleImageMenu(.ratio)
        }
    }

    private var imageTierChip: some View {
        let px = model.imagePixelSize
        return imageOptionChip("square.grid.3x3", text: L(model.imageTier.rawValue),
                               help: "\(L("分辨率")) \(px.width)×\(px.height)",
                               key: "chat-tier", menu: .tier) {
            model.toggleImageMenu(.tier)
        }
    }

    private var imageDetailChip: some View {
        imageOptionChip(model.imageDetail.symbol, text: L(model.imageDetail.chip),
                        help: "\(L("精细程度")) \(L(model.imageDetail.rawValue))",
                        key: "chat-detail", menu: .detail) {
            model.toggleImageMenu(.detail)
        }
    }

    private func imageOptionChip(_ symbol: String, text: String, help: String,
                                 key: String, menu: IslandModel.ImageMenu,
                                 action: @escaping () -> Void) -> some View {
        let open = model.imageMenu == menu
        let hot = HoverState.shared.key == key || open
        return Button(action: action) {
            HStack(spacing: 3.5 * s) {
                Image(systemName: symbol)
                    .font(.system(size: 7.5 * s, weight: .semibold))
                    .foregroundColor(model.effectiveAccent.opacity(hot ? 0.95 : 0.7))
                Text(text)
                    .font(.system(size: 9.5 * s, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(hot ? 0.95 : 0.72))
                    .lineLimit(1)
                    .fixedSize()
                // 能拉开的小箭头：跟模型选择器一个语义，别让人以为是「点一下换一个」
                Image(systemName: "chevron.down")
                    .font(.system(size: 6 * s, weight: .bold))
                    .foregroundColor(.white.opacity(open ? 0.6 : 0.32))
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .padding(.horizontal, 6.5 * s)
            .frame(height: 20 * s)
            .background(
                Capsule().fill(Color.white.opacity(open ? 0.17 : (hot ? 0.14 : 0.07)))
            )
            .overlay(
                Capsule().strokeBorder(
                    open ? model.effectiveAccent.opacity(0.45) : Color.white.opacity(hot ? 0.16 : 0.07),
                    lineWidth: open ? 0.8 : 0.6
                )
            )
            .contentShape(Capsule())
            .background(GeometryReader { g in
                // 把自己的位置交出去，下拉要长在这个按钮正下方
                Color.clear.preference(key: ChipAnchorKey.self,
                                       value: [menu: g.frame(in: .named("chatPanel"))])
            })
        }
        .buttonStyle(ChipPressStyle())
        .hoverBoost(key, scale: 1.05, lift: 0, glow: 0.1)
        .fixedSize()
        .help(help)
        .accessibilityLabel(help)
        .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .leading)))
    }

    /// 三个胶囊共用的下拉：贴着被点那颗的下沿长出来，缩放进场，整块留在岛里
    private func imageMenuPopover(_ menu: IslandModel.ImageMenu,
                                  anchor: CGRect?,
                                  size: CGSize) -> some View {
        let width = (menu == .detail ? 186 : (menu == .model ? 196 : 150)) * s
        let chip = anchor ?? CGRect(x: 10 * s, y: 28 * s, width: 0, height: 0)
        // 左边缘对齐按钮，靠右时往回缩，别越出岛
        let x = min(max(chip.minX, 8 * s), max(8 * s, size.width - width - 8 * s))
        let y = min(chip.maxY + 5 * s, max(8 * s, size.height - 96 * s))

        return ZStack(alignment: .topLeading) {
            // 背景不压暗，只铺一层看不见的点击区：点空白处收起。
            // 从顶栏下面才开始，三个胶囊本身还能点——再点一下收起，点另一个直接换
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { model.closeImageMenu() }
                .padding(.top, 24 * s)

            ImageOptionMenu(model: model, menu: menu, s: s)
                .offset(x: x, y: y)
                .transition(.asymmetric(
                    insertion: .scale(scale: 0.9, anchor: .topLeading)
                        .combined(with: .opacity)
                        .combined(with: .offset(y: -6 * s)),
                    removal: .scale(scale: 0.97, anchor: .topLeading).combined(with: .opacity)
                ))
        }
        .animation(IslandModel.menuSpring, value: menu)
    }

    /// 图片模式下把模型名换成出图那位，并且能点开换人——
    /// 跟三个参数胶囊同一套下拉，别让人以为模型是写死的
    private var imageChip: some View {
        let open = model.imageMenu == .model
        let hot = HoverState.shared.key == "chat-imodel" || open
        return Button {
            model.toggleImageMenu(.model)
        } label: {
            HStack(spacing: 4 * s) {
                Image(systemName: model.imageModel.symbol)
                    .font(.system(size: 8.5 * s, weight: .semibold))
                    .foregroundColor(model.effectiveAccent.opacity(hot ? 1 : 0.9))
                Text(model.imageModel.chip)
                    .font(.system(size: 11.5 * s, weight: .medium))
                    .foregroundColor(.white.opacity(hot ? 0.95 : 0.86))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 6.5 * s, weight: .bold))
                    .foregroundColor(.white.opacity(open ? 0.6 : 0.35))
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .padding(.horizontal, 8 * s)
            .padding(.vertical, 3 * s)
            .background(Capsule().fill(model.effectiveAccent.opacity(open ? 0.24 : 0.16)))
            .overlay(Capsule().strokeBorder(
                open ? model.effectiveAccent.opacity(0.6) : model.effectiveAccent.opacity(0.35),
                lineWidth: 0.6))
            .contentShape(Capsule())
            .background(GeometryReader { g in
                Color.clear.preference(key: ChipAnchorKey.self,
                                       value: [.model: g.frame(in: .named("chatPanel"))])
            })
        }
        .buttonStyle(.plain)
        .hoverBoost("chat-imodel", scale: 1.05, lift: 0, glow: 0.12)
        .fixedSize()
        .help("\(model.imageModel.title) · 本机 ComfyUI")
        .accessibilityLabel(L("出图模型") + " · " + model.imageModel.title)
    }

    // 自绘下拉浮层：不再整块压暗，菜单像 macOS 一样直接从触发处展开
    private func modelPickerPopover(size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(IslandModel.menuSpring) { model.showModelPicker = false }
                }

            pickerCard(size: size)
                .transition(.asymmetric(
                    insertion: .scale(scale: 0.94, anchor: .topLeading)
                        .combined(with: .opacity)
                        .combined(with: .offset(y: -5 * s)),
                    removal: .scale(scale: 0.98, anchor: .topLeading).combined(with: .opacity)
                ))
        }
    }

    /// 卡片本体：死黑底 + 一圈白细线；正对着模型按钮，从它正下方展开。
    private func pickerCard(size: CGSize) -> some View {
        let anchor = model.pickerAnchor
        let cardW = min(280 * s, max(180 * s, size.width - 24 * s))
        let available = max(140 * s, size.height - 46 * s)
        let measured = model.pickerContentHeight > 1 ? model.pickerContentHeight : 210 * s
        let height = min(max(140 * s, measured + 16 * s), available)
        // 锚点还没量到（第一帧）就先贴左上，量到之后立刻归位
        let ax = anchor == .zero ? 12 * s : anchor.minX
        let ay = anchor == .zero ? 32 * s : anchor.maxY + 5 * s
        let x = max(8 * s, min(ax, size.width - cardW - 8 * s))
        let y = max(8 * s, min(ay, size.height - 120 * s))
        return ScrollView {
            pickerList
                .background(GeometryReader { g in
                    Color.clear.preference(key: PickerContentHeightKey.self,
                                           value: g.size.height)
                })
        }
        .mask(pickerFade)
        .padding(8 * s)
        .frame(width: cardW, height: height)
        .background(
            RoundedRectangle(cornerRadius: 10 * s, style: .continuous)
                .fill(Color(white: 0.012))
        )
        .clipShape(RoundedRectangle(cornerRadius: 10 * s, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10 * s, style: .continuous)
                .strokeBorder(Color.white.opacity(0.30), lineWidth: 0.7 * s)
        )
        .shadow(color: .black.opacity(0.55), radius: 16 * s, y: 6 * s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .offset(x: x, y: y)
        .onPreferenceChange(PickerContentHeightKey.self) { h in
            MainActor.assumeIsolated {
                if abs(model.pickerContentHeight - h) > 0.5 {
                    model.pickerContentHeight = h
                }
            }
        }
    }

    @ViewBuilder
    private var pickerList: some View {
        VStack(alignment: .leading, spacing: 3 * s) {
            pickerSectionTitle("本地模型")
            if model.llamaModels.isEmpty {
                pickerRow(title: L("刷新模型列表"), cloud: false, selected: false) {
                    model.refreshLlamaModels()
                }
            } else {
                ForEach(model.llamaModels, id: \.self) { name in
                    pickerRow(title: name, cloud: false,
                              selected: !model.usingCloudChat && model.llamaModel == name) {
                        model.chooseLocalModel(name)
                    }
                }
            }
            if !model.cloudProviders.isEmpty {
                Divider().padding(.vertical, 2 * s)
                ForEach(model.cloudProviders) { p in
                    let st = model.cloudState(p)
                    pickerSectionTitle(p.name)
                    if p.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        pickerHint(L("还没填 API Key · 去设置里填上"))
                        pickerRow(title: L("去设置填 API Key"), cloud: false, selected: false) {
                            model.showModelPicker = false
                            model.openSettings()
                        }
                    } else if st.models.isEmpty {
                        if st.loading {
                            pickerHint(L("正在从厂商获取模型…"))
                        } else {
                            pickerHint(st.errorText.isEmpty ? L("没拿到模型列表") : st.errorText)
                            pickerRow(title: L("重新获取"), cloud: true, selected: false) {
                                model.refreshCloudModels(p)
                            }
                        }
                    } else {
                        ForEach(st.models, id: \.self) { m in
                            pickerRow(title: m, cloud: true,
                                      selected: model.activeCloudID == p.id && p.model == m) {
                                model.chooseCloudModel(p, m)
                            }
                        }
                    }
                }
            }
        }
    }

    /// 下拉列表底部的渐隐（单独抽出来，避免内联进大 body 把类型检查拖爆）
    private var pickerFade: LinearGradient {
        LinearGradient(stops: [.init(color: .black, location: 0.0),
                               .init(color: .black, location: 0.93),
                               .init(color: .clear, location: 1.0)],
                       startPoint: .top, endPoint: .bottom)
    }

    /// 下拉里的说明行：加载中 / 出错 / 还没填 Key
    private func pickerHint(_ t: String) -> some View {
        Text(t)
            .font(.system(size: 9.5 * s))
            .foregroundColor(.white.opacity(0.45))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6 * s)
            .padding(.vertical, 3 * s)
    }

    private func pickerSectionTitle(_ t: String) -> some View {
        Text(t)
            .font(.system(size: 9 * s, weight: .semibold))
            .foregroundColor(.white.opacity(0.4))
            .padding(.horizontal, 4 * s)
            .padding(.top, 2 * s)
    }

    private func pickerRow(title: String, cloud: Bool, selected: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7 * s) {
                Image(systemName: cloud ? "cloud.fill" : "internaldrive")
                    .font(.system(size: 10 * s))
                    .foregroundColor(.white.opacity(cloud ? 0.45 : 0.4))
                    .frame(width: 14 * s)
                Text(title)
                    .font(.system(size: 11 * s))
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(1)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9 * s, weight: .bold))
                        .foregroundColor(model.effectiveAccent)
                }
            }
            .padding(.horizontal, 6 * s)
            .padding(.vertical, 5 * s)
            .background(
                RoundedRectangle(cornerRadius: 7 * s)
                    .fill(selected ? model.effectiveAccent.opacity(0.14) : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    private func iconButton(_ symbol: String, hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9 * s, weight: .semibold))
                .foregroundColor(.white.opacity(0.45))
                .frame(width: 18 * s, height: 16 * s)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(hint)
    }

    // 修改后端地址
    private var endpointRow: some View {
        HStack(spacing: 6 * s) {
            TextField("http://127.0.0.1:11434", text: endpointBinding)
                .textFieldStyle(.plain)
                .font(.system(size: 9.5 * s, design: .monospaced))
                .foregroundColor(.white.opacity(0.85))
                .padding(.horizontal, 7 * s)
                .padding(.vertical, 4 * s)
                .background(Capsule().fill(Tokens.S.sunken))
                .onSubmit { model.saveEndpoint(model.llamaEndpoint) }

            Button(L("连接")) { model.saveEndpoint(model.llamaEndpoint) }
                .buttonStyle(.plain)
                .font(.system(size: 9.5 * s, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 9 * s)
                .padding(.vertical, 4 * s)
                .background(Capsule().fill(model.effectiveAccent.opacity(0.32)))
        }
    }

    // MARK: 图片模式（本机出图）

    /// 竖图卡片的宽度：9:16 立在对话区里，宽度 100 正好不顶满高度
    private var imageCardWidth: CGFloat { 100 * s }

    /// 长边固定，短边按画幅收——换比例时卡片大小不会忽大忽小得没谱
    private func imageCardBox(_ aspect: CGFloat) -> CGSize {
        let long: CGFloat = 232 * s
        if aspect >= 1 { return CGSize(width: long, height: long / aspect) }
        return CGSize(width: long * aspect, height: long)
    }

    private var imageConversation: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 9 * s) {
                    ForEach(model.imageTurns) { turn in
                        imageTurnRow(turn).id(turn.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2 * s)
            }
            .overlay {
                if model.imageTurns.isEmpty { imageEmptyHint }
            }
            .onChange(of: model.imageTurns.count) { _, _ in
                guard let last = model.imageTurns.last else { return }
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
        .padding(.horizontal, 8 * s)
        .padding(.vertical, 6 * s)
        .background(
            RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                .fill(Color.white.opacity(0.04))
        )
    }

    private func imageTurnRow(_ turn: IslandModel.ImageTurn) -> some View {
        VStack(alignment: .leading, spacing: 5 * s) {
            HStack {
                Spacer(minLength: 26 * s)
                Text(turn.prompt)
                    .font(.system(size: 11 * s))
                    .foregroundColor(.white.opacity(0.92))
                    .padding(.horizontal, 9 * s)
                    .padding(.vertical, 5 * s)
                    .background(
                        RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                            .fill(model.effectiveAccent.opacity(0.20))
                    )
            }

            HStack(alignment: .top) {
                if let path = turn.path {
                    imageResultCard(path: path, aspect: turn.aspect)
                } else if let failed = turn.failed {
                    imageFailCard(turn, reason: failed)
                } else {
                    imageProgressCard(turn)
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// 生成中外壳：照 ChatGPT 出图那一段的状态卡做——左上角是不断换词的短语，
    /// 中间一整片点阵从中心向外点亮，右下角一枚「42%」小胶囊，没有进度条也没有转圈。
    private func imageProgressCard(_ turn: IslandModel.ImageTurn) -> some View {
        let pct = min(1, max(0, model.imageProgress))
        let box = imageCardBox(turn.aspect)
        // 顶部让给状态文字的那一条：点阵铺满整张卡，只有这一条不带点
        let textBand = 34 * s
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 14 * s, style: .continuous)
                .fill(Color(white: 0.030))
                .overlay(
                    // 深黑底，只留一点点从右上角漫下去的微光，不是死黑也不糊点
                    RoundedRectangle(cornerRadius: 14 * s, style: .continuous)
                        .fill(LinearGradient(colors: [Color.white.opacity(0.055), Color.white.opacity(0.012), .clear],
                                             startPoint: .topTrailing, endPoint: .bottomLeading))
                )

            // 点阵铺满整幅卡片，一直顶到圆角边上——成片接管时尺寸完全一致，接缝看不出来。
            // 顶部用一层渐变把点擦掉，文字压在自己干净的底上，点不压字。
            DotMatrixProgress(progress: DotMatrixProgress.coverage(progress: pct),
                              tint: model.effectiveAccent)
                .frame(width: box.width, height: box.height)
                .mask(
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .clear, location: max(0.001, (textBand - 10 * s) / box.height)),
                        .init(color: .white, location: min(0.999, textBand / box.height))
                    ], startPoint: .top, endPoint: .bottom)
                )
                .overlay(alignment: .top) {
                    // 文字底下垫一层极淡的黑，压住从下面透上来的光点
                    LinearGradient(colors: [Color(white: 0.030).opacity(0.96), .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: textBand * 1.05)
                        .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: 14 * s, style: .continuous))

            VStack(alignment: .leading, spacing: 0) {
                LiveStatusLine(progress: pct, modelName: turn.model.chip,
                               steps: turn.steps, startedAt: turn.startedAt, scale: s)
                    .frame(height: textBand - 10 * s, alignment: .top)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11 * s)
            .padding(.top, 10 * s)

            PercentPill(percent: DotMatrixProgress.displayedPercent(pct), scale: s,
                        onDark: true)
                .padding(.trailing, 9 * s)
                .padding(.bottom, 9 * s)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
        .frame(width: box.width, height: box.height)
        .overlay(
            RoundedRectangle(cornerRadius: 14 * s, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.7)
        )
        .shadow(color: .black.opacity(0.35), radius: 6 * s, y: 2 * s)
        .animation(.easeInOut(duration: 0.3), value: pct)
    }

    private func imageResultCard(path: String, aspect: CGFloat) -> some View {
        let box = imageCardBox(aspect)
        return Group {
            if FileManager.default.fileExists(atPath: path) {
                RevealImage(path: path, box: box)
                    .clipShape(RoundedRectangle(cornerRadius: 14 * s, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14 * s, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.7)
                    )
                    .shadow(color: .black.opacity(0.45), radius: 8 * s, y: 3 * s)
                    .onTapGesture {
                        NSWorkspace.shared.open(URL(fileURLWithPath: path))
                    }
                    .help(L("点开看原图"))
            } else {
                imageFailCardText(L("图片文件不在了"))
            }
        }
    }

    private func imageFailCard(_ turn: IslandModel.ImageTurn, reason: String) -> some View {
        VStack(alignment: .leading, spacing: 5 * s) {
            imageFailCardText(reason)
            Button { model.retryImageGen(turn) } label: {
                HStack(spacing: 3 * s) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 8.5 * s, weight: .semibold))
                    Text(L("重试"))
                        .font(.system(size: 9.5 * s, weight: .medium))
                }
                .foregroundColor(.white.opacity(0.75))
                .padding(.horizontal, 8 * s)
                .padding(.vertical, 3.5 * s)
                .background(Capsule().fill(Color.white.opacity(0.10)))
            }
            .buttonStyle(.plain)
        }
    }

    private func imageFailCardText(_ text: String) -> some View {
        HStack(spacing: 5 * s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 9 * s))
                .foregroundColor(Color(red: 1.0, green: 0.6, blue: 0.3))
            Text(text)
                .font(.system(size: 10 * s))
                .foregroundColor(.white.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 9 * s)
        .padding(.vertical, 6 * s)
        .background(
            RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                .fill(Color.white.opacity(0.055))
        )
    }

    private var imageEmptyHint: some View {
        VStack(spacing: 7 * s) {
            Image(systemName: "photo.stack")
                .font(.system(size: 15 * s, weight: .medium))
                .foregroundColor(.white.opacity(Tokens.A.tertiary))

            Text(L("描述一张图"))
                .font(.system(size: Tokens.FS.title * s, weight: .semibold))
                .foregroundColor(.white.opacity(Tokens.A.primary))

            Text("\(model.imageRatio.rawValue) · \(model.imagePixelSize.width)×\(model.imagePixelSize.height) · FLUX 3 Klein")
                .font(.system(size: Tokens.FS.caption * s))
                .foregroundColor(.white.opacity(Tokens.A.tertiary))
                .lineLimit(1)
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 10 * s)
    }

    // MARK: 视频模式（本机出片）

    /// 片子卡片的框：跟图片一样长边钉死，按画幅算另一条边
    private func videoCardBox(_ aspect: CGFloat) -> CGSize {
        let long: CGFloat = 232 * s
        if aspect >= 1 { return CGSize(width: long, height: long / aspect) }
        return CGSize(width: long * aspect, height: long)
    }

    /// 后端切换：LTX-2 int4（质量）↔ FastMetal 5B（草稿）
    private var videoBackendChip: some View {
        let hot = HoverState.shared.key == "chat-videobackend"
        return Button {
            withAnimation(IslandModel.menuSpring) {
                model.videoBackend = model.videoBackend == .ltx ? .fast : .ltx
            }
        } label: {
            HStack(spacing: 3.5 * s) {
                Image(systemName: "film.stack")
                    .font(.system(size: 8.5 * s, weight: .semibold))
                Text(model.videoBackend.chip)
                    .font(.system(size: 9.5 * s, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(.white.opacity(hot ? 0.9 : 0.62))
            .padding(.horizontal, 7 * s)
            .frame(height: 20 * s)
            .background(Capsule().fill(Color.white.opacity(hot ? 0.16 : 0.09)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.6))
        }
        .buttonStyle(IslandPressStyle(scale: 0.96))
        .fixedSize()
        .hoverBoost("chat-videobackend", scale: 1.04, lift: 0, glow: 0.12)
        .help(model.videoBackend.hint)
        .accessibilityLabel(L("视频模型") + " · " + model.videoBackend.chip)
    }

    /// 视频画幅：跟图片那颗同一套胶囊，只是选项按片的比例来
    private var videoRatioChip: some View {
        imageOptionChip("crop", text: model.videoRatio.rawValue,
                        help: "\(L("画幅")) \(model.videoRatio.rawValue)",
                        key: "chat-vratio", menu: .vratio) {
            model.toggleImageMenu(.vratio)
        }
    }

    /// 视频档位：三档，数字就是真实出片尺寸
    private var videoTierChip: some View {
        let px = model.videoPixelSize
        return imageOptionChip("square.grid.3x3", text: L(model.videoTier.rawValue),
                               help: "\(L("分辨率")) \(px.width)×\(px.height)",
                               key: "chat-vsize", menu: .vsize) {
            model.toggleImageMenu(.vsize)
        }
    }

    private var videoConversation: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10 * s) {
                    ForEach(model.videoTurns) { turn in
                        videoTurnRow(turn).id(turn.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2 * s)
            }
            .overlay {
                if model.videoTurns.isEmpty { videoEmptyHint }
            }
            .onChange(of: model.videoTurns.count) { _, _ in
                guard let last = model.videoTurns.last else { return }
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
        .padding(.horizontal, 8 * s)
        .padding(.vertical, 6 * s)
        .background(
            RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                .fill(Color.white.opacity(0.04))
        )
        .clipShape(RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous))
    }

    private func videoTurnRow(_ turn: IslandModel.VideoTurn) -> some View {
        VStack(alignment: .leading, spacing: 6 * s) {
            HStack(alignment: .top, spacing: 5 * s) {
                Image(systemName: "movieclapper")
                    .font(.system(size: 9 * s, weight: .medium))
                    .foregroundColor(.white.opacity(0.35))
                    .padding(.top, 1 * s)
                Text(turn.prompt)
                    .font(.system(size: 10.5 * s))
                    .foregroundColor(.white.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let path = turn.path {
                videoResultCard(path: path, aspect: turn.aspect)
            } else if let reason = turn.failed {
                VStack(alignment: .leading, spacing: 5 * s) {
                    imageFailCardText(reason)
                    Button { model.retryVideoGen(turn) } label: {
                        HStack(spacing: 3 * s) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 8.5 * s, weight: .semibold))
                            Text(L("重试"))
                                .font(.system(size: 9.5 * s, weight: .medium))
                        }
                        .foregroundColor(.white.opacity(0.75))
                        .padding(.horizontal, 8 * s)
                        .padding(.vertical, 3.5 * s)
                        .background(Capsule().fill(Color.white.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                }
            } else {
                videoProgressCard(turn)
            }

            Text("\(turn.width)×\(turn.height) · \(turn.frames)帧 · \(String(format: "%.1f", turn.seconds))s · \(turn.backend.chip)")
                .font(.system(size: 8.5 * s))
                .foregroundColor(.white.opacity(0.30))
                .lineLimit(1)
        }
    }

    /// 没出完时的进度卡：跟自己出图那张同一套点阵，别另造一种视觉
    private func videoProgressCard(_ turn: IslandModel.VideoTurn) -> some View {
        let box = videoCardBox(turn.aspect)
        let pct = model.videoProgress
        return ZStack {
            RoundedRectangle(cornerRadius: 14 * s, style: .continuous)
                .fill(Color(white: 0.030))
                .overlay(
                    RoundedRectangle(cornerRadius: 14 * s, style: .continuous)
                        .fill(LinearGradient(colors: [Color.white.opacity(0.055), Color.white.opacity(0.012), .clear],
                                             startPoint: .topTrailing, endPoint: .bottomLeading))
                )

            DotMatrixProgress(progress: DotMatrixProgress.coverage(progress: pct),
                              tint: model.effectiveAccent)
                .frame(width: box.width, height: box.height)
                .clipShape(RoundedRectangle(cornerRadius: 14 * s, style: .continuous))

            VStack(alignment: .leading, spacing: 0) {
                LiveStatusLine(progress: pct, modelName: turn.backend.chip,
                               steps: 24, startedAt: turn.startedAt, scale: s)
                    .frame(maxHeight: .infinity, alignment: .top)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11 * s)
            .padding(.top, 10 * s)

            PercentPill(percent: DotMatrixProgress.displayedPercent(pct), scale: s, onDark: true)
                .padding(.trailing, 9 * s)
                .padding(.bottom, 9 * s)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
        .frame(width: box.width, height: box.height)
        .overlay(
            RoundedRectangle(cornerRadius: 14 * s, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.7)
        )
        .animation(.easeInOut(duration: 0.3), value: pct)
    }

    /// 成片卡：岛内直接循环播放，静音；点一下用系统播放器打开
    private func videoResultCard(path: String, aspect: CGFloat) -> some View {
        let box = videoCardBox(aspect)
        return Group {
            if FileManager.default.fileExists(atPath: path) {
                IslandVideoView(path: path)
                    .frame(width: box.width, height: box.height)
                    .clipShape(RoundedRectangle(cornerRadius: 14 * s, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14 * s, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.7)
                    )
                    .overlay(alignment: .bottomLeading) {
                        Image(systemName: "speaker.slash.fill")
                            .font(.system(size: 7.5 * s, weight: .semibold))
                            .foregroundColor(.white.opacity(0.55))
                            .padding(4 * s)
                            .background(Circle().fill(Color.black.opacity(0.35)))
                            .padding(6 * s)
                    }
                    .shadow(color: .black.opacity(0.45), radius: 8 * s, y: 3 * s)
                    .onTapGesture {
                        NSWorkspace.shared.open(URL(fileURLWithPath: path))
                    }
                    .help(L("点开看原片（带声音）"))
            } else {
                imageFailCardText(L("视频文件不在了"))
            }
        }
    }

    private var videoEmptyHint: some View {
        VStack(spacing: 7 * s) {
            Image(systemName: "movieclapper")
                .font(.system(size: 15 * s, weight: .medium))
                .foregroundColor(.white.opacity(Tokens.A.tertiary))

            Text(L("描述一段画面"))
                .font(.system(size: Tokens.FS.title * s, weight: .semibold))
                .foregroundColor(.white.opacity(Tokens.A.primary))

            Text("\(model.videoRatio.rawValue) · \(model.videoPixelSize.width)×\(model.videoPixelSize.height) · \(model.videoBackend.chip)")
                .font(.system(size: Tokens.FS.caption * s))
                .foregroundColor(.white.opacity(Tokens.A.tertiary))
                .lineLimit(1)
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 10 * s)
    }

    // 对话记录
    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.chatTurns.enumerated()), id: \.element.id) { index, turn in
                        let previousRole = index > 0 ? model.chatTurns[index - 1].role : nil
                        let nextRole = index + 1 < model.chatTurns.count ? model.chatTurns[index + 1].role : nil
                        bubble(turn, isGroupEnd: nextRole != turn.role)
                            .padding(.top, index == 0 ? 0 : (previousRole == turn.role ? 2 * s : 9 * s))
                            .id(turn.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2 * s)
            }
            .overlay {
                if model.chatTurns.isEmpty { emptyHint }
            }
            .onChange(of: model.chatTurns.count) { _, _ in follow(proxy) }
            .onChange(of: model.chatTurns.last?.text) { _, _ in followStream(proxy) }
            .onChange(of: model.chatTurns.last?.thought) { _, _ in followStream(proxy) }
            .onChange(of: model.chatBusy) { _, busy in
                if !busy { follow(proxy) }
            }
        }
        .onDrop(of: [.image], isTargeted: $model.dropImagesInside) { providers in
            model.addImages(from: providers)
            return true
        }
        .overlay {
            if model.dropImagesInside {
                RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                    .strokeBorder(model.effectiveAccent.opacity(0.85), style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                    .background(
                        RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                            .fill(model.effectiveAccent.opacity(0.10))
                    )
                    .overlay(
                        Text(L("松手就加进待发送"))
                            .font(.system(size: 10 * s, weight: .medium))
                            .foregroundColor(.white.opacity(0.9))
                    )
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 8 * s)
        .padding(.vertical, 6 * s)
    }

    private func follow(_ proxy: ScrollViewProxy, animated: Bool = true) {
        guard let last = model.chatTurns.last else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.15)) {
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        }
    }

    /// 流式输出时不用动画逐字追底：节流 + 直接定位，结束后再由 chatBusy 补一次平滑到底。
    private func followStream(_ proxy: ScrollViewProxy) {
        let now = Date.timeIntervalSinceReferenceDate
        guard now - Self.lastStreamFollow >= 0.1 else { return }
        Self.lastStreamFollow = now
        follow(proxy, animated: false)
    }

    private var emptyHint: some View {
        VStack(spacing: 7 * s) {
            Image(systemName: "sparkles")
                .font(.system(size: 15 * s, weight: .medium))
                .foregroundColor(.white.opacity(Tokens.A.tertiary))

            Text(model.llamaError == nil ? L("我们要构建什么？") : L("连不上后端"))
                .font(.system(size: Tokens.FS.title * s, weight: .semibold))
                .foregroundColor(.white.opacity(model.llamaError == nil ? Tokens.A.primary : 0.9))

            Text(model.llamaConnected
                 ? "\(model.llamaModels.count) 个模型 · 直连本机"
                 : (model.llamaError ?? model.llamaEndpoint))
                .font(.system(size: Tokens.FS.caption * s))
                .foregroundColor(.white.opacity(Tokens.A.tertiary))
                .lineLimit(1)

        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 10 * s)
    }

    @ViewBuilder
    private func bubble(_ turn: IslandModel.ChatTurn, isGroupEnd: Bool) -> some View {
        let bubbleRadius = 15 * s
        let groupedCornerRadius = 5 * s
        if turn.role == "user" {
            HStack {
                Spacer(minLength: 38 * s)
                VStack(alignment: .trailing, spacing: 3 * s) {
                    if !turn.images.isEmpty {
                        HStack(spacing: 3 * s) {
                            ForEach(turn.images.prefix(3), id: \.self) { data in
                                if let img = ChatImage.thumbnail(data, size: 84 * s) {
                                    Image(nsImage: img)
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                        .frame(width: 84 * s, height: 84 * s)
                                        .clipShape(RoundedRectangle(cornerRadius: 8 * s, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
                                        .shadow(color: .black.opacity(0.3), radius: 3 * s, y: 1 * s)
                                }
                            }
                        }
                    }
                    Text(turn.text)
                        .font(.system(size: 11.5 * s))
                        .foregroundColor(Color.black.opacity(0.88))
                        .padding(.horizontal, 10 * s)
                        .padding(.vertical, 6.5 * s)
                        .background(
                            UnevenRoundedRectangle(
                                topLeadingRadius: bubbleRadius,
                                bottomLeadingRadius: bubbleRadius,
                                bottomTrailingRadius: isGroupEnd ? groupedCornerRadius : bubbleRadius,
                                topTrailingRadius: bubbleRadius,
                                style: .continuous
                            )
                            .fill(Color.white)
                        )
                }
            }
        } else {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 6 * s) {
                    Text(turn.text.isEmpty ? AttributedString(thinkingTail(turn.thought)) : richText(turn.text))
                        .font(.system(size: turn.text.isEmpty ? 10.5 * s : 11.5 * s))
                        .foregroundColor(turn.text.isEmpty ? .white.opacity(0.46) : .white.opacity(0.86))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)

                    if turn.failed, model.chatCanRetry, turn.id == model.chatTurns.last?.id {
                        Button { model.retryLast() } label: {
                            HStack(spacing: 3 * s) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 8.5 * s, weight: .semibold))
                                Text(L("重试"))
                                    .font(.system(size: 9.5 * s, weight: .medium))
                            }
                            .foregroundColor(.white.opacity(0.72))
                            .padding(.horizontal, 8 * s)
                            .padding(.vertical, 3.5 * s)
                            .background(Capsule().fill(Color.white.opacity(0.10)))
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 1 * s)
                    }
                }
                .padding(.horizontal, 10 * s)
                .padding(.vertical, 7.5 * s)
                .background(
                    UnevenRoundedRectangle(
                        topLeadingRadius: bubbleRadius,
                        bottomLeadingRadius: isGroupEnd ? groupedCornerRadius : bubbleRadius,
                        bottomTrailingRadius: bubbleRadius,
                        topTrailingRadius: bubbleRadius,
                        style: .continuous
                    )
                    .fill(Color(white: turn.failed ? 0.145 : 0.105))
                )
                .overlay(
                    UnevenRoundedRectangle(
                        topLeadingRadius: bubbleRadius,
                        bottomLeadingRadius: isGroupEnd ? groupedCornerRadius : bubbleRadius,
                        bottomTrailingRadius: bubbleRadius,
                        topTrailingRadius: bubbleRadius,
                        style: .continuous
                    )
                    .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.6)
                )

                Spacer(minLength: 30 * s)
            }
        }
    }

    /// 模型常输出 **加粗** / `代码` 这类 Markdown：渲染成真实样式，而不是把星号直接画出来
    private func richText(_ raw: String) -> AttributedString {
        if let cached = ChatRichTextCache.shared.value(for: raw) { return cached }
        let opts = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        let parsed = (try? AttributedString(markdown: raw, options: opts)) ?? AttributedString(raw)
        ChatRichTextCache.shared.store(parsed, for: raw)
        return parsed
    }

    /// 思考过程只留最后几行，避免撑满面板
    private func thinkingTail(_ thought: String) -> String {
        let trimmed = thought.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "思考中…" }
        let lines = trimmed.components(separatedBy: .newlines).filter { !$0.isEmpty }
        let tail = lines.suffix(3).joined(separator: "\n")
        return "思考中…\n" + String(tail.suffix(180))
    }

    // 附件菜单：选本地图 / 用剪贴板里的图
    private var attachMenuRow: some View {
        VStack(spacing: 1 * s) {
            attachItem(icon: "photo.on.rectangle.angled",
                       title: L("选择图片…（最多 3 张）"),
                       enabled: true) { model.pickImageFiles() }
            attachItem(icon: "doc.on.clipboard",
                       title: model.clipboardHasImage ? L("用剪贴板里的图") : L("剪贴板里没有图片"),
                       enabled: model.clipboardHasImage) { model.attachFromPasteboard() }
        }
        .padding(4 * s)
        .background(
            RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                .fill(Tokens.S.floating)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                .strokeBorder(Tokens.S.stroke, lineWidth: 0.6)
        )
        .frame(maxWidth: .infinity, alignment: .trailing)
        .transition(.asymmetric(
            insertion: .scale(scale: 0.94, anchor: .bottomTrailing)
                .combined(with: .opacity)
                .combined(with: .offset(y: 5 * s)),
            removal: .opacity
        ))
    }

    private func attachItem(icon: String, title: String, enabled: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6 * s) {
                Image(systemName: icon)
                    .font(.system(size: 9.5 * s))
                    .foregroundColor(.white.opacity(enabled ? 0.5 : 0.2))
                    .frame(width: 13 * s)
                Text(title)
                    .font(.system(size: 10 * s))
                    .foregroundColor(.white.opacity(enabled ? 0.8 : 0.25))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6 * s)
            .padding(.vertical, 4 * s)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    // 待发送的图片缩略条
    private var pendingImagesRow: some View {
        HStack(spacing: 5 * s) {
            ForEach(Array(model.pendingImages.enumerated()), id: \.offset) { idx, data in
                ZStack(alignment: .topTrailing) {
                    if let img = ChatImage.thumbnail(data, size: 34 * s) {
                        Image(nsImage: img)
                            .resizable()
                            .frame(width: 34 * s, height: 34 * s)
                            .clipShape(RoundedRectangle(cornerRadius: 6 * s, style: .continuous))
                    }
                    Button { model.removePendingImage(idx) } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 9 * s))
                            .foregroundColor(.white.opacity(0.92))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("移除图片"))
                    .offset(x: 3 * s, y: -3 * s)
                }
            }
            Text(model.followUpsLoading ? L("正在想追问…") : L("发送时一起带上"))
                .font(.system(size: 9 * s))
                .foregroundColor(.white.opacity(0.3))
            Spacer(minLength: 0)
        }
    }

    private func noticeRow(_ text: String) -> some View {
        HStack(spacing: 4 * s) {
            Image(systemName: "sparkles")
                .font(.system(size: 8 * s))
                .foregroundColor(model.effectiveAccent.opacity(0.75))
            Text(text)
                .font(.system(size: 9 * s))
                .foregroundColor(.white.opacity(0.42))
            Spacer(minLength: 0)
        }
        .frame(height: 14 * s)
    }

    private var followUpsLoadingRow: some View {
        HStack(spacing: 4 * s) {
            Image(systemName: "arrow.turn.down.right")
                .font(.system(size: 8 * s, weight: .semibold))
                .foregroundColor(.white.opacity(0.18))
            Text(L("正在想你可能想问的…"))
                .font(.system(size: 9 * s))
                .foregroundColor(.white.opacity(0.26))
            Spacer(minLength: 0)
        }
        .frame(height: 24 * s)
    }

    // 回复落地后自动生成的追问
    private var followUpRow: some View {
        HStack(spacing: 4 * s) {
            Image(systemName: "arrow.turn.down.right")
                .font(.system(size: 8 * s, weight: .semibold))
                .foregroundColor(.white.opacity(0.25))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4 * s) {
                    ForEach(model.followUps, id: \.self) { q in
                        Button { model.sendFollowUp(q) } label: {
                            Text(q)
                                .font(.system(size: 9.5 * s, weight: .medium))
                                .foregroundColor(.white.opacity(0.72))
                                .lineLimit(1)
                                .padding(.horizontal, 8 * s)
                                .frame(height: 22 * s)
                                .background(Capsule().fill(Color.white.opacity(0.07)))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(height: 24 * s)
    }

    // 参考图条：只在这种「改这张」的模式下出现，缩略图 + 文件名 + 撤回
    private var imageRefRow: some View {
        HStack(spacing: 6 * s) {
            Group {
                if let path = model.imageRefPath, let img = NSImage(contentsOfFile: path) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 10 * s))
                        .foregroundColor(.white.opacity(0.4))
                }
            }
            .frame(width: 26 * s, height: 26 * s)
            .clipShape(RoundedRectangle(cornerRadius: 6 * s, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6 * s, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.6))

            VStack(alignment: .leading, spacing: 0.5 * s) {
                Text(L("参考图"))
                    .font(.system(size: 9.5 * s, weight: .medium))
                    .foregroundColor(.white.opacity(0.8))
                Text((model.imageRefPath as NSString?)?.lastPathComponent ?? "")
                    .font(.system(size: 8 * s, design: .monospaced))
                    .foregroundColor(.white.opacity(0.35))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4 * s)

            if let last = model.lastImagePath, last != model.imageRefPath {
                Button {
                    model.useLastImageAsReference()
                } label: {
                    Text(L("用上一张"))
                        .font(.system(size: 8.5 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.7))
                        .padding(.horizontal, 6 * s)
                        .frame(height: 18 * s)
                        .background(Capsule().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .hoverBoost("imref-last", scale: 1.04, lift: 0, glow: 0.1)
                .help(L("把上一张成片接进来继续改"))
            }

            Button {
                model.clearImageReference()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8 * s, weight: .bold))
                    .foregroundColor(.white.opacity(0.5))
                    .frame(width: 18 * s, height: 18 * s)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverBoost("imref-clear", scale: 1.1, lift: 0, glow: 0.15)
            .accessibilityLabel(L("取消参考图"))
        }
        .padding(.horizontal, 7 * s)
        .padding(.vertical, 4 * s)
        .background(RoundedRectangle(cornerRadius: 9 * s, style: .continuous)
            .fill(Color.white.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 9 * s, style: .continuous)
            .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.6))
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    // 审批卡：一句话摘要 + 取消/同意。完整单子仍落盘，但不再往聊天里贴路径
    private func agentQuestionBar(_ question: AgentQuestionRequest) -> some View {
        VStack(alignment: .leading, spacing: 7 * s) {
            HStack(spacing: 5 * s) {
                Image(systemName: "questionmark.bubble.fill")
                    .font(.system(size: 10 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.72))
                Text(L(question.title))
                    .font(.system(size: 10 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.82))
                Spacer(minLength: 0)
                Button {
                    model.cancelAgentQuestion()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8 * s, weight: .bold))
                        .foregroundColor(.white.opacity(0.42))
                        .frame(width: 18 * s, height: 18 * s)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("取消回答"))
            }

            Text(question.question)
                .font(.system(size: 10.5 * s, weight: .medium))
                .foregroundColor(.white.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if !question.options.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5 * s) {
                        ForEach(Array(question.options.enumerated()), id: \.offset) { _, option in
                            Button {
                                model.answerAgentQuestion(option)
                            } label: {
                                Text(option)
                                    .font(.system(size: 9.5 * s, weight: .medium))
                                    .lineLimit(1)
                                    .padding(.horizontal, 8 * s)
                                    .frame(height: 21 * s)
                                    .background(Capsule().fill(Color.white.opacity(0.09)))
                                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.16),
                                                                    lineWidth: 0.6))
                                    .foregroundColor(.white.opacity(0.88))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Text(L("也可以直接在下面输入框回答，回车发送"))
                .font(.system(size: 8.5 * s))
                .foregroundColor(.white.opacity(0.34))
        }
        .padding(.horizontal, 10 * s)
        .padding(.vertical, 8 * s)
        .background(RoundedRectangle(cornerRadius: 12 * s, style: .continuous)
            .fill(Color(white: 0.115)))
        .overlay(RoundedRectangle(cornerRadius: 12 * s, style: .continuous)
            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6))
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private var approvalBar: some View {
        VStack(alignment: .leading, spacing: 7 * s) {
            HStack(spacing: 5 * s) {
                Image(systemName: hasIrreversibleStep ? "exclamationmark.octagon.fill" : "hand.raised.fill")
                    .font(.system(size: 9 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.86))
                Text(L("要我动手？"))
                    .font(.system(size: 9.5 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.55))
                if hasIrreversibleStep {
                    Text(L("不可逆"))
                        .font(.system(size: 8.5 * s, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 5 * s)
                        .frame(height: 15 * s)
                        .background(Capsule().fill(Color.white.opacity(0.16)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.5))
                }
                Spacer(minLength: 0)
                if model.approvalBriefLoading && model.approvalBrief == nil {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.55)
                        .tint(.white.opacity(0.72))
                        .frame(width: 12 * s, height: 12 * s)
                }
            }

            // 固定的「动作 + 参数」行：命令和路径逐字来自审批单，模型摘要只做陪衬
            VStack(alignment: .leading, spacing: 2 * s) {
                ForEach(Array(approvalLines.lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 10.5 * s, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if approvalLines.more > 0 {
                    Text(L("另有 \(approvalLines.more) 步"))
                        .font(.system(size: 8.5 * s))
                        .foregroundColor(.white.opacity(0.35))
                }
            }
            .padding(.horizontal, 7 * s)
            .padding(.vertical, 5 * s)
            .background(RoundedRectangle(cornerRadius: 7 * s, style: .continuous)
                .fill(Color.white.opacity(0.05)))

            if let detail = model.approvalDetail?
                .trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 8.8 * s, weight: .regular, design: .monospaced))
                    .foregroundColor(.white.opacity(0.72))
                    .lineLimit(7)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 7 * s)
                    .padding(.vertical, 5 * s)
                    .background(RoundedRectangle(cornerRadius: 7 * s, style: .continuous)
                        .fill(Color.black.opacity(0.22)))
                    .overlay(RoundedRectangle(cornerRadius: 7 * s, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
            }

            Text(model.approvalBrief ?? L("共 \(model.pendingApproval.count) 步操作，等你点头"))
                .font(.system(size: 10 * s, weight: .regular))
                .foregroundColor(.white.opacity(0.45))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 5 * s) {
                Button {
                    model.cancelFromIsland()
                } label: {
                    Text(L("拒绝"))
                        .font(.system(size: 10 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.78))
                        .frame(width: 48 * s, height: 22 * s)
                        .background(Capsule().fill(Color.white.opacity(0.09)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6))
                }
                .buttonStyle(.plain)
                .hoverBoost("approval-cancel", scale: 1.03, lift: 0, glow: 0.2)

                Button {
                    model.approveFromIsland()
                } label: {
                    Text(L("批准一次"))
                        .font(.system(size: 10 * s, weight: .bold))
                        .foregroundColor(.black)
                        .frame(width: 58 * s, height: 22 * s)
                        .background(Capsule().fill(Color.white))
                }
                .buttonStyle(.plain)
                .hoverBoost("approval-ok", scale: 1.03, lift: 0, glow: 0.12)

                Button {
                    model.approveFromIsland(remember: true)
                } label: {
                    Text(L("本会话允许"))
                        .font(.system(size: 9.5 * s, weight: .semibold))
                        .foregroundColor(.white.opacity(0.88))
                        .frame(width: 70 * s, height: 22 * s)
                        .background(Capsule().fill(Color.white.opacity(0.10)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.6))
                }
                .buttonStyle(.plain)
                .hoverBoost("approval-always", scale: 1.02, lift: 0, glow: 0.08)

                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 10 * s)
        .padding(.vertical, 8 * s)
        .background(RoundedRectangle(cornerRadius: 12 * s, style: .continuous)
            .fill(Color(white: 0.115)))
        .overlay(RoundedRectangle(cornerRadius: 12 * s, style: .continuous)
            .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private var hasIrreversibleStep: Bool {
        !model.pendingApproval.isEmpty && model.pendingApproval.contains { $0.needsApproval }
    }

    /// 动作行：纯规则拼，和摘要模型互不影响
    private var approvalLines: (lines: [String], more: Int) {
        ApprovalText.lines(for: ApprovalBrief.actions(model.pendingApproval))
    }

    private var trimmedDraftEmpty: Bool {
        model.chatDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 最后一条回复的正文（朗读按钮用；思考中/失败的空气泡不算）
    private var lastAnswerText: String {
        guard let last = model.chatTurns.last, last.role == "assistant", !last.failed else { return "" }
        return last.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var inputPlaceholder: String {
        if dictation.recording || model.spaceDictating { return L("正在听写… 松开空格结束") }
        if let message = dictation.message, !message.isEmpty { return message }
        if model.imageMode {
            return model.imageRefPath == nil ? L("描述画面… 回车出图") : L("要改哪里… 回车改图")
        }
        if model.codingMode { return L("描述要改什么… 回车执行") }
        if model.videoMode { return L("描述一个镜头… 回车出片") }
        if model.pendingAgentQuestion != nil { return L("回答它的问题… 回车发送") }
        return L("问点什么… 回车发送")
    }

    private var inputBorderColor: Color {
        if dictation.recording || model.spaceDictating { return dictationTint.opacity(0.45) }
        if model.imageMode { return model.effectiveAccent.opacity(0.32) }
        if model.videoMode { return model.effectiveAccent.opacity(0.32) }
        if model.codingMode { return model.effectiveAccent.opacity(0.28) }
        return Tokens.S.stroke
    }

    // 输入行
    private var inputRow: some View {
        HStack(spacing: 6 * s) {
            // 图片模式下这颗按钮换了含义：不再是「发给 AI 看」，而是「拿它当底图来改」
            if model.imageMode {
                Button {
                    model.pickImageReference()
                } label: {
                    Image(systemName: model.imageRefPath == nil ? "photo.badge.plus" : "photo.badge.checkmark")
                        .font(.system(size: 11 * s, weight: .semibold))
                        .foregroundColor(model.imageRefPath == nil ? .white.opacity(0.45) : model.effectiveAccent)
                        .frame(width: 22 * s, height: 24 * s)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverBoost("chat-imgref", scale: 1.10, lift: 0, glow: 0.2)
                .help(L("挑一张图来改（编辑）"))
                .accessibilityLabel(L("参考图"))
            } else {
                Button {
                    withAnimation(IslandModel.menuSpring) { model.showAttachMenu.toggle() }
                } label: {
                    Image(systemName: model.pendingImages.isEmpty ? "photo" : "photo.badge.checkmark")
                        .font(.system(size: 11 * s, weight: .semibold))
                        .foregroundColor(model.pendingImages.isEmpty ? .white.opacity(0.45) : model.effectiveAccent)
                        .frame(width: 22 * s, height: 24 * s)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverBoost("chat-attach", scale: 1.10, lift: 0, glow: 0.2)
                .help("发图片给 AI")
                .accessibilityLabel(L("发图片给 AI"))
            }

            // 取屏：点一下岛缩回去，鼠标变十字框一块画面，松手就连图带回来
            if !model.codingMode && !model.imageMode {
                Button {
                    model.captureScreenRegion()
                } label: {
                    Image(systemName: model.regionSelecting ? "viewfinder.circle.fill" : "viewfinder")
                        .font(.system(size: 11 * s, weight: .semibold))
                        .foregroundColor(model.regionSelecting ? model.effectiveAccent : .white.opacity(0.45))
                        .frame(width: 20 * s, height: 24 * s)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverBoost("chat-screen", scale: 1.10, lift: 0, glow: 0.2)
                .help(L("框选屏幕上的一块发给 AI"))
                .accessibilityLabel(L("框选屏幕"))
            }

            TextField("", text: draftBinding)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5 * s))
                .foregroundColor(.white)
                .padding(.horizontal, 9 * s)
                .padding(.vertical, 5 * s)
                .overlay(alignment: .leading) {
                    if model.chatDraft.isEmpty {
                        Text(inputPlaceholder)
                            .font(.system(size: Tokens.FS.strong * s))
                            .foregroundColor(.white.opacity(Tokens.A.faint))
                            .padding(.leading, 9 * s)
                            .allowsHitTesting(false)
                    }
                }
                .background(Capsule().fill(Tokens.S.sunken))
                .overlay(Capsule().strokeBorder(inputBorderColor, lineWidth: 0.6))
                .help(L("按住空格说话，松开自动结束并转成文字"))
                .onSubmit {
                    if model.videoMode { model.sendVideoPrompt() } else if model.imageMode { model.sendImagePrompt() } else { model.sendChat() }
                }

            // 朗读：只在有可念的回复时出现，不占常驻位置
            if !model.imageMode && !model.codingMode && !model.chatBusy,
               speech.speaking || !lastAnswerText.isEmpty {
                Button {
                    model.speakLastAnswer()
                } label: {
                    Image(systemName: speech.speaking ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 10.5 * s, weight: .semibold))
                        .foregroundColor(speech.speaking ? model.effectiveAccent : .white.opacity(0.4))
                        .frame(width: 18 * s, height: 24 * s)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverBoost("chat-speak", scale: 1.10, lift: 0, glow: 0.2)
                .help(speech.speaking ? L("停止朗读") : L("朗读这条回复"))
                .accessibilityLabel(L("朗读"))
            }

            // 强度面板不再用 NSPopover：那是另一个窗口，鼠标一进它就等于出了岛，
            // 滑到右端 Max 时会直接触发收起。改成岛内浮层，见 reasoningOverlay
            if !model.imageMode && !model.videoMode {
                Button {
                    withAnimation(IslandModel.menuSpring) { model.showReasoningPanel.toggle() }
                } label: {
                    ContextOrb(usedTokens: model.chatContextTokens,
                               limitTokens: Double(model.aiNumCtx),
                               level: model.reasoningIndex,
                               busy: model.chatBusy,
                               scale: s)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("推理强度") + " · " + IslandModel.reasoningNames[min(model.reasoningIndex, 4)])
                .padding(.leading, 1 * s)
                .padding(.trailing, 1 * s)
            }

            if model.videoMode ? model.videoBusy : (model.imageMode ? model.imageBusy : model.chatBusy) {
                // 跑着的时候同一位置变成停止键，点一下就断
                Button {
                    if model.videoMode { model.stopVideoGen() } else if model.imageMode { model.stopImageGen() } else { model.stopChat() }
                } label: {
                    Image(systemName: "square.fill")
                        .font(.system(size: 9 * s, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 26 * s, height: 26 * s)
                        .background(Circle().fill(Color(white: 0.22)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.videoMode ? L("停止出片") : (model.imageMode ? L("停止出图") : L("停止生成")))
            } else {
                Button {
                    if model.videoMode { model.sendVideoPrompt() } else if model.imageMode { model.sendImagePrompt() } else { model.sendChat() }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11 * s, weight: .bold))
                        .foregroundColor(.white.opacity(trimmedDraftEmpty ? 0.35 : 1))
                        .frame(width: 26 * s, height: 26 * s)
                        .background(Circle().fill(trimmedDraftEmpty
                                                  ? Color(white: 0.18)
                                                  : model.effectiveAccent))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.videoMode ? L("出片") : (model.imageMode ? L("出图") : L("发送")))
                .disabled(trimmedDraftEmpty)
            }
        }
    }
}

// MARK: - 听写电平

/// 顶栏里的三根小电平条：只有按住空格时才出现，不占按钮位。
private struct DictationBars: View {
    var level: Double
    var tint: Color
    var scale: CGFloat

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 1.5 * scale) {
                ForEach(0..<3, id: \.self) { i in
                    let phase = sin(t * 8.5 + Double(i) * 1.7)
                    let strength = 0.35 + 0.65 * level
                    let h = 3 + 9 * strength * (0.55 + 0.45 * phase)
                    Capsule()
                        .fill(tint.opacity(0.85))
                        .frame(width: 1.7 * scale, height: CGFloat(max(2, h)) * scale)
                }
            }
        }
        .frame(width: 12 * scale, height: 14 * scale)
        .accessibilityHidden(true)
    }
}

// MARK: - 出图动画

/// 生成中的那团「细点」。
///
/// 学的是 ChatGPT 出图卡的样子：不是转圈，也不是一根孤零零的进度条，
/// 而是一小片点数随进度变多、范围变大、明暗轻微呼吸的粒子云——像画面正在显影。
/// 96 个点的位置/相位在启动时算一次（固定种子，帧间不跳），每帧只做三角函数与绘制，
/// 20 fps 下开销可以忽略。
struct GenerationDots: View {
    var progress: Double
    var tint: Color

    private static let field: [(angle: Double, radius: Double, phase: Double, tone: Double)] = {
        var out: [(Double, Double, Double, Double)] = []
        var seed: UInt64 = 0x5EED_1234
        func next() -> Double {
            // xorshift：要的是稳定复现，不是密码学随机
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Double(seed % 10_000) / 10_000.0
        }
        for _ in 0..<96 {
            out.append((next() * .pi * 2, next(), next() * .pi * 2, next()))
        }
        return out
    }()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            Canvas { g, size in
                let p = min(1, max(0, progress))
                let shown = Int(Double(Self.field.count) * (0.16 + 0.84 * p))
                let grow = 0.34 + 0.78 * p
                for i in 0..<shown {
                    let d = Self.field[i]
                    let wobble = sin(t * 0.85 + d.phase) * 0.010
                    let rr = (0.5 + 0.5 * sqrt(d.radius)) * grow + wobble
                    let x = size.width * 0.5 + cos(d.angle) * size.width * 0.40 * rr
                    let y = size.height * 0.5 + sin(d.angle) * size.height * 0.38 * rr
                    let flicker = 0.62 + 0.38 * sin(t * 1.7 + d.phase * 2.3)
                    let alpha = (0.10 + 0.30 * d.tone) * flicker * (0.55 + 0.45 * p)
                    let radius = (0.7 + 1.0 * d.tone) * (1 + 0.5 * p)
                    let dot = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
                    // 少量点掺色，整团才有光，而不是灰噪点
                    let color = d.tone > 0.72 ? tint.opacity(alpha * 1.25) : Color.white.opacity(alpha)
                    g.fill(Path(ellipseIn: dot), with: .color(color))
                }
            }
        }
        .allowsHitTesting(false)
        .drawingGroup()
    }
}

/// 出图进度点阵：整幅等大的密点，蓝的是一片一片「亮起来」的区域——不是球，也不放大。
/// 三条决定了它不像手搓：点的大小完全一致、边界是连成一片推过去的波前、灰点整幅静止。
/// 场用平滑值噪声（格子哈希 + smoothstep 双线性插值），时间层之间再插值，所以逐帧连续、不闪。
struct DotMatrixProgress: View {
    var progress: Double
    var tint: Color

    /// 录屏/逐帧渲染时把时间钉住，离线也能逐帧对齐；正常运行时是 nil
    nonisolated(unsafe) static var frozenTime: Double?

    static let cols = 34

    /// 服务回调的进度是一步一步蹦的（1%、2% 地跳），直接喂进去点阵会一格一格突进。
    /// 这里先做一次时间上的指数低通，肉眼看到的是连续推进。
    final class Smoother {
        private var target: Double = 0
        private var value: Double = 0
        private var lastT: Double = -1
        func step(to v: Double, at t: Double) -> Double {
            if lastT < 0 { lastT = t; target = v; value = v; return v }
            let dt = min(0.12, max(0, t - lastT))
            lastT = t
            target = v
            let k = 1 - exp(-dt / 0.14)   // 时间常数 0.14s：够快不拖，台阶又看不出来
            value += (target - value) * k
            return value
        }
    }
    nonisolated(unsafe) static let smoother = Smoother()

    /// 真实进度 → 显示百分比，按流水线阶段分段给数：
    /// 采样 2→92（每步都往前走），解码 92→95，进超分就顶到 98 并一直挂着，
    /// 直到成片落盘——后半程看得见「卡在 98」的等待感，而不是一路匀着涨。
    static func displayedPercent(_ p: Double) -> Int {
        let x = min(1, max(0, p))
        if x < 0.012 { return 2 }
        if x < 0.86 {                       // 采样：数字和画面里的水线同速，别跑在前面
            return max(2, min(93, Int((x * 100).rounded())))
        }
        if x < 0.94 {                       // 解码 / 超分起步
            return 93 + Int((x - 0.86) / 0.08 * 4)   // 93 → 97
        }
        return 98                           // 超分 + 写盘：一直挂 98，直到落盘
    }

    /// 真实进度 → 水线位置。用连续值算，不经过整数百分比，所以不会一格一格跳。
    /// 位置按参考视频对过表：42% 时在四成处、85% 时七成、98% 时几乎铺满——
    /// 所以数字和画面不是同步走的，后半程数字顶住 98，水线还在慢慢吞掉剩下的。
    static func coverage(progress p: Double) -> Double {
        let x = min(1, max(0, p))
        let pts: [(Double, Double)] = [
            (0.00, -0.06), (0.30, 0.26), (0.42, 0.40), (0.62, 0.565),
            (0.85, 0.705), (0.94, 0.865), (0.98, 0.985), (1.00, 1.06)
        ]
        if x <= pts[0].0 { return pts[0].1 }
        for i in 1..<pts.count where x <= pts[i].0 {
            let (x0, y0) = pts[i - 1], (x1, y1) = pts[i]
            var u = (x - x0) / max(0.0001, x1 - x0)
            u = u * u * (3 - 2 * u)          // 段内也走 smoothstep，接头处不出折角
            return y0 + (y1 - y0) * u
        }
        return pts[pts.count - 1].1
    }

    // MARK: - 平滑值噪声

    @inline(__always)
    static func rand2(_ x: Int, _ y: Int, _ z: Int) -> Double {
        var h = UInt32(truncatingIfNeeded: x &* 374_761_393)
        h = h &+ UInt32(truncatingIfNeeded: y &* 668_265_263)
        h = h &+ UInt32(truncatingIfNeeded: z &* 2_246_822_519)
        h = h &* 1_664_525 &+ 1_013_904_223
        h ^= h >> 15
        h = h &* 2_246_822_519
        h ^= h >> 13
        return Double(h) / 4_294_967_295.0
    }

    /// 双线性 + smoothstep：相邻点之间只差一点点，画出来是一整片，不是撒盐。
    @inline(__always)
    static func noise(_ x: Double, _ y: Double, _ z: Int) -> Double {
        let xf = floor(x), yf = floor(y)
        let xi = Int(xf), yi = Int(yf)
        let fx = x - xf, fy = y - yf
        let sx = fx * fx * (3 - 2 * fx)
        let sy = fy * fy * (3 - 2 * fy)
        let a = rand2(xi, yi, z), b = rand2(xi + 1, yi, z)
        let c = rand2(xi, yi + 1, z), d = rand2(xi + 1, yi + 1, z)
        let ab = a + (b - a) * sx
        let cd = c + (d - c) * sx
        return ab + (cd - ab) * sy
    }

    /// 两层低频叠加：团块大约占画面三分之一宽，边缘带一点毛，但不碎。
    @inline(__always)
    static func fbm(_ nx: Double, _ ny: Double, _ z: Int) -> Double {
        let a = noise(nx * 1.7, ny * 2.2, z)
        let b = noise(nx * 3.6 + 17, ny * 4.6 - 9, z &+ 91)
        let c = noise(nx * 7.8 - 5, ny * 8.4 + 3, z &+ 173)
        return 0.54 * a + 0.31 * b + 0.15 * c
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { ctx in
            let t = Self.frozenTime ?? ctx.date.timeIntervalSinceReferenceDate
            Canvas { g, size in
                let p = Self.smoother.step(to: min(1, max(0, progress)), at: t)

                let cols = Self.cols
                let pitch = size.width / CGFloat(cols)
                let rows = max(1, Int(round(CGFloat(cols) * size.height / max(1, size.width))))
                let rad = pitch * 0.175
                let top = (size.height - pitch * CGFloat(rows)) / 2

                // 前缘：一条从左往右推的「水线」。位置由 coverage 查表给出，
                // p=0 时在左边界外（整幅灰），p=1 时越过右边界（整幅蓝）。
                let front = p

                // 时间层：每 10 秒挪一格，两层之间插值，水线在轻微起伏而不是死的直线
                let zf = t * 0.10
                let z0 = Int(floor(zf))
                let fz = zf - Double(z0)

                for r in 0..<rows {
                    for c in 0..<cols {
                        let x = pitch * (CGFloat(c) + 0.5)
                        let y = top + pitch * (CGFloat(r) + 0.5)
                        let rect = CGRect(x: x - rad, y: y - rad, width: rad * 2, height: rad * 2)
                        let dot = Path(ellipseIn: rect)

                        let nx = Double(x / max(1, size.width))
                        let ny = Double(y / max(1, size.height))
                        let f0 = Self.fbm(nx, ny, z0)
                        let f1 = Self.fbm(nx, ny, z0 &+ 1)
                        let raw = f0 + (f1 - f0) * fz        // 空间连续，但集中在 0.5 附近
                        let nz = min(1, max(0, (raw - 0.5) * 2.5 + 0.5))   // 拉开到 0…1

                        // 每点一个固定抖动（不随时间变，所以不闪），前缘才有一两颗零散的淡蓝
                        let jitter = (Self.rand2(c, r, 3) - 0.5) * 0.07
                        let warped = nx + 0.30 * (nz - 0.5) * 2
                            + 0.04 * sin(ny * 5.0 + 1.3 + t * 0.25) + jitter
                        // 前缘带 0.20 宽，里面是连续亮度：不给档位，直接用算出来的值
                        var soft = min(1, max(0, (front - warped) / 0.22))
                        soft = soft * soft * (3 - 2 * soft)   // S 形缓动，进出都不突然

                        let hole = Self.rand2(c, r, 9) < 0.03 && soft < 0.92
                        if soft > 0 && !hole {
                            // 每颗点各自一个 opacity，0.40 → 1.00 连续取值，没有台阶
                            g.fill(dot, with: .color(tint.opacity(0.14 + 0.86 * soft)))
                        } else {
                            // 灰点同样连续：按位置哈希取 0.075…0.150，静止不动
                            g.fill(dot, with: .color(Color.white.opacity(0.075 + 0.075 * Self.rand2(c, r, 5))))
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .drawingGroup()
    }
}

/// 右下角那枚小胶囊：只有百分数，没有条。数字用等宽数字，跳动时不抖位。
struct PercentPill: View {
    var percent: Int
    var scale: CGFloat
    /// 压在点阵上时用深底，数字才不会被脚下的光点糊掉
    var onDark: Bool = false

    var body: some View {
        Text("\(percent)%")
            .font(.system(size: 10 * scale, weight: .medium, design: .rounded))
            .monospacedDigit()
            .foregroundColor(.white.opacity(0.86))
            .padding(.horizontal, 7 * scale)
            .padding(.vertical, 3.5 * scale)
            .background(
                Capsule()
                    .fill(onDark ? Color(white: 0.045).opacity(0.92) : Color.white.opacity(0.10))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(onDark ? 0.16 : 0.20), lineWidth: 0.6))
            )
            .contentTransition(.numericText(value: Double(percent)))
            .animation(.easeInOut(duration: 0.35), value: percent)
    }
}

/// 左上角那行字不再抄参考视频：按这一轮真实的状态拼出来——
/// 采样到第几步、已经跑了多少秒、现在在解码还是超分，都是实时的。
struct LiveStatusLine: View {
    var progress: Double
    var modelName: String
    var steps: Int
    var startedAt: Date
    var scale: CGFloat

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let elapsed = max(0, Int(ctx.date.timeIntervalSince(startedAt)))
            Text(Self.text(progress: progress, modelName: modelName, steps: steps, elapsed: elapsed))
                .font(.system(size: 9.5 * scale))
                .foregroundColor(.white.opacity(0.50))
                .lineLimit(1)
                .monospacedDigit()
        }
    }

    static func text(progress: Double, modelName: String, steps: Int, elapsed: Int) -> String {
        let p = min(1, max(0, progress))
        if p <= 0.012 { return "准备 \(modelName)" }
        if p < 0.80 {
            let step = min(steps, max(1, Int((p / 0.80 * Double(steps)).rounded())))
            return "\(step)/\(steps)步·\(elapsed)s"
        }
        if p < 0.86 { return "解码·\(elapsed)s" }
        if p < 0.96 { return "超分·\(elapsed)s" }
        return "写盘·马上好"
    }
}

/// 成片的「显影」：先给一张 24 px 的粗块，再 56、128、全分辨率地一层层换上来。
/// 降采样用 `.none` 插值绘制，放大后就是一块块方格子——正好对上那种从马赛克变清楚的感觉。
/// 图片本身不处理，只是叠了几层缩图，开图前后都只在内存里，不落盘。
///
/// 状态放在一个小 class 里而不是 @State：这些赋值发生在 async 方法内部，
/// 结构体的 @State 在非 mutating 的异步方法里写不进去（编译器直接判 self 不可变）。
@MainActor
final class RevealState: ObservableObject {
    @Published var layers: [NSImage] = []
    @Published var top = 0

    nonisolated static let steps: [CGFloat] = [24, 56, 128]

    func load(path: String) async {
        guard let full = NSImage(contentsOfFile: path) else { return }

        // 缩图放后台：2048 级别的几次重绘，别让它在主线程上顿一下
        let made = await Task.detached(priority: .userInitiated) { () -> [NSImage] in
            var out: [NSImage] = []
            for side in RevealState.steps {
                if let small = RevealState.downsample(full, maxSide: side) { out.append(small) }
            }
            out.append(full)
            return out
        }.value

        layers = made
        top = 0

        // 0.09 s 一层，总共 ~0.36 s：快到不耽误看，慢到能看出「在显影」
        for i in 1..<max(1, made.count) {
            try? await Task.sleep(nanoseconds: 90_000_000)
            withAnimation(.easeOut(duration: 0.16)) { top = i }
        }
    }

    /// 直接缩到目标像素，别保留原图尺寸——后面靠 .none 插值放大才有方块感
    nonisolated private static func downsample(_ image: NSImage, maxSide: CGFloat) -> NSImage? {
        let src = image.size
        guard src.width > 1, src.height > 1 else { return nil }
        let k = maxSide / max(src.width, src.height)
        let w = max(1, Int((src.width * k).rounded()))
        let h = max(1, Int((src.height * k).rounded()))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: w, pixelsHigh: h,
                                         bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: w, height: h)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()

        let out = NSImage(size: NSSize(width: w, height: h))
        out.addRepresentation(rep)
        return out
    }
}

struct RevealImage: View {
    let path: String
    let box: CGSize

    @StateObject private var state = RevealState()

    var body: some View {
        ZStack {
            if state.layers.isEmpty {
                Color.white.opacity(0.04)
            }
            ForEach(Array(state.layers.enumerated()), id: \.offset) { index, image in
                Image(nsImage: image)
                    .resizable()
                    .interpolation(index == state.layers.count - 1 ? .high : .none)
                    .scaledToFit()
                    .frame(width: box.width, height: box.height)
                    .opacity(state.top >= index ? 1 : 0)
            }
        }
        .frame(width: box.width, height: box.height)
        .clipped()
        .task(id: path) { await state.load(path: path) }
    }
}

/// 画幅 / 档位 / 精细程度 的下拉本体。
/// 单独抽出来：三条分支塞进 LlamaPanel 的 body 会把类型检查拖到超时。
private struct ImageOptionMenu: View {
    @ObservedObject var model: IslandModel
    @ObservedObject private var hover = HoverState.shared
    let menu: IslandModel.ImageMenu
    let s: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 2 * s) {
            switch menu {
            case .ratio:
                ForEach(IslandModel.ImageRatio.allCases, id: \.self) { r in
                    let px = IslandModel.imageSize(r, model.imageTier)
                    row(r.rawValue, note: "\(px.width)×\(px.height)",
                        selected: model.imageRatio == r, key: "imenu-ratio-\(r.rawValue)") {
                        model.setImageRatio(r)
                    }
                }
            case .tier:
                ForEach(IslandModel.ImageTier.allCases, id: \.self) { t in
                    let px = IslandModel.imageSize(model.imageRatio, t)
                    row(L(t.rawValue), note: "\(px.width)×\(px.height)",
                        selected: model.imageTier == t, key: "imenu-tier-\(t.rawValue)") {
                        model.setImageTier(t)
                    }
                }
            case .detail:
                ForEach(IslandModel.ImageDetail.allCases, id: \.self) { d in
                    row(L(d.rawValue), note: L(d.note), selected: model.imageDetail == d,
                        key: "imenu-detail-\(d.rawValue)") {
                        model.setImageDetail(d)
                    }
                }
            case .model:
                ForEach(IslandModel.ImageModel.allCases, id: \.self) { m in
                    row(m.title, note: L(m.note), selected: model.imageModel == m,
                        key: "imenu-model-\(m.rawValue)") {
                        model.setImageModel(m)
                    }
                }
            case .vratio:
                ForEach(IslandModel.VideoRatio.allCases, id: \.self) { r in
                    let px = IslandModel.videoSize(r, model.videoTier)
                    row(r.rawValue, note: "\(px.width)×\(px.height)",
                        selected: model.videoRatio == r, key: "vmenu-ratio-\(r.rawValue)") {
                        model.setVideoRatio(r)
                    }
                }
            case .vsize:
                ForEach(IslandModel.VideoTier.allCases, id: \.self) { t in
                    let px = IslandModel.videoSize(model.videoRatio, t)
                    row(L(t.rawValue), note: "\(px.width)×\(px.height)",
                        selected: model.videoTier == t, key: "vmenu-size-\(t.rawValue)") {
                        model.setVideoTier(t)
                    }
                }
            }
        }
        .padding(5 * s)
        .frame(width: (menu == .detail ? 186 : (menu == .model ? 196 : 150)) * s,
               alignment: .leading)
        .islandCard(scale: s)
    }

    private func row(_ title: String, note: String, selected: Bool, key: String,
                     action: @escaping () -> Void) -> some View {
        let hot = hover.key == key
        return Button(action: action) {
            HStack(spacing: 6 * s) {
                Text(title)
                    .font(.system(size: 10.5 * s, weight: selected ? .semibold : .regular))
                    .foregroundColor(.white.opacity(selected ? 0.95 : (hot ? 0.92 : 0.78)))
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 4 * s)
                Text(note)
                    .font(.system(size: 8.5 * s, design: .monospaced))
                    .foregroundColor(.white.opacity(hot ? 0.55 : 0.38))
                    .lineLimit(1)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8 * s, weight: .bold))
                        .foregroundColor(model.effectiveAccent)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 6 * s)
            .frame(height: 22 * s)
            .background(
                RoundedRectangle(cornerRadius: 6 * s, style: .continuous)
                    .fill(selected ? model.effectiveAccent.opacity(0.15)
                          : (hot ? Color.white.opacity(0.07) : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverBoost(key, scale: 1, lift: 0, glow: 0)
        .animation(.easeOut(duration: 0.12), value: hot)
        .animation(IslandModel.menuSpring, value: selected)
    }
}


/// 模型下拉的内容高度：菜单短就收，菜单长才滚
private struct PickerContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 模型按钮在面板里的位置：下拉据此对齐到它正下方
private struct ModelAnchorKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// 三个胶囊把各自在面板里的位置交上来，下拉据此决定从哪儿长出来
private struct ChipAnchorKey: PreferenceKey {
    static var defaultValue: [IslandModel.ImageMenu: CGRect] = [:]
    static func reduce(value: inout [IslandModel.ImageMenu: CGRect],
                       nextValue: () -> [IslandModel.ImageMenu: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// 按钮按下去缩一点点，给出「这一下点到了」的手感
private struct ChipPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.spring(response: 0.16, dampingFraction: 0.62), value: configuration.isPressed)
    }
}


/// 空格监听只会有份，用一个全局小抽屉存 AppKit 的 monitor token，
/// 免得为它再引一个 @State（面板反复创建时也能保证只装一次）。
private enum SpaceKeyMonitor {
    static var token: Any?
}
