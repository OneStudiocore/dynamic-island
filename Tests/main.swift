import Foundation
import AppKit
import Carbon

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
check("悬浮岛收起与展开共用顶部锚点") {
    try expectEqual(WindowGeometry.outerTopInset(attachedToTop: false,
                                                 userTopInset: 5,
                                                 compactScale: 0.8), 4)
    try expectEqual(WindowGeometry.outerTopInset(attachedToTop: true,
                                                 userTopInset: 5,
                                                 compactScale: 0.8), 0)
    try expectEqual(WindowGeometry.outerTopInset(attachedToTop: false,
                                                 userTopInset: -3,
                                                 compactScale: 1), 0)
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

check("刘海宽度：无刘海永远为零") {
    try expectEqual(WindowGeometry.notchWidth(screenWidth: 1440, safeAreaTop: 0,
                                              auxiliaryGap: 200, profileWidth: 196), 0)
    try expectEqual(WindowGeometry.notchWidth(screenWidth: .nan, safeAreaTop: 32,
                                              auxiliaryGap: 200, profileWidth: 196), 0)
}
check("刘海宽度：系统辅助区优先于机型表") {
    try expectEqual(WindowGeometry.notchWidth(screenWidth: 1512, safeAreaTop: 32,
                                              auxiliaryGap: 203, profileWidth: 180), 203)
}
check("刘海宽度：异常间隙降级到机型再按比例") {
    try expectEqual(WindowGeometry.notchWidth(screenWidth: 1512, safeAreaTop: 32,
                                              auxiliaryGap: -1, profileWidth: 194), 194)
    try expectEqual(WindowGeometry.notchWidth(screenWidth: 1000, safeAreaTop: 32,
                                              auxiliaryGap: nil, profileWidth: nil), 122)
    try expectEqual(WindowGeometry.notchWidth(screenWidth: 300, safeAreaTop: 32,
                                              auxiliaryGap: 999, profileWidth: nil), 300)
}
check("visibleFrame 直接判定全屏且拒绝坏输入") {
    try expect(WindowGeometry.visibleFrameIndicatesFullScreen(screenMaxY: 1000,
                                                              visibleMaxY: 1000, visibleHeight: 1000))
    try expect(!WindowGeometry.visibleFrameIndicatesFullScreen(screenMaxY: 1000,
                                                               visibleMaxY: 975, visibleHeight: 975))
    try expect(!WindowGeometry.visibleFrameIndicatesFullScreen(screenMaxY: 1000,
                                                               visibleMaxY: 1000, visibleHeight: 0))
}
check("全屏窗口匹配点坐标和像素坐标") {
    try expect(WindowGeometry.windowMatchesScreen(width: 1512, height: 982,
                                                  screenWidth: 1512, screenHeight: 982, backingScale: 2))
    try expect(WindowGeometry.windowMatchesScreen(width: 3024, height: 1964,
                                                  screenWidth: 1512, screenHeight: 982, backingScale: 2))
    try expect(!WindowGeometry.windowMatchesScreen(width: 1200, height: 800,
                                                   screenWidth: 1512, screenHeight: 982, backingScale: 2))
    try expect(!WindowGeometry.windowMatchesScreen(width: .infinity, height: 982,
                                                   screenWidth: 1512, screenHeight: 982, backingScale: 2))
}
check("快捷键新增 Option-Space 且旧下标不变") {
    try MainActor.assumeIsolated {
        try expectEqual(HotKeyManager.presets[0].name, "⌥⌘ I")
        try expectEqual(HotKeyManager.presets[1].name, "⌥⌘ 空格")
        try expectEqual(HotKeyManager.presets[2].name, "⌃⌥ 空格")
        try expectEqual(HotKeyManager.presets[3].name, "⌥ 空格")
        try expectEqual(HotKeyManager.presets[3].keyCode, UInt32(kVK_Space))
        try expectEqual(HotKeyManager.presets[3].modifiers, UInt32(optionKey))
    }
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
check("自训小模型的裸动作 JSON 能翻译成工具调用") {
    let bare = try expectNonNil(MCPToolSyntax.parse("{\"index\": 2}"), "裸 index 没翻译")
    try expectEqual(bare.tool, "local.mouse_action")
    try expect(bare.argsJSON.contains("\"index\":2") || bare.argsJSON.contains("\"index\" : 2"), "index 丢了")
    try expect(bare.argsJSON.contains("click"), "没补默认 click")

    let named = try expectNonNil(
        MCPToolSyntax.parse("{\"name\":\"gui.control\",\"arguments\":{\"action\":\"click\",\"index\":5}}"),
        "带 name 的动作没翻译")
    try expectEqual(named.tool, "local.mouse_action")
    try expect(named.argsJSON.contains("5"), "index 丢了")

    let openApp = try expectNonNil(
        MCPToolSyntax.parse("{\"name\":\"open_app\",\"arguments\":{\"name\":\"Safari\"}}"),
        "open_app 没翻译")
    try expectEqual(openApp.tool, "local.open_app")
    try expect(openApp.argsJSON.contains("Safari"), "应用名丢了")

    let point = try expectNonNil(MCPToolSyntax.parse("{\"x\":0.5,\"y\":0.25}"), "坐标没翻译")
    try expectEqual(point.tool, "local.mouse_action")

    try expect(MCPToolSyntax.parse("候选控件：0 窗口标题「demo」") == nil)
    try expectEqual(MCPToolSyntax.strip("开始 {\"index\": 2} 结束"), "开始  结束")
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

// MARK: - 16. 自动化配方规划

check("配方按扩展名归类，未知类型落入其他") {
    try expectEqual(RecipeCategory.classify(fileName: "photo.HEIC"), .images)
    try expectEqual(RecipeCategory.classify(fileName: "movie.mov"), .videos)
    try expectEqual(RecipeCategory.classify(fileName: "report.PDF"), .documents)
    try expectEqual(RecipeCategory.classify(fileName: "setup.dmg"), .installers)
    try expectEqual(RecipeCategory.classify(fileName: "mystery.dat"), .other)
}

check("月份分组固定为 yyyy-MM") {
    var c = DateComponents()
    c.year = 2026
    c.month = 1
    c.day = 2
    let date = Calendar(identifier: .gregorian).date(from: c)!
    try expectEqual(RecipePlanner.monthGroup(from: date), "2026-01")
}

check("目标路径支持类型、类型月份和纯月份三种结构") {
    let root = URL(fileURLWithPath: "/tmp/Downloads")
    let byCategory = RecipePlanner.destinationURL(
        fileName: "a.jpg", root: root, category: .images, month: "2026-12", strategy: .category)
    try expectEqual(byCategory.path, "/tmp/Downloads/图片/a.jpg")

    let byCategoryMonth = RecipePlanner.destinationURL(
        fileName: "a.jpg", root: root, category: .images, month: "2026-12", strategy: .categoryMonth)
    try expectEqual(byCategoryMonth.path, "/tmp/Downloads/图片/2026-12/a.jpg")

    let byMonth = RecipePlanner.destinationURL(
        fileName: "a.jpg", root: root, category: .images, month: "2026-12", strategy: .month)
    try expectEqual(byMonth.path, "/tmp/Downloads/2026-12/a.jpg")
}

check("重名目标自动追加序号，不覆盖已有文件") {
    let root = tmpRoot.appendingPathComponent("recipe-collision", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let desired = root.appendingPathComponent("a.png")
    let source = root.appendingPathComponent("source.png")
    try Data().write(to: desired)
    var occupied = Set<String>()

    let first = RecipePlanner.uniqueDestination(desired, source: source, occupied: &occupied)
    try expectEqual(first.lastPathComponent, "a 1.png")
    occupied.insert(first.path)
    let second = RecipePlanner.uniqueDestination(desired, source: source, occupied: &occupied)
    try expectEqual(second.lastPathComponent, "a 2.png")
}

check("配方只整理顶层文件，跳过隐藏项和子文件夹并处理目标重名") {
    let root = tmpRoot.appendingPathComponent("recipe-downloads", isDirectory: true)
    try? FileManager.default.removeItem(at: root)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("img".utf8).write(to: root.appendingPathComponent("a.jpg"))
    try Data("movie".utf8).write(to: root.appendingPathComponent("b.mp4"))
    try Data("hidden".utf8).write(to: root.appendingPathComponent(".DS_Store"))
    try FileManager.default.createDirectory(at: root.appendingPathComponent("已有文件夹"),
                                            withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("图片"),
                                            withIntermediateDirectories: true)
    try Data("old".utf8).write(to: root.appendingPathComponent("图片/a.jpg"))

    let plan = try RecipePlanner.makePlan(root: root.path, strategy: .category)
    try expectEqual(plan.items.count, 2)
    try expectEqual(plan.skippedHidden, 1)
    // 「已有文件夹」和已存在的分类目录「图片」都不会被递归整理。
    try expectEqual(plan.skippedDirectories, 2)

    let imageMove = try expectNonNil(plan.items.first { $0.category == "图片" }, "应生成图片移动项")
    try expect((imageMove.destinationPath as NSString).lastPathComponent == "a 1.jpg",
               "与目标目录已有文件重名时应追加序号：\(imageMove.destinationPath)")
    try expect(imageMove.destinationPath.contains("/图片/"), "图片应进入图片分类目录")
    try expect(plan.items.contains { $0.category == "视频" }, "视频应进入视频分类目录")
}

check("系统目录和用户主目录不能作为配方根") {
    try expect(!RecipePlanner.isAllowedRoot("/"))
    try expect(!RecipePlanner.isAllowedRoot("/System"))
    try expect(!RecipePlanner.isAllowedRoot(NSHomeDirectory()))
    try expect(RecipePlanner.isAllowedRoot(NSHomeDirectory() + "/Downloads"))
    try expect(RecipePlanner.isAllowedRoot("/Volumes/External/资料"))
}

// MARK: - URL 路由

check("URL Scheme 能解析面板、中心和中文草稿") {
    try expectEqual(
        IslandRouter.parse(URL(string: "dynamicisland://open?panel=files")!),
        .open(panel: "files", hub: nil)
    )
    try expectEqual(
        IslandRouter.parse(URL(string: "lingdongdao://open?hub=recipes")!),
        .open(panel: nil, hub: "recipes")
    )
    try expectEqual(
        IslandRouter.parse(URL(string: "dynamicisland://ask?text=%E6%80%BB%E7%BB%93%E4%B8%80%E4%B8%8B")!),
        .ask(text: "总结一下")
    )
    try expectEqual(
        IslandRouter.parse(URL(string: "dynamicisland:/recipe")!),
        .recipe(id: nil)
    )
}

check("URL Scheme 拒绝未知面板、非法配方 ID 和不支持的动作") {
    try expectEqual(IslandRouter.parse(URL(string: "other://open?panel=files")!), nil)
    try expectEqual(IslandRouter.parse(URL(string: "dynamicisland://open?panel=root")!), nil)
    try expectEqual(IslandRouter.parse(URL(string: "dynamicisland://recipe?id=not-uuid")!), nil)
    try expectEqual(IslandRouter.parse(URL(string: "dynamicisland://clipboard")!), nil)
    try expectEqual(IslandRouter.parse(URL(string: "dynamicisland://delete-everything")!), nil)
}

check("URL Scheme 支持剪贴板、快捷工作台和设置路由") {
    try expectEqual(
        IslandRouter.parse(URL(string: "dynamicisland://clipboard?action=translate")!),
        .clipboard(action: "translate")
    )
    try expectEqual(
        IslandRouter.parse(URL(string: "dynamicisland://workbench?op=compress")!),
        .workbench(op: "compress")
    )
    try expectEqual(
        IslandRouter.parse(URL(string: "dynamicisland://settings")!),
        .settings(section: nil)
    )
}

// MARK: - 候选清单：AX 溢出菜单项过滤 / 名字归一

check("AX 自动生成的溢出菜单项被识别为噪声") {
    for title in [
        "可对“Apple”快捷方式执行的更多操作",
        "可对“极限竞速：地平线5网页版在线免费玩”快捷方式执行的更多操作",
        "“应用商店”的更多操作",
        "“Apple”的更多选项",
        "More actions for “Apple”",
        "Show more actions for “Apple”"
    ] {
        try expect(GUICandidates.isAuxiliaryNoise(title), "应判为噪声：\(title)")
    }
}

check("真实按钮不会被误杀") {
    for title in [
        "更多操作",
        "更多",
        "添加扩展程序，保持井然有序、简化任务并提升浏览体验",
        "返回",
        "Apple",
        "应用商店",
        "买日历. 开始于2026年12月20日 15:00，结束于16:00。"
    ] {
        try expect(!GUICandidates.isAuxiliaryNoise(title), "不该判为噪声：\(title)")
    }
}

check("名字归一去掉 AX 截断省略号") {
    try expectEqual(GUICandidates.normalizedTitle("夜览…"), "夜览")
    try expectEqual(GUICandidates.normalizedTitle("夜览..."), "夜览")
    try expectEqual(GUICandidates.normalizedTitle("  夜览  "), "夜览")
    try expectEqual(GUICandidates.normalizedTitle("买日历. 开始于2026年12月20日 15:00，结束于16:00。"),
                    "买日历. 开始于2026年12月20日 15:00，结束于16:00。")
}


// MARK: - AppLocations 路径解析

check("home 相对路径用 NSString 拼接，不依赖写死用户名") {
    let got = AppLocations.home("Desktop/a.png")
    let expected = (NSHomeDirectory() as NSString).appendingPathComponent("Desktop/a.png")
    try expectEqual(got, expected)
    try expect(got.hasPrefix("/Users/"), "主目录应在 /Users 下：\(got)")
}

check("应用支持目录落在 DynamicIsland 子目录") {
    let url = AppLocations.supportDirectory("ANE")
    try expect(url.path.hasSuffix("Application Support/DynamicIsland/ANE"), url.path)
}

check("外置优先目录始终是 DynamicIsland/<子目录> 结构（盘在不在都成立）") {
    let url = AppLocations.externalDirectoryOrPreferred("VideoGen")
    try expect(url.path.hasPrefix("/Volumes/"), url.path)
    try expect(url.path.hasSuffix("DynamicIsland/VideoGen"), url.path)
}

check("dataDirectory 与外置优先目录在有外置数据盘时一致") {
    if AppLocations.externalIslandRoot() != nil {
        try expectEqual(AppLocations.dataDirectory("ANE").path,
                        AppLocations.externalDirectory("ANE")?.path)
    }
}

check("不存在的工具名返回 nil，且缓存失效可重复解析") {
    try expectEqual(AppLocations.bundledTool(named: "island-no-such-tool-\(UUID().uuidString)"), nil)
    AppLocations.invalidateExternalRootCache()
    _ = AppLocations.externalIslandRoot()
    AppLocations.invalidateExternalRootCache()
}

// MARK: - CoordinateNormalizer 坐标换算

check("标准 0...1 坐标原样通过且无提示") {
    let r = try CoordinateNormalizer.normalize(x: 0.5, y: 1.0)
    try expectEqual(r.x, 0.5); try expectEqual(r.y, 1.0)
    try expect(r.note == nil, "不应有换算提示：\(String(describing: r.note))")
}

check("0-999 刻度自动除以 1000") {
    let r = try CoordinateNormalizer.normalize(x: 500, y: 250)
    try expectEqual(r.x, 0.5); try expectEqual(r.y, 0.25)
    try expect(r.note?.contains("1000") == true, "应提示千级换算")
}

check("轻微越界被钳制而不是报错") {
    let r = try CoordinateNormalizer.normalize(x: 1.01, y: -0.01)
    try expectEqual(r.x, 1.0); try expectEqual(r.y, 0.0)
    try expect(r.note?.contains("钳制") == true, "应提示钳制")
}

check("大幅越界直接拒绝") {
    var threw = false
    do { _ = try CoordinateNormalizer.normalize(x: 5000, y: 0.5) }
    catch CoordinateNormalizer.Failure.outOfRange { threw = true }
    try expect(threw, "5000 属于像素级/异常值，应抛 outOfRange")
}

check("非有限坐标拒绝") {
    var threw = false
    do { _ = try CoordinateNormalizer.normalize(x: .nan, y: 0.5) }
    catch CoordinateNormalizer.Failure.nonFinite { threw = true }
    try expect(threw, "NaN 应抛 nonFinite")
}

// MARK: - AgentRecoveryHint 失败恢复提示

check("辅助功能权限错误给出授权引导且不建议重试") {
    let h = AgentRecoveryHint.hint(tool: "local.mouse_action",
                                   result: "灵动岛还没有辅助功能权限。请在系统设置中允许。")
    try expect(h?.contains("辅助功能") == true, "应提示辅助功能授权")
    try expect(h?.contains("不要重复") == true, "应明确不要盲目重试")
}

check("网页 NOT_FOUND 建议换方式而非重复同文案") {
    let h = AgentRecoveryHint.hint(tool: "local.web_click",
                                   result: "页面上没找到写着「折扣」的可点元素。候选（前 40 个）：...")
    try expect(h?.contains("不要用完全相同的文字再点一次") == true, "应阻止原样重复")
}

check("坐标错误给格式纠正") {
    let h = AgentRecoveryHint.hint(tool: "local.mouse_action",
                                   result: "坐标不合法：x=5000。请使用 0...1 的归一化坐标。")
    try expect(h?.contains("0...1") == true, "应说明正确坐标格式")
}

check("空候选引导走截图坐标") {
    let h = AgentRecoveryHint.hint(tool: "local.gui_candidates",
                                   result: "候选控件：无（当前界面没有可读控件，可直接根据截图给坐标）")
    try expect(h?.contains("截图") == true, "应引导截图坐标")
}

check("正常成功结果不注入恢复提示") {
    try expect(AgentRecoveryHint.hint(tool: "local.mouse_action",
                                      result: "单击 (50%, 50%)，屏幕点 100,200。") == nil,
               "成功返回不应有恢复提示")
}

check("无关工具的普通文本不命中") {
    try expect(AgentRecoveryHint.hint(tool: "local.read_file",
                                      result: "文件内容：hello world") == nil,
               "普通文件结果不应误判")
}

// MARK: - PathGuard 路径沙箱

check("正常授权根内路径放行") {
    let base = AppLocations.home(".pg-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(atPath: base + "/allowed",
                                            withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: base) }
    try expect(PathGuard.isInside(base + "/allowed/a/b.txt", root: base + "/allowed"),
               "根内文件应放行")
}

check("前缀相似目录不得误放行（/a 与 /ab）") {
    let base = AppLocations.home(".pg-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(atPath: base + "/a", withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: base + "/ab", withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: base) }
    try expect(!PathGuard.isInside(base + "/ab/x.txt", root: base + "/a"),
               "必须按路径段比较前缀")
}

check(".. 路径段拒绝，但文件名中的连续点不误伤") {
    try expect(PathGuard.containsParentTraversal("/a/../etc") == true, "目录回溯应识别")
    try expect(PathGuard.containsParentTraversal("/a/report..final.txt") == false,
               "文件名里的两个点不是父目录段")
    let base = AppLocations.home(".pg-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: base) }
    try expect(PathGuard.isInside(base + "/report..final.txt", root: base),
               "含连续点的合法文件名应在根内")
    try expect(!PathGuard.isInside(base + "/allowed/../../escape", root: base + "/allowed"),
               "词法回溯必须拒绝")
}

check("系统目录即使作为根内目标也拒绝") {
    try expect(!PathGuard.isInside("/etc/passwd", root: "/"), "/etc 属于禁止根")
    try expect(!PathGuard.isInside("/private/etc/passwd", root: "/private"), "/private 禁止")
}

check("父目录软链逃逸：已存在文件与未创建的新叶子都要拦截") {
    let fm = FileManager.default
    let base = AppLocations.home(".pg-symlink-\(UUID().uuidString)")
    let allowed = base + "/allowed"
    try fm.createDirectory(atPath: allowed, withIntermediateDirectories: true)
    defer { try? fm.removeItem(atPath: base) }
    // allowed/escape -> /etc；hosts 存在，newfile 不存在（模拟 Agent 新建文件）。
    try fm.createSymbolicLink(atPath: allowed + "/escape", withDestinationPath: "/etc")

    let existing = PathGuard.canonical(allowed + "/escape/hosts")
    try expect(!existing.hasPrefix(allowed + "/escape"),
               "已存在文件应沿软链解析出授权根：\(existing)")
    try expect(!PathGuard.isInside(allowed + "/escape/hosts", root: allowed),
               "经软链访问 /etc 已存在文件必须拒绝")

    let newLeaf = PathGuard.canonical(allowed + "/escape/island_new_file.txt")
    try expect(!newLeaf.hasPrefix(allowed),
               "不存在的叶子也要沿已存在的软链父目录解析出授权根：\(newLeaf)")
    try expect(!PathGuard.isInside(allowed + "/escape/island_new_file.txt", root: allowed),
               "经软链在系统目录新建文件必须拒绝")
}

// MARK: - ScrollPlanner 滚动量规整

check("缺省滚动量为向下 5 行") {
    try expectEqual(ScrollPlanner.lines(raw: nil), -5)
}

check("滚动量限幅到 ±12 并取整") {
    try expectEqual(ScrollPlanner.lines(raw: 999), 12)
    try expectEqual(ScrollPlanner.lines(raw: -999), -12)
    try expectEqual(ScrollPlanner.lines(raw: 2.4), 2)
}

check("NaN/无穷大返回 nil 而不是 trap") {
    try expect(ScrollPlanner.lines(raw: .nan) == nil, "NaN 应返回 nil")
    try expect(ScrollPlanner.lines(raw: .infinity) == nil, "无穷大应返回 nil")
}

check("滚动拆块保持方向且每块不超过 3 行") {
    let down = ScrollPlanner.chunks(total: -5)
    try expectEqual(down, [-3, -2])
    let up = ScrollPlanner.chunks(total: 12)
    try expectEqual(up, [3, 3, 3, 3])
    try expect(ScrollPlanner.chunks(total: 0).isEmpty, "0 行应为空")
}

// MARK: - EndpointProbe 端点诊断

check("视觉端点保持独立默认槽且裁剪尾斜杠") {
    let suite = "endpoint-probe-test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    try expectEqual(AppEndpoints.gui(base: defaults), AppEndpoints.guiShimDefault)
    defaults.set("http://127.0.0.1:9999/", forKey: AppEndpoints.DefaultsKey.guiEndpoint)
    try expectEqual(AppEndpoints.gui(base: defaults), "http://127.0.0.1:9999/")
    try expectEqual(AppEndpoints.normalizedBase(" http://127.0.0.1:9999/// "),
                    "http://127.0.0.1:9999")
}

check("端点 URL 展示移除 query 密码与账号密码") {
    let shown = EndpointProbe.displayURL("http://admin:p4ss@127.0.0.1:8099/api?token=secret&x=1")
    try expect(shown.contains("127.0.0.1:8099"), "应保留主机端口")
    try expect(!shown.contains("p4ss"), "不得保留 URL 密码")
    try expect(!shown.contains("secret"), "不得保留 query token")
}

check("HTTP 状态与网络错误归类") {
    try expectEqual(EndpointProbe.classify(httpStatus: 200, error: nil), .reachable)
    try expectEqual(EndpointProbe.classify(httpStatus: 404, error: nil), .degraded)
    let refused = NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost)
    try expectEqual(EndpointProbe.classify(httpStatus: nil, error: refused), .unreachable)
    let badURL = NSError(domain: NSURLErrorDomain, code: NSURLErrorBadURL)
    try expectEqual(EndpointProbe.classify(httpStatus: nil, error: badURL), .invalidURL)
}

check("诊断包写入端点健康表与 JSON") {
    let fm = FileManager.default
    let base = AppLocations.home(".pg-health-\(UUID().uuidString)")
    try fm.createDirectory(atPath: base, withIntermediateDirectories: true)
    defer { try? fm.removeItem(atPath: base) }
    let statuses = [
        EndpointProbe.Status(name: "测试服务", url: "http://127.0.0.1:1", healthPath: "/health",
                             state: .unreachable, detail: "连接被拒绝", latencyMS: 3)
    ]
    let dir = try DiagnosticExporter.writeBundle(
        version: "test",
        reportText: "体检",
        destinationDirectory: URL(fileURLWithPath: base),
        defaultsRaw: [:],
        logs: [],
        health: statuses
    )
    let md = try String(contentsOf: dir.appendingPathComponent("诊断信息.md"), encoding: .utf8)
    try expect(md.contains("端点健康探测"), "应含健康表标题")
    try expect(md.contains("连接被拒绝"), "应含错误详情")
    let json = try Data(contentsOf: dir.appendingPathComponent("endpoint-health.json"))
    let decoded = try JSONDecoder().decode([EndpointProbe.Status].self, from: json)
    try expectEqual(decoded.count, 1)
    try expectEqual(decoded.first?.state, .unreachable)
}

// MARK: - AuditSanitizer 审计脱敏

check("审计文本脱敏 JSON/环境变量/Bearer/URL 密码") {
    let raw = """
    {"cloudApiKey":"sk-xyz-123","model":"m1","nested":{"token":"abc"}},
    CLOUD_API_KEY=sk-env
    Authorization: Bearer abc.def.ghi
    https://admin:p4ss@example.com/path
    """
    let safe = AuditSanitizer.redact(raw)
    try expect(!safe.contains("sk-xyz-123"), "JSON API Key 应脱敏")
    try expect(!safe.contains("sk-env"), "环境变量密钥应脱敏")
    try expect(!safe.contains("abc.def.ghi"), "Bearer Token 应脱敏")
    try expect(!safe.contains("p4ss"), "URL 密码应脱敏")
    try expect(safe.contains("m1"), "非敏感模型名应保留")
    try expect(safe.contains("example.com/path"), "URL 主机与路径应保留")
    try expect(AuditSanitizer.redact(nil).isEmpty, "nil 归一为空字符串")
}

// MARK: - DiagnosticExporter 诊断包

check("诊断配置只导出白名单且过滤密钥") {
    let raw: [String: Any] = [
        "llamaEndpoint": "http://127.0.0.1:11434",
        "guiEndpoint": "http://127.0.0.1:8099",
        "cloudApiKey": "sk-secret-123",
        "someToken": "tok",
        "unknownPref": "x",
        "ui.panelScale": 1.0,
    ]
    let safe = DiagnosticExporter.safeDefaults(from: raw)
    let keys = safe.map { $0.key }
    try expect(keys.contains("llamaEndpoint"), "白名单端点应保留")
    try expect(keys.contains("ui.panelScale"), "白名单界面项应保留")
    try expect(!keys.contains("cloudApiKey"), "API Key 不得导出")
    try expect(!keys.contains("someToken"), "令牌不得导出")
    try expect(!keys.contains("unknownPref"), "未知键默认不导出")
    try expect(safe.first { $0.key == "llamaEndpoint" }?.value.contains("11434") == true,
               "端点值应可读")
}

check("日志尾部裁剪到指定行数") {
    let text = (1...10).map { "line\($0)" }.joined(separator: "\n") + "\n"
    let tail = DiagnosticExporter.tailLines(text, maxLines: 3)
    try expectEqual(tail, "line8\nline9\nline10")
}

check("writeBundle 生成诊断 md 与日志尾部且不含密钥") {
    let fm = FileManager.default
    let base = AppLocations.home(".pg-diag-\(UUID().uuidString)")
    try fm.createDirectory(atPath: base, withIntermediateDirectories: true)
    defer { try? fm.removeItem(atPath: base) }

    let logURL = URL(fileURLWithPath: base).appendingPathComponent("audit.jsonl")
    try "secret-arg-line\nline2\nline3".write(to: logURL, atomically: true, encoding: .utf8)
    let dir = try DiagnosticExporter.writeBundle(
        version: "9.9.9-test",
        reportText: "OK · 辅助功能：已授权",
        destinationDirectory: URL(fileURLWithPath: base),
        defaultsRaw: ["llamaModel": "m1", "apiKey": "sk-xyz"],
        logs: [DiagnosticExporter.LogFile(name: "audit-tail.jsonl", url: logURL)]
    )

    let md = try String(contentsOf: dir.appendingPathComponent("诊断信息.md"), encoding: .utf8)
    try expect(md.contains("9.9.9-test"), "应含版本")
    try expect(md.contains("辅助功能"), "应含体检文本")
    try expect(md.contains("llamaModel"), "应含白名单模型配置")
    try expect(!md.contains("sk-xyz"), "md 不得含密钥")
    let copiedLog = try String(contentsOf: dir.appendingPathComponent("audit-tail.jsonl"),
                               encoding: .utf8)
    try expect(copiedLog.contains("line3"), "应复制日志尾部")
}

// MARK: - 暂存持久化（独立临时目录，不碰真实用户数据）

check("暂存路径归一化、去重并拒绝非文件 URL") {
    try MainActor.assumeIsolated {
        let directory = tmpRoot.appendingPathComponent("stash-store", isDirectory: true)
        let store = StashStore(directory: directory)
        let payload = tmpRoot.appendingPathComponent("stash-payload.txt")
        try Data("payload".utf8).write(to: payload)
        let alias = URL(fileURLWithPath: directory.path + "/../stash-payload.txt")
        let added = store.stash([payload, alias, URL(string: "https://example.com/file")!])
        try expectEqual(added, 1)
        try expectEqual(store.files.first?.path, payload.standardizedFileURL.path)
        try expectEqual(StashStore(directory: directory).files.count, 1)
    }
}

check("外置盘文件离线后暂存引用仍保留") {
    try MainActor.assumeIsolated {
        let directory = tmpRoot.appendingPathComponent("offline-stash", isDirectory: true)
        let payload = tmpRoot.appendingPathComponent("offline-payload.txt")
        try Data("offline".utf8).write(to: payload)
        let store = StashStore(directory: directory)
        try expectEqual(store.stash([payload]), 1)
        try FileManager.default.removeItem(at: payload)
        let reloaded = StashStore(directory: directory)
        try expectEqual(reloaded.files.count, 1)
        try expect(reloaded.files.first?.exists == false)
        // 后续任意保存也不能顺手删掉离线记录。
        try expect(reloaded.addNote("keep offline entry"))
        try expectEqual(StashStore(directory: directory).files.count, 1)
    }
}

check("笔记、待办与速记原子保存后可读回") {
    try MainActor.assumeIsolated {
        let directory = tmpRoot.appendingPathComponent("roundtrip-stash", isDirectory: true)
        let store = StashStore(directory: directory)
        try expect(!store.addNote(" \n "))
        try expect(store.addNote("  hello island  \n"))
        try expect(store.addTodo("test"))
        store.saveScratchpad("draft")
        let reloaded = StashStore(directory: directory)
        try expectEqual(reloaded.notes.first?.text, "hello island")
        try expectEqual(reloaded.todos.first?.title, "test")
        try expectEqual(reloaded.scratchpad, "draft")
        for name in ["notes.json", "stash.json", "todos.json"] {
            let data = try Data(contentsOf: directory.appendingPathComponent(name))
            _ = try JSONSerialization.jsonObject(with: data)
        }
    }
}

check("损坏 JSON 不崩溃也不覆盖原文件现场") {
    try MainActor.assumeIsolated {
        let directory = tmpRoot.appendingPathComponent("corrupt-stash", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let notesURL = directory.appendingPathComponent("notes.json")
        try Data("{broken".utf8).write(to: notesURL)
        let store = StashStore(directory: directory)
        try expect(store.notes.isEmpty)
        try expectEqual(try Data(contentsOf: notesURL), Data("{broken".utf8))
    }
}

// MARK: - 汇总

try? FileManager.default.removeItem(at: tmpRoot)
print("\n\(passed) 通过 / \(failed) 失败")
if failed > 0 { exit(1) }

func expectNonNil<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else { throw AssertionFailure(description: message) }
    return value
}
