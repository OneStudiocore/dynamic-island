import Foundation
import AppKit

// 轻量断言（不引 XCTest：仓库是纯 swiftc 工程，测试脚本直接编这一份）
var passed = 0
var failed = 0

func check(_ name: String, _ body: () throws -> Void) {
    do {
        try body()
        passed += 1
        print("  ✓ \(name)")
    } catch {
        failed += 1
        print("  ✗ \(name) —— \(error)")
    }
}

struct AssertionFailure: Error, CustomStringConvertible {
    var description: String
}

func expect(_ condition: Bool, _ message: String = "断言失败") throws {
    if !condition { throw AssertionFailure(description: message) }
}

func expectEqual<T: Equatable>(_ a: T, _ b: T, _ message: String = "") throws {
    if a != b { throw AssertionFailure(description: "\(message) 期望 \(b)，实际 \(a)") }
}

print("==> 灵动岛 · 逻辑测试")

// MARK: - 1. 验签（GuardianService）

// 测试根放 HOME 下：系统目录（/var、/private、/tmp）本来就被守卫拉黑，
// 放那儿测不出「根内放行」。
let tmpRoot = URL(fileURLWithPath: NSHomeDirectory())
    .appendingPathComponent(".island-tests-\(UUID().uuidString.prefix(6))", isDirectory: true)
try? FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
let keyURL = tmpRoot.appendingPathComponent("guardian.key")
let guardian = GuardianService(keyURL: keyURL)

check("签发后原样校验通过") {
    let g = guardian.issue(taskID: "t1", steps: [("read_file", tmpRoot.path)], perRunLimit: 3)
    try expectEqual(guardian.verify(g, tool: "read_file", path: tmpRoot.path + "/a.txt", usedInRun: 0), .ok)
}
check("改一个字段就报签名错") {
    var g = guardian.issue(taskID: "t1", steps: [("read_file", tmpRoot.path)], perRunLimit: 3)
    g.maxCallsPerRun = 99
    try expectEqual(guardian.verify(g, tool: "read_file", path: nil, usedInRun: 0), .badSignature)
}
check("换工具报未授权") {
    let g = guardian.issue(taskID: "t1", steps: [("read_file", tmpRoot.path)], perRunLimit: 3)
    try expectEqual(guardian.verify(g, tool: "move_file", path: tmpRoot.path + "/a", usedInRun: 0), .toolNotGranted)
}
check("黑名单工具永远拒绝") {
    let g = guardian.issue(taskID: "t1", steps: [("shell", tmpRoot.path)], perRunLimit: 3)
    try expectEqual(guardian.verify(g, tool: "shell", path: nil, usedInRun: 0), .bannedTool)
}
check("过期单拒绝") {
    var g = guardian.issue(taskID: "t1", steps: [("read_file", tmpRoot.path)], perRunLimit: 3)
    g.expiresAt = Date(timeIntervalSinceNow: -60)
    g.signature = ""   // 过期也先过签名：这里重新签一张过期单
    let expired = guardian.issue(taskID: "t2", steps: [("read_file", tmpRoot.path)], perRunLimit: 3, days: -1)
    try expectEqual(guardian.verify(expired, tool: "read_file", path: nil, usedInRun: 0), .expired)
    _ = g
}
check("撤销单拒绝") {
    var g = guardian.issue(taskID: "t1", steps: [("read_file", tmpRoot.path)], perRunLimit: 3)
    g.revoked = true
    try expectEqual(guardian.verify(g, tool: "read_file", path: nil, usedInRun: 0), .revoked)
}
check("超过次数拒绝") {
    let g = guardian.issue(taskID: "t1", steps: [("read_file", tmpRoot.path)], perRunLimit: 2)
    try expectEqual(guardian.verify(g, tool: "read_file", path: nil, usedInRun: 2), .budgetExceeded)
}
check("路径越界拒绝") {
    let g = guardian.issue(taskID: "t1", steps: [("read_file", tmpRoot.path)], perRunLimit: 3)
    try expectEqual(guardian.verify(g, tool: "read_file", path: "/etc/passwd", usedInRun: 0),
                    .outsideRoot(PathGuard.canonical(tmpRoot.path)))
}
check("存盘后读回签名仍有效") {
    let g = guardian.issue(taskID: "t1", steps: [("read_file", tmpRoot.path)], perRunLimit: 3)
    let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
    let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
    let data = try enc.encode(g)
    let back = try dec.decode(Grant.self, from: data)
    try expectEqual(guardian.verify(back, tool: "read_file", path: tmpRoot.path + "/x", usedInRun: 0), .ok)
}

