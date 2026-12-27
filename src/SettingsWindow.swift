import SwiftUI
import AppKit

// MARK: - 真实品牌 logo 加载（Resources/logos 内 SVG）
enum BrandLogo {
    private static var cache: [String: NSImage] = [:]

    static func image(_ name: String) -> NSImage? {
        if let cached = cache[name] { return cached }
        let url = Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "logos")
            ?? Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "logos")
            ?? Bundle.main.url(forResource: name, withExtension: "svg")
            ?? Bundle.main.url(forResource: name, withExtension: "png")
        guard let url, let img = NSImage(contentsOf: url) else { return nil }
        cache[name] = img
        return img
    }
}

struct BrandLogoView: View {
    let file: String
    let fallback: String
    var size: CGFloat = 24

    var body: some View {
        if let ns = BrandLogo.image(file) {
            Image(nsImage: ns)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Image(systemName: fallback)
                .font(.system(size: size * 0.78, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: size, height: size)
        }
    }
}

// MARK: - 设置窗口

@MainActor
final class SettingsWindowController: NSObject {
    private var window: NSWindow?
    private let model: IslandModel

    init(model: IslandModel) {
        self.model = model
        super.init()
    }

    func show() {
        model.settingsVisible = true
        Task { @MainActor in await model.probeLlamaHealth() }
        if let window {
            constrainToVisibleScreen(window)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let hosting = NSHostingView(rootView: SettingsView(model: model,
                                                          onClose: { [weak self] in self?.close() }))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 620),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered,
                         defer: false)
        w.title = L("灵动岛设置")
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.backgroundColor = NSColor(red: 0.075, green: 0.078, blue: 0.086, alpha: 1)
        w.contentView = hosting
        w.minSize = NSSize(width: 700, height: 520)
        w.center()
        w.isReleasedWhenClosed = false
        w.delegate = self
        window = w

        constrainToVisibleScreen(w)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    /// 换显示器、分辨率变化或外接屏拔掉后，记住的窗口原点可能落在屏幕外；每次显示前拉回可见区域。
    private func constrainToVisibleScreen(_ window: NSWindow) {
        let visible = window.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        var frame = window.frame
        frame.size.width = min(frame.width, visible.width)
        frame.size.height = min(frame.height, visible.height)
        frame.origin.x = max(visible.minX, min(frame.minX, visible.maxX - frame.width))
        frame.origin.y = max(visible.minY, min(frame.minY, visible.maxY - frame.height))
        window.setFrame(frame, display: true)
    }

    private func close() {
        model.settingsVisible = false
        window?.orderOut(nil)
    }
}

extension SettingsWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        model.settingsVisible = false
    }
}

// MARK: - 设置界面

enum SettingsSection: String, CaseIterable, Identifiable {
    case general, tuning, appearance, tabs, toolbar, widgets, pet, ai, cloudAI, enhance, storage, help, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return L("通用")
        case .tuning: return L("精细调节")
        case .appearance: return L("外观与尺寸")
        case .tabs: return L("页签")
        case .toolbar: return L("顶部工具栏")
        case .widgets: return L("主页组件")
        case .pet: return L("桌宠")
        case .ai: return L("本地 AI")
        case .cloudAI: return L("云端 AI")
        case .enhance: return L("AI 增强")
        case .storage: return L("笔记与暂存")
        case .help: return L("排障")
        case .about: return L("检查更新")
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gear"
        case .tuning: return "slider.horizontal.3"
        case .appearance: return "rectangle.on.rectangle"
        case .tabs: return "square.grid.2x2"
        case .toolbar: return "menubar.rectangle"
        case .widgets: return "square.stack.3d.up"
        case .pet: return "pawprint.fill"
        case .ai: return "sparkles"
        case .cloudAI: return "cloud"
        case .enhance: return "sparkles.rectangle.stack"
        case .storage: return "tray.full"
        case .help: return "stethoscope"
        case .about: return "arrow.triangle.2.circlepath"
        }
    }

    /// 侧栏实际展示的合并栏目。旧的 tuning/toolbar 仍保留给 URL、搜索和自动化跳转。
    static let sidebarCases: [SettingsSection] = [
        .general, .appearance, .tabs, .widgets, .pet,
        .ai, .cloudAI, .enhance, .storage, .help, .about
    ]

    /// 旧栏目在侧栏中归属到哪个合并入口。
    var sidebarSelection: SettingsSection {
        switch self {
        case .tuning: return .appearance
        case .toolbar: return .tabs
        default: return self
        }
    }

    var sidebarTitle: String {
        switch sidebarSelection {
        case .appearance: return L("外观与调节")
        case .tabs: return L("页签与工具栏")
        default: return title
        }
    }

    var sidebarSymbol: String {
        switch sidebarSelection {
        case .appearance: return "rectangle.on.rectangle"
        case .tabs: return "square.grid.2x2"
        default: return symbol
        }
    }
}

@MainActor
final class SettingsState: ObservableObject {
    static let shared = SettingsState()
    private static let key = "settings.section"

    /// 记住上次停留的设置页，下次打开原地继续（以前每次都跳回外观页）
    @Published var section: SettingsSection = SettingsState.loaded {
        didSet {
            guard section != oldValue else { return }
            UserDefaults.standard.set(section.rawValue, forKey: SettingsState.key)
        }
    }

    /// 重复点击当前侧栏项时递增，驱动合并设置页回到顶部。
    @Published var sidebarTopScrollToken = 0

    func requestSidebarTopScroll() {
        sidebarTopScrollToken += 1
    }

    private static var loaded: SettingsSection {
        guard let raw = UserDefaults.standard.string(forKey: key),
              let v = SettingsSection(rawValue: raw) else { return .appearance }
        return v
    }
}

struct SettingsView: View {
    @ObservedObject var model: IslandModel
    var onClose: () -> Void

    @ObservedObject private var state = SettingsState.shared
    @ObservedObject private var hover = HoverState.shared
    @FocusState private var searchFocused: Bool

    private var section: SettingsSection {
        get { state.section }
        nonmutating set { state.section = newValue }
    }

    private let sidebarWidth: CGFloat = 168

