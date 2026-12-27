import Foundation
import SwiftUI

/// 设置索引里的一条：用户口语 → 具体某页的某张卡
struct SettingsEntry: Identifiable, Hashable {
    var id: String { section.rawValue + "#" + anchor }
    var section: SettingsSection
    var anchor: String          // 卡片锚点；"page" 表示只跳到页首
    var title: String           // 卡片/开关名
    var detail: String          // 一句话说明它管什么
    var keys: [String]          // 口语说法、别称、常见问法

    /// 面包屑：通用 › 提示 HUD
    var crumb: String { section.sidebarTitle + " › " + title }
}

/// 手写的设置索引。宁可少而准，也别把没做锚点的卡片写进来
enum SettingsIndex {
    static let all: [SettingsEntry] = [
        // 通用
        .init(section: .general, anchor: "g.start", title: L("开机自动启动"),
              detail: L("登录后自动把灵动岛跑起来"), keys: ["开机", "自启", "启动", "登录", "自动启动"]),
        .init(section: .general, anchor: "g.backup", title: L("备份与恢复"),
              detail: L("把设置和偏好导出、再导回来"), keys: ["备份", "恢复", "导出", "导入", "迁移"]),
        .init(section: .general, anchor: "g.hotkey", title: L("全局快捷键"),
              detail: L("在任何 App 里一键呼出灵动岛"), keys: ["快捷键", "热键", "呼出", "组合键"]),
        .init(section: .general, anchor: "g.focus", title: L("专注模式"),
              detail: L("全屏自动隐藏、双击 Shift 呼出、免打扰时段"), keys: ["专注", "免打扰", "全屏", "隐藏", "打游戏"]),
        .init(section: .general, anchor: "g.hud", title: L("提示 HUD"),
              detail: L("音量、剪贴板、计时结束时顶部的弹窗"), keys: ["提示", "hud", "弹窗", "音量提示", "关掉提示"]),
        .init(section: .general, anchor: "g.live", title: L("实时活动"),
              detail: L("电源、蓝牙、麦克风占用的状态显示"), keys: ["实时活动", "电源", "电量", "蓝牙", "麦克风"]),
        .init(section: .general, anchor: "g.ext", title: L("扩展"),
              detail: L("打开或关闭第三方 JS 扩展"), keys: ["扩展", "插件", "js", "脚本"]),
        .init(section: .general, anchor: "g.health", title: L("健康提醒"),
              detail: L("喝水提醒和久坐提醒"), keys: ["喝水", "久坐", "健康", "提醒", "起身"]),
        .init(section: .general, anchor: "g.notch", title: L("顶部形态"),
              detail: L("贴顶悬浮还是仿 iPhone 刘海"), keys: ["刘海", "形态", "贴顶", "外形"]),

        // 精细调节
        .init(section: .tuning, anchor: "t.accent", title: L("强调色"),
              detail: L("选中、按钮、进度条用的主色"), keys: ["颜色", "主色", "强调色", "主题色", "配色"]),
        .init(section: .tuning, anchor: "t.glass", title: L("玻璃与光影"),
              detail: L("液态玻璃的浓度、厚度、高光"), keys: ["玻璃", "透明", "模糊", "光影", "毛玻璃"]),
        .init(section: .tuning, anchor: "t.motion", title: L("动效与字号"),
              detail: L("动画快慢、减弱动态效果、文字大小"), keys: ["动画", "速度", "字体大小", "字号", "卡顿", "减弱动效"]),
        .init(section: .tuning, anchor: "t.window", title: L("悬停与窗口"),
              detail: L("菜单栏图标、点击岛外自动收起"), keys: ["菜单栏", "图标", "收起", "窗口", "点外面"]),
        .init(section: .tuning, anchor: "t.clip", title: L("剪贴板与番茄钟"),
              detail: L("剪贴板历史条数、去重、番茄钟间隔"), keys: ["剪贴板", "复制", "历史", "番茄钟", "专注计时"]),
        .init(section: .tuning, anchor: "t.sound", title: L("提示音与单位"),
              detail: L("计时提示音、音量百分比、24 小时制"), keys: ["提示音", "声音", "24小时", "单位", "音量百分比"]),

        // 外观与尺寸
        .init(section: .appearance, anchor: "a.size", title: L("尺寸"),
              detail: L("灵动岛的宽度、高度、圆角"), keys: ["大小", "尺寸", "宽度", "高度", "变宽", "变窄", "圆角"]),
        .init(section: .appearance, anchor: "a.glass", title: L("液态玻璃"),
              detail: L("纯黑背景下的玻璃亮度、顶部高光与展开态质感"), keys: ["玻璃", "质感", "死黑", "纯黑", "高光", "反光", "透明"]),
        .init(section: .appearance, anchor: "a.collapsed", title: L("收起态（非展开）"),
              detail: L("顶部距离、长度、厚度与收起比例；展开时沿用同一顶部锚点"),
              keys: ["收起", "小条", "未展开", "收起态", "顶部间距", "展开下移", "刘海间距"]),
        .init(section: .appearance, anchor: "a.form", title: L("形态"),
              detail: L("贴顶悬浮 / 展开上半死黑"), keys: ["形态", "悬浮", "死黑"]),

        // 页签 / 工具栏 / 组件
        .init(section: .tabs, anchor: "tabs.list", title: L("显示哪些页签"),
              detail: L("首页、启动台、文件、音乐、计时……留哪些"), keys: ["页签", "标签", "分页", "首页", "启动台", "文件", "音乐"]),
        .init(section: .toolbar, anchor: "tb.count", title: L("第一行保留几个页签"),
              detail: L("顶栏第一行放几个、其余的怎么挤"), keys: ["顶部", "工具栏", "第一行", "几个页签"]),
        .init(section: .toolbar, anchor: "tb.date", title: L("顶部元素"),
              detail: L("顶栏显示日期等元素"), keys: ["日期", "时间", "顶部元素"]),
        .init(section: .toolbar, anchor: "tb.pins", title: L("右侧固定项"),
              detail: L("顶栏右边固定住哪些按钮"), keys: ["右侧", "固定", "按钮"]),
        .init(section: .widgets, anchor: "w.grid", title: L("主页组件"),
              detail: L("主页上摆哪些小组件、怎么排"), keys: ["组件", "小组件", "主页", "布局"]),
        .init(section: .widgets, anchor: "w.count", title: L("卡片里显示几条"),
              detail: L("组件卡片里最多显示几行"), keys: ["卡片", "条数", "几行", "显示几条"]),
        .init(section: .widgets, anchor: "w.weather", title: L("天气"),
              detail: L("天气组件用的城市和单位"), keys: ["天气", "城市", "气温", "摄氏度", "华氏度"]),

        // 本地 AI
        .init(section: .ai, anchor: "ai.backend", title: L("本机后端"),
              detail: L("Ollama 接口地址、连接状态、刷新模型"), keys: ["ollama", "接口", "地址", "连接", "后端", "模型列表"]),
        .init(section: .ai, anchor: "ai.params", title: L("生成参数"),
              detail: L("温度、上下文长度、最大输出"), keys: ["温度", "参数", "上下文", "回复长度", "temperature"]),
        .init(section: .ai, anchor: "ai.quick", title: L("快捷指令"),
              detail: L("空白对话里显示快捷指令"), keys: ["快捷指令", "提示词", "空白对话"]),
        .init(section: .ai, anchor: "ai.ane", title: L("神经网络引擎加速"),
              detail: L("从镜像下载 CoreML 模型，改用 ANE 跑"), keys: ["ane", "神经引擎", "加速", "coreml", "苹果芯片", "下载模型"]),

        // 云端 AI
        .init(section: .cloudAI, anchor: "c.route", title: L("聊天用哪个"),
              detail: L("本地还是云端、用哪家服务商"), keys: ["云端", "聊天用哪个", "切换模型", "服务商", "api"]),
        .init(section: .cloudAI, anchor: "c.download", title: L("模型下载"),
              detail: L("拉取云端模型到本机"), keys: ["下载模型", "拉取", "模型"]),
        .init(section: .cloudAI, anchor: "c.provider", title: L("添加服务商"),
              detail: L("一键接入主流厂商的 API"), keys: ["服务商", "api key", "密钥", "接入", "openai", "deepseek", "kimi"]),

        // 桌宠 / 增强 / 笔记
        .init(section: .pet, anchor: "page", title: L("桌宠"),
              detail: L("桌宠外观、动作、位置"), keys: ["桌宠", "宠物", "小人", "动作"]),
        .init(section: .enhance, anchor: "page", title: L("AI 增强"),
              detail: L("记忆、屏幕感知、语音播报"), keys: ["增强", "记忆", "屏幕感知", "语音播报", "tts"]),
        .init(section: .storage, anchor: "s.notes", title: L("笔记"),
              detail: L("速记存在哪、怎么清"), keys: ["笔记", "速记", "便签", "存储"]),
        .init(section: .storage, anchor: "s.stash", title: L("文件暂存"),
              detail: L("拖进来的文件放哪、怎么打开目录"), keys: ["暂存", "文件", "拖拽", "隔空投送", "airdrop"]),

        // 帮助 / 更新
        .init(section: .help, anchor: "page", title: L("排障"),
              detail: L("体检、日志、对着源码找原因"), keys: ["排障", "排查", "日志", "自检", "出问题", "坏了", "故障"]),
        .init(section: .about, anchor: "page", title: L("检查更新"),
              detail: L("版本号、正式版与测试版更新"), keys: ["更新", "版本", "升级", "测试版", "预发布", "beta", "prerelease"]),
    ]
}

