import AppKit
import SwiftUI
import CoreText

/// 判断这台机器上有没有「用过的痕迹」：没有任何自己的键、也没有素材/待办存下来，才算真开箱
enum UsageStore {
    static var isFreshInstall: Bool {
        let d = UserDefaults.standard
        if d.bool(forKey: "welcome.done") { return false }
        let prefixes = ["pet.", "hardware.", "island.", "hud.", "clock.", "ai.", "shortcut."]
        let anyKey = d.dictionaryRepresentation().keys.contains { k in
            prefixes.contains { k.hasPrefix($0) }
        }
        if anyKey { return false }
        let dir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DynamicIsland")
        if let items = try? FileManager.default.contentsOfDirectory(atPath: dir.path),
           !items.isEmpty { return false }
        return true
    }
}

/// 开箱向导的状态：页码与两个选择，用 ObservableObject 而不是 @State
final class SearchField: ObservableObject {
    @Published var query = ""
}

@MainActor
final class WelcomeModel: ObservableObject {
    static let shared = WelcomeModel()
    enum Stage { case hello, guide, finale }
    let clock = HelloClock()
    let regionSearch = SearchField()
    let languageSearch = SearchField()
    @Published var stage: Stage = .hello
    @Published var page = 0
    @Published var notch = true
    @Published var region = RegionKit.regionDisplayName(UserDefaults.standard.string(forKey: "welcome.region") ?? "中国大陆")
    @Published var language = RegionKit.languageDisplayName(UserDefaults.standard.string(forKey: "welcome.lang") ?? "中文")
    /// 收尾页那行「已设成 …」的确认文案
    @Published var activationLine = ""
    @Published var activated = false
    @Published var finished = false
    @Published var writeProgress: CGFloat = 0
    @Published var showDone = false
    /// 没装 Ollama 就点「继续」时的提示
    @Published var skipOllamaWarning = false
}

// MARK: - 浅色规范（沿用设置助理的语言：浅灰画布、白卡、细描边、蓝作为唯一选中色）

private enum WP {
    static let card       = Color(white: 0.992)
    static let tile       = Color.white
    static let well       = Color(white: 0.945)
    static let title      = Color.black.opacity(0.88)
    static let body       = Color.black.opacity(0.52)
    static let tertiary   = Color.black.opacity(0.34)
    static let hairline   = Color.black.opacity(0.075)
    static let blue       = Color(red: 0.0, green: 0.45, blue: 0.90)
    static let totalSteps = 7
}

// MARK: - 世界数据：国家和地区 / 语言（全部取自系统 Locale，名称按中文）

enum WorldData {
    /// 清单跟着界面语言变：中文「中国大陆」、英文「China Mainland」、日文「中国本土」
    @MainActor static var regions: [String] { RegionKit.displayNames().regions }
    /// ISO 639 里的全部语言（含方言与古语）
    @MainActor static var languages: [String] { RegionKit.displayNames().languages }
}

struct WelcomeView: View {
    @ObservedObject var model: WelcomeModel
    @ObservedObject var island: IslandModel
    @ObservedObject var pet = PetStore.shared
    var onClose: () -> Void

