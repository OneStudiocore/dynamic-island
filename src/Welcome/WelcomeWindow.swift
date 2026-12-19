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
    /// 条款页：勾了同意才能继续
    @Published var termsAgreed = false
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
    static let totalSteps = 10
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
                // 再统一压一层暗纱：亮壁纸/窗口虚化后不会在白卡外圈晕出一圈白光
                Color.black.opacity(0.22)
                    .ignoresSafeArea()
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
        case 6: pageComfy
        case 7: pageHelpers
        case 8: pageKeys
        default: pageTerms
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
                          isOn: Binding(get: { island.showHeaderDate },
                                        set: { island.showHeaderDate = $0 }))
                Rectangle().fill(WP.hairline).frame(height: 0.7).padding(.horizontal, 18)
                switchRow(L("全屏应用时自动隐藏"),
                          isOn: Binding(get: { island.hideOnFullScreen },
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

    /// 本机内存能力档：低内存直接提示不可用，其余按档位推荐模型
    private let capability = LocalAICapability.current

    private var pageModel: some View {
        pageShell(L("AI 用哪个模型")) {
            if capability.localSupported {
                VStack(spacing: 11) {
                    memoryBanner
                    ollamaCard

                    if installer.phase == .missing || isFailed {
                        modelHint
                    } else if !isBusy {
                        if !downloadable.isEmpty { catalogRow }
                        modelList
                    }
                }
            } else {
                unsupportedAICard
            }
        }
        .onAppear {
            // 内存不够时不再引导安装 Ollama，避免下了也跑不动
            guard capability.localSupported else { return }
            installer.check()
            island.refreshLlamaModels()
        }
        .onChange(of: pull.finished) { _, done in
            if done { island.refreshLlamaModels() }
        }
    }

    /// 内存检测 + 推荐档位条
    private var memoryBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "memorychip")
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(WP.blue)
                .frame(width: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text(String(format: L("检测到本机内存 %d GB"), capability.memoryGB))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(WP.title)
                Text(L(capability.adviceKey))
                    .font(.system(size: 11.5))
                    .foregroundColor(WP.body)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            if let best = capability.bestModelName(from: ModelPullService.catalog) {
                Text(L("推荐") + " " + best)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(WP.blue)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(Capsule().fill(WP.blue.opacity(0.10)))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(width: 560)
        .background(Squircle(radius: 14).fill(WP.tile))
        .overlay(Squircle(radius: 14).stroke(WP.hairline, lineWidth: 0.8))
        .clipShape(Squircle(radius: 14))
    }

    /// 低内存：本地 AI 不可用，给出云端出路，不硬拦整个向导
    private var unsupportedAICard: some View {
        VStack(spacing: 14) {
            ZStack {
                Squircle(radius: 18)
                    .fill(Color(red: 0.95, green: 0.62, blue: 0.12).opacity(0.12))
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundColor(Color(red: 0.92, green: 0.55, blue: 0.10))
            }
            .frame(width: 64, height: 64)

            Text(L("AI 能力不可用"))
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(WP.title)

            Text(String(format: L("这台设备只有 %d GB 内存，跑不了本地大模型（至少需要 8 GB）。基础功能可以继续使用；也可以配置云端模型来使用 AI。"), capability.memoryGB))
                .font(.system(size: 13))
                .foregroundColor(WP.body)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .frame(width: 460)

            HStack(spacing: 10) {
                Button {
                    withAnimation(ease(0.22)) { model.page = 8 }
                } label: {
                    Text(L("去配置云端模型"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 22)
                        .frame(height: 36)
                        .background(Capsule().fill(WP.blue))
                }
                .buttonStyle(SpringGlassStyle())
                .focusable(false)

                Button {
                    advancePast()
                } label: {
                    Text(L("稍后再说"))
                        .font(.system(size: 13))
                        .foregroundColor(WP.body)
                        .padding(.horizontal, 22)
                        .frame(height: 36)
                        .background(Squircle(radius: 10).fill(WP.well))
                }
                .buttonStyle(SpringGlassStyle())
                .focusable(false)
            }
            .padding(.top, 4)
        }
        .frame(width: 560)
        .padding(.vertical, 30)
        .background(Squircle(radius: 18).fill(WP.tile))
        .overlay(Squircle(radius: 18).stroke(WP.hairline, lineWidth: 0.8))
        .clipShape(Squircle(radius: 18))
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
        VStack(alignment: .leading, spacing: 5) {
            Text(L("可以现在就下载"))
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(WP.tertiary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(orderedCatalog) { item in
                        let isBest = item.name == capability.bestModelName(from: ModelPullService.catalog)
                        Button { pull.pull(item.name) } label: {
                            HStack(spacing: 6) {
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 5) {
                                        Text(item.name)
                                            .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                                            .foregroundColor(WP.title)
                                        if isBest {
                                            Text(L("推荐"))
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .foregroundColor(.white)
                                                .padding(.horizontal, 5)
                                                .frame(height: 14)
                                                .background(Capsule().fill(WP.blue))
                                        }
                                    }
                                    Text(item.size)
                                        .font(.system(size: 11))
                                        .foregroundColor(WP.tertiary)
                                }
                                Image(systemName: "arrow.down.circle")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(WP.blue)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Squircle(radius: 8).fill(WP.tile))
                            .overlay(
                                Squircle(radius: 8)
                                    .stroke(isBest ? WP.blue.opacity(0.45) : WP.hairline,
                                            lineWidth: isBest ? 1 : 0.8)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressScaleStyle())
                        .focusable(false)
                        .disabled(pull.isRunning)
                    }
                }
            }
        }
        .frame(width: 560)
    }

    /// 可下载模型：按内存过滤后，把本机最推荐的那个排到最前，避免横向滚动时被裁在末尾
    private var orderedCatalog: [ModelPullService.CatalogModel] {
        let items = downloadable
        guard let best = capability.bestModelName(from: ModelPullService.catalog),
              let idx = items.firstIndex(where: { $0.name == best }) else { return items }
        var reordered = items
        let first = reordered.remove(at: idx)
        reordered.insert(first, at: 0)
        return reordered
    }

    private var downloadable: [ModelPullService.CatalogModel] {
        let installed = Set(island.llamaModels.map { $0 })
        return capability
            .recommendedModels(from: ModelPullService.catalog)
            .filter { !installed.contains($0.name) }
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
        .frame(width: 560, height: pullStripVisible ? 203 : 176)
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

    // MARK: - 7 出图（ComfyUI + 图像模型）

    @ObservedObject private var comfy = ComfySetup.shared
    @ObservedObject private var imodels = ImageModelStore.shared

    private var pageComfy: some View {
        pageShell(L("顺手把出图也装上")) {
            VStack(spacing: 12) {
                comfyCard

                if comfy.canUseComfy {
                    imageModelList
                } else {
                    Text(L("ComfyUI 就绪后，这里会列出可直接下载的图像模型；不装也不影响文字与朗读。"))
                        .font(.system(size: 12))
                        .foregroundColor(WP.body)
                        .frame(width: 560, alignment: .leading)
                        .padding(.horizontal, 2)
                }
            }
        }
        .onAppear { comfy.check() }
    }

    @ViewBuilder
    private var comfyCard: some View {
        switch comfy.phase {
        case .checking:
            plainCard(dot: WP.tertiary, title: L("正在检查本机的 ComfyUI"), subtitle: "")

        case .found(let path, let running):
            plainCard(dot: running ? Color(red: 0.20, green: 0.72, blue: 0.35) : Color(red: 0.95, green: 0.62, blue: 0.12),
                      title: running ? L("ComfyUI 正在运行") : L("装了 ComfyUI，但没在跑"),
                      subtitle: L("位置：") + path,
                      trailing: running ? nil : AnyView(
                        Button { comfy.startExisting() } label: {
                            Text(L("启动"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(WP.title)
                                .padding(.horizontal, 18)
                                .frame(height: 30)
                                .background(Squircle(radius: 8).fill(Color.white))
                                .overlay(Squircle(radius: 8).stroke(Color.black.opacity(0.14), lineWidth: 0.8))
                        }
                        .buttonStyle(SpringGlassStyle())
                        .focusable(false)))

        case .missing, .failed:
            plainCard(dot: Color(red: 0.95, green: 0.62, blue: 0.12),
                      title: L("未检测到 ComfyUI"),
                      subtitle: comfyFailedText.isEmpty
                        ? L("出图要靠它跑，会顺带把 Python 依赖装好")
                        : comfyFailedText,
                      trailing: AnyView(
                        Button { comfy.install() } label: {
                            Text(L("下载") + " · " + L("约 1.2 GB"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 18)
                                .frame(height: 32)
                                .background(Capsule().fill(WP.blue))
                        }
                        .buttonStyle(SpringGlassStyle())
                        .focusable(false)))

        case .preparing, .downloading, .unpacking, .deps, .launching, .done:
            comfyProgressCard
        }
    }

    private var comfyFailedText: String {
        if case .failed(let why) = comfy.phase { return why }
        return ""
    }

    private var comfyProgressCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                comfyBadge
                VStack(alignment: .leading, spacing: 5) {
                    Text(comfyTitle)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(WP.title)
                    Text(comfySubtitle)
                        .font(.system(size: 11.5))
                        .foregroundColor(WP.body)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Text("\(Int(comfy.progress * 100))%")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(WP.body)
            }

            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.black.opacity(0.09))
                    Capsule().fill(WP.blue)
                        .frame(width: max(2, g.size.width * CGFloat(comfy.progress)))
                }
            }
            .frame(height: 5)
            .animation(.linear(duration: 0.28), value: comfy.progress)
            .padding(.top, 14)

            HStack(spacing: 0) {
                Text(comfy.etaText.isEmpty ? " " : comfy.etaText)
                Spacer()
                Text(comfy.speedText.isEmpty ? comfy.receivedText
                        : comfy.receivedText + "  ·  " + comfy.speedText)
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
    }

    private var comfyTitle: String {
        switch comfy.phase {
        case .preparing: return L("正在准备下载 ComfyUI")
        case .downloading: return L("正在下载 ComfyUI")
        case .unpacking: return L("正在解压 ComfyUI")
        case .deps: return L("正在装 Python 依赖")
        case .launching: return L("正在启动图像服务")
        case .done: return L("ComfyUI 已就绪")
        default: return "ComfyUI"
        }
    }

    private var comfySubtitle: String {
        switch comfy.phase {
        case .preparing: return L("正在连接国内加速…")
        case .downloading: return L("源码包，走 gh-proxy 加速")
        case .unpacking: return L("展开到应用支持目录")
        case .deps: return L("torch 与 ComfyUI 依赖，走清华 PyPI 镜像")
        case .launching: return L("8188 端口，等它把模型列表读出来")
        case .done:
            if case .done(let p) = comfy.phase { return L("已安装到") + " " + p }
            return ""
        default: return ""
        }
    }

    private var comfyBadge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(white: 0.94))
            Image(systemName: "wand.and.stars")
                .font(.system(size: 18, weight: .medium))
                .foregroundColor(Color.black.opacity(0.6))
        }
        .frame(width: 40, height: 40)
    }

    private func plainCard(dot: Color, title: String, subtitle: String, trailing: AnyView? = nil) -> some View {
        HStack(spacing: 14) {
            comfyBadge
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
                        .truncationMode(.middle)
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

    private var imageModelList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(L("可下载的图像模型"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(WP.tertiary)
                Spacer(minLength: 8)
                Text(L("全部走国内镜像"))
                    .font(.system(size: 11.5))
                    .foregroundColor(WP.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 6)

            ForEach(Array(ImageModelStore.catalog.enumerated()), id: \.element.id) { idx, item in
                imageModelRow(item)
                if idx < ImageModelStore.catalog.count - 1 {
                    Rectangle().fill(WP.hairline).frame(height: 0.7).padding(.leading, 16)
                }
            }
        }
        .padding(.bottom, 6)
        .frame(width: 560)
        .background(Squircle(radius: 14).fill(WP.tile))
        .overlay(Squircle(radius: 14).stroke(WP.hairline, lineWidth: 0.8))
        .clipShape(Squircle(radius: 14))
    }

    @ViewBuilder
    private func imageModelRow(_ item: ImageModelStore.Item) -> some View {
        let st = imodels.state(item.id)
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(WP.title)
                Text(item.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundColor(WP.body)
                    .lineLimit(1)
                Text(item.mirror)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(WP.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)

            switch st {
            case .done:
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(Color(red: 0.20, green: 0.72, blue: 0.35))
                    Text(L("已就绪"))
                        .font(.system(size: 11.5))
                        .foregroundColor(WP.body)
                }
            case .working(let p, let eta, let speed, _):
                VStack(alignment: .trailing, spacing: 4) {
                    Text("\(Int(p * 100))%")
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundColor(WP.body)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.black.opacity(0.09))
                            Capsule().fill(WP.blue)
                                .frame(width: max(2, g.size.width * CGFloat(p)))
                        }
                    }
                    .frame(width: 108, height: 4)
                    Text([eta, speed].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                        .font(.system(size: 10))
                        .foregroundColor(WP.tertiary)
                        .lineLimit(1)
                }
            case .failed(let why):
                Button { imodels.download(item.id) } label: {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(L("重试"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(WP.blue)
                        Text(why)
                            .font(.system(size: 10))
                            .foregroundColor(WP.tertiary)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                .focusable(false)
            case .idle:
                Button { imodels.download(item.id) } label: {
                    HStack(spacing: 5) {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(L("下载"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(WP.blue)
                            Text(ComfySetup.sizeText(item.bytes))
                                .font(.system(size: 10))
                                .foregroundColor(WP.tertiary)
                        }
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(WP.blue)
                    }
                }
                .buttonStyle(PressScaleStyle())
                .focusable(false)
                .disabled(comfy.isBusy)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 66)
    }

    private var ollamaReady: Bool {
        switch installer.phase {
        case .found, .done: return true
        default: return false
        }
    }

    // MARK: - 8 两只轻量助手

    private var pageHelpers: some View {
        pageShell(L("再装上两只小助手")) {
            VStack(spacing: 12) {
                helperRow(name: "deepseek-r1:1.5b",
                          title: "DeepSeek-R1 1.5B",
                          note: L("排障时对着源码找原因、给修法"),
                          size: L("约 1.1 GB"))
                helperRow(name: "qwen2.5:0.5b",
                          title: "Qwen2.5 0.5B",
                          note: L("设置里搜东西、听懂你的说法"),
                          size: L("约 400 MB"))

                Text(L("都装在 Ollama 里，只占一点内存；不装也能用，只是搜设置和排障会笨一些。"))
                    .font(.system(size: 12))
                    .foregroundColor(WP.body)
                    .frame(width: 560, alignment: .leading)
                    .padding(.horizontal, 2)
            }
        }
    }

    private func helperRow(name: String, title: String, note: String, size: String) -> some View {
        let installed = !ComfySetup.simulatingEmpty && island.llamaModels.contains(name)
        let running = pull.isRunning && pull.model == name
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(WP.title)
                Text(note)
                    .font(.system(size: 11.5))
                    .foregroundColor(WP.body)
                Text(name)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(WP.tertiary)
            }
            Spacer(minLength: 8)

            if running {
                VStack(alignment: .trailing, spacing: 4) {
                    Text("\(Int(pull.progress * 100))%")
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundColor(WP.body)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.black.opacity(0.09))
                            Capsule().fill(WP.blue)
                                .frame(width: max(2, g.size.width * CGFloat(pull.progress)))
                        }
                    }
                    .frame(width: 108, height: 4)
                    Text([pull.etaText, pull.speedText].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                        .font(.system(size: 10))
                        .foregroundColor(WP.tertiary)
                        .lineLimit(1)
                }
            } else if installed {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(Color(red: 0.20, green: 0.72, blue: 0.35))
                    Text(L("已就绪"))
                        .font(.system(size: 11.5))
                        .foregroundColor(WP.body)
                }
            } else {
                Button { pull.pull(name) } label: {
                    HStack(spacing: 5) {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(L("下载"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(WP.blue)
                            Text(size)
                                .font(.system(size: 10))
                                .foregroundColor(WP.tertiary)
                        }
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(WP.blue)
                    }
                }
                .buttonStyle(PressScaleStyle())
                .focusable(false)
                .disabled(pull.isRunning || !ollamaReady)
            }
        }
        .padding(.horizontal, 16)
        .frame(width: 560, height: 72)
        .background(Squircle(radius: 14).fill(WP.tile))
        .overlay(Squircle(radius: 14).stroke(WP.hairline, lineWidth: 0.8))
        .clipShape(Squircle(radius: 14))
    }

    // MARK: - 10 使用声明与许可条款

    private var pageTerms: some View {
        pageShell(L("使用声明与许可条款")) {
            VStack(spacing: 12) {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(Self.terms.enumerated()), id: \.offset) { _, section in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(section.title)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundColor(WP.title)
                                Text(section.body)
                                    .font(.system(size: 11.5))
                                    .foregroundColor(WP.body)
                                    .lineSpacing(2.5)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(16)
                }
                .frame(width: 560, height: 268)
                .background(Squircle(radius: 14).fill(WP.tile))
                .overlay(Squircle(radius: 14).stroke(WP.hairline, lineWidth: 0.8))
                .clipShape(Squircle(radius: 14))

                Button {
                    model.termsAgreed.toggle()
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: model.termsAgreed ? "checkmark.square.fill" : "square")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(model.termsAgreed ? WP.blue : WP.tertiary)
                        Text(L("我已阅读并同意以上声明与条款"))
                            .font(.system(size: 12.5))
                            .foregroundColor(WP.title)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 4)
                    .frame(width: 560)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
            }
        }
    }

    /// 条款正文：段落写得实一点，别拿一句「本软件仅供参考」糊过去
    static let terms: [(title: String, body: String)] = [
        ("一、关于这份软件", "灵动岛是开源的 macOS 菜单栏/刘海增强工具，以 MIT 许可证发布。源码在 GitHub 上公开，你可以自由查看、修改、再分发；再分发时请保留原版权声明与许可证文本，并且不要暗示开发者为你改过的版本背书。"),
        ("二、本地优先，数据在你手里", "默认情况下，文字对话、朗读（Kokoro-82M）、出图（ComfyUI）都在你的 Mac 本地完成，不会上传到任何服务器。只有当你主动选择云端 AI（如 DeepSeek、Kimi、通义等）时，这段对话才会发送给你自己配置的那家服务商，并按他们的隐私政策处理。我们不设账号、不做行为统计、不上报使用数据。"),
        ("三、系统权限", "为了实现屏幕感知、语音听写、朗读、快捷键、待办提醒等功能，软件可能申请屏幕录制、麦克风、辅助功能、通知与文件访问权限。所有权限都可以在「系统设置 → 隐私与安全性」里随时撤销，撤销后相应功能会停用，其余功能不受影响。"),
        ("四、第三方组件与模型", "软件内使用或调用了若干开源组件与模型：ComfyUI（GPL-3.0）、Ollama（MIT）、Kokoro-82M（Apache-2.0）、FLUX / Qwen-Image / Mage-Flow 等图像模型及其文本编码器、VAE（各模型自带许可，多数为非商业或需遵守额外条款）。向导里的下载链接指向第三方镜像（hf-mirror.com、ModelScope、gh-proxy），仅作加速，不改变原作者的许可。用于商业用途前，请自行核对该模型的许可证。"),
        ("五、免责声明", "本软件按「现状」提供，不附带任何明示或默示担保，包括但不限于适销性、特定用途适用性与不侵权担保。AI 生成的内容可能不准确、过时或带有偏见，不构成医疗、法律、财务或安全方面的专业建议；涉及重要决定请咨询有资质的专业人士。因使用本软件导致的模型文件损坏、磁盘空间占用、系统卡顿、数据丢失、设备损坏或第三方索赔，开发者不承担责任。请自行做好备份。"),
        ("六、使用限制", "你不得利用本软件从事违法活动，包括但不限于：制作或传播违法信息；侵犯他人著作权、商标权、肖像权与隐私；伪造他人身份或制作误导性的深度伪造内容；生成涉及未成年人的色情或不当内容；骚扰、诈骗、跟踪他人；绕过他人系统的安全机制；将软件用于任何违反当地法律与平台规则的用途。"),
        ("七、你对生成内容负责", "你输入的提示词、参考图与最终生成结果由你负责。公开发布 AI 生成内容时，请遵守发布平台规则与所在地法律，必要时标注「AI 生成」。若内容涉及真实人物、品牌或受版权保护的作品，请先取得授权。"),
        ("八、隐私与日志", "崩溃日志、运行日志只保存在本机（/tmp 与应用支持目录），不会自动上传；你可以在「排障」页手动复制或删除。卸载 App 并删除 ~/Library/Application Support/DynamicIsland 即可清除全部本地数据。"),
        ("九、未成年人与监护", "未满 18 周岁的使用者应在监护人知情并同意的前提下使用；监护人对其使用行为与生成内容负责。软件不会主动收集年龄信息，也无法识别使用者年龄。"),
        ("十、责任限制", "在法律允许的最大范围内，开发者对任何间接、附带、特殊或惩罚性损害（包括利润损失、数据丢失、业务中断）不承担责任；就本软件产生的全部责任，累计不超过你为它实际支付的金额（本软件免费，即为 0 元）。"),
        ("十一、条款更新与终止", "条款会随版本更新而调整，更新后会在新版本的向导与本页展示。你若不同意更新后的条款，可以停止使用并卸载软件。开发者保留随时停止维护、调整功能或下架项目的权利。"),
        ("十二、适用法律与争议解决", "本条款适用中华人民共和国法律（不含港澳台地区法律）。因本软件产生的争议，双方应先友好协商；协商不成的，提交开发者所在地有管辖权的人民法院解决。"),
        ("十三、联系我们", "问题、漏洞与建议请提到 GitHub 仓库的 Issues（OneStudiocore/dynamic-island）。涉及安全问题的，请先在 Issue 里说明「安全」并避免公开可利用细节。")
    ]

    // MARK: - 9 快捷键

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
                          isOn: Binding(get: { island.hotKeyEnabled },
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
                Text(model.page == 9 ? L("同意并继续") : L("继续"))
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
            .disabled(model.page == 9 && !model.termsAgreed)
            .opacity(model.page == 9 && !model.termsAgreed ? 0.45 : 1)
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
        // 条款页：没勾同意就不往下走
        if model.page == 9, !model.termsAgreed { return }
        // 模型页：内存够但没装 Ollama（也没在下载）就点继续，先提示 AI 会受限；
        // 内存不足的机器走的是「AI 不可用」卡，不再弹 Ollama 下载提醒。
        if model.page == 5, capability.localSupported, !isBusy {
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