// MARK: - 2. 路径守卫

check("根内的文件放行") {
    try expect(PathGuard.isInside(tmpRoot.path + "/deep/a.txt", root: tmpRoot.path))
}
check("根自己也算根内") {
    try expect(PathGuard.isInside(tmpRoot.path, root: tmpRoot.path))
}
check("前缀相同但不是子目录不放行") {
    try expect(!PathGuard.isInside(tmpRoot.path + "evil/a.txt", root: tmpRoot.path))
}
check("带 .. 一律拒绝") {
    try expect(!PathGuard.isInside(tmpRoot.path + "/../secret", root: tmpRoot.path))
}
check("系统目录一律拒绝") {
    try expect(!PathGuard.isInside("/System/Library/CoreServices", root: "/"))
    try expect(!PathGuard.isInside("/usr/bin/env", root: "/usr"))
}
check("指向根外的软链不放行") {
    let link = tmpRoot.appendingPathComponent("escape")
    try? FileManager.default.removeItem(at: link)
    try? FileManager.default.createSymbolicLink(at: link,
        withDestinationURL: URL(fileURLWithPath: "/etc"))
    try expect(!PathGuard.isInside(link.path + "/passwd", root: tmpRoot.path))
}
check("公共根只退到公共前缀") {
    try expectEqual(PathGuard.commonRoot(of: ["/Users/a/Pictures", "/Users/a/Downloads"]), "/Users/a")
    try expectEqual(PathGuard.commonRoot(of: ["/Users/a", "/Volumes/x"]), "/")
}
check("给文件路径时根退到父目录") {
    try expectEqual(PathGuard.rootFor(tmpRoot.appendingPathComponent("nofile.txt").path),
                    PathGuard.canonical(tmpRoot.path))
}

// MARK: - 3. 审批卡文案

check("动作行是「动作 + 参数」") {
    let a = ApprovalAction(title: "运行命令", arg: "rm -rf ~/Downloads/旧素材", intent: "", irreversible: true)
    try expectEqual(ApprovalText.line(for: a), "运行命令  rm -rf ~/Downloads/旧素材")
}
check("没有参数的动作只有动作名") {
    try expectEqual(ApprovalText.line(for: ApprovalAction(title: "截屏", arg: "  ", intent: "", irreversible: false)), "截屏")
}
check("超长参数保留头尾") {
    let long = String(repeating: "a", count: 200)
    let short = ApprovalText.shorten(long)
    try expect(short.count < long.count)
    try expect(short.hasSuffix(String(long.suffix(5))))
}
check("卡片最多两行，其余折成另有 N 步") {
    let three = (0..<3).map { ApprovalAction(title: "打开应用", arg: "App\($0)", intent: "", irreversible: false) }
    let r = ApprovalText.lines(for: three)
    try expectEqual(r.lines.count, 2)
    try expectEqual(r.more, 1)
}
check("摘要去掉序号和重复句") {
    let raw = "1. 删除旧素材；2. 删除旧素材；3. 打开微信"
    let tidy = ApprovalText.tidy(raw, needsApproval: true)
    try expectEqual(tidy, "删除旧素材，打开微信（不可逆）")
}
check("兜底摘要带不可逆标记并截断") {
    let actions = [ApprovalAction(title: "运行命令", arg: "rm -rf ~/Downloads/旧素材", intent: "", irreversible: true)]
    let f = ApprovalText.fallback(actions)
    try expect(f.contains("不可逆"))
}