    var body: some View {
        GeometryReader { g in
            HStack(spacing: 0) {
                    sidebar
                        .zIndex(20)
                    Divider().overlay(Tokens.S.stroke)
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            content
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                                .frame(width: max(0, g.size.width - sidebarWidth - 45), alignment: .topLeading)
                                .padding(22)
                                .id("page")
                        }
                        .onReceive(search.$jump) { jump in
                            guard let jump else { return }
                            state.section = jump.section
                            // 等新页面布局完再滚，早了找不到锚点
                            // 换页后内容要重建，滚早了锚点还不存在；分几次对齐
                            let target = jump.anchor == "page" ? "page" : jump.anchor
                            for delay in [0.16, 0.55, 1.1, 1.8] {
                                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                                    if delay > 0.9 {
                                        proxy.scrollTo(target, anchor: .top)
                                    } else {
                                        withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
                                            proxy.scrollTo(target, anchor: .top)
                                        }
                                    }
                                }
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                                if search.highlight == jump.anchor {
                                    withAnimation(.easeOut(duration: 0.5)) { search.highlight = nil }
                                }
                            }
                            search.jump = nil
                        }
                        .onChange(of: state.section) { _, newSection in
                            // 合并页共用同一棵滚动视图；从侧栏进入时主动定位到对应分组，
                            // 否则 SwiftUI 会保留上一个分组的滚动位置。
                            let target: String
                            switch newSection {
                            case .tuning: target = "t.accent"
                            case .appearance: target = "a.size"
                            case .tabs: target = "tabs.list"
                            case .toolbar: target = "tb.count"
                            default: target = "page"
                            }
                            for delay in [0.08, 0.28] {
                                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                                    withAnimation(.easeOut(duration: 0.22)) {
                                        proxy.scrollTo(target, anchor: .top)
                                    }
                                }
                            }
                        }
                        .onChange(of: state.sidebarTopScrollToken) { _, _ in
                            for delay in [0.04, 0.18] {
                                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                                    withAnimation(.easeOut(duration: 0.22)) {
                                        proxy.scrollTo("page", anchor: .top)
                                    }
                                }
                            }
                        }
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.hoverBox, g.frame(in: .global))
            .background(Tokens.S.window)
            .tint(Tokens.Control.settingsAccent)
            .preferredColorScheme(.dark)
        }
        .onAppear { search.probeModel() }
    }

    // MARK: 顶部设置搜索（千问 2.5 · 0.5B 兜底关键词）

    @ObservedObject private var search = SettingsSearchCenter.shared

    private var settingsSearchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.white.opacity(0.4))

            TextField(L("搜设置"),
                      text: Binding(get: { search.query },
                                    set: { search.update($0) }))
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundColor(.white.opacity(0.88))
                .focused($searchFocused)

            if search.thinking {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.7)
                    .frame(width: 14, height: 14)
            } else if !search.query.isEmpty {
                Button {
                    search.update("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.32))
                }
                .buttonStyle(.plain)
            }

            Image(systemName: "sparkle.magnifyingglass")
                .font(.system(size: 9))
                .foregroundColor(.white.opacity(search.modelReady ? 0.55 : 0.18))
                .help(search.modelReady
                      ? L("正在用本机 qwen2.5:0.5b 理解你的说法")
                      : L("本机没连上千问 0.5B，先用关键词匹配"))
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: Tokens.R.field, style: .continuous)
                .fill(Tokens.Control.fieldFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.R.field, style: .continuous)
                .strokeBorder(searchFocused ? Color.white.opacity(0.20) : Tokens.Control.fieldStroke,
                              lineWidth: searchFocused ? 0.9 : 0.7)
        )
        .animation(Tokens.Motion.selection, value: searchFocused)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                Image(systemName: "capsule.portrait.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white.opacity(0.8))
                Text(L("灵动岛"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
            }
            .padding(.leading, 18)
            .padding(.top, 26)
            .padding(.bottom, 12)

            // 搜索框：贴在「灵动岛」标题下面，宽度跟侧栏齐平
            settingsSearchBar
                .padding(.horizontal, 10)
                .padding(.bottom, 10)

            if searching { searchResults } else { sectionList }

            Spacer()

            Button(action: onClose) {
                Text(L("关闭"))
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.4))
                    .padding(.horizontal, 4)
            }
            .buttonStyle(.plain)
            .hoverBoost("sec-close", scale: 1.08, lift: 0, glow: 0.16)
            .padding(18)
        }
        .frame(width: sidebarWidth)
        .background(Tokens.S.sidebar)
    }

    /// 输入框里有字：整个菜单列让位给搜索结果
    private var searching: Bool {
        !search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var searchResults: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Text(search.thinking ? L("千问在找…")
                     : (search.approximate ? L("没直接命中 · 相近 \(search.hits.count) 项")
                                           : L("找到 \(search.hits.count) 项")))
                    .font(.system(size: 9))
                    .foregroundColor(.white.opacity(0.3))
                Spacer()
                if search.usedModel {
                    Text(L("千问 2.5 · 0.5B"))
                        .font(.system(size: 8, weight: .medium))
                        .foregroundColor(.white.opacity(Tokens.A.tertiary))
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 4)

            if search.hits.isEmpty {
                Text(search.thinking ? L("等一下…") : L("没找到，换个说法试试"))
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.32))
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(search.hits) { e in
                        let key = "srch-" + e.id
                        let hot = hover.key == key
                        Button { search.focus(e) } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: e.section.symbol)
                                    .font(.system(size: 9.5, weight: .medium))
                                    .frame(width: 13, height: 13)
                                    .foregroundColor(.white.opacity(hot ? 0.85 : 0.38))
                                    .padding(.top, 1)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(e.title)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(.white.opacity(0.9))
                                        .lineLimit(1)
                                    Text(e.section.sidebarTitle)
                                        .font(.system(size: 8.5))
                                        .foregroundColor(.white.opacity(0.3))
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 2)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: Tokens.R.row, style: .continuous)
                                .fill(hot ? Tokens.S.cardHover : Color.clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .hoverBoost(key, scale: 1, lift: 0, glow: 0)
                        .padding(.horizontal, 8)
                    }
                }
            }
        }
        .padding(.bottom, 4)
    }

    private var sectionList: some View {
        ForEach(SettingsSection.sidebarCases) { sec in
            let key = "sec-" + sec.rawValue
                let hot = hover.key == key
                let on = state.section.sidebarSelection == sec
                Button {
                    if state.section == sec {
                        state.requestSidebarTopScroll()
                    } else {
                        state.section = sec
                    }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: sec.sidebarSymbol)
                            .font(.system(size: 11, weight: .medium))
                            .frame(width: 16, height: 16)
                            .foregroundColor(on
                                            ? Tokens.Control.settingsAccent
                                            : .white.opacity(hot ? 0.85 : 0.4))
                            .scaleEffect(hot ? 1.06 : 1)
                        Text(sec.sidebarTitle)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white.opacity(on ? 0.92 : (hot ? 0.78 : 0.55)))
                        Spacer()
                        if hot && !on {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundColor(.white.opacity(0.5))
                                .transition(.opacity)
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: Tokens.R.row, style: .continuous)
                            .fill(on ? Tokens.Control.settingsAccentSoft : (hot ? Tokens.S.cardHover : Color.clear))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Tokens.R.row, style: .continuous)
                            .strokeBorder(on ? Tokens.Control.settingsAccentStroke : Color.clear, lineWidth: 0.7)
                    )
                    .offset(x: hot && !on ? 2 : 0)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .hoverBoost(key, scale: 1, lift: 0, glow: 0)
                .animation(Tokens.Motion.selection, value: hot)
                .padding(.horizontal, 10)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch state.section {
        case .general: GeneralPage(model: model)
        case .tuning, .appearance: appearanceAndTuningPage
        case .tabs, .toolbar: tabsAndToolbarPage
        case .widgets: WidgetsPage(model: model)
        case .pet: PetPage()
        case .ai: AIPage(model: model)
        case .cloudAI: CloudAIPage(model: model)
        case .enhance: EnhancePage(model: model)
        case .storage: StoragePage(model: model)
        case .help: HelpPage()
        case .about: SoftwareUpdateView()
        }
    }

    /// 精细调节与外观尺寸合并为一个滚动页；旧锚点仍在同一棵视图树里。
    private var appearanceAndTuningPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            TuningPage(model: model)
            AppearancePage(model: model)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 页签与顶部工具栏合并，减少侧栏中过细的同级入口。
    private var tabsAndToolbarPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            TabsPage(model: model)
            ToolbarPage(model: model)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 各页

struct SettingsCard<Content: View>: View {
    var title: String?
    /// 搜索命中后要滚到的锚点
    var anchor: String?
    @ViewBuilder var content: Content

    var body: some View {
        let card = VStack(alignment: .leading, spacing: Tokens.SP.m) {
            if let title {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white.opacity(Tokens.A.tertiary))
                    .tracking(0.15)
            }
            content
        }
        .padding(Tokens.SP.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Tokens.R.card, style: .continuous)
                .fill(Tokens.S.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.R.card, style: .continuous)
                .strokeBorder(Tokens.S.stroke, lineWidth: 0.7)
        )

        if let anchor {
            card.settingsAnchor(anchor)
        } else {
            card
        }
    }
}

struct SettingRow<Content: View>: View {
    var label: String
    var hint: String?
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.white.opacity(Tokens.A.primary))
                if let hint {
                    Text(hint)
                        .font(.system(size: 10.5))
                        .foregroundColor(.white.opacity(Tokens.A.tertiary))
                }
            }
            Spacer(minLength: 12)
            content
        }
    }
}

struct ExtensionButton: View {
    var title: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 10)
                .frame(height: 26)
        }
        .buttonStyle(IslandCapsuleButtonStyle())
    }
}

struct IslandCapsuleButtonStyle: ButtonStyle {
    var destructive: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(IslandCapsuleButtonAppearance(
                pressed: configuration.isPressed,
                destructive: destructive
            ))
    }
}

private struct IslandCapsuleButtonAppearance: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false
    let pressed: Bool
    let destructive: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.R.field, style: .continuous)
        content
            .foregroundColor(destructive
                             ? Color(red: 1, green: 0.62, blue: 0.56)
                             : Color.white.opacity(Tokens.A.primary))
            .background(shape.fill(pressed
                                    ? Tokens.Control.fillActive
                                    : (hovered ? Tokens.Control.fillHover : Tokens.Control.fill)))
            .overlay(shape.strokeBorder(Tokens.Control.fieldStroke, lineWidth: 0.7))
            .opacity(isEnabled ? (pressed ? 0.82 : 1) : 0.38)
            .scaleEffect(pressed ? 0.985 : 1)
            .animation(Tokens.Motion.press, value: pressed)
            .animation(Tokens.Motion.selection, value: hovered)
            .onHover { hovered = $0 }
    }
}

struct SettingsToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? Tokens.Control.settingsAccent : Color.white.opacity(0.16))
                Capsule()
                    .strokeBorder(isOn ? Color.clear : Color.white.opacity(0.12), lineWidth: 0.7)
                Circle()
                    .fill(Color.white)
                    .frame(width: 16, height: 16)
                    .padding(3)
                    .shadow(color: .black.opacity(0.35), radius: 2, x: 0, y: 1)
            }
            .frame(width: 38, height: 22)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }
}

struct ToggleRow: View {
    var label: String
    var hint: String?
    var isOn: Bool
    var onChange: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.white.opacity(Tokens.A.primary))
                Spacer()
                SettingsToggle(isOn: Binding(get: { isOn }, set: { onChange($0) }))
            }
            if let hint {
                Text(hint)
                    .font(.system(size: 10.5))
                    .foregroundColor(.white.opacity(Tokens.A.tertiary))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SettingsSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>

    private var fraction: Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(1, max(0, (value - range.lowerBound) / span))
    }

    var body: some View {
        GeometryReader { geo in
            let thumb: CGFloat = 18
            let available = max(1, geo.size.width - thumb)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.14))
                    .frame(height: 6)
                Capsule()
                    .fill(LinearGradient(colors: [Tokens.Control.settingsAccent.opacity(0.78),
                                                  Tokens.Control.settingsAccent],
                                         startPoint: .leading,
                                         endPoint: .trailing))
                    .frame(width: max(0, thumb / 2 + fraction * available), height: 6)
                Circle()
                    .fill(Color.white)
                    .strokeBorder(Color.black.opacity(0.38), lineWidth: 1.2)
                    .frame(width: thumb, height: thumb)
                    .shadow(color: .black.opacity(0.40), radius: 3, x: 0, y: 1)
                    .offset(x: fraction * available)
            }
            .frame(height: 22)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let raw = (drag.location.x - thumb / 2) / available
                        let clamped = min(1, max(0, raw))
                        value = range.lowerBound + clamped * (range.upperBound - range.lowerBound)
                    }
            )
        }
        .frame(height: 22)
        .accessibilityElement()
        .accessibilityValue(String(format: "%.2f", value))
        .accessibilityAdjustableAction { direction in
            let step = (range.upperBound - range.lowerBound) / 20
            switch direction {
            case .increment:
                value = min(range.upperBound, value + step)
            case .decrement:
                value = max(range.lowerBound, value - step)
            @unknown default:
                break
            }
        }
    }
}