    private let pageCount = WP.totalSteps
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: WelcomeModel, island: IslandModel, onClose: @escaping () -> Void) {
        self.model = model
        self.island = island
        self.onClose = onClose
    }

    var body: some View {
        ZStack {
            if model.stage == .hello {
                HelloWriteView(clock: model.clock, onDone: {
                    withAnimation(.easeInOut(duration: 0.45)) { model.stage = .guide }
                })
                .transition(.opacity)
            } else if model.stage == .guide {
                // 与哈喽界面同一层磨砂：同一套离屏模糊快照、同一档进度，不再另做一层“浅灰画布”
                DeskBackdrop(progress: 1.0)
                card
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
            } else {
                DeskBackdrop(progress: 1.0)
                finale
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .preferredColorScheme(model.stage == .hello ? .dark : .light)
    }

    private var card: some View {
        ZStack(alignment: .topLeading) {
            if model.skipOllamaWarning { skipWarningLayer }
            VStack(spacing: 0) {
                content
                    .id(model.page)
                    .transition(.opacity)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 46)
                    .padding(.top, 44)
                    .padding(.bottom, 22)
                    .blur(radius: model.skipOllamaWarning ? 6 : 0)

                Rectangle().fill(WP.hairline).frame(height: 0.7)

                footer
                    .padding(.horizontal, 26)
                    .frame(height: pullStripVisible ? 112 : 56)
                    .blur(radius: model.skipOllamaWarning ? 6 : 0)
            }

            HStack(spacing: 10) {
                if model.page > 0 {
                    Button {
                        withAnimation(ease(0.22)) {
                            model.page = max(0, model.page - 1)
                        }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(WP.title)
                            .frame(width: 30, height: 30)
                            .glassEffect(.regular.tint(.white.opacity(0.55)), in: Circle())
                            .overlay(
                                Circle().stroke(
                                    LinearGradient(colors: [.white.opacity(0.9), .white.opacity(0.15)],
                                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                                    lineWidth: 0.7)
                            )
                            .shadow(color: .black.opacity(0.10), radius: 5, x: 0, y: 2)
                    }
                    .buttonStyle(SpringGlassStyle())
                    .focusable(false)
                    .accessibilityLabel(L("上一步"))
                }
            }
            .padding(.leading, 20)
            .padding(.top, 18)
        }
        .frame(width: 900, height: pullStripVisible ? 664 : 600)
        .background(Squircle(radius: 72, exponent: 5.0).fill(WP.card))
        .clipShape(Squircle(radius: 72, exponent: 5.0))
        .overlay(Squircle(radius: 72, exponent: 5.0).stroke(Color.black.opacity(0.07), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.22), radius: 40, x: 0, y: 18)
    }

    @ViewBuilder
    private var content: some View {
        switch model.page {
        case 0: pageRegion
        case 1: pageLanguage
        case 2: pageLook
        case 3: pageHeader
        case 4: pagePet
        case 5: pageModel
        default: pageKeys
        }
    }

    // 统一版式：标题居中，下面一块放选项，整块在卡片里垂直居中
    private func pageShell<Body: View>(_ title: String, @ViewBuilder body: () -> Body) -> some View {
        VStack(spacing: 28) {
            Text(title)
                .font(.system(size: 30, weight: .semibold))
                .tracking(0.2)
                .foregroundColor(WP.title)
            body()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .padding(.horizontal, 46)
    }

    // MARK: - 1 国家与地区

    private var pageRegion: some View {
        PickerList(title: L("选择国家或地区"),
                   unit: L("个国家与地区"),
                   placeholder: L("搜索国家或地区"),
                   items: WorldData.regions,
                   selection: $model.region,
                   search: model.regionSearch)
    }

    // MARK: - 2 语言

    private var pageLanguage: some View {
        PickerList(title: L("选择语言"),
                   unit: L("种语言"),
                   placeholder: L("搜索语言"),
                   items: WorldData.languages,
                   selection: $model.language,
                   search: model.languageSearch)
    }

    private func listShell<Body: View>(height: CGFloat = 248, @ViewBuilder body: () -> Body) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(spacing: 0) { body() }
        }
        .frame(width: 560, height: height)
        .background(Squircle(radius: 14).fill(WP.tile))
        .overlay(Squircle(radius: 14).stroke(WP.hairline, lineWidth: 0.8))
        .clipShape(Squircle(radius: 14))
    }

    // MARK: - 3 贴法

    private var pageLook: some View {
        pageShell("它怎么贴在屏幕上") {
            HStack(spacing: 20) {
                lookTile(title: L("贴着刘海"), notch: true, selected: model.notch) { model.notch = true }
                lookTile(title: L("悬空胶囊"), notch: false, selected: !model.notch) { model.notch = false }
            }
        }
    }

    /// 屏幕缩略：直接把刘海的样子复刻出来，而不是"把胶囊贴在一个灰块上"
    private func screenThumb(notched: Bool) -> some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(white: 0.985), Color(white: 0.945)],
                           startPoint: .top, endPoint: .bottom)

            // 菜单栏上的几颗小图标：让"这是屏幕顶边"一眼能认出来
            HStack(spacing: 5) {
                Capsule().fill(Color.black.opacity(0.16)).frame(width: 10, height: 3)
                Capsule().fill(Color.black.opacity(0.16)).frame(width: 16, height: 3)
                Spacer(minLength: 0)
                Capsule().fill(Color.black.opacity(0.16)).frame(width: 8, height: 3)
                Capsule().fill(Color.black.opacity(0.16)).frame(width: 14, height: 3)
                Capsule().fill(Color.black.opacity(0.16)).frame(width: 6, height: 3)
            }
            .padding(.horizontal, 11)
            .padding(.top, 8)

            if notched {
                NotchThumb()
            } else {
                FlatIsland(width: 104, height: 23)
                    .shadow(color: .black.opacity(0.16), radius: 4, y: 2)
                    .padding(.top, 15)
            }
        }
    }

    private func lookTile(title: String, notch: Bool,
                          selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                screenThumb(notched: notch)
                    .frame(height: 124)
                    .clipShape(Squircle(radius: 10, exponent: 4.0))

                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(WP.title)
                    Spacer(minLength: 0)
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(WP.blue)
                        .opacity(selected ? 1 : 0)
                }
                .padding(.horizontal, 2)
                .padding(.top, 15)
                .padding(.bottom, 4)
            }
            .padding(14)
            .frame(width: 282)
            .background(Squircle(radius: 14).fill(WP.tile))
            .overlay(Squircle(radius: 14).stroke(selected ? WP.blue.opacity(0.8) : WP.hairline,
                                                 lineWidth: selected ? 1.6 : 0.8))
        }
        .buttonStyle(.plain)
        .focusable(false)
    }

    // MARK: - 4 顶栏什么时候出现

    private var pageHeader: some View {
        pageShell("什么时候让它出现") {
            VStack(spacing: 0) {
                switchRow(L("在顶栏显示日期"),
                          isOn: Binding(get: { island.showHeaderDate ?? false },
                                        set: { island.showHeaderDate = $0 }))
                Rectangle().fill(WP.hairline).frame(height: 0.7).padding(.horizontal, 18)
                switchRow(L("全屏应用时自动隐藏"),
                          isOn: Binding(get: { island.hideOnFullScreen ?? true },
                                        set: { island.hideOnFullScreen = $0 }))
            }
            .frame(width: 560)
            .background(Squircle(radius: 14).fill(WP.tile))
            .overlay(Squircle(radius: 14).stroke(WP.hairline, lineWidth: 0.8))
        }
    }

    private func switchRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 20) {
            Text(title)
                .font(.system(size: 13.5))
                .foregroundColor(WP.title)
            Spacer(minLength: 0)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(WP.blue)
        }
        .padding(.horizontal, 18)
        .frame(height: 56)
    }

    // MARK: - 5 桌宠

    private var pagePet: some View {
        pageShell("要不要挂一只小东西") {
            HStack(alignment: .center, spacing: 30) {
                ZStack(alignment: .top) {
                    LinearGradient(colors: [Color(white: 0.985), Color(white: 0.945)],
                                   startPoint: .top, endPoint: .bottom)
                    VStack(spacing: 0) {
                        FlatIsland(width: 92, height: 21)
                        Rectangle().fill(Color.black.opacity(0.34))
                            .frame(width: 1.3, height: 12)
                        hanger
                    }
                    .padding(.top, 6)
                }
                .frame(width: 236, height: 200)
                .clipShape(Squircle(radius: 10, exponent: 4.0))

                VStack(alignment: .leading, spacing: 18) {
                    Text(pet.asset == nil ? L("还没有桌宠") : L("已经挂上了一只"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(WP.title)

                    Button(action: pickPhotos) {
                        Text(pet.asset == nil ? L("挑照片…") : L("换一张…"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(WP.title)
                            .padding(.horizontal, 18)
                            .frame(height: 30)
                            .background(Squircle(radius: 8).fill(Color.white))
                            .overlay(Squircle(radius: 8).stroke(Color.black.opacity(0.14), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .disabled(pet.busy)

                    Toggle(isOn: Binding(get: { pet.enabled }, set: { pet.enabled = $0 })) {
                        Text(L("挂在岛下面"))
                            .font(.system(size: 12.5))
                            .foregroundColor(WP.title)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .tint(WP.blue)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.leading, 60)
        }
    }

    /// 挂件示意：用当前这只桌宠的剪影（去背景 + 纯 alpha 上色），不再拿人形占位图糊
    @ViewBuilder private var hanger: some View {
        if let sil = silhouetteImage() {
            Image(nsImage: sil)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(height: 98)
                .foregroundColor(Color(white: 0.08))
                // 照片下缘是硬切的，收尾处淡掉一点，才像一坨黑影而不是一块石头
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.0),
                                             .init(color: .black, location: 0.90),
                                             .init(color: .clear, location: 1.0)],
                                     startPoint: .top, endPoint: .bottom))
        } else {
            figure
        }
    }

    private static var silCache: [String: NSImage] = [:]

    /// 把当前桌宠的部件按位置拼成一张整图；调用方再用 template 渲染成剪影
    private func silhouetteImage() -> NSImage? {
        guard let asset = pet.asset else { return nil }
        let key = "\(asset.id)-\(asset.parts.count)-\(asset.single ?? "")"
        if let c = Self.silCache[key] { return c }

        // 有整图就直接用整图：拼出来的部件剪影容易糊成一坨
        if let whole = NSImage(contentsOf: pet.dir.appendingPathComponent("pet_full.png")) {
            Self.silCache[key] = whole
            return whole
        }

        let w: CGFloat = 360
        let h = w / CGFloat(max(0.2, asset.aspect))
        let out = NSImage(size: NSSize(width: w, height: h))
        out.lockFocus()
        if let single = asset.single, let img = pet.images[single] {
            img.draw(in: NSRect(x: 0, y: 0, width: w, height: h),
                     from: NSRect(origin: .zero, size: img.size),
                     operation: .sourceOver, fraction: 1)
        } else {
            for part in asset.parts.sorted(by: { $0.z < $1.z }) {
                guard let img = pet.images[part.file] else { continue }
                let r = NSRect(x: part.rect.minX * w,
                               y: (1 - part.rect.maxY) * h,
                               width: part.rect.width * w,
                               height: part.rect.height * h)
                img.draw(in: r, from: NSRect(origin: .zero, size: img.size),
                         operation: .sourceOver, fraction: 1)
            }
        }
        out.unlockFocus()
        Self.silCache[key] = out
        return out
    }

    /// 桌宠示意：一个能认出是人形的小剪影（浅色底上用实心深灰，不描阴影）
    private var figure: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color.black.opacity(0.42))
                .frame(width: 6, height: 26)
                .rotationEffect(.degrees(-24), anchor: .top)
                .offset(x: -17, y: 24)
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color.black.opacity(0.42))
                .frame(width: 6, height: 26)
                .rotationEffect(.degrees(24), anchor: .top)
                .offset(x: 17, y: 24)
            VStack(spacing: 3) {
                Circle().fill(Color.black.opacity(0.55)).frame(width: 18, height: 18)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.black.opacity(0.52))
                    .frame(width: 27, height: 38)
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color.black.opacity(0.40)).frame(width: 7, height: 22)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color.black.opacity(0.40)).frame(width: 7, height: 22)
                }
            }
        }
    }

    // MARK: - 6 本地模型

    private var pageModel: some View {
        pageShell(L("AI 用哪个模型")) {
            VStack(spacing: 14) {
                ollamaCard

                if installer.phase == .missing || isFailed {
                    modelHint
                } else if !isBusy {
                    if !downloadable.isEmpty { catalogRow }
                    modelList
                }
            }
        }
        .onAppear {
            installer.check()
            island.refreshLlamaModels()
        }
        .onChange(of: pull.finished) { _, done in
            if done { island.refreshLlamaModels() }
        }
    }

    @ObservedObject private var installer = OllamaInstaller.shared
    @ObservedObject private var pull = ModelPullService.shared

    private var pullStripVisible: Bool { pull.isRunning || pull.finished || !pull.errorText.isEmpty }

    private var isFailed: Bool {
        if case .failed = installer.phase { return true }
        return false
    }

    private var isBusy: Bool {
        switch installer.phase {
        case .preparing, .downloading, .unpacking, .installing, .done: return true
        default: return false
        }
    }

    // MARK: Ollama 状态卡

    @ViewBuilder
    private var ollamaCard: some View {
        switch installer.phase {
        case .checking:
            statusCard(dot: WP.tertiary, title: L("正在检查本机的 Ollama"), subtitle: "", trailing: nil)

        case .found(_, let place):
            statusCard(dot: Color(red: 0.20, green: 0.72, blue: 0.35),
                       title: L("已检测到 Ollama"),
                       subtitle: L("位置：") + place,
                       trailing: nil)

        case .missing, .failed:
            statusCard(dot: Color(red: 0.95, green: 0.62, blue: 0.12),
                       title: L("未检测到 Ollama"),
                       subtitle: isFailed ? failedText : L("本机模型要靠它来跑，需要先下载"),
                       trailing: AnyView(
                           Button {
                               installer.startDownload()
                           } label: {
                               Text(L("下载") + " · " + L("约 232 MB"))
                                   .font(.system(size: 12.5, weight: .semibold))
                                   .foregroundColor(.white)
                                   .padding(.horizontal, 18)
                                   .frame(height: 32)
                                   .background(Capsule().fill(WP.blue))
                           }
                           .buttonStyle(SpringGlassStyle())
                           .focusable(false)
                       ))

        case .preparing, .downloading, .unpacking, .installing, .done:
            updateCard
        }
    }

    private var failedText: String {
        if case .failed(let why) = installer.phase { return why }
        return ""
    }

    /// 真图标：直接取本机 Ollama.app 的图标；没装时退回占位
    private var ollamaBadge: some View {
        Group {
            if let icon = OllamaIcon.image {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 40, height: 40)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color(white: 0.94))
                    Image(systemName: "cylinder.split.1x2")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundColor(Color.black.opacity(0.6))
                }
                .frame(width: 40, height: 40)
            }
        }
    }

    private func statusCard(dot: Color, title: String, subtitle: String, trailing: AnyView?) -> some View {
        HStack(spacing: 14) {
            ollamaBadge

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Circle().fill(dot).frame(width: 7, height: 7)
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(WP.title)
                }
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundColor(WP.body)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let trailing { trailing }
        }
        .padding(.horizontal, 16)
        .frame(width: 560, height: 74)
        .background(Squircle(radius: 14).fill(WP.tile))
        .overlay(Squircle(radius: 14).stroke(WP.hairline, lineWidth: 0.8))
        .clipShape(Squircle(radius: 14))
    }

    // MARK: 下载 / 安装进度卡（照系统软件更新的那套）

    private var updateCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                ollamaBadge

                VStack(alignment: .leading, spacing: 5) {
                    Text(updateTitle)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(WP.title)
                    Text(updateSubtitle)
                        .font(.system(size: 11.5))
                        .foregroundColor(WP.body)
                }
                Spacer(minLength: 0)
                Text("\(Int(installer.progress * 100))%")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(WP.body)
            }

            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.black.opacity(0.09))
                    Capsule().fill(WP.blue)
                        .frame(width: max(2, g.size.width * CGFloat(installer.progress)))
                }
            }
            .frame(height: 5)
            .animation(.linear(duration: 0.28), value: installer.progress)
            .padding(.top, 14)

            HStack(spacing: 0) {
                Text(installer.etaText.isEmpty ? " " : installer.etaText)
                Spacer()
                Text(installer.speedText.isEmpty ? installer.receivedText
                        : installer.receivedText + "  ·  " + installer.speedText)
            }
            .font(.system(size: 11.5))
            .foregroundColor(WP.tertiary)
            .padding(.top, 8)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: 560)
        .background(Squircle(radius: 14).fill(WP.tile))
        .overlay(Squircle(radius: 14).stroke(WP.hairline, lineWidth: 0.8))
        .clipShape(Squircle(radius: 14))
        .onChange(of: installer.phase) { _, new in
            if case .done = new { island.refreshLlamaModels() }
        }
    }

    private var updateTitle: String {
        switch installer.phase {
        case .preparing: return L("正在准备下载")
        case .downloading: return L("正在下载 Ollama")
        case .unpacking: return L("正在解压 Ollama")
        case .installing: return L("正在安装 Ollama")
        case .done: return L("Ollama 已安装")
        default: return "Ollama"
        }
    }

    private var updateSubtitle: String {
        switch installer.phase {
        case .preparing: return L("正在连接国内镜像…")
        case .downloading: return L("从国内镜像下载安装包")
        case .unpacking: return L("展开安装包")
        case .installing: return L("拷贝到「应用程序」，比原位置更快启动")
        case .done:
            if case .done(let p) = installer.phase { return L("已安装到") + " " + p }
            return ""
        default: return ""
        }
    }

    // MARK: 模型清单（检测不到时给一句说明）

    private var modelHint: some View {
        Text(L("下载完成后就能挑模型了；也可以稍后在设置里再选。"))
            .font(.system(size: 12.5))
            .foregroundColor(WP.body)
            .frame(width: 560, alignment: .leading)
            .padding(.horizontal, 2)
    }

    private var catalogRow: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(L("可以现在就下载"))
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(WP.tertiary)
            HStack(spacing: 8) {
                ForEach(downloadable, id: \.name) { item in
                    Button { pull.pull(item.name) } label: {
                        HStack(spacing: 6) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.name)
                                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                                    .foregroundColor(WP.title)
                                Text(item.size)
                                    .font(.system(size: 11.5))
                                    .foregroundColor(WP.tertiary)
                            }
                            Image(systemName: "arrow.down.circle")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(WP.blue)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Squircle(radius: 8).fill(WP.tile))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleStyle())
                    .focusable(false)
                    .disabled(pull.isRunning)
                }
                Spacer(minLength: 0)
            }
        }
        .frame(width: 560)
    }

    private var downloadable: [(name: String, size: String, note: String)] {
        let installed = Set(island.llamaModels.map { $0 })
        return ModelPullService.catalog.filter { !installed.contains($0.name) }
    }

    private var modelList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                if !island.llamaModels.isEmpty {
                    ForEach(Array(island.llamaModels.enumerated()), id: \.element) { idx, name in
                        modelRow(name, selected: island.llamaModel == name) {
                            island.llamaModel = name
                        }
                        if idx < island.llamaModels.count - 1 {
                            Rectangle().fill(WP.hairline).frame(height: 0.7).padding(.leading, 18)
                        }
                    }
                } else {
                    Text(L("本机还没读到模型列表"))
                        .font(.system(size: 13))
                        .foregroundColor(WP.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 18)
                        .frame(height: 48)
                }

            }
        }
        .frame(width: 560, height: pullStripVisible ? 203 : 244)
        .background(Squircle(radius: 14).fill(WP.tile))
        .overlay(Squircle(radius: 14).stroke(WP.hairline, lineWidth: 0.8))
        .clipShape(Squircle(radius: 14))
        .mask(
            LinearGradient(stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: 0.92),
                .init(color: .clear, location: 1)
            ], startPoint: .top, endPoint: .bottom)
        )
    }

    private func modelRow(_ name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(name)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(WP.title)
                Spacer(minLength: 0)
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(WP.blue)
                    .opacity(selected ? 1 : 0)
            }
            .padding(.horizontal, 18)
            .frame(height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .focusable(false)
    }

    // MARK: - 7 快捷键

    private var pageKeys: some View {
        pageShell("记住这一个键") {
            VStack(spacing: 26) {
                HStack(spacing: 10) {
                    ForEach(["⌥", "⌘", "I"], id: \.self) { k in
                        Text(k)
                            .font(.system(size: 21, weight: .medium))
                            .foregroundColor(WP.title)
                            .frame(width: 52, height: 52)
                            .background(Squircle(radius: 10, exponent: 4.0).fill(Color.white))
                            .overlay(Squircle(radius: 10, exponent: 4.0)
                                .stroke(Color.black.opacity(0.14), lineWidth: 0.9))
                    }
                }

                switchRow(L("启用全局快捷键"),
                          isOn: Binding(get: { island.hotKeyEnabled ?? true },
                                        set: { island.hotKeyEnabled = $0 }))
                    .frame(width: 560)
                    .background(Squircle(radius: 14).fill(WP.tile))
                    .overlay(Squircle(radius: 14).stroke(WP.hairline, lineWidth: 0.8))
            }
        }
    }

    // MARK: - 收尾：像 Hello 那面一样，只有一句「欢迎使用」

    private var finale: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(0.34).ignoresSafeArea()

                VStack(spacing: 18) {
                    SkeletalText(text: "欢迎使用",
                                 progress: 1, autoAnimate: true)
                        .shadow(color: .black.opacity(0.30), radius: 26, x: 0, y: 10)

                    Text(model.activated ? "已设为 \(model.activationLine)" : "正在按你的选择设置灵动岛…")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.white.opacity(model.activated ? 0.92 : 0.62))
                        .shadow(color: .black.opacity(0.35), radius: 6, x: 0, y: 2)
                        .opacity(model.writeProgress > 0.6 ? 1 : 0)
                        .animation(.easeOut(duration: 0.35), value: model.activated)
                }
                .offset(y: -34)

                VStack {
                    Spacer()
                    Button(action: finish) {
                        Text(L("完成"))
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(WP.title)
                            .padding(.horizontal, 54)
                            .frame(height: 42)
                            .background(Capsule().fill(Color.white.opacity(0.90)))
                            .glassEffect(.regular.interactive(), in: Capsule())
                            .overlay(
                                Capsule().stroke(
                                    LinearGradient(colors: [.white.opacity(0.92), .white.opacity(0.16)],
                                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                                    lineWidth: 0.7)
                            )
                            .shadow(color: .black.opacity(0.18), radius: 12, x: 0, y: 5)
                    }
                    .buttonStyle(SpringGlassStyle())
                    .focusable(false)
                    .keyboardShortcut(.return, modifiers: [])
                    .opacity(model.showDone ? 1 : 0)
                    .scaleEffect(model.showDone ? 1 : 0.92)
                    .allowsHitTesting(model.showDone)
                    .padding(.bottom, 108)
                }
            }
        }
        .onAppear {
            model.writeProgress = 0
            model.showDone = false
            DispatchQueue.main.async {
                withAnimation(.linear(duration: 1.5)) { model.writeProgress = 1 }
            }
            // 写完「欢迎使用」后开始激活：把地区/语言写进灵动岛
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.85) {
                activate()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.95) {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.68)) { model.showDone = true }
            }
        }
    }


    // MARK: - 底栏

    private var skipWarningLayer: some View {
        ZStack {
            Color.white.opacity(0.72)
                .contentShape(Rectangle())
                .onTapGesture {}

            VStack(alignment: .leading, spacing: 0) {
                Text(L("没有检测到 Ollama"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(WP.title)
                    .padding(.bottom, 8)

                Text(L("没有 Ollama，AI 功能可能会受限：本地模型暂时用不了，AI 面板会显示不可用。"))
                    .font(.system(size: 13.5))
                    .foregroundColor(WP.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(3)
                    .padding(.bottom, 20)

                HStack(spacing: 10) {
                    Spacer()
                    Button(L("仍然继续")) {
                        withAnimation(ease(0.16)) { model.skipOllamaWarning = false }
                        advancePast()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundColor(WP.body)
                    .padding(.horizontal, 18)
                    .frame(height: 36)
                    .background(Squircle(radius: 10).fill(WP.well))
                    .keyboardShortcut(.cancelAction)

                    Button(L("去下载")) {
                        withAnimation(ease(0.16)) { model.skipOllamaWarning = false }
                        installer.startDownload()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 24)
                    .frame(height: 36)
                    .background(Capsule().fill(WP.blue))
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 22)
            .frame(width: 396)
            .background(
                Squircle(radius: 22).fill(Color.white)
                    .shadow(color: .black.opacity(0.22), radius: 34, x: 0, y: 10)
            )
            .overlay(Squircle(radius: 22).stroke(Color.black.opacity(0.06), lineWidth: 0.8))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity)
        .zIndex(3)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            if pullStripVisible { pullStrip }
            footerRow
        }
    }

    // 底部拉长的一小段：进度条 + 剩余时间 + 后台说明
    private var pullStrip: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text(pull.errorText.isEmpty
                     ? L("正在下载") + " " + pull.model
                     : L("下载失败") + " " + (pull.errorText.isEmpty ? "" : "· " + pull.errorText))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(pull.errorText.isEmpty ? WP.title : Color(red: 0.82, green: 0.22, blue: 0.18))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if pull.isRunning {
                    Button(L("取消")) { pull.cancel() }
                        .buttonStyle(SpringGlassStyle())
                        .font(.system(size: 11.5))
                        .foregroundColor(WP.tertiary)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .fixedSize()
                        .focusable(false)
                }
                if pull.errorText.isEmpty, let pct = progressPercent {
                    Text(pct).font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundColor(WP.body)
                }
            }

            if pull.errorText.isEmpty {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.black.opacity(0.12))
                        Capsule().fill(WP.blue)
                            .frame(width: max(2, g.size.width * CGFloat(pull.progress)))
                    }
                }
                .frame(height: 5)
                .animation(.linear(duration: 0.28), value: pull.progress)

                HStack(spacing: 0) {
                    Text([pull.etaText, pull.bytesText, pull.speedText]
                            .filter { !$0.isEmpty }.joined(separator: "  ·  "))
                        .font(.system(size: 11.5))
                        .foregroundColor(WP.tertiary)
                    Spacer(minLength: 8)
                    Text(L("后台继续下载，可在设置里查看进度"))
                        .font(.system(size: 11.5))
                        .foregroundColor(WP.tertiary)
                }
            } else {
                Text(L("可以稍后再试；模型列表不受影响"))
                    .font(.system(size: 11.5))
                    .foregroundColor(WP.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private var progressPercent: String? {
        guard pull.isRunning || pull.finished else { return nil }
        return "\(Int(pull.progress * 100))%"
    }

    private var footerRow: some View {
        HStack(spacing: 0) {
            HStack(spacing: 5) {
                ForEach(0..<pageCount, id: \.self) { i in
                    Circle()
                        .fill(Color.black.opacity(i == model.page ? 0.42 : 0.10))
                        .frame(width: 6, height: 6)
                }
            }

            if model.page == 0 {
                Button(L("跳过")) {
                    withAnimation(.easeInOut(duration: 0.35)) {
                        model.stage = .finale
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundColor(WP.body)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .padding(.leading, 14)
            }

            Spacer()

            Button(action: advance) {
                Text(L("继续"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 27)
                    .frame(height: 34)
                    .background(Capsule().fill(WP.blue))
                    .background(Capsule().fill(Color.white.opacity(0.001)))
                    .glassEffect(.regular.interactive(), in: Capsule())
                    .overlay(
                        Capsule().stroke(
                            LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.04)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            lineWidth: 0.8)
                    )
                    .shadow(color: WP.blue.opacity(0.28), radius: 8, x: 0, y: 3)
            }
            .buttonStyle(SpringGlassStyle())
            .focusable(false)
            .padding(.leading, 10)
        }
    }

    private func ghostButton(_ title: String, action: @escaping () -> Void) -> some View {
        Text(title)
            .font(.system(size: 12))
            .foregroundColor(WP.body)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
    }

    private func ease(_ d: Double) -> Animation? {
        reduceMotion ? nil : .easeInOut(duration: d)
    }

    private func advance() {
        // 模型页：没装 Ollama（也没在下载）就点继续，先提示 AI 会受限
        if model.page == 5, !isBusy {
            switch installer.phase {
            case .missing, .failed:
                withAnimation(ease(0.18)) { model.skipOllamaWarning = true }
                return
            default:
                break
            }
        }
        advancePast()
    }

    private func advancePast() {
        if model.page < pageCount - 1 {
            withAnimation(ease(0.22)) { model.page += 1 }
        } else {
            withAnimation(.easeInOut(duration: 0.35)) { model.stage = .finale }
        }
    }

    /// 激活：地区 → 语言 → 温度单位 / 默认城市 / 日期写法 / 12-24 小时制 / AI 回答语言
    private func activate() {
        // 先把前面几页选的形态与偏好落盘（之前只是改了内存里的值，没写盘）
        island.setForceNotch(model.notch)
        if !island.llamaModel.isEmpty {
            UserDefaults.standard.set(island.llamaModel, forKey: "llamaModel")
        }
        island.saveSettings()

        let line = RegionKit.activate(region: model.region,
                                      language: model.language,
                                      island: island)
        model.activationLine = line
        withAnimation(.easeOut(duration: 0.35)) { model.activated = true }
    }

    private func finish() {
        if !model.activated { activate() }
        model.finished = true
        UserDefaults.standard.set(true, forKey: "welcome.done")
        onClose()
    }

    private func pickPhotos() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        panel.prompt = "建桌宠"
        panel.message = "最多 5 张，同一角色的不同角度更好"
        guard panel.runModal() == .OK else { return }
        pet.importPhotos(Array(panel.urls.prefix(5)), style: pet.style)
    }
}

// MARK: - 2D 示意件

/// 超椭圆（squircle）：苹果图标/卡片的连续曲率，而不是四段圆弧硬拼
struct Squircle: Shape {
    var radius: CGFloat = 16
    /// 苹果连续曲率近似：n≈4.5，越大越方
    var exponent: CGFloat = 4.5

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let r = min(radius, min(rect.width, rect.height) / 2)
        let n = exponent
        let seg = 24

        func corner(_ cx: CGFloat, _ cy: CGFloat, _ sx: CGFloat, _ sy: CGFloat, _ t: CGFloat) -> CGPoint {
            CGPoint(x: cx + pow(abs(cos(t)), 2 / n) * r * sx,
                    y: cy + pow(abs(sin(t)), 2 / n) * r * sy)
        }

        p.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        // 右上
        for i in 0...seg {
            let t = (1 - CGFloat(i) / CGFloat(seg)) * .pi / 2
            p.addLine(to: corner(rect.maxX - r, rect.minY + r, 1, -1, t))
        }
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        // 右下
        for i in 0...seg {
            let t = CGFloat(i) / CGFloat(seg) * .pi / 2
            p.addLine(to: corner(rect.maxX - r, rect.maxY - r, 1, 1, t))
        }
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        // 左下
        for i in 0...seg {
            let t = (1 - CGFloat(i) / CGFloat(seg)) * .pi / 2
            p.addLine(to: corner(rect.minX + r, rect.maxY - r, -1, 1, t))
        }
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        // 左上
        for i in 0...seg {
            let t = CGFloat(i) / CGFloat(seg) * .pi / 2
            p.addLine(to: corner(rect.minX + r, rect.minY + r, -1, -1, t))
        }
        p.closeSubpath()
        return p
    }
}

/// 液态玻璃的按压回弹：按下缩一点，松开用弹簧回到原位
struct RowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.black.opacity(configuration.isPressed ? 0.045 : 0))
    }
}

struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

@MainActor
enum OllamaIcon {
    static let image: NSImage? = {
        guard let hit = OllamaInstaller.locate() else { return nil }
        let base = NSWorkspace.shared.icon(forFile: hit.path)
        guard let copy = base.copy() as? NSImage else { return base }
        copy.size = NSSize(width: 512, height: 512)
        return copy
    }()
}

struct SpringGlassStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.52, blendDuration: 0),
                       value: configuration.isPressed)
    }
}


// MARK: - 苹果原生描边字体 Macintosh Skeletal

enum SkeletalFont {
    static let font: CTFont? = {
        let url = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/SetupAssistantSupportUI.framework/Versions/A/Resources/MacintoshSkeletal.otf")
        if FileManager.default.fileExists(atPath: url.path) {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            return CTFontCreateWithName("MacintoshSkeletal-Regular" as CFString, 100, nil)
        }
        return nil
    }()
}

/// 用系统里那个「只在开机/激活时出现」的 Macintosh Skeletal 字体。
/// 不再按 CFF 轮廓描边（那串点把多笔画首尾硬连成一条线，会多出一条假连接），
/// 而是读 strk 表：每笔独立的中心线 + 逐点半径，填成真正的管状笔画。
final class SkeletalGlyphView: NSView {
    var text: String = "欢迎使用" { didSet { if text != oldValue { needsDisplay = true } } }
    /// 有官方 Hello/<code>.json 的语言就用那份数据（笔画已接好），否则退回字体
    var code: String? { didSet { if code != oldValue { needsDisplay = true } } }
    var progress: Double = 1 { didSet { needsDisplay = true } }
    /// 线宽倍率：擦除带扫过时笔画先鼓起 19.5% 再平复（官方开机动效）
    var widthBoost: CGFloat = 1 { didSet { if widthBoost != oldValue { needsDisplay = true } } }
    private var timer: Timer?
    private var startedAt = Date()