// MARK: - 4. SSE 流式解析

check("data 行解析成 JSON") {
    try expectEqual(SSE.parse("data: {\"a\":1}"), .json("{\"a\":1}"))
}
check("[DONE] 结束") {
    try expectEqual(SSE.parse("data: [DONE]"), .done)
}
check("空行与注释行忽略") {
    try expectEqual(SSE.parse(""), .ignore)
    try expectEqual(SSE.parse(": keep-alive"), .ignore)
    try expectEqual(SSE.parse("event: message"), .ignore)
}
check("乱掉的半行 JSON 不抛错") {
    try expectEqual(SSE.parse("data: {\"a\":"), .json("{\"a\":"))
    try expect(SSE.delta(inJSON: "{\"a\":") == nil)
}
check("取正文增量，保留换行") {
    let json = "{\"choices\":[{\"delta\":{\"content\":\"line1\\nline2\"}}]}"
    try expectEqual(SSE.delta(inJSON: json), "line1\nline2")
}
check("role 首帧没有 content 返回 nil") {
    let json = "{\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}"
    try expect(SSE.delta(inJSON: json) == nil)
}

// MARK: - 5. 剪贴板去重

check("同一条再来一次会提到最前") {
    let r = ClipboardHistory.merge(["b", "a"], new: "a", maxCount: 6, dedupe: true)
    try expectEqual(r, ["a", "b"])
}
check("关掉去重就允许重复") {
    let r = ClipboardHistory.merge(["a"], new: "a", maxCount: 6, dedupe: false)
    try expectEqual(r, ["a", "a"])
}
check("超过上限裁掉最旧的") {
    var list = ["c", "b", "a"]
    list = ClipboardHistory.merge(list, new: "d", maxCount: 3, dedupe: true)
    try expectEqual(list, ["d", "c", "b"])
}
check("空白内容不入库") {
    try expectEqual(ClipboardHistory.merge(["a"], new: "  \n ", maxCount: 6, dedupe: true), ["a"])
}
check("超长内容截到 400 字") {
    let long = String(repeating: "x", count: 500)
    let r = ClipboardHistory.merge([], new: long, maxCount: 6, dedupe: true)
    try expectEqual(r.first?.count, 400)
}

// MARK: - 6. 窗口几何

check("缩放有上下限") {
    try expectEqual(WindowGeometry.scale(screenWidth: 1000), 0.85)
    try expectEqual(WindowGeometry.scale(screenWidth: 1728), 1.0)
    try expectEqual(WindowGeometry.scale(screenWidth: 3000), 1.7)
}
check("窗口不小于紧凑面板") {
    let s = WindowGeometry.desiredSize(screenWidth: 1512, screenHeight: 982, scale: 0.875,
                                       panelWidth: 560, panelScale: 1.1,
                                       codingPanelHeight: 620, notchClearance: 12)
    try expect(s.width >= 880 * 0.875)
    try expect(s.height >= 640 * 0.875)
}
check("窗口不超过屏幕") {
    let s = WindowGeometry.desiredSize(screenWidth: 1000, screenHeight: 700, scale: 1.7,
                                       panelWidth: 900, panelScale: 1.4,
                                       codingPanelHeight: 900, notchClearance: 20)
    try expect(s.width <= 984.5)
    try expect(s.height <= 692.5)
}
check("顶部居中贴边") {
    let o = WindowGeometry.frameOrigin(windowWidth: 1280, windowHeight: 864,
                                       screenX: 0, screenWidth: 2560, screenMaxY: 1440)
    try expectEqual(o.x, 640)
    try expectEqual(o.y, 576)
}
check("半点的抖动不重设窗口") {
    try expect(!WindowGeometry.needsReframe(current: (0, 0, 1280, 864),
                                            target: (0.3, 0, 1280, 864.2)))
    try expect(WindowGeometry.needsReframe(current: (0, 0, 1280, 864),
                                           target: (0, 0, 1280, 870)))
}