struct SliderRow: View {
    var label: String
    var hint: String?
    var value: Double
    var range: ClosedRange<Double>
    var format: String
    /// 0.80 这类比例值按百分比显示
    var percent: Bool = false
    var onChange: (Double) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.white.opacity(Tokens.A.primary))
                Spacer()
                Text(String(format: format, percent ? value * 100 : value))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundColor(.white.opacity(0.84))
            }
            SettingsSlider(value: Binding(get: { value }, set: { onChange($0) }), range: range)
            if let hint {
                Text(hint)
                    .font(.system(size: 10.5))
                    .foregroundColor(.white.opacity(Tokens.A.tertiary))
            }
        }
    }
}

struct TuningPage: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        // 滚动交给设置窗外面那一层，锚点才滚得到
        VStack(alignment: .leading, spacing: 14) {
            accentCard
            lightCard
            motionCard
            windowCard
            clipPomoCard
            soundUnitCard
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 强调色
    private var accentCard: some View {
        SettingsCard(title: L("强调色"), anchor: "t.accent") {
            HStack(spacing: 9) {
                accentDot(index: 0, color: model.accent)
                ForEach(Array(IslandModel.accentPresets.enumerated()), id: \.offset) { idx, color in
                    accentDot(index: idx + 1, color: color)
                }
            }
        }
    }

    private func accentDot(index: Int, color: Color) -> some View {
        Circle()
            .fill(color)
            .frame(width: 22, height: 22)
            .overlay(Circle().strokeBorder(.white, lineWidth: model.customAccent == index ? 2 : 0))
            .overlay(Circle().strokeBorder(.black.opacity(0.35), lineWidth: 0.5))
            .onTapGesture { model.customAccent = index }
            .accessibilityLabel(index == 0 ? L("跟随封面") : L("预设强调色") + " \(index)")
    }

    // MARK: 玻璃与光影
    private var lightCard: some View {
        SettingsCard(title: L("玻璃与光影"), anchor: "t.glass") {
            VStack(spacing: 12) {
                SliderRow(label: L("阴影强度"), value: model.shadowStrength, range: 0...1, format: "%.2f") {
                    model.shadowStrength = $0
                }
                SliderRow(label: L("边缘描边亮度"), value: model.rimBrightness, range: 0...1, format: "%.2f") {
                    model.rimBrightness = $0
                }
                SliderRow(label: L("顶部高光强度"), value: model.sheenStrength, range: 0...1, format: "%.2f") {
                    model.sheenStrength = $0
                }
                SliderRow(label: L("面板不透明度"), value: model.panelOpacity, range: 0.5...1.0, format: "%.2f") {
                    model.panelOpacity = $0
                }
            }
        }
    }

    // MARK: 动效与字号
    private var motionCard: some View {
        SettingsCard(title: L("动效与字号"), anchor: "t.motion") {
            VStack(spacing: 12) {
                SliderRow(label: L("动画速度"), value: model.animationSpeed, range: 0.5...1.5, format: "%.2f×") {
                    model.animationSpeed = $0
                }
                ToggleRow(label: L("减弱动态效果"), hint: L("用短时长线性过渡替代弹性动画"),
                          isOn: model.reduceMotion) { model.reduceMotion = $0 }
                menuPicker(label: L("收起态圆角"),
                           selection: Binding(get: { model.compactRoundStyle },
                                              set: { model.compactRoundStyle = $0 }),
                           options: [(0, L("全圆")), (1, L("连续圆角"))])
                menuPicker(label: L("字体大小"),
                           selection: Binding(get: { model.textSizeBase },
                                              set: { model.textSizeBase = $0 }),
                           options: [(0.9, L("小")), (1.0, L("标准")), (1.15, L("大"))])
            }
        }
    }

    // MARK: 悬停与窗口
    private var windowCard: some View {
        SettingsCard(title: L("悬停与窗口"), anchor: "t.window") {
            VStack(spacing: 12) {
                ToggleRow(label: L("显示菜单栏图标"), isOn: model.showMenuBarIcon) {
                    model.showMenuBarIcon = $0
                }
                ToggleRow(label: L("点击岛外自动收起"), isOn: model.clickOutsideCollapse) {
                    model.clickOutsideCollapse = $0
                }
                SliderRow(label: L("悬停展开延迟"), value: model.hoverExpandDelay, range: 0...0.6, format: "%.2f " + L("秒")) {
                    model.hoverExpandDelay = $0
                }
                SliderRow(label: L("收起延迟"), value: model.collapseDelay, range: 0.2...1.5, format: "%.2f " + L("秒")) {
                    model.collapseDelay = $0
                }
            }
        }
    }

    // MARK: 剪贴板与番茄钟
    private var clipPomoCard: some View {
        SettingsCard(title: L("剪贴板与番茄钟"), anchor: "t.clip") {
            VStack(spacing: 12) {
                SliderRow(label: L("剪贴板历史条数"),
                          value: Double(model.clipboardMaxCount), range: 3...20, format: "%.0f " + L("条")) {
                    model.clipboardMaxCount = Int($0)
                }
                ToggleRow(label: L("剪贴板自动去重"), isOn: model.clipboardDedup) {
                    model.clipboardDedup = $0
                }
                SliderRow(label: L("番茄钟默认专注"),
                          value: model.pomodoroDefaultMinutes, range: 5...60, format: "%.0f " + L("分")) {
                    model.pomodoroDefaultMinutes = $0
                }
                SliderRow(label: L("短休息时长"),
                          value: model.pomodoroBreakMinutes, range: 1...20, format: "%.0f " + L("分")) {
                    model.pomodoroBreakMinutes = $0
                }
            }
        }
    }

    // MARK: 提示音与单位
    private var soundUnitCard: some View {
        SettingsCard(title: L("提示音与单位"), anchor: "t.sound") {
            VStack(spacing: 12) {
                ToggleRow(label: L("计时结束播放提示音"), isOn: model.timerSoundEnabled) {
                    model.timerSoundEnabled = $0
                }
                menuPicker(label: L("提示音"),
                           selection: Binding(get: { model.timerSoundName },
                                              set: { model.timerSoundName = $0 }),
                           options: IslandModel.timerSoundOptions.map { ($0, $0) })
                ToggleRow(label: L("音量 HUD 显示百分比"), isOn: model.volumeShowPercent) {
                    model.volumeShowPercent = $0
                }
                menuPicker(label: L("温度单位"),
                           selection: Binding(get: { model.temperatureUnit },
                                              set: { model.temperatureUnit = $0 }),
                           options: [(0, L("摄氏度 °C")), (1, L("华氏度 °F"))])
                ToggleRow(label: L("使用 24 小时制"), isOn: model.use24Hour) {
                    model.use24Hour = $0
                }
                SliderRow(label: L("天气自动刷新间隔"),
                          value: Double(model.weatherRefreshMinutes), range: 15...120, format: "%.0f " + L("分")) {
                    model.weatherRefreshMinutes = Int($0)
                }
                SliderRow(label: L("AI 保留对话轮数"),
                          value: Double(model.aiHistoryTurns), range: 2...20, format: "%.0f " + L("轮")) {
                    model.aiHistoryTurns = Int($0)
                }
            }
        }
    }

    // MARK: 通用菜单选择行
    private func menuPicker<T: Hashable>(label: String, selection: Binding<T>,
                                         options: [(T, String)]) -> some View {
        SettingRow(label: label) {
            Picker("", selection: selection) {
                ForEach(options, id: \.0) { value, text in
                    Text(text).tag(value)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
        }
    }
}

struct GeneralPage: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: L("启动"), anchor: "g.start") {
                ToggleRow(label: L("开机自动启动"),
                          hint: L("登录 Mac 时自动打开灵动岛，不用每次手动开"),
                          isOn: model.launchAtLogin) { on in
                    model.setLaunchAtLogin(on)
                }
            }

            SettingsCard(title: L("备份与恢复"), anchor: "g.backup") {
                HStack(spacing: 8) {
                    Button {
                        model.exportSettingsFile()
                    } label: {
                        Text(L("导出设置"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.85))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    Button {
                        model.importSettingsFile()
                    } label: {
                        Text(L("恢复设置"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.85))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                Text(L("只含界面与行为设置，不含对话记录、API 密钥和文件；恢复后需重启灵动岛"))
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.35))
                    .fixedSize(horizontal: false, vertical: true)
            }

            SettingsCard(title: L("全局快捷键"), anchor: "g.hotkey") {
                ToggleRow(label: L("启用全局快捷键"),
                          hint: L("在任何 App 里按一下，都能唤起或收起灵动岛"),
                          isOn: model.hotKeyEnabled) { on in
                    model.hotKeyEnabled = on
                    model.saveSettings()
                }
                HStack(spacing: 6) {
                    ForEach(HotKeyManager.presets.indices, id: \.self) { i in
                        let preset = HotKeyManager.presets[i]
                        Button {
                            model.hotKeyPreset = i
                            model.saveSettings()
                        } label: {
                            Text(preset.name)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(.white.opacity(model.hotKeyPreset == i ? 0.95 : 0.5))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    Capsule().fill(Color.white.opacity(model.hotKeyPreset == i ? 0.14 : 0.05))
                                )
                                .overlay(
                                    Capsule().strokeBorder(
                                        Color.white.opacity(model.hotKeyPreset == i ? 0.22 : 0.08),
                                        lineWidth: 0.6)
                                )
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(!model.hotKeyEnabled)
                    }
                    Spacer()
                }
                .opacity(model.hotKeyEnabled ? 1 : 0.4)
            }

            SettingsCard(title: L("专注模式"), anchor: "g.focus") {
                ToggleRow(label: L("全屏 App 时自动隐藏"),
                          hint: L("看视频、演示或全屏工作时，灵动岛自动淡出，不挡内容"),
                          isOn: model.hideOnFullScreen) { on in
                    model.hideOnFullScreen = on
                    model.saveSettings()
                }
                ToggleRow(label: L("全屏时快速双击 Shift 呼出"),
                          hint: L("全屏里岛已隐藏，连按两下 Shift 也能把它叫出来；首次使用需在系统设置里允许「输入监控」"),
                          isOn: model.peekOnFullScreen) { on in
                    model.peekOnFullScreen = on
                    model.saveSettings()
                }
                ToggleRow(label: L("免打扰时段"),
                          hint: L("时段内不自动弹出音量、剪贴板、计时提示"),
                          isOn: model.dndScheduleEnabled) { on in
                    model.dndScheduleEnabled = on
                    model.saveSettings()
                }
                HStack(spacing: 10) {
                    hourPicker(title: L("开始"), selection: Binding(
                        get: { model.dndStartHour },
                        set: { model.dndStartHour = $0; model.saveSettings() }))
                    Text(L("到"))
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.5))
                    hourPicker(title: L("结束"), selection: Binding(
                        get: { model.dndEndHour },
                        set: { model.dndEndHour = $0; model.saveSettings() }))
                    Spacer()
                }
                .opacity(model.dndScheduleEnabled ? 1 : 0.4)
                .disabled(!model.dndScheduleEnabled)
            }

            SettingsCard(title: L("提示 HUD"), anchor: "g.hud") {
                ToggleRow(label: L("音量提示"), hint: L("调整音量时在顶部弹出"),
                          isOn: model.showVolumeHUD) { on in
                    model.showVolumeHUD = on; model.saveSettings() }
                ToggleRow(label: L("剪贴板提示"), hint: L("复制新内容时在顶部弹出"),
                          isOn: model.showClipboardHUD) { on in
                    model.showClipboardHUD = on; model.saveSettings() }
                ToggleRow(label: L("计时结束提示"),
                          hint: L("倒计时归零后在顶部弹出（提示音不受影响）"),
                          isOn: model.showTimerHUD) { on in
                    model.showTimerHUD = on; model.saveSettings() }
                SliderRow(label: L("停留时长"), hint: L("提示在屏幕上停留多久"),
                          value: model.hudDuration, range: 0.8...4.0, format: "%.1f " + L("秒")) { v in
                    model.hudDuration = v; model.saveSettings() }
            }

            SettingsCard(title: L("实时活动"), anchor: "g.live") {
                ToggleRow(label: L("电源状态"),
                          hint: LiveActivityCenter.hasBattery
                              ? L("插上电源、充满、电量低于 20% 时在顶部提示")
                              : L("这台 Mac 没有内置电池，插拔电源不会触发"),
                          isOn: model.livePowerOn) { on in
                    model.livePowerOn = on; model.saveSettings() }
                    .disabled(!LiveActivityCenter.hasBattery)
                    .opacity(LiveActivityCenter.hasBattery ? 1 : 0.45)
                ToggleRow(label: L("蓝牙设备"),
                          hint: L("蓝牙耳机等设备连上或断开时提示"),
                          isOn: model.liveBluetoothOn) { on in
                    model.liveBluetoothOn = on; model.saveSettings() }
                ToggleRow(label: L("麦克风占用"),
                          hint: L("有 App 开始用麦克风时提示；首次使用需在系统设置里允许"),
                          isOn: model.liveMicOn) { on in
                    model.liveMicOn = on; model.saveSettings() }
            }

            SettingsCard(title: L("扩展"), anchor: "g.ext") {
                ToggleRow(label: L("启用扩展"),
                          hint: L("本地 JS 小脚本，定时跑一次，能在岛上弹提示"),
                          isOn: model.extensionsOn) { on in
                    model.setExtensionsOn(on) }

                if model.extensions.isEmpty {
                    Text(L("把扩展文件夹放进 ~/Library/Application Support/灵动岛/extensions"))
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.35))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(model.extensions) { ext in
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(ext.name)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(.white.opacity(0.85))
                                    Text(ext.version.isEmpty ? "" : "v\(ext.version)")
                                        .font(.system(size: 9, weight: .medium))
                                        .foregroundColor(.white.opacity(0.3))
                                }
                                Text(ext.problem ?? (ext.summary.isEmpty ? "\(Int(ext.interval)) " + L("秒") : "\(ext.summary) · \(Int(ext.interval)) " + L("秒")))
                                    .font(.system(size: 10))
                                    .foregroundColor(ext.problem == nil ? .white.opacity(0.4) : Color(red: 1, green: 0.55, blue: 0.3))
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            SettingsToggle(isOn: Binding(
                                get: { !model.disabledExtensions.contains(ext.id) },
                                set: { model.setExtension(ext.id, enabled: $0) }
                            ))
                            .disabled(!model.extensionsOn || ext.problem != nil)
                            .opacity(ext.problem == nil ? 1 : 0.4)
                        }
                    }
                }

                HStack(spacing: 8) {
                    ExtensionButton(title: L("打开扩展文件夹")) { model.openExtensionsFolder() }
                    ExtensionButton(title: L("重新扫描")) { model.reloadExtensions() }
                }

                Text(L("脚本拿不到文件和网络，只能读系统状态、往岛上弹提示"))
                    .font(.system(size: 9.5))
                    .foregroundColor(.white.opacity(0.28))
                    .fixedSize(horizontal: false, vertical: true)
            }

            SettingsCard(title: L("健康提醒"), anchor: "g.health") {
                ToggleRow(label: L("喝水提醒"), hint: L("每隔一段时间提醒你喝水"),
                          isOn: model.waterReminderOn) { on in
                    model.setWaterReminder(on: on) }
                SliderRow(label: L("喝水间隔"), hint: L("两次喝水提醒之间的时间"),
                          value: model.waterReminderInterval, range: 30...180,
                          format: "%.0f " + L("分钟")) { v in
                    model.setWaterInterval(v) }
                .opacity(model.waterReminderOn ? 1 : 0.4)
                ToggleRow(label: L("久坐提醒"), hint: L("长时间没活动时提醒你起身"),
                          isOn: model.sedentaryReminderOn) { on in
                    model.setSedentaryReminder(on: on) }
                SliderRow(label: L("久坐间隔"), hint: L("多久没活动就提醒"),
                          value: model.sedentaryReminderInterval, range: 25...120,
                          format: "%.0f " + L("分钟")) { v in
                    model.setSedentaryInterval(v) }
                .opacity(model.sedentaryReminderOn ? 1 : 0.4)
            }

            SettingsCard(title: L("顶部形态"), anchor: "g.notch") {
                ToggleRow(label: L("改为刘海"),
                          hint: L("打开：按刘海适配，内容向下多让一行半；关闭：按灵动岛适配，让一行"),
                          isOn: model.forceNotchMode) { on in
                    model.setForceNotch(on) }
                Text(currentFormText)
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.35))
            }
        }
    }

    private var currentFormText: String {
        switch model.effectiveDeviceKind {
        case .standard: return L("当前生效：普通 Mac（无顶部遮挡）")
        case .notch:
            let notch = model.notchWidth > 1
                ? " · " + L("相机") + " " + String(format: "%.0f×%.0f", model.notchWidth, model.topCutout)
                : ""
            return L("当前生效：刘海屏，避让") + " \(String(format: "%.0f", model.notchClearance))px" + notch
        case .dynamicIsland: return L("当前生效：灵动岛，避让") + " \(String(format: "%.0f", model.notchClearance))px"
        }
    }

    private func hourPicker(title: String, selection: Binding<Int>) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 10))
                .foregroundColor(.white.opacity(0.4))
            Picker("", selection: selection) {
                ForEach(0..<24) { h in
                    Text(String(format: "%02d:00", h)).tag(h)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 92)
        }
    }
}