    struct Layered {
        var stroke: SkeletalInk.Stroke
        var offset: CGPoint
        var length: CGFloat
    }

    private static var inkCache: [String: (items: [Layered], box: CGRect)] = [:]

    /// 整行文本的笔画：多字形按各自位置拼在一起，中/日/韩是单个连写字形，拉丁语是逐字母
    static func ink(_ text: String, code: String?) -> (items: [Layered], box: CGRect)? {
        let key = (code ?? "-") + "|" + text
        if let hit = inkCache[key] { return hit }

        if let c = code, let official = HelloInk.strokes(code: c) {
            var items: [Layered] = []
            var minX = CGFloat.greatestFiniteMagnitude, minY = CGFloat.greatestFiniteMagnitude
            var maxX = -CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
            for st in official {
                var len: CGFloat = 0
                for k in 1..<st.points.count {
                    len += hypot(st.points[k].x - st.points[k-1].x, st.points[k].y - st.points[k-1].y)
                }
                items.append(Layered(stroke: SkeletalInk.Stroke(points: st.points, radii: st.radii, closed: false),
                                     offset: .zero, length: max(len, 0.001)))
                for (j, p) in st.points.enumerated() {
                    let r = st.radii[j]
                    minX = min(minX, p.x - r); maxX = max(maxX, p.x + r)
                    minY = min(minY, p.y - r); maxY = max(maxY, p.y + r)
                }
            }
            guard !items.isEmpty, maxX > minX else { return nil }
            let out = (items: items, box: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
            inkCache[key] = out
            return out
        }

        guard let base = SkeletalFont.font else { return nil }
        let font = CTFontCreateCopyWithAttributes(base, 1000, nil, nil)
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: [.font: font]))
        let runs = CTLineGetGlyphRuns(line) as! [CTRun]
        var items: [Layered] = []
        var minX = CGFloat.greatestFiniteMagnitude, minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
        for run in runs {
            let n = CTRunGetGlyphCount(run)
            guard n > 0 else { continue }
            var glyphs = [CGGlyph](repeating: 0, count: n)
            CTRunGetGlyphs(run, CFRange(location: 0, length: n), &glyphs)
            var pos = [CGPoint](repeating: .zero, count: n)
            CTRunGetPositions(run, CFRange(location: 0, length: n), &pos)
            for i in 0..<n {
                let strokes = SkeletalInk.strokes(for: glyphs[i])
                let off = CGPoint(x: pos[i].x / 1000, y: pos[i].y / 1000)
                for s in strokes {
                    var len: CGFloat = 0
                    for k in 1..<max(1, s.points.count) {
                        len += hypot(s.points[k].x - s.points[k-1].x, s.points[k].y - s.points[k-1].y)
                    }
                    items.append(Layered(stroke: s, offset: off, length: max(len, 0.001)))
                    for (j, p) in s.points.enumerated() {
                        let r = s.radii[j] * SkeletalInk.radiusBoost
                        let x = p.x + off.x, y = p.y + off.y
                        minX = min(minX, x - r); maxX = max(maxX, x + r)
                        minY = min(minY, y - r); maxY = max(maxY, y + r)
                    }
                }
            }
        }
        guard !items.isEmpty, maxX > minX else { return nil }