/// 设置搜索：先本地关键词排一遍，再让本机千问 2.5 0.5B 复核一遍
@MainActor
final class SettingsSearchCenter: ObservableObject {
    static let shared = SettingsSearchCenter()

    struct Jump: Equatable {
        var section: SettingsSection
        var anchor: String
    }

    @Published var query = ""
    @Published var hits: [SettingsEntry] = []
    @Published var thinking = false
    /// 本机千问能不能用：能用就显示「千问 2.5 · 0.5B」，否则显示「关键词匹配」
    @Published var modelReady = false
    @Published var usedModel = false
    /// 没有直接命中，列表是「意思相近」的兜底结果
    @Published var approximate = false
    /// 跳转请求，SettingsView 消费完置空
    @Published var jump: Jump?
    /// 正在闪的那张卡
    @Published var highlight: String?

    /// 用户明确要求接的就是这个模型
    static let model = "qwen2.5:0.5b"

    private var task: Task<Void, Never>?
    private var probed = false

    private var endpoint: URL {
        URL(string: UserDefaults.standard.string(forKey: "llamaEndpoint") ?? "http://127.0.0.1:11434")
            ?? URL(string: "http://127.0.0.1:11434")!
    }

    func probeModel() {
        guard !probed else { return }
        probed = true
        Task { [weak self] in
            guard let self else { return }
            let names = (try? await LlamaService.models(baseURL: endpoint)) ?? []
            let ready = names.contains { $0 == Self.model || $0.hasPrefix("qwen2.5:0.5b") }
            self.modelReady = ready
            if !ready { self.probed = false }
        }
    }