struct AppearancePage: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            preview

            SettingsCard(title: L("尺寸"), anchor: "a.size") {
                VStack(spacing: 12) {
                    SliderRow(label: L("面板宽度"), hint: L("基准宽度，启动台 +156、AI +116 在此基础上加宽"),
                              value: model.panelWidth, range: 340...560, format: "%.0f pt") { v in
                        model.panelWidth = v
                        model.saveSettings()
                    }
                    SliderRow(label: L("展开尺寸"), hint: L("所有展开面板整体放大 / 缩小，1.00 为默认"),
                              value: model.panelScale, range: 0.85...1.25, format: "×%.2f") { v in
                        model.panelScale = v
                        model.saveSettings()
                    }
                    SliderRow(label: L("面板圆角"), hint: L("调小一点，边上的按钮才不会被圆角切到"),
                              value: model.cornerRadius, range: 10...44, format: "%.0f pt") { v in
                        model.cornerRadius = v
                        model.saveSettings()
                    }
                }
            }

            SettingsCard(title: L("收起态（非展开）"), anchor: "a.collapsed") {
                VStack(spacing: 12) {
                    SliderRow(label: L("距屏幕顶部"), hint: L("悬浮形态下收起和展开共用的顶部距离；仿刘海贴顶时为 0"),
                              value: model.compactTopInset, range: 0...24, format: "%.0f pt") { v in
                        model.compactTopInset = v
                        model.saveSettings()
                    }
                    SliderRow(label: L("左右长度"), hint: L("小胶囊的横向长度，两端留白随之变化"),
                              value: model.compactWidth, range: 120...320, format: "%.0f pt") { v in
                        model.compactWidth = v
                        model.saveSettings()
                    }
                    SliderRow(label: L("厚度"), hint: L("小胶囊的高度，圆角自动取一半"),
                              value: model.compactHeight, range: 24...52, format: "%.0f pt") { v in
                        model.compactHeight = v
                        model.saveSettings()
                    }
                    SliderRow(label: L("收起态比例"), hint: L("只影响收起的小胶囊，展开面板不变"),
                              value: model.compactRatio, range: 0.6...1.0, format: "%.0f%%", percent: true) { v in
                        model.compactRatio = v
                        model.saveSettings()
                    }
                }
            }

            GlassTunerCard(model: model)

            SettingsCard(title: L("当前尺寸"), anchor: "a.reset") {
                HStack(spacing: 8) {
                    Text(currentSizeText)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.42))
                    Spacer()
                    Button {
                        model.panelWidth = 404
                        model.panelScale = 1.0
                        model.cornerRadius = 24
                        model.compactRatio = 0.80
                        model.glassStrength = 0.30
                        model.glassTintLuma = 0.14
                        model.glassHighlight = 0.18
                        model.compactTopInset = 5
                        model.compactWidth = 180
                        model.compactHeight = 36
                        model.saveSettings()
                    } label: {
                        Text(L("恢复默认"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(Color(red: 0.45, green: 0.72, blue: 1.0))
                    }
                    .buttonStyle(.plain)
                }
            }

            SettingsCard(title: L("形态"), anchor: "a.form") {
                SettingRow(label: L("贴顶悬浮"), hint: L("四角全圆，不做仿刘海")) { EmptyView() }
                SettingRow(label: L("展开上半死黑"), hint: L("下半根据玻璃浓度渐变")) { EmptyView() }
            }
        }
    }

    private var currentSizeText: String {
        let k = CGFloat(model.panelScale)
        let base = CGFloat(model.panelWidth)
        let s = model.screenScale
        func px(_ v: CGFloat) -> String { "\(Int((v * k * s).rounded()))" }
        return "启动台 \(px(base + 156)) × \(px(452))　·　AI \(px(base + 116)) × \(px(418))"
    }

    /// 预览用壁纸（不打包资源时退回渐变）
    private var previewWallpaper: NSImage? {
        guard let url = Bundle.main.url(forResource: "preview-wallpaper", withExtension: "png") else { return nil }
        return NSImage(contentsOf: url)
    }

    /// 缩略比例：真实像素 → 预览里的像素
    private var mockScale: CGFloat { 0.34 }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(L("预览"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.4))
                Spacer()
                Text(L("拖动下面滑杆，这里实时变化"))
                    .font(.system(size: 9.5))
                    .foregroundColor(.white.opacity(0.26))
            }

            GeometryReader { geo in
                let k = max(0.04, (geo.size.width - 40) / CGFloat(model.panelWidth + 156))
                ZStack {
                    if let img = previewWallpaper {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        LinearGradient(colors: [Color(white: 0.24), Color(white: 0.1)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    Color.black.opacity(0.16)

                    VStack(spacing: 8) {
                        // 收起态
                        Capsule()
                            .fill(Color.black)
                            .frame(width: CGFloat(model.compactWidth) * CGFloat(model.compactRatio) * k,
                                   height: CGFloat(model.compactHeight) * CGFloat(model.compactRatio) * k)
                            .shadow(color: .black.opacity(0.45), radius: 6, y: 3)

                        expandedMock(k)
                    }
                    .padding(.top, 14)
                }
            }
            .frame(height: 232)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8)
            )

            Text(currentSizeText)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundColor(.white.opacity(0.42))
        }
    }

    /// 启动台比例的面板缩略（宽高圆角都跟着滑杆走）
    private func expandedMock(_ k: CGFloat) -> some View {
        let w = CGFloat(model.panelWidth + 156) * CGFloat(model.panelScale) * k
        let h: CGFloat = 452 * CGFloat(model.panelScale) * k
        let r = CGFloat(model.cornerRadius) * CGFloat(model.panelScale) * k
        let iconSize = 6.2 * CGFloat(model.panelScale)

        return RoundedRectangle(cornerRadius: r, style: .continuous)
            .fill(
                LinearGradient(stops: [
                    .init(color: .black, location: 0.00),
                    .init(color: .black, location: 0.72),
                    .init(color: .black.opacity(0.55), location: 0.88),
                    .init(color: .black.opacity(0.18), location: 1.00)
                ], startPoint: .top, endPoint: .bottom)
            )
            .frame(width: w, height: h)
            .overlay(
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        ForEach(IslandPanel.allCases.prefix(7)) { p in
                            Image(systemName: p.symbol)
                                .font(.system(size: iconSize, weight: .semibold))
                                .foregroundColor(.white.opacity(p == .launcher ? 0.75 : 0.35))
                        }
                    }
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.white.opacity(0.10))
                        .frame(width: w * 0.55, height: 5)
                    HStack(spacing: 6) {
                        ForEach(0..<4, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.white.opacity(0.075))
                                .frame(width: w * 0.19, height: h * 0.34)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(10 * CGFloat(model.panelScale))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading),
                alignment: .topLeading
            )
            .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
    }

}