        // 连接：strk 每笔的 start/end 带 target 与 tangency，同一字形里相邻两笔、
        // 以及连写字母之间，端点其实是同一个点。按端点重合把它们接成一笔连续画，
        // 否则两头各盖一个圆帽，接缝处会鼓出一颗疙瘩。
        var chained: [Layered] = []
        for it in items {
            if var last = chained.last,
               let lp = last.stroke.points.last,
               let fp = it.stroke.points.first,
               let lr = last.stroke.radii.last,
               let fr = it.stroke.radii.first {
                let ax = lp.x + last.offset.x, ay = lp.y + last.offset.y
                let bx = fp.x + it.offset.x, by = fp.y + it.offset.y
                if hypot(ax - bx, ay - by) < 0.012 {
                    let shift = CGPoint(x: it.offset.x - last.offset.x, y: it.offset.y - last.offset.y)
                    var pts = last.stroke.points
                    var rs = last.stroke.radii
                    for (k, p) in it.stroke.points.enumerated() {
                        pts.append(CGPoint(x: p.x + shift.x, y: p.y + shift.y))
                        rs.append(it.stroke.radii[k])
                    }
                    last.stroke = SkeletalInk.Stroke(points: pts, radii: rs, closed: last.stroke.closed || it.stroke.closed)
                    last.length += it.length
                    _ = (lr, fr)
                    chained[chained.count - 1] = last
                    continue
                }
            }
            chained.append(it)
        }