    func update(_ text: String) {
        query = text
        task?.cancel()
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            hits = []
            thinking = false
            usedModel = false
            approximate = false
            return
        }
        if !probed { probeModel() }

        var local = Self.rank(q)
        approximate = false
        if local.isEmpty {
            // 没有直接命中：退一步按字面相近度给几条，别让列表空着
            local = Self.rankLoose(q)
            approximate = !local.isEmpty
        }
        hits = local
        thinking = modelReady

        guard modelReady else { return }
        task = Task { [weak self] in
            guard let self else { return }
            // 打字停顿一下再问，别每敲一个字都跑一遍 0.5B
            try? await Task.sleep(nanoseconds: 320_000_000)
            if Task.isCancelled { return }
            let picked = await Self.askModel(q, candidates: Array(local.prefix(12)))
            if Task.isCancelled { return }
            if let picked, !picked.isEmpty {
                self.hits = picked
                self.usedModel = true
                self.approximate = false
            }
            self.thinking = false
        }
    }

    func submit() {
        if let first = hits.first { focus(first) }
    }

    func focus(_ entry: SettingsEntry) {
        SettingsState.shared.section = entry.section
        highlight = entry.anchor
        jump = Jump(section: entry.section, anchor: entry.anchor)
        query = ""
        hits = []
    }

    // MARK: 本地排序

    nonisolated static func rank(_ query: String) -> [SettingsEntry] {
        let q = normalize(query)
        guard !q.isEmpty else { return [] }
        let bigrams = Set(bigramsOf(q))

        var scored: [(SettingsEntry, Double)] = []
        for e in SettingsIndex.all {
            var score = 0.0
            var strong = false   // 标题/别称直接命中才算真的相关，光靠字面重合不算
            let title = normalize(e.title)
            let detail = normalize(e.detail)
            let sectionName = normalize(e.section.title)
            let keys = e.keys.map(normalize)

            if title == q { score += 40; strong = true }
            if title.contains(q) { score += 18; strong = true }
            if q.contains(title) && title.count >= 2 { score += 12; strong = true }
            if sectionName.contains(q) || q.contains(sectionName) { score += 6; strong = true }
            if detail.contains(q) { score += 5; strong = true }
            for k in keys {
                if k == q { score += 26; strong = true }
                if k.contains(q) || q.contains(k) { score += 10; strong = true }
            }
            // 中文没有空格，用二元组重合度兜底，但只当加权，不让它单独凑出结果
            let hay = title + " " + detail + " " + keys.joined(separator: " ") + " " + sectionName
            let overlap = bigrams.intersection(bigramsOf(hay)).count
            if overlap > 0 { score += Double(overlap) * 0.5 }
            if strong { scored.append((e, score)) }
        }
        let sorted = scored.sorted { $0.1 > $1.1 }
        guard let top = sorted.first?.1 else { return [] }
        // 和第一名差太远的就别塞进来了，宁缺勿滥
        return sorted.filter { $0.1 >= max(10, top * 0.55) }.prefix(5).map(\.0)
    }

    /// 口语 → 设置里常用的说法，命中一条就够用了
    nonisolated private static let synonyms: [String: [String]] = [
        "安静": ["静音", "声音", "提示音", "音效", "音量"],
        "静音": ["静音", "声音", "提示音"],
        "吵": ["声音", "提示音", "音效"],
        "别响": ["静音", "声音", "提示音"],
        "太大": ["尺寸", "大小", "宽度", "高度"],
        "太小": ["尺寸", "大小", "宽度", "高度"],
        "改小": ["尺寸", "大小"],
        "改大": ["尺寸", "大小"],
        "透明": ["玻璃", "材质", "透明度"],
        "毛玻璃": ["玻璃", "材质"],
        "模糊": ["玻璃", "材质"],
        "卡": ["动画", "动效", "流畅", "帧"],
        "掉帧": ["动画", "动效", "帧"],
        "流畅": ["动画", "动效"],
        "顺滑": ["动画", "动效"],
        "快": ["动画", "速度", "时长"],
        "慢": ["动画", "速度", "时长"],
        "开机": ["启动", "登录"],
        "启动": ["启动", "登录"],
        "不弹": ["提示", "关闭"],
        "别弹": ["提示", "关闭"],
        "关掉": ["关闭", "开关"],
        "隐藏": ["隐藏", "显示"],
        "颜色": ["主题", "强调色", "深色"],
        "黑": ["深色", "主题"],
        "快捷键": ["快捷键", "热键"],
        "模型": ["模型", "AI", "千问", "本地"],
        "电池": ["电源", "续航"],
        "电": ["电源"],
        "天气": ["天气"],
        "笔记": ["笔记"],
        "桌面": ["桌宠", "桌面"]
    ]

    nonisolated static func expansion(of q: String) -> [String] {
        let n = normalize(q)
        var out: [String] = []
        for (k, vs) in synonyms where n.contains(k) {
            for v in vs where !out.contains(v) { out.append(v) }
        }
        return out
    }

    /// 直接命中为空时的兜底：只看字面相近度（二元组重合 + 关键词碎片），不再要求 strong
    nonisolated static func rankLoose(_ query: String) -> [SettingsEntry] {
        let q = normalize(query)
        guard q.count >= 2 else { return [] }
        let bq = Set(bigramsOf(q))
        let chars = Set(q)
        let extra = expansion(of: q).map(normalize)
        var scored: [(SettingsEntry, Double)] = []
        for e in SettingsIndex.all {
            let hay = normalize(e.title) + " " + normalize(e.detail) + " "
                + e.keys.map(normalize).joined(separator: " ") + " " + normalize(e.section.title)
            let bg = Set(bigramsOf(hay))
            let overlap = Double(bq.intersection(bg).count)
            let single = Double(chars.intersection(Set(hay)).count)
            var score = overlap * 2 + single * 0.6
            // 同一页签里的项稍微靠前一点，读起来更像「同一类设置」
            if sectionHit(q, e.section.title) { score += 2 }
            for t in extra where hay.contains(t) { score += 6 }
            if score > 1 { scored.append((e, score)) }
        }
        let sorted = scored.sorted { $0.1 > $1.1 }
        guard let top = sorted.first?.1 else { return [] }
        // 只要有一点字面关系就留下来，别让侧栏空着
        let kept = sorted.filter { $0.1 >= max(1.5, top * 0.30) }.prefix(4).map(\.0)
        if !kept.isEmpty { return kept }
        return scored.prefix(3).map(\.0)
    }

    nonisolated private static func sectionHit(_ q: String, _ section: String) -> Bool {
        let s = normalize(section)
        guard s.count >= 2 else { return false }
        return q.contains(s) || s.contains(q)
    }

    nonisolated private static func normalize(_ s: String) -> String {
        let drop = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters)
            .union(.symbols)
        return String(s.lowercased().unicodeScalars.filter { !drop.contains($0) })
    }

    nonisolated private static func bigramsOf(_ s: String) -> [String] {
        let chars = Array(s)
        guard chars.count >= 2 else { return chars.map(String.init) }
        return (0..<(chars.count - 1)).map { String(chars[$0]) + String(chars[$0 + 1]) }
    }

    // MARK: 让千问复核

    nonisolated private static func askModel(_ query: String, candidates: [SettingsEntry]) async -> [SettingsEntry]? {
        guard !candidates.isEmpty else { return nil }
        var menu: [String] = []
        for (i, e) in candidates.enumerated() {
            menu.append("\(i + 1). \(e.section.title) / \(e.title)：\(e.detail)（别称：\(e.keys.joined(separator: "、"))）")
        }
        let system = """
        你是「灵动岛」这个 Mac App 的设置搜索助手。下面编号是设置项清单。
        请判断用户想找哪一项，输出最相关的 1 到 3 个编号，用英文逗号分隔。
        只输出编号，不要任何解释。若都不相关，输出 0。
        """
        let user = "清单：\n" + menu.joined(separator: "\n") + "\n\n用户：\(query)"
        let base = URL(string: UserDefaults.standard.string(forKey: "llamaEndpoint") ?? "http://127.0.0.1:11434")
            ?? URL(string: "http://127.0.0.1:11434")!
        guard let reply = try? await LlamaService.complete(
            baseURL: base, model: model,
            messages: [ChatMessage("system", system), ChatMessage("user", user)],
            numCtx: 4096, temperature: 0, maxTokens: 24, timeout: 9
        ) else { return nil }

        let numbers = reply.components(separatedBy: CharacterSet.decimalDigits.inverted)
            .compactMap { Int($0) }
            .filter { $0 >= 1 && $0 <= candidates.count }
        let unique = Array(NSOrderedSet(array: numbers)) as? [Int] ?? numbers
        guard !unique.isEmpty else { return nil }
        return unique.map { candidates[$0 - 1] }
    }
}