struct TabsPage: View {
    @ObservedObject var model: IslandModel
    @ObservedObject private var hover = HoverState.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: L("显示哪些页签"), anchor: "tabs.list") {
                ForEach(IslandPanel.allCases) { p in
                    let key = "tabs-" + p.rawValue
                    let hot = hover.key == key
                    HStack(spacing: 9) {
                        Image(systemName: p.symbol)
                            .font(.system(size: (hot ? 12.5 : 11), weight: .medium))
                            .foregroundColor(.white.opacity(hot ? 0.98 : 0.5))
                            .frame(width: 18)
                            .scaleEffect(hot ? 1.12 : 1)
                            .shadow(color: hot ? Color.white.opacity(0.45) : .clear,
                                    radius: hot ? 6 : 0)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p.title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.white.opacity(hot ? 1 : 0.85))
                            Text(p.tall ? L("加高面板") : L("标准面板"))
                                .font(.system(size: 9.5))
                                .foregroundColor(.white.opacity(hot ? 0.55 : 0.35))
                        }
                        Spacer()
                        SettingsToggle(isOn: Binding(
                            get: { !model.hiddenTabs.contains(p.rawValue) },
                            set: { model.toggleTab(p, visible: $0) }
                        ))
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.white.opacity(hot ? 0.06 : 0))
                    )
                    .contentShape(Rectangle())
                    .hoverBoost(key, scale: 1, lift: 0, glow: 0)
                    .animation(.easeOut(duration: 0.18), value: hot)
                }
            }
        }
    }
}

struct ToolbarPage: View {
    @ObservedObject var model: IslandModel

    private let counts = [3, 4, 5, 6]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: L("第一行保留几个页签"), anchor: "tb.count") {
                Text(L("第一行是常用功能的页签，右边固定相机、设置与收起；更次要的功能都在主页小组件里。"))
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.45))
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    ForEach(counts, id: \.self) { n in
                        Button {
                            model.primaryTabCount = n
                            model.saveSettings()
                        } label: {
                            Text("\(n) 个")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(model.primaryTabCount == n
                                                 ? .white : .white.opacity(0.5))
                                .frame(width: 56, height: 28)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.white.opacity(model.primaryTabCount == n ? 0.16 : 0.06))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Color.white.opacity(model.primaryTabCount == n ? 0.22 : 0.06),
                                                      lineWidth: 0.7)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hoverBoost("tabs-count-\(n)", scale: 1.05, lift: 0, glow: 0.14)
                    }
                    Spacer()
                }

                Text("当前可见 \(model.visiblePanels.count) 个页签，第一行固定显示 \(model.primaryPanels.count) 个。")
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.35))
            }

            SettingsCard(title: L("顶部元素"), anchor: "tb.date") {
                ToggleRow(label: L("显示日期"),
                          hint: L("右对齐的小字日期，关掉后第一行只剩图标"),
                          isOn: model.showHeaderDate) { v in
                    model.showHeaderDate = v
                    model.saveSettings()
                }
            }

            SettingsCard(title: L("右侧固定项"), anchor: "tb.pins") {
                HStack(spacing: 10) {
                    Image(systemName: "gearshape")
                        .foregroundColor(.white.opacity(0.45))
                    Text(L("齿轮菜单：摄像头镜子 / 设置 / 退出"))
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.55))
                    Spacer()
                }
                HStack(spacing: 10) {
                    Image(systemName: "xmark")
                        .foregroundColor(.white.opacity(0.45))
                    Text(L("收起灵动岛"))
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.55))
                    Spacer()
                }
            }
        }
    }
}