        let out = (items: chained, box: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
        inkCache[key] = out
        return out
    }

    override var isFlipped: Bool { true }

    /// 逐笔写出来：60fps 推进，全程 duration 秒
    func animateWrite(delay: Double = 0.55, duration: Double = 2.0) {
        timer?.invalidate()
        progress = 0
        startedAt = Date().addingTimeInterval(delay)
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            let p = max(0, min(1, Date().timeIntervalSince(self.startedAt) / duration))
            self.progress = p
            if p >= 1 { t.invalidate() }
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext,
              let ink = Self.ink(text, code: code) else { return }
        let box = ink.box
        guard box.width > 0.001, box.height > 0.001 else { return }
        let inset: CGFloat = 24
        // 所有语言统一按字高定大小：短词不会被放大成巨字，长词才按宽度收
        let targetH = (bounds.height - inset * 2) * 0.66
        var scale = targetH / box.height
        let maxW = bounds.width - inset * 2
        if box.width * scale > maxW { scale = maxW / box.width }
        ctx.saveGState()
        ctx.translateBy(x: (bounds.width - box.width * scale) / 2,
                        y: (bounds.height + box.height * scale) / 2)
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -box.minX, y: -box.minY)

        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.setFillColor(white)
        ctx.setStrokeColor(white)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // 每一笔：strk 的中心线按长度截断，再用该笔的半径描边；圆头由 CG 负责
        let total = max(1, ink.items.count)
        let head = progress >= 1 ? total : Int(progress * Double(total))
        for (i, item) in ink.items.enumerated() {
            if i > head { break }
            let frac: CGFloat = (i < head || progress >= 1)
                ? 1
                : CGFloat(progress * Double(total) - Double(head))
            let s = SkeletalInk.truncate(SkeletalInk.densify(item.stroke), fraction: frac)
            let (path, width) = SkeletalInk.centerline(s, offset: item.offset, unit: 1)
            guard !path.isEmpty else { continue }
            if width <= 0 {
                ctx.addPath(path); ctx.fillPath()
            } else {
                ctx.setLineWidth(width * widthBoost)
                ctx.addPath(path); ctx.strokePath()
            }
        }
        ctx.restoreGState()
    }
}