// MARK: - 7. 设置导出与恢复

let suiteA = UserDefaults(suiteName: "island.tests.a")!
let suiteB = UserDefaults(suiteName: "island.tests.b")!
for s in [suiteA, suiteB] {
    s.removePersistentDomain(forName: s == suiteA ? "island.tests.a" : "island.tests.b")
}
suiteA.set(2, forKey: "tune.clipMax")
suiteA.set(true, forKey: "tune.clipDedup")
suiteA.set(0.4, forKey: "panelScale")          // 不在前缀里，不该被带走
suiteA.set(["a", "b"], forKey: "ui.hiddenTabs")
suiteA.set(Date(), forKey: "ui.lastOpened")    // 不认识的类型，丢弃

check("只导出设置前缀下的键") {
    let dict = SettingsSnapshot.export(from: suiteA)
    try expectEqual(dict.count, 3)
    try expect(dict["panelScale"] == nil)
    try expect(dict["ui.lastOpened"] == nil)
}
check("导出 → JSON → 读回 → 写进另一个域") {
    let dict = SettingsSnapshot.export(from: suiteA)
    let data = try expectNonNil(SettingsSnapshot.encode(dict), "编码失败")
    let back = try expectNonNil(SettingsSnapshot.decode(data), "解码失败")
    let written = SettingsSnapshot.write(back, to: suiteB)
    try expectEqual(written, 3)
    try expectEqual(suiteB.integer(forKey: "tune.clipMax"), 2)
    try expectEqual(suiteB.bool(forKey: "tune.clipDedup"), true)
    try expectEqual(suiteB.stringArray(forKey: "ui.hiddenTabs") ?? [], ["a", "b"])
}
check("脏数据不会写进去") {
    let written = SettingsSnapshot.write(["ui.bad": Date(), "evil.key": 1], to: suiteB)
    try expectEqual(written, 0)
}

// MARK: - 8. 版本比较

check("更高版本才算更新") {
    try expect(VersionCompare.isNewer("1.5.0", than: "1.4"))
    try expect(VersionCompare.isNewer("v1.10.0", than: "1.9"))
    try expect(!VersionCompare.isNewer("1.4", than: "1.4"))
    try expect(!VersionCompare.isNewer("1.4.0", than: "1.4"))
    try expect(!VersionCompare.isNewer("1.3.9", than: "1.4.0"))
}
check("缺段按 0 补齐") {
    try expect(VersionCompare.isNewer("1.4.1", than: "1.4"))
    try expect(!VersionCompare.isNewer("1.4", than: "1.4.1"))
}

// MARK: - 9. 排查与帮助

check("解析 [OPEN:xxx] 指令") {
    try expectEqual(HelpIntent.parseDirective("去外观页改 [OPEN:appearance]"), "appearance")
    try expectEqual(HelpIntent.parseDirective("[OPEN:PET]"), "pet")
    try expect(HelpIntent.parseDirective("[OPEN:unknown]") == nil)
    try expect(HelpIntent.parseDirective("没有指令") == nil)
}
check("指令会从正文里剥掉") {
    let out = HelpIntent.stripDirective("在「桌面宠物」页这里调大小。\n[OPEN:pet]")
    try expect(!out.contains("OPEN"))
    try expect(out.contains("桌面宠物"))
}
check("模型没给指令时按关键词兜底") {
    try expectEqual(HelpIntent.localMatch("桌宠怎么调大小"), "pet")
    try expectEqual(HelpIntent.localMatch("自动更新能不能关"), "about")
    try expectEqual(HelpIntent.localMatch("剪贴板历史存哪"), "storage")
}
check("源码索引按文件切分并检索") {
    let index = """
    // ==== FILE: src/Pet/PetView.swift ====
    struct PetView { let petSize = 42 }
    // ==== FILE: src/SettingsWindow.swift ====
    struct SettingsView { let width = 780 }
    """
    let chunks = SourceDigest.split(index)
    try expectEqual(chunks.count, 2)
    try expectEqual(chunks[0].path, "src/Pet/PetView.swift")
    let got = SourceDigest.retrieve(index: index, query: "桌宠大小 petSize")
    try expect(got.contains("PetView.swift"))
    try expect(got.contains("petSize"))
}
check("检索为空时不硬塞内容") {
    try expectEqual(SourceDigest.retrieve(index: "// ==== FILE: a.swift ====\nlet x = 1", query: ""), "")
}