struct WidgetsPage: View {
    @ObservedObject var model: IslandModel

    private func countRow(_ label: String, value: Int, set: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(.white.opacity(0.85))
            Spacer()
            Text("\(value) 条")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.white.opacity(0.55))
                .frame(width: 40, alignment: .trailing)
            Stepper("", value: Binding(get: { value }, set: {
                set($0)
                model.saveSettings()
            }), in: 1...4)
                .labelsHidden()
                .controlSize(.small)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: L("卡片里显示几条"), anchor: "w.count") {
                Text(L("卡片高度是固定的，条数调多会挤，1–4 条之间比较稳。"))
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.45))

                countRow(L("待办"), value: model.todoVisibleCount) { model.todoVisibleCount = $0 }
                countRow(L("最近笔记"), value: model.noteVisibleCount) { model.noteVisibleCount = $0 }
                countRow(L("文件暂存"), value: model.fileVisibleCount) { model.fileVisibleCount = $0 }
            }

            SettingsCard(title: L("天气"), anchor: "w.weather") {
                // 三个输入框同一行高、同一圆角，最后那个按钮跟卡片右边线对齐
                HStack(spacing: 8) {
                    TextField(L("城市名（仅显示用）"), text: Binding(
                        get: { model.weatherCity }, set: { model.weatherCity = $0 }
                    ))
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(0.07)))

                    TextField(L("纬度"), value: Binding(
                        get: { model.weatherLat }, set: { model.weatherLat = $0 }
                    ), format: .number)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.trailing)
                    .padding(.horizontal, 8)
                    .frame(width: 82, height: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(0.07)))

                    TextField(L("经度"), value: Binding(
                        get: { model.weatherLon }, set: { model.weatherLon = $0 }
                    ), format: .number)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.trailing)
                    .padding(.horizontal, 8)
                    .frame(width: 82, height: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(0.07)))

                    Button {
                        model.saveSettings()
                        model.refreshWeather()
                    } label: {
                        Text(L("应用并刷新"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.white.opacity(0.9))
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity)
                Text(L("数据来自 Open-Meteo，无需 API key；沈阳默认 41.80 / 123.43"))
                    .font(.system(size: 9.5))
                    .foregroundColor(.white.opacity(0.3))
            }
        }
        .onChange(of: model.weatherCity) { _, _ in model.saveSettings() }
    }
}

struct AIPage: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: L("本机后端"), anchor: "ai.backend") {
                SettingRow(label: L("接口地址"), hint: L("Ollama 默认 http://127.0.0.1:11434")) {
                    TextField("http://127.0.0.1:11434", text: Binding(
                        get: { model.llamaEndpoint }, set: { model.llamaEndpoint = $0 }
                    ))
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.white)
                    .frame(width: 240)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.07)))
                }

                SettingRow(label: L("连接状态"), hint: model.llamaConnected ? L("已连接") : L("未连接")) {
                    Circle()
                        .fill(model.llamaConnected ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                }

                SettingRow(label: L("刷新模型列表"), hint: "当前 \(model.llamaModels.count) 个模型") {
                    Button(L("刷新")) {
                        model.saveEndpoint(model.llamaEndpoint)
                        model.refreshLlamaModels()
                    }
                    .font(.system(size: 11))
                }
            }

            SettingsCard(title: L("视觉操控专用端点"), anchor: "ai.vision") {
                SettingRow(label: L("接口地址"), hint: L("留空就沿用上面的本机后端")) {
                    TextField("http://127.0.0.1:8099", text: Binding(
                        get: { model.guiEndpoint }, set: { model.saveGuiEndpoint($0) }
                    ))
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.white)
                    .frame(width: 240)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.07)))
                }

                SettingRow(label: L("模型名"), hint: L("填服务端 /v1/models 列出的 id")) {
                    TextField("models/MiniCPM-V-4.7-1B", text: Binding(
                        get: { model.guiModel }, set: { model.saveGuiModel($0) }
                    ))
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.white)
                    .frame(width: 240)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.07)))
                }

                SettingRow(label: L("当前状态"), hint: model.guiEndpointActive ? L("已接管视觉操控") : L("未配置，跟着本机后端走")) {
                    Circle()
                        .fill(model.guiEndpointActive ? Color.green : Color.white.opacity(0.24))
                        .frame(width: 8, height: 8)
                }

                Text(L("只对「视觉操控」发起的操控任务生效；日常对话和识图仍走上面的 Ollama，两边互不抢占"))
                    .font(.system(size: 9.5))
                    .foregroundColor(.white.opacity(0.3))
            }

            ANEAccelCard(model: model)

            SettingsCard(title: L("生成参数"), anchor: "ai.params") {
                SliderRow(label: L("上下文长度 num_ctx"),
                          hint: L("太长会让思考型模型首字变慢"),
                          value: Double(model.aiNumCtx), range: 2048...16384, format: "%.0f") { v in
                    model.aiNumCtx = Int(v)
                    model.saveSettings()
                }
                SliderRow(label: L("温度 temperature"),
                          hint: L("越低越稳定，越高越发散"),
                          value: model.aiTemperature, range: 0.0...1.5, format: "%.2f") { v in
                    model.aiTemperature = v
                    model.saveSettings()
                }
            }

            SettingsCard(title: L("快捷指令"), anchor: "ai.quick") {
                ToggleRow(label: L("在空白对话里显示"),
                          hint: L("对话为空时，AI 面板底部出现前三条指令，点一下直接发送"),
                          isOn: model.showQuickPrompts) { v in
                    model.showQuickPrompts = v
                    model.saveSettings()
                }

                Text(L("点击即发送；{clip} 会被替换成剪贴板正文（最多 1500 字）。"))
                    .font(.system(size: 10.5))
                    .foregroundColor(.white.opacity(0.4))
                    .fixedSize(horizontal: false, vertical: true)

                ForEach(model.quickPrompts.indices, id: \.self) { i in
                    TextField(L("指令"), text: Binding(
                        get: { i < model.quickPrompts.count ? model.quickPrompts[i] : "" },
                        set: { if i < model.quickPrompts.count { model.quickPrompts[i] = $0 } }
                    ))
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundColor(.white)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.07)))
                }

                HStack {
                    Button(L("保存")) { model.saveSettings() }
                        .font(.system(size: 11))
                    Button(L("恢复默认")) {
                        model.quickPrompts = IslandModel.defaultQuickPrompts
                        model.saveSettings()
                    }
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.6))
                    Spacer()
                }
            }
        }
    }
}


// MARK: - 神经网络引擎（ANE）加速模型

/// 本地 AI 页里的「神经网络引擎」一块：
/// 左边说明 + 下面列出已就绪的 ANE 模型，最右边一个「+」打开本机模型清单，
/// 选中之后去 hf-mirror 拉同参数的 CoreML 版，过程中显示百分比。
struct ANEAccelCard: View {
    @ObservedObject var model: IslandModel
    @ObservedObject private var store = ANEModelStore.shared

    /// 路径提示单独算好，别在 Text 里塞三元表达式（编译器会嫌太长）
    private var rootHint: String {
        if store.rootIsExternal {
            return L("模型存在外置盘") + "：" + store.root.path
        }
        return L("外置盘没挂载，暂存到应用数据目录") + "：" + store.root.path
    }

