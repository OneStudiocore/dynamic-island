import Foundation
import AppKit
import JavaScriptCore

// MARK: - 一个装了扩展的文件夹

struct IslandExtension: Identifiable, Equatable {
    var id: String
    var name: String
    var summary: String
    var version: String
    /// 秒；小于 5 会被夹到 5，避免有人写成 0.1 把风扇拉满
    var interval: Double
    var folder: URL
    var entry: URL
    var problem: String?
}

// MARK: - 扩展运行时

/// 本地 JS 扩展：一个文件夹一个 manifest.json + 一个 .js。
/// 宿主每 interval 秒调一次全局 onTick()，脚本只能通过 island.* 跟岛说话。
final class ExtensionCenter {
    static let shared = ExtensionCenter()

    /// 脚本要弹气泡（标题、说明、图标、秒数）
    var onNotify: ((String, String, String, Double) -> Void)?
    /// 给脚本读的系统状态（JSON 字符串），由 IslandModel 在主线程组装
    var stateJSON: (() -> String)?

    private let queue = DispatchQueue(label: "local.niuniu.dynamicisland.extensions", qos: .utility)
    private var runtimes: [String: Runtime] = [:]
    private var started = false

    static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("灵动岛/extensions", isDirectory: true)
    }

    // MARK: 扫描

    func scan() -> [IslandExtension] {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.root, withIntermediateDirectories: true)
        let dirs = (try? fm.contentsOfDirectory(at: Self.root,
                                               includingPropertiesForKeys: [.isDirectoryKey],
                                               options: [.skipsHiddenFiles])) ?? []

        var list: [IslandExtension] = []
        for dir in dirs {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let id = dir.lastPathComponent
            if id.hasPrefix(".") || id.hasPrefix("_") { continue }

            let manifestURL = dir.appendingPathComponent("manifest.json")
            guard let data = try? Data(contentsOf: manifestURL),
                  let raw = try? JSONSerialization.jsonObject(with: data),
                  let obj = raw as? [String: Any] else {
                list.append(IslandExtension(id: id, name: id, summary: "", version: "",
                                            interval: 60, folder: dir,
                                            entry: dir.appendingPathComponent("main.js"),
                                            problem: L("缺少或读不懂 manifest.json")))
                continue
            }

            let entryName = (obj["entry"] as? String)?.trimmingCharacters(in: .whitespaces) ?? "main.js"
            let entry = dir.appendingPathComponent(entryName.isEmpty ? "main.js" : entryName)
            let interval = min(86_400, max(5, (obj["interval"] as? Double) ?? Double(obj["interval"] as? Int ?? 60)))
            var problem: String?
            if !fm.fileExists(atPath: entry.path) { problem = L("找不到脚本文件") }

            list.append(IslandExtension(
                id: id,
                name: (obj["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id,
                summary: (obj["description"] as? String) ?? "",
                version: (obj["version"] as? String) ?? "",
                interval: interval,
                folder: dir,
                entry: entry,
                problem: problem
            ))
        }
        return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: 启动 / 停止

    /// enabled 里是要跑的 id；不在里面的一律停掉
    func reload(_ extensions: [IslandExtension], enabled: Set<String>) {
        queue.async { [weak self] in
            guard let self else { return }
            let wanted = extensions.filter { enabled.contains($0.id) && $0.problem == nil }
            let wantedIDs = Set(wanted.map(\.id))

            for (id, rt) in self.runtimes where !wantedIDs.contains(id) {
                rt.stop()
                self.runtimes[id] = nil
            }
            for ext in wanted where self.runtimes[ext.id] == nil {
                if let rt = Runtime(ext: ext, center: self) {
                    self.runtimes[ext.id] = rt
                    rt.start()
                }
            }
        }
        started = true
    }

    func stopAll() {
        queue.async { [weak self] in
            guard let self else { return }
            self.runtimes.values.forEach { $0.stop() }
            self.runtimes.removeAll()
            self.started = false
        }
    }

    func openFolder() {
        let url = Self.root
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    /// 首次启动放一个整点报时的例子，用户能照着改
    func seedExampleIfNeeded() {
        let key = "extensions.seeded"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)

        let fm = FileManager.default
        let dir = Self.root.appendingPathComponent("clock-chime", isDirectory: true)
        guard !fm.fileExists(atPath: dir.path) else { return }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let manifest = """
        {
          "name": "整点报时",
          "version": "1.0",
          "description": "每到整点，在岛上敲一声",
          "interval": 30,
          "entry": "main.js"
        }
        """
        let js = """
        // 整点报时 · 示例扩展
        // 每 30 秒被调用一次；到整点就弹一下，别的分钟什么都不做。
        function onTick() {
          var now = new Date();
          if (now.getMinutes() !== 0) return;
          island.notify("整点报时", now.getHours() + " 点整", "clock.fill", 5);
        }
        """
        try? manifest.data(using: .utf8)?.write(to: dir.appendingPathComponent("manifest.json"))
        try? js.data(using: .utf8)?.write(to: dir.appendingPathComponent("main.js"))
    }

    // MARK: 运行时

    fileprivate final class Runtime {
        let ext: IslandExtension
        let context: JSContext
        private var timer: DispatchSourceTimer?

        init?(ext: IslandExtension, center: ExtensionCenter) {
            guard let ctx = JSContext() else { return nil }
            self.ext = ext
            self.context = ctx

            ctx.exceptionHandler = { _, exc in
                let msg = exc?.toString() ?? "unknown"
                NSLog("[extension:\(ext.id)] \(msg)")
            }

            let bridge = ExtensionBridge(center: center, name: ext.id)
            ctx.setObject(bridge, forKeyedSubscript: "islandNative" as NSString)

            // 给脚本一层薄包装：参数都做兜底，避免 undefined 直接撞桥
            let prelude = """
            var island = {
              notify: function (title, detail, symbol, seconds) {
                islandNative.notify(
                  title == null ? "" : String(title),
                  detail == null ? "" : String(detail),
                  symbol == null ? "sparkles" : String(symbol),
                  seconds == null ? 4 : Number(seconds)
                );
              },
              log: function (message) { islandNative.log(String(message == null ? "" : message)); },
              state: function () {
                try { return JSON.parse(islandNative.stateJSON()); } catch (e) { return {}; }
              }
            };
            """
            ctx.evaluateScript(prelude)

            guard let source = try? String(contentsOf: ext.entry, encoding: .utf8) else { return nil }
            ctx.evaluateScript(source, withSourceURL: ext.entry)

            // onLoad 失败不影响后面按秒跑
            ctx.evaluateScript("typeof onLoad === 'function' && onLoad();")
        }

        func start() {
            let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "extension.\(ext.id)"))
            t.schedule(deadline: .now() + ext.interval, repeating: ext.interval, leeway: .milliseconds(500))
            t.setEventHandler { [weak self] in
                self?.context.evaluateScript("typeof onTick === 'function' && onTick();")
            }
            t.resume()
            timer = t
        }

        func stop() {
            timer?.cancel()
            timer = nil
        }
    }
}

// MARK: - 脚本能看到的原生对象

@objc protocol ExtensionBridgeExports: JSExport {
    func notify(_ title: String, _ detail: String, _ symbol: String, _ seconds: Double)
    func log(_ message: String)
    func stateJSON() -> String
}

final class ExtensionBridge: NSObject, ExtensionBridgeExports {
    private weak var center: ExtensionCenter?
    private let name: String

    init(center: ExtensionCenter, name: String) {
        self.center = center
        self.name = name
    }

    func notify(_ title: String, _ detail: String, _ symbol: String, _ seconds: Double) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty || !detail.isEmpty else { return }
        let d = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let sym = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        let stay = min(12, max(2, seconds))
        DispatchQueue.main.async { [weak self] in
            self?.center?.onNotify?(t, d, sym.isEmpty ? "sparkles" : sym, stay)
        }
    }

    func log(_ message: String) {
        NSLog("[extension:\(name)] \(message)")
    }

    func stateJSON() -> String {
        center?.stateJSON?() ?? "{}"
    }
}