check("只保留 </think> 后的正式回答") {
    let raw = "先想一想…\n</think>\n在「桌宠」页调大小。\n[OPEN:pet]"
    let ans = HelpIntent.finalAnswer(raw)
    try expect(ans.hasPrefix("在「桌宠」页"))
    try expect(!ans.contains("先想一想"))
    try expectEqual(HelpIntent.finalAnswer("没有思考标签"), "没有思考标签")
}

check("自动识别：找功能 vs 报故障") {
    try expect(!HelpIntent.looksLikeTrouble("桌宠大小在哪调"))
    try expect(!HelpIntent.looksLikeTrouble("怎么关掉自动更新"))
    try expect(!HelpIntent.looksLikeTrouble("剪贴板历史在哪里"))
    try expect(HelpIntent.looksLikeTrouble("展开面板后鼠标移动会卡一下"))
    try expect(HelpIntent.looksLikeTrouble("App 一打开就闪退"))
    try expect(HelpIntent.looksLikeTrouble("点击设置按钮没反应"))
}
check("思考阶段不算答案") {
    try expect(!HelpIntent.hasAnswer("用户问了个问题…"))
    try expect(!HelpIntent.hasAnswer("还在想第一步"))
    try expect(HelpIntent.hasAnswer("想一想\n</think>\n在「桌宠」页。"))
}

// MARK: - 10. MCP 工具审批门

check("明确的只读工具可以直接放行") {
    try expect(!MCPToolPolicy.requiresApproval(tool: "filesystem/read_file"))
    try expect(!MCPToolPolicy.requiresApproval(tool: "github/list_issues"))
    try expect(!MCPToolPolicy.requiresApproval(tool: "db/query"))
}
check("写文件与删数据必须审批") {
    try expect(MCPToolPolicy.requiresApproval(tool: "filesystem/write_file"))
    try expect(MCPToolPolicy.requiresApproval(tool: "filesystem/delete_file"))
    try expect(MCPToolPolicy.requiresApproval(tool: "github/create_issue"))
}
check("命令执行必须审批") {
    try expect(MCPToolPolicy.requiresApproval(tool: "demo/shell"))
    try expect(MCPToolPolicy.requiresApproval(tool: "demo/run_command"))
    try expect(MCPToolPolicy.requiresApproval(tool: "demo/exec"))
}
check("只读名字里夹写操作也不能漏过") {
    try expect(MCPToolPolicy.requiresApproval(tool: "files/read_then_delete"))
    try expect(MCPToolPolicy.requiresApproval(tool: "files/list_and_move"))
}
check("陌生工具默认先问") {
    try expect(MCPToolPolicy.requiresApproval(tool: "demo/echo"))
    try expect(MCPToolPolicy.requiresApproval(tool: "custom/do_something"))
}
// MARK: - 11. 屏幕图进入本轮多模态消息

check("屏幕图会追加为 data URL，手动附件不丢") {
    let image = NSImage(size: NSSize(width: 32, height: 16))
    image.lockFocus()
    NSColor.systemBlue.setFill()
    NSRect(x: 0, y: 0, width: 32, height: 16).fill()
    image.unlockFocus()
    let images = ChatImage.appendingScreenImage(image, to: ["data:image/jpeg;base64,manual"])
    try expectEqual(images.count, 2)
    try expectEqual(images.first, "data:image/jpeg;base64,manual")
    try expect(images.last?.hasPrefix("data:image/jpeg;base64,") == true)
    let raw = try expectNonNil(images.last.map(ChatImage.stripPrefix), "缺少屏幕图 data URL")
    try expect(Data(base64Encoded: raw) != nil, "屏幕图必须是有效 base64")
}
check("没有屏幕图或图像编码失败时不制造空附件") {
    let pending = ["data:image/jpeg;base64,manual"]
    try expectEqual(ChatImage.appendingScreenImage(nil, to: pending), pending)
}