    var body: some View {
        SettingsCard(title: L("神经网络引擎加速"), anchor: "ai.ane") {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("让本地模型改用 Apple 神经引擎跑"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white.opacity(0.85))
                    Text(rootHint)
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.36))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)

                Button {
                    model.anePickerOpen.toggle()
                    if model.anePickerOpen { store.scanCatalog() }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white.opacity(0.8))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.1), lineWidth: 0.6))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L("从镜像里挑一个完整的 CoreML 模型下载"))
                .popover(isPresented: Binding(get: { model.anePickerOpen },
                                             set: { model.anePickerOpen = $0 }),
                         arrowEdge: .bottom) {
                    localPicker.background(PopoverDark())
                }
            }

            if store.entries.isEmpty {
                Text(L("还没有 ANE 模型。点右上角「+」，从镜像里挑一个下载。"))
                    .font(.system(size: 10.5))
                    .foregroundColor(.white.opacity(0.38))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(store.entries) { e in
                    HStack(spacing: 8) {
                        Image(systemName: e.ready ? "bolt.fill" : "bolt.slash")
                            .font(.system(size: 10))
                            .foregroundColor(e.ready ? Color(red: 0.45, green: 0.75, blue: 1) : .white.opacity(0.3))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(ANEModelStore.identify(e.repo).title)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.white.opacity(0.88))
                                .lineLimit(1)
                            Text(ANEModelStore.identify(e.repo).kind + " · " + byteText(e.bytes) + " · " + e.repo)
                                .font(.system(size: 9))
                                .foregroundColor(.white.opacity(0.32))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 6)
                        Button(L("删除")) { store.remove(e) }
                            .font(.system(size: 10))
                            .foregroundColor(.white.opacity(0.45))
                            .buttonStyle(.plain)
                    }
                    .padding(.vertical, 4)
                }
            }

            // 正在跑的任务：百分比 + 进度条
            ForEach(Array(store.jobs.keys).sorted(), id: \.self) { key in
                if let job = store.jobs[key] {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(ANEModelStore.identify(key).title)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundColor(.white.opacity(0.85))
                                    .lineLimit(1)
                                Text(key)
                                    .font(.system(size: 8.5, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.26))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 4)
                            Text(job.stage == .failed ? L("失败")
                                 : job.stage == .cancelled ? L("已取消")
                                 : job.stage == .done ? L("完成")
                                 : "\(Int(job.progress * 100))%")
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundColor(.white.opacity(0.62))
                            if store.isInstalling(key), job.speed > 0 {
                                Text(speedText(job.speed))
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.4))
                            }
                            if store.isInstalling(key) {
                                Button {
                                    store.cancelInstall(key)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 12))
                                        .foregroundColor(.white.opacity(0.55))
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .help(L("停止下载"))
                            }
                        }
                        ProgressView(value: job.progress)
                            .progressViewStyle(.linear)
                            .controlSize(.mini)
                        Text(job.text)
                            .font(.system(size: 9.5))
                            .foregroundColor(.white.opacity(0.34))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 2)
                }
            }

            Text(L("闪电只在真的检测到对应参数的苹果格式模型时才出现：设置里装好之后，AI 面板模型名旁边会多一个闪电，点亮即改走神经引擎。"))
                .font(.system(size: 10))
                .foregroundColor(.white.opacity(0.32))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func speedText(_ bps: Double) -> String {
        if bps >= 1024 * 1024 { return String(format: "%.1f MB/s", bps / 1024 / 1024) }
        if bps >= 1024 { return String(format: "%.0f KB/s", bps / 1024) }
        return String(format: "%.0f B/s", bps)
    }

    private func byteText(_ b: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f.string(fromByteCount: b)
    }

    private var localPicker: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(L("镜像里可下载的 CoreML 模型"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white.opacity(0.8))
                Spacer(minLength: 4)
                Button {
                    store.scanCatalog(force: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.5))
                }
                .buttonStyle(.plain)
                .help(L("重新扫一遍镜像"))
                Button { model.anePickerOpen = false } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.white.opacity(0.45))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)

            Divider().opacity(0.15)

            if store.catalogScanning || store.catalog.isEmpty {
                HStack(spacing: 6) {
                    if store.catalogScanning { ProgressView().controlSize(.small) }
                    Text(store.catalogText.isEmpty ? L("正在搜索镜像…") : store.catalogText)
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.45))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(10)
                .frame(width: 340, height: 120, alignment: .top)
            }

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(store.catalog) { item in
                        catalogRow(item)
                    }
                }
            }
            .frame(width: 340, height: 320)

            if !store.catalogText.isEmpty && !store.catalog.isEmpty {
                Text(store.catalogText)
                    .font(.system(size: 9))
                    .foregroundColor(.white.opacity(0.32))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
            }
        }
    }

    @ViewBuilder
    private func catalogRow(_ item: ANECatalogItem) -> some View {
        let installed = store.entry(forRepo: item.repo)?.ready == true
        let job = store.job(for: item.repo)
        HStack(spacing: 7) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(item.title)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.88))
                        .lineLimit(1)
                    Text(item.kindText)
                        .font(.system(size: 8.5))
                        .foregroundColor(.white.opacity(0.45))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.white.opacity(0.07)))
                }
                Text(byteText(item.bytes) + " · \(item.fileCount) 文件 · " + item.repo)
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundColor(.white.opacity(0.28))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)

            if let job, job.stage == .downloading || job.stage == .fetching || job.stage == .verifying {
                Text("\(Int(job.progress * 100))%")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.55))
                if job.speed > 0 {
                    Text(speedText(job.speed))
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundColor(.white.opacity(0.32))
                }
                Button {
                    store.cancelInstall(item.repo)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.55))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L("停止下载"))
            } else if job?.stage == .cancelled {
                Text(L("已取消"))
                    .font(.system(size: 9.5))
                    .foregroundColor(.white.opacity(0.35))
                Button(L("重试")) { store.install(item) }
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundColor(Color(red: 0.62, green: 0.84, blue: 1))
                    .buttonStyle(.plain)
            } else if installed {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 9))
                    .foregroundColor(Color(red: 0.45, green: 0.75, blue: 1))
            } else {
                Button(L("下载")) {
                    store.install(item)
                }
                .font(.system(size: 9.5, weight: .medium))
                .foregroundColor(Color(red: 0.62, green: 0.84, blue: 1))
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

struct CloudAIPage: View {
    @ObservedObject var model: IslandModel
    @ObservedObject private var pull = ModelPullService.shared

    // 一行两个，横向排列，不挤在一起
    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
                // 聊天来源
                SettingsCard(title: L("聊天用哪个"), anchor: "c.route") {
                    sourceRow(title: L("本地 llama（Ollama）"),
                              isSelected: !model.usingCloudChat) { model.setActiveCloud(nil) }
                    ForEach(model.cloudProviders) { p in
                        sourceRow(title: p.name,
                                  isSelected: model.activeCloudID == p.id) {
                            model.setActiveCloud(p.id)
                        }
                    }
                }

                // 模型下载进度：向导里点了下载，关掉向导也能在这里看百分比
                if !pull.model.isEmpty {
                    SettingsCard(title: L("模型下载"), anchor: "c.download") {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 8) {
                                Text(pull.model)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.86))
                                Spacer(minLength: 0)
                                Text(pull.errorText.isEmpty ? "\(Int(pull.progress * 100))%" : L("失败"))
                                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.55))
                            }
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.white.opacity(0.14))
                                    Capsule().fill(Color(red: 0.30, green: 0.62, blue: 1.0))
                                        .frame(width: max(2, g.size.width * CGFloat(pull.progress)))
                                }
                            }
                            .frame(height: 5)
                            .animation(.linear(duration: 0.28), value: pull.progress)
                            HStack(spacing: 0) {
                                Text(pull.errorText.isEmpty
                                     ? [pull.statusText, pull.etaText, pull.speedText].filter { !$0.isEmpty }.joined(separator: "  ·  ")
                                     : pull.errorText)
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.white.opacity(0.45))
                                Spacer(minLength: 8)
                                Text(pull.bytesText)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.45))
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }
                }

                // 一键添加预设
                SettingsCard(title: L("添加服务商（主流厂商，一键添加）"), anchor: "c.provider") {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                        ForEach(CloudPresets.all) { preset in
                            let added = model.cloudProviders.contains { $0.presetId == preset.id }
                            Button {
                                model.addPreset(preset)
                            } label: {
                                HStack(spacing: 10) {
                                    // 大的公司品牌图标（真实 logo）
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(added ? Color.white.opacity(0.04)
                                                        : Color.white.opacity(0.10))
                                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.6))
                                        BrandLogoView(file: preset.logoFile,
                                                      fallback: preset.brandIcon, size: 23)
                                            .opacity(added ? 0.5 : 1.0)
                                    }
                                    .frame(width: 40, height: 40)

                                    // 公司名 + 模型图标和模型名
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(preset.name)
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundColor(added ? .white.opacity(0.5) : .white.opacity(0.92))
                                            .lineLimit(1)
                                        HStack(spacing: 3) {
                                            Image(systemName: preset.modelIcon)
                                                .font(.system(size: 8, weight: .medium))
                                            Text(URL(string: preset.baseURL)?.host ?? L("OpenAI 兼容接口"))
                                                .font(.system(size: 8.5, design: .monospaced))
                                                .lineLimit(1)
                                        }
                                        .foregroundColor(.white.opacity(0.42))
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: added ? "checkmark.circle.fill" : "plus.circle.fill")
                                        .font(.system(size: 15))
                                        .foregroundColor(added ? .white.opacity(0.35)
                                                              : Tokens.Control.accent)
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.white.opacity(added ? 0.03 : 0.07)))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.white.opacity(added ? 0.04 : 0.09), lineWidth: 0.7))
                            }
                            .buttonStyle(.plain)
                            .disabled(added)
                        }
                    }
                    Button {
                        model.addCustomProvider()
                    } label: {
                        Label(L("自定义服务商（OpenAI 兼容接口）"), systemImage: "slider.horizontal.below.square.and.square.filled")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 8)
                                .fill(Color.white.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                }

                // 已添加的服务商
                if model.cloudProviders.isEmpty {
                    Text(L("还没有云端服务商，先从上面添加一个，再填入 API Key。Key 只保存在本机。"))
                        .font(.system(size: 10.5))
                        .foregroundColor(.white.opacity(0.4))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(model.cloudProviders) { p in
                        CloudProviderCard(model: model, provider: p)
                    }
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sourceRow(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 12))
                    .foregroundColor(isSelected ? Tokens.Control.accent : .white.opacity(0.4))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.85))
                Spacer()
            }
            .padding(.vertical, 3)
        }
        .buttonStyle(.plain)
    }
}

private struct CloudProviderCard: View {
    @ObservedObject var model: IslandModel
    let provider: CloudProvider