struct SkeletalText: View {
    var text: String
    var progress: Double
    var box: CGSize = CGSize(width: 640, height: 250)
    var code: String? = nil
    var widthBoost: CGFloat = 1
    var autoAnimate: Bool = true

    var body: some View {
        SkeletalRepresentable(text: text, progress: progress, code: code,
                              widthBoost: widthBoost, autoAnimate: autoAnimate)
            .frame(width: box.width, height: box.height)
    }
}

struct SkeletalRepresentable: NSViewRepresentable {
    var text: String
    var progress: Double
    var code: String? = nil
    var widthBoost: CGFloat = 1
    /// 由外部推进进度（问候轮播）时不要再自己跑一遍动画，否则两边打架会闪
    var autoAnimate: Bool = true
    func makeNSView(context: Context) -> SkeletalGlyphView {
        let v = SkeletalGlyphView()
        v.text = text
        v.code = code
        v.widthBoost = widthBoost
        v.progress = autoAnimate ? 0 : progress
        if autoAnimate { DispatchQueue.main.async { v.animateWrite() } }
        return v
    }
    func updateNSView(_ v: SkeletalGlyphView, context: Context) {
        if v.text != text || v.code != code {
            v.text = text
            v.code = code
            if autoAnimate { v.animateWrite() }
        }
        v.widthBoost = widthBoost
        if !autoAnimate { v.progress = progress }
    }
}

/// 纯平的岛示意：一块实心黑胶囊，一条浅边。没有渐变、没有内发光、没有投影。
/// 真实刘海：上沿贴着屏幕边，只有底下两个圆角——和 MacBook 的 notch 一致
struct NotchThumb: View {
    var width: CGFloat = 76
    var height: CGFloat = 26