// MARK: - 12. MCP 工具块解析与版本同步

check("围栏工具块能解析嵌套参数与字符串中的大括号") {
    let text = "先查一下\n```tool\n{\"tool\":\"filesystem/read_file\",\"args\":{\"path\":\"/tmp/a\",\"note\":\"brace } only\"}}\n```"
    let call = try expectNonNil(MCPToolSyntax.parse(text), "没有解析出围栏工具块")
    try expectEqual(call.tool, "filesystem/read_file")
    let data = try expectNonNil(call.argsJSON.data(using: .utf8), "参数不是 UTF-8")
    let args = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    try expectEqual(args?["path"] as? String, "/tmp/a")
    try expectEqual(args?["note"] as? String, "brace } only")
}
check("裸工具调用可从正文剥离") {
    let text = "前tool: {\"tool\":\"demo/shell\",\"args\":{\"command\":\"printf '{ok}'\"}}后"
    let call = try expectNonNil(MCPToolSyntax.parse(text), "没有解析出裸工具块")
    try expectEqual(call.tool, "demo/shell")
    try expect(call.argsJSON.contains("printf"), "命令参数丢失")
    try expectEqual(MCPToolSyntax.strip(text), "前后")
}
check("空工具名、坏 JSON 和未闭合块不执行") {
    try expect(MCPToolSyntax.parse("tool {\"tool\":\"  \",\"args\":{}}") == nil)
    try expect(MCPToolSyntax.parse("tool {bad json}") == nil)
    try expect(MCPToolSyntax.parse("tool {\"tool\":\"demo/shell\"") == nil)
}
check("MCP 客户端版本跟随 App 信息") {
    try expectEqual(MCPClientIdentity.version(from: ["CFBundleShortVersionString": "2.3.4", "CFBundleVersion": "99"]), "2.3.4")
    try expectEqual(MCPClientIdentity.version(from: ["CFBundleShortVersionString": " ", "CFBundleVersion": "100"]), "100")
    try expectEqual(MCPClientIdentity.version(from: nil), "unknown")
}

// MARK: - 13. 播报文本清洗

check("播报去掉代码、Markdown 与链接但保留正文") {
    let raw = "# 标题\n- **重点** [链接](https://example.com)\n```swift\nlet secret = 1\n```\n尾巴 https://example.com/end"
    let text = SpeechText.plain(raw)
    for wanted in ["标题", "重点", "链接", "尾巴"] {
        try expect(text.contains(wanted), "正文丢失：\(wanted)")
    }
    for unwanted in ["secret", "```", "**", "http", "#"] {
        try expect(!text.contains(unwanted), "不该念出：\(unwanted)")
    }
}
check("未闭合代码块不念，超长回复有收尾提示") {
    try expectEqual(SpeechText.plain("正常回答\n```swift\nlet x = 1", stripTrailingPause: true), "正常回答")
    let long = SpeechText.plain(String(repeating: "甲", count: 850))
    try expect(long.hasSuffix("……后面还有，看屏幕吧。"))
    try expect(long.count < 850)
}
check("分句朗读中间块保留停顿标点，整段收尾才去掉结尾逗号") {
    // 中间块留着逗号，引擎才会在块尾停一下，否则块尾字会和下一块开头连读
    try expectEqual(SpeechText.plain("先说一句，"), "先说一句，")
    try expectEqual(SpeechText.plain("先说一句,"), "先说一句，")
    // 整段说完不需要悬空逗号
    try expectEqual(SpeechText.plain("先说一句，", stripTrailingPause: true), "先说一句")
    try expectEqual(SpeechText.plain("先说一句，然后。", stripTrailingPause: true), "先说一句，然后。")
    // 顿号在 Kokoro 前端念不出停顿，合成前统一成逗号
    try expectEqual(SpeechText.plain("苹果、香蕉、橘子"), "苹果，香蕉，橘子")
}