// MARK: - 锚点与高亮

private struct SettingsAnchorModifier: ViewModifier {
    let id: String
    @ObservedObject private var search = SettingsSearchCenter.shared

    func body(content: Content) -> some View {
        content
            .id(id)
            .overlay(
                RoundedRectangle(cornerRadius: Tokens.R.card, style: .continuous)
                    .strokeBorder(Color.white.opacity(search.highlight == id ? 0.55 : 0),
                                  lineWidth: 1.2)
                    .shadow(color: Color.white.opacity(search.highlight == id ? 0.16 : 0),
                            radius: 10)
                    .allowsHitTesting(false)
                    .animation(.easeOut(duration: 0.3), value: search.highlight)
            )
    }
}

extension View {
    func settingsAnchor(_ id: String) -> some View {
        modifier(SettingsAnchorModifier(id: id))
    }
}

/// 搜索框下面那张结果小卡
struct SettingsSearchPanel: View {
    var entries: [SettingsEntry]
    var thinking: Bool
    var usedModel: Bool
    @ObservedObject private var search = SettingsSearchCenter.shared
    @ObservedObject private var hover = HoverState.shared

    private var hovered: String? { hover.key }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if entries.isEmpty {
                HStack(spacing: 6) {
                    if thinking { ProgressView().controlSize(.mini).scaleEffect(0.7) }
                    Text(thinking ? L("千问 2.5 · 0.5B 正在找…") : L("没找到对应的设置项，换个说法试试"))
                        .font(.system(size: 10.5))
                        .foregroundColor(.white.opacity(0.42))
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
            } else {
                ForEach(Array(entries.enumerated()), id: \.element.id) { idx, e in
                    let key = "searchhit-" + e.id
                    let hot = hovered == key
                    Button {
                        search.focus(e)
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: e.section.symbol)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.white.opacity(hot ? 0.85 : 0.45))
                                .frame(width: 16)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    Text(e.title)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(.white.opacity(0.9))
                                    if idx == 0 && usedModel {
                                        Text(L("千问选中"))
                                            .font(.system(size: 8))
                                            .foregroundColor(.white.opacity(Tokens.A.secondary))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(Tokens.Control.fill))
                                    }
                                }
                                Text(e.crumb + " · " + e.detail)
                                    .font(.system(size: 9))
                                    .foregroundColor(.white.opacity(0.33))
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 6)
                            Image(systemName: "arrow.turn.down.right")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundColor(.white.opacity(hot ? 0.6 : 0.16))
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(RoundedRectangle(cornerRadius: Tokens.R.row, style: .continuous)
                            .fill(hot ? Tokens.S.cardHover : Color.clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverBoost(key, scale: 1, lift: 0, glow: 0)
                    .padding(.horizontal, 6)
                }
                if thinking {
                    Text(L("正在让千问复核…"))
                        .font(.system(size: 9))
                        .foregroundColor(.white.opacity(0.24))
                        .padding(.horizontal, 12)
                        .padding(.bottom, 7)
                }
            }
        }
        .padding(.vertical, 5)
        .frame(width: 400, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Tokens.R.sheet, style: .continuous)
                .fill(Tokens.S.floating)
                .shadow(color: .black.opacity(0.45), radius: 20, y: 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.R.sheet, style: .continuous)
                .strokeBorder(Tokens.S.stroke, lineWidth: 0.7)
        )
    }
}