    var body: some View {
        UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 8,
                               bottomTrailingRadius: 8, topTrailingRadius: 0,
                               style: .continuous)
            .fill(Color.black)
            .frame(width: width, height: height)
            .overlay(alignment: .trailing) {
                Circle().fill(Color(white: 0.22))
                    .frame(width: 5, height: 5)
                    .padding(.trailing, 7)
                    .padding(.bottom, 10)
            }
            .frame(maxWidth: .infinity, alignment: .center)
    }
}

struct FlatIsland: View {
    var width: CGFloat = 160
    var height: CGFloat = 34

    var body: some View {
        RoundedRectangle(cornerRadius: height / 2, style: .continuous)
            .fill(Color.black)
            .frame(width: width, height: height)
            .overlay(RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                .stroke(Color.white.opacity(0.10), lineWidth: 0.6))
    }
}

/// 首次开箱：桌面磨砂 + 中央向导卡。App 是 LSUIElement，所以自己铺一层覆盖窗
@MainActor
final class WelcomeWindowController {
    static let shared = WelcomeWindowController()
    private var window: NSWindow?

    func show(model island: IslandModel) {
        if let w = window {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        guard let screen = NSScreen.main else { return }
        let w = WelcomeWindow(contentRect: screen.frame,
                              styleMask: [.borderless],
                              backing: .buffered, defer: false)
        w.title = ""
        w.isOpaque = false
        w.hasShadow = false
        w.backgroundColor = .clear
        // 盖住菜单栏和 Dock，才像系统开箱那一刻；
        if CommandLine.arguments.contains("--welcome-float") {
            // 演示/录制时降到普通浮层，系统录屏才拍得到
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)))
        } else {
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
        }
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.isReleasedWhenClosed = false

        let model = WelcomeModel.shared
        model.page = 0
        if CommandLine.arguments.contains("--welcome-guide") {
            model.stage = .guide
        }
        if CommandLine.arguments.contains("--welcome-finale") {
            model.stage = .finale
        }
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--welcome-page=") }),
           let n = Int(arg.dropFirst("--welcome-page=".count)) {
            model.page = min(max(n, 0), WP.totalSteps - 1)
            model.stage = .guide
        }

        let root = WelcomeView(model: model, island: island, onClose: { [weak w] in
            w?.close()
        })

        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: screen.frame.size)
        host.autoresizingMask = [.width, .height]
        w.contentView = host
        // Esc 也能退出，别把人困在向导里
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak w] ev in
            if ev.keyCode == 53, let w = w, w.isVisible {
                w.close()
                return nil
            }
            return ev
        }
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
        w.alphaValue = 1
        NSApp.activate(ignoringOtherApps: true)
        window = w
    }
}

/// 带搜索框的长列表：标题 + 总数 + 搜索 + 可滚动的选择列表
private struct PickerList: View {
    var title: String
    var unit: String
    var placeholder: String
    var items: [String]
    @Binding var selection: String
    @ObservedObject var search: SearchField

    private var query: String { search.query }

    private var filtered: [String] {
        let q = search.query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return items }
        return items.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 7) {
                Text(title)
                    .font(.system(size: 30, weight: .semibold))
                    .tracking(0.2)
                    .foregroundColor(WP.title)
                Text(L("共") + " \(items.count) " + unit)
                    .font(.system(size: 12.5))
                    .foregroundColor(WP.tertiary)
            }

            VStack(spacing: 0) {
                searchField
                Rectangle().fill(WP.hairline).frame(height: 0.7)
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 0) {
                            ForEach(filtered, id: \.self) { name in
                                row(name)
                                if name != filtered.last {
                                    Rectangle().fill(WP.hairline)
                                        .frame(height: 0.7)
                                        .padding(.leading, 18)
                                }
                            }
                            if filtered.isEmpty {
                                Text("没有找到“\(search.query)”")
                                    .font(.system(size: 12.5))
                                    .foregroundColor(WP.tertiary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 30)
                            }
                        }
                    }
                    .frame(height: 330)
                    // 顶部淡出一点，滚动到半行时不会露出被切掉的字
                    .overlay(alignment: .top) {
                        LinearGradient(colors: [WP.tile, WP.tile.opacity(0)],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: 12)
                            .allowsHitTesting(false)
                    }
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            proxy.scrollTo(selection, anchor: .center)
                        }
                    }
                }
            }
            .frame(width: 560)
            .background(Squircle(radius: 14).fill(WP.tile))
            .overlay(Squircle(radius: 14).stroke(WP.hairline, lineWidth: 0.8))
            .clipShape(Squircle(radius: 14))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .padding(.horizontal, 46)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(WP.tertiary)
            AppKitTextField(text: $search.query, placeholder: placeholder)
            if !search.query.isEmpty {
                Button {
                    search.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(WP.tertiary)
                }
                .buttonStyle(.plain)
                .focusable(false)
            }
        }
        .padding(.horizontal, 15)
        .frame(height: 41)
    }

    private func row(_ name: String) -> some View {
        Button {
            selection = name
        } label: {
            HStack(spacing: 12) {
                Text(name)
                    .font(.system(size: 13.5, weight: selection == name ? .medium : .regular))
                    .foregroundColor(WP.title)
                Spacer(minLength: 0)
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(WP.blue)
                    .opacity(selection == name ? 1 : 0)
            }
            .padding(.horizontal, 18)
            .frame(height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .id(name)
    }
}

/// 无边框窗口里的 SwiftUI TextField 拿不到键盘焦点，这里换成 AppKit 的输入框，
/// 出现时直接把 first responder 抢过来，用户一进来就能打字搜索
private struct AppKitTextField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String

    final class Coord: NSObject, NSTextFieldDelegate {
        var binding: Binding<String>
        init(_ b: Binding<String>) { binding = b }
        func controlTextDidChange(_ n: Notification) {
            guard let f = n.object as? NSTextField else { return }
            binding.wrappedValue = f.stringValue
        }
    }

    func makeCoordinator() -> Coord { Coord($text) }

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = .systemFont(ofSize: 13)
        f.textColor = NSColor.black.withAlphaComponent(0.88)
        f.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: NSColor.black.withAlphaComponent(0.34),
                .font: NSFont.systemFont(ofSize: 13)
            ])
        f.delegate = context.coordinator
        DispatchQueue.main.async {
            if let w = f.window { w.makeFirstResponder(f) }
        }
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        if f.stringValue != text { f.stringValue = text }
        context.coordinator.binding = $text
    }
}

/// 无边框窗口默认 canBecomeKey = false，键盘事件（搜索框、Esc）全都会被丢掉
final class WelcomeWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override var acceptsFirstResponder: Bool { true }
}