// MARK: - 14. 本地记忆检索计分

check("稀有词与中文二元组权重大于常见词和单字") {
    let rare = MemoryRanker.inverseDocumentFrequency(documentCount: 100, postingCount: 1)
    let common = MemoryRanker.inverseDocumentFrequency(documentCount: 100, postingCount: 80)
    try expect(rare > common)
    let bigram = MemoryRanker.relevance(termFrequency: 1, documentLength: 30, tokenLength: 2, inverseDocumentFrequency: rare)
    let single = MemoryRanker.relevance(termFrequency: 1, documentLength: 30, tokenLength: 1, inverseDocumentFrequency: rare)
    try expect(bigram > single)
}
check("词频加分、长文档归一化、30 天后不再有时间加成") {
    let repeated = MemoryRanker.relevance(termFrequency: 3, documentLength: 30, tokenLength: 2, inverseDocumentFrequency: 1)
    let once = MemoryRanker.relevance(termFrequency: 1, documentLength: 30, tokenLength: 2, inverseDocumentFrequency: 1)
    let longDoc = MemoryRanker.relevance(termFrequency: 1, documentLength: 300, tokenLength: 2, inverseDocumentFrequency: 1)
    try expect(repeated > once && once > longDoc)
    try expectEqual(MemoryRanker.applyingRecency(to: 10, ageInDays: 0), 11.5)
    try expectEqual(MemoryRanker.applyingRecency(to: 10, ageInDays: 30), 10)
    try expectEqual(MemoryRanker.applyingRecency(to: 10, ageInDays: 90), 10)
}

// MARK: - 15. 上下文占用换算

check("中文按 1.5 字/token、代码按 4 字/token，代码不再被虚高") {
    let han = ContextMeter.tokens(in: String(repeating: "汉", count: 150))
    try expect(abs(han - 100) < 0.5, "150 个汉字应约 100 token，实际 \(han)")
    let latin = ContextMeter.tokens(in: String(repeating: "a", count: 400))
    try expect(abs(latin - 100) < 0.5, "400 个 ASCII 应约 100 token，实际 \(latin)")
    // 同样的字符数，汉字比 ASCII 占更多 token；旧的「字数/1.5」把两者当一回事
    let sameLengthLatin = ContextMeter.tokens(in: String(repeating: "a", count: 150))
    try expect(han > sameLengthLatin, "150 汉字应多于 150 个 ASCII 字符的 token 数")
}
check("系统提示与目录树都计入，不再只数界面上那几行") {
    let visible = ContextMeter.tokens(in: "改一下登录页")
    let system = ContextMeter.tokens(in: String(repeating: "You are a coding agent. ", count: 40))
    let tree = ContextMeter.tokens(in: String(repeating: "src/Services/SomeFile.swift\n", count: 60))
    let full = ContextMeter.tokens(in: ["改一下登录页",
                                        String(repeating: "You are a coding agent. ", count: 40),
                                        String(repeating: "src/Services/SomeFile.swift\n", count: 60)])
    try expect(full > visible * 3, "整段提示词远大于可见文字")
    try expect(abs(full - (visible + system + tree)) < 0.5)
}
check("百分比夹在 0…100，窗口未知时不显示假数") {
    try expectEqual(ContextMeter.percent(tokens: 0, limit: 4096), 0)
    try expectEqual(ContextMeter.percent(tokens: 2048, limit: 4096), 50)
    try expectEqual(ContextMeter.percent(tokens: 9000, limit: 4096), 100)
    try expectEqual(ContextMeter.percent(tokens: 500, limit: 0), 0)
}

// MARK: - 汇总

try? FileManager.default.removeItem(at: tmpRoot)
print("\n\(passed) 通过 / \(failed) 失败")
if failed > 0 { exit(1) }

func expectNonNil<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else { throw AssertionFailure(description: message) }
    return value
}
