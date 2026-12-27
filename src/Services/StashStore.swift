import Foundation

// MARK: - 本地存储：快速笔记 + 文件暂存

struct QuickNote: Identifiable, Equatable, Codable {
    var id = UUID()
    var text: String
    var date: Date
}

struct StashedFile: Identifiable, Equatable, Codable {
    var id = UUID()
    var path: String
    var addedAt: Date

    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.lastPathComponent }
    var exists: Bool { FileManager.default.fileExists(atPath: path) }
}

// MARK: - 待办事项

struct TodoItem: Identifiable, Equatable, Codable {
    var id = UUID()
    var title: String
    var done: Bool = false
    var createdAt: Date
}

@MainActor
final class StashStore {
    static let shared = StashStore()

    private(set) var notes: [QuickNote] = []
    private(set) var files: [StashedFile] = []
    private(set) var todos: [TodoItem] = []
    /// 速记草稿（单段常驻文本，自动保存）
    private(set) var scratchpad: String = ""

    private let dir: URL

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private var notesURL: URL { dir.appendingPathComponent("notes.json") }
    private var filesURL: URL { dir.appendingPathComponent("stash.json") }
    private var todosURL: URL { dir.appendingPathComponent("todos.json") }
    private var scratchpadURL: URL { dir.appendingPathComponent("scratchpad.txt") }

    /// 测试可注入独立目录；正式使用仍落在当前用户的 Application Support。
    init(directory: URL? = nil) {
        if let directory {
            dir = directory
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            dir = base.appendingPathComponent("DynamicIsland", isDirectory: true)
        }
        load()
    }

    private func ensureDir() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func decode<Value: Decodable>(_ type: Value.Type, from url: URL) -> Value? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            return try decoder.decode(type, from: data)
        } catch {
            // 【自研优化】损坏/权限问题不再静默变成空数据；保留现场并给出可诊断日志。
            NSLog("[DynamicIsland][Stash] 读取 %@ 失败：%@", url.lastPathComponent, error.localizedDescription)
            return nil
        }
    }

    private func encode<Value: Encodable>(_ value: Value, to url: URL) {
        do {
            try ensureDir()
            let data = try encoder.encode(value)
            try data.write(to: url, options: .atomic)
        } catch {
            NSLog("[DynamicIsland][Stash] 写入 %@ 失败：%@", url.lastPathComponent, error.localizedDescription)
        }
    }

    private func load() {
        do { try ensureDir() }
        catch { NSLog("[DynamicIsland][Stash] 创建目录失败：%@", error.localizedDescription) }
        if let list = decode([QuickNote].self, from: notesURL) {
            notes = list
        }
        if let list = decode([StashedFile].self, from: filesURL) {
            // 【自研优化】外置盘暂时拔掉 ≠ 用户要删除记录；只丢弃无路径的坏项。
            // 是否在线由 StashedFile.exists 在展示/操作时判断，不在加载时永久抹掉。
            files = list.filter { !$0.path.isEmpty }
        }
        if let list = decode([TodoItem].self, from: todosURL) {
            todos = list
        }
        do {
            scratchpad = try String(contentsOf: scratchpadURL, encoding: .utf8)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            scratchpad = ""
        } catch {
            NSLog("[DynamicIsland][Stash] 读取 scratchpad.txt 失败：%@", error.localizedDescription)
        }
    }

    private func persist() {
        encode(notes, to: notesURL)
        encode(files, to: filesURL)
        encode(todos, to: todosURL)
    }

    // MARK: 笔记

    @discardableResult
    func addNote(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        notes.insert(QuickNote(text: trimmed, date: Date()), at: 0)
        if notes.count > 300 { notes.removeLast(notes.count - 300) }
        persist()
        return true
    }

    func clearNotes() {
        notes.removeAll()
        persist()
    }

    // MARK: 文件暂存

    @discardableResult
    func stash(_ urls: [URL]) -> Int {
        var added = 0
        for url in urls where url.isFileURL {
            let normalized = url.standardizedFileURL
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: normalized.path, isDirectory: &isDir) else { continue }
            guard !files.contains(where: { $0.path == normalized.path }) else { continue }
            files.insert(StashedFile(path: normalized.path, addedAt: Date()), at: 0)
            added += 1
        }
        if !files.isEmpty { persist() }
        return added
    }

    func removeFile(_ file: StashedFile) {
        files.removeAll { $0.id == file.id }
        persist()
    }

    func clearFiles() {
        files.removeAll()
        persist()
    }

    var directory: URL { dir }

    // MARK: 待办事项

    @discardableResult
    func addTodo(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        todos.insert(TodoItem(title: trimmed, createdAt: Date()), at: 0)
        persist()
        return true
    }

    func toggleTodo(_ item: TodoItem) {
        guard let i = todos.firstIndex(where: { $0.id == item.id }) else { return }
        todos[i].done.toggle()
        persist()
    }

    func removeTodo(_ item: TodoItem) {
        todos.removeAll { $0.id == item.id }
        persist()
    }

    func clearDoneTodos() {
        todos.removeAll { $0.done }
        persist()
    }

    // MARK: 速记草稿

    func saveScratchpad(_ text: String) {
        scratchpad = text
        do {
            try ensureDir()
            try text.data(using: .utf8)?.write(to: scratchpadURL, options: .atomic)
        } catch {
            NSLog("[DynamicIsland][Stash] 写入 scratchpad.txt 失败：%@", error.localizedDescription)
        }
    }
}