    private var id: UUID { provider.id }
    private var showKey: Bool { model.cloudShowKey.contains(id) }
    private var preset: CloudPreset? {
        guard let pid = provider.presetId else { return nil }
        return CloudPresets.all.first { $0.id == pid }
    }

    var body: some View {
        SettingsCard {
            // 标题行：logo + 名称 + 启用 + 删除
            HStack(spacing: 8) {
                if let preset {
                    BrandLogoView(file: preset.logoFile, fallback: preset.brandIcon, size: 19)
                        .hoverBoost("cloud-" + id.uuidString, scale: 1.28, lift: 0, glow: 0.3)
                }
                TextField(L("名称"), text: bind(\.name))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.white)
                Spacer()
                SettingsToggle(isOn: bindBool(\.enabled))
                Button {
                    model.removeProvider(provider.id)
                } label: {
                    Image(systemName: "trash").font(.system(size: 11))
                }
                .buttonStyle(.plain).foregroundColor(.white.opacity(0.45))
            }

            labeledField(L("接口地址")) {
                TextField("https://.../v1", text: bind(\.baseURL))
                    .textFieldStyle(.plain)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.white)
            }

            labeledField("API Key") {
                HStack(spacing: 6) {
                    Group {
                        if showKey {
                            TextField(L("粘贴 API Key"), text: bind(\.apiKey))
                                .textFieldStyle(.plain)
                        } else {
                            SecureField(L("粘贴 API Key"), text: bind(\.apiKey))
                        }
                    }
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.white)
                    Button {
                        model.toggleCloudKeyVisible(id)
                    } label: {
                        Image(systemName: showKey ? "eye.slash" : "eye")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(.plain).foregroundColor(.white.opacity(0.5))
                }
            }

            CloudModelRow(provider: provider, model: model, preset: preset)

            Divider().opacity(0.12)

            if let preset {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "key.horizontal")
                        .font(.system(size: 9))
                        .foregroundColor(.white.opacity(0.4))
                        .padding(.top, 1)
                    Text(preset.id == "ark"
                         ? L("豆包的 Key 由字节跳动的火山方舟发放，去控制台创建一个")
                         : L("还没有 Key？去厂商控制台创建一个，填进来就会自动列出账号能用的模型"))
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.42))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    Button {
                        if let url = URL(string: preset.keyURL) { NSWorkspace.shared.open(url) }
                    } label: {
                        HStack(spacing: 3) {
                            Text(preset.id == "ark" ? L("字节跳动控制台") : L("获取 API Key"))
                                .font(.system(size: 10, weight: .semibold))
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .foregroundColor(Tokens.Control.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Tokens.Control.accent.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .help(preset.keyURL)
                }
            } else {
                Text(L("自定义服务商：模型清单同样从接口的 /models 实时拉取，不写死"))
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.38))
            }
        }
    }

    private func labeledField(_ label: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundColor(.white.opacity(0.5))
                .frame(width: 52, alignment: .leading)
            content()
                .frame(maxWidth: .infinity)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.07)))
        }
    }

    private func bind(_ keyPath: WritableKeyPath<CloudProvider, String>) -> Binding<String> {
        Binding(get: { provider[keyPath: keyPath] },
                set: {
                    var p = provider
                    p[keyPath: keyPath] = $0
                    model.updateProvider(p)
                })
    }

    private func bindBool(_ keyPath: WritableKeyPath<CloudProvider, Bool>) -> Binding<Bool> {
        Binding(get: { provider[keyPath: keyPath] },
                set: {
                    var p = provider
                    p[keyPath: keyPath] = $0
                    model.updateProvider(p)
                })
    }
}

/// 模型一行：清单只来自厂商的 /models，填完 Key 自动拉，不再摆预设
private struct CloudModelRow: View {
    let provider: CloudProvider
    @ObservedObject var model: IslandModel
    let preset: CloudPreset?

    private var st: CloudModelCatalog.State { model.cloudState(provider) }
    private var query: String { model.cloudModelQuery[provider.id] ?? "" }
    private var open: Bool { model.cloudPickerOpen.contains(provider.id) }
    private var shown: [String] {
        guard !query.isEmpty else { return st.models }
        return st.models.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(L("模型"))
                    .font(.system(size: 10.5))
                    .foregroundColor(.white.opacity(0.5))
                    .frame(width: 52, alignment: .leading)

                Button {
                    model.cloudModelQuery[provider.id] = ""
                    if open { model.cloudPickerOpen.remove(provider.id) }
                    else { model.cloudPickerOpen.insert(provider.id) }
                } label: {
                    HStack(spacing: 6) {
                        Text(provider.model.isEmpty ? L("选择模型") : provider.model)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(provider.model.isEmpty ? .white.opacity(0.4) : .white)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.white.opacity(0.45))
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.07)))
                    .overlay(RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: Binding(
                    get: { open },
                    set: { if !$0 { model.cloudPickerOpen.remove(provider.id) } }
                ), arrowEdge: .bottom) {
                    picker.background(PopoverDark())
                }

                Button {
                    model.refreshCloudModels(provider)
                } label: {
                    Group {
                        if st.loading {
                            ProgressView().controlSize(.small).scaleEffect(0.6)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5))
                                .foregroundColor(.white.opacity(0.5))
                        }
                    }
                    .frame(width: 24, height: 26)
                }
                .buttonStyle(.plain)
                .disabled(st.loading)
                .help(L("重新获取模型列表"))
            }

            Text(statusLine)
                .font(.system(size: 10))
                .foregroundColor(st.errorText.isEmpty ? .white.opacity(0.4) : Color(red: 1, green: 0.55, blue: 0.5))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 62)
        }
        // Key 一改就重拉；首屏也拉一次，保证看到的是厂商真实清单
        .task(id: "\(provider.baseURL)|\(provider.apiKey)") {
            if !provider.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                model.refreshCloudModels(provider, debounce: 0.8)
            }
        }
    }

    private var statusLine: String {
        if !st.errorText.isEmpty { return st.errorText + " · " + L("点右侧刷新重试") }
        if st.loading { return L("正在从厂商获取模型…") }
        if st.models.isEmpty {
            return provider.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? L("填上 API Key 后会自动获取可选模型")
                : L("没拿到模型列表，点右侧刷新重试")
        }
        var s = L("已获取") + " \(st.models.count) " + L("个模型，点开选择")
        if st.hidden > 0 { s += " · " + L("已过滤") + " \(st.hidden) " + L("个非对话模型") }
        return s
    }

    private var picker: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.45))
                TextField(L("搜索模型"), text: Binding(
                    get: { query },
                    set: { model.cloudModelQuery[provider.id] = $0 }))
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundColor(.white)
                Button { model.cloudPickerOpen.remove(provider.id) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.white.opacity(0.45))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 10)
            .padding(.trailing, 6)
            .frame(height: 30)

            Divider().opacity(0.15)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(shown, id: \.self) { m in
                        Button {
                            var p = provider
                            p.model = m
                            model.updateProvider(p)
                            model.cloudPickerOpen.remove(provider.id)
                        } label: {
                            HStack(spacing: 6) {
                                Text(m)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.9))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 6)
                                if m == provider.model {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundColor(Color(red: 0.36, green: 0.66, blue: 1))
                                }
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PickerRowStyle())
                    }
                    if shown.isEmpty {
                        Text(st.models.isEmpty ? L("还没有模型列表") : L("没有匹配的模型"))
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.4))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                }
            }
            .frame(height: CGFloat(min(max(shown.count, 1), 5)) * 26 + (shown.isEmpty ? 8 : 0))

            Divider().opacity(0.15)
            HStack(spacing: 6) {
                Image(systemName: "pencil")
                    .font(.system(size: 9))
                    .foregroundColor(.white.opacity(0.4))
                TextField(L("或直接填模型名"), text: Binding(
                    get: { provider.model },
                    set: {
                        var p = provider
                        p.model = $0
                        model.updateProvider(p, refetch: false)
                    }))
                    .textFieldStyle(.plain)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.white)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
        }
        .frame(width: 300)
        .padding(.vertical, 4)
        .background(Color(white: 0.115))
        .environment(\.colorScheme, .dark)
    }
}

/// 系统 popover 默认跟系统浅色外观，这里把它的窗口切到深色、去掉材质底板
private struct PopoverDark: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.appearance = NSAppearance(named: .darkAqua)
            w.isOpaque = true
            w.backgroundColor = NSColor(white: 0.115, alpha: 1)
        }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private struct PickerRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.white.opacity(0.09) : Color.clear)
    }
}

struct StoragePage: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: L("笔记"), anchor: "s.notes") {
                SettingRow(label: "已保存 \(model.notes.count) 条", hint: L("存在 Application Support/DynamicIsland/notes.json")) {
                    Button(L("清空笔记")) { StashStore.shared.clearNotes(); model.notes = [] }
                        .font(.system(size: 11))
                }
            }

            SettingsCard(title: L("文件暂存"), anchor: "s.stash") {
                SettingRow(label: "已暂存 \(model.stashedFiles.count) 项",
                           hint: L("拖到岛上的文件会被记住，随时拖出")) {
                    Button(L("清空暂存")) { model.clearStashed() }
                        .font(.system(size: 11))
                }
                SettingRow(label: L("显示暂存目录"), hint: nil) {
                    Button(L("在访达中打开")) { model.revealStashFolder() }
                        .font(.system(size: 11))
                }
            }
        }
    }
}
