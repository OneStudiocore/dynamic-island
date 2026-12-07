import AppKit
import Foundation

/// 一行歌词（LRC 解析后的结果；没有时间轴的行 time = -1）
struct LyricLine: Identifiable, Equatable {
    let id = UUID()
    var time: Double
    var text: String

    static func == (lhs: LyricLine, rhs: LyricLine) -> Bool {
        lhs.time == rhs.time && lhs.text == rhs.text
    }
}

/// 歌词来源：Apple Music 走本地脚本，其它平台按「歌名 + 歌手」去网易云找。
///
/// 拿不到就返回空数组——界面上显示「这首没有歌词」，绝不编词。
final class LyricsService {
    static let shared = LyricsService()

    private var cache: [String: [LyricLine]] = [:]

    func fetch(title: String, artist: String, platform: String,
               completion: @escaping ([LyricLine]) -> Void) {
        let key = "\(title)|\(artist)|\(platform)"
        if let hit = cache[key] {
            completion(hit)
            return
        }
        // Apple Music 曲库里有内嵌歌词，直接问脚本，最准
        if platform.contains("Apple Music") {
            if let text = Self.musicAppLyrics(), !text.isEmpty {
                let lines = Self.parsePlain(text)
                cache[key] = lines
                completion(lines)
                return
            }
        }
        // 其它平台（QQ 音乐 / 汽水音乐 / Spotify…）按元数据去网易云查
        searchNetease(title: title, artist: artist) { [weak self] lines in
            guard let self else { return }
            self.cache[key] = lines
            completion(lines)
        }
    }

    // MARK: Apple Music

    private static func musicAppLyrics() -> String? {
        let src = """
        tell application "System Events"
            if not (exists process "Music") then return ""
        end tell
        tell application "Music"
            if player state is playing or player state is paused then
                try
                    return lyrics of current track
                on error
                    return ""
                end try
            end if
        end tell
        return ""
        """
        guard let script = NSAppleScript(source: src) else { return nil }
        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        guard errorInfo == nil else { return nil }
        let text = result.stringValue ?? ""
        return text.isEmpty ? nil : text
    }

    private static func parsePlain(_ text: String) -> [LyricLine] {
        text.split(separator: "\n", omittingEmptySubsequences: true)
            .map { LyricLine(time: -1, text: $0.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.text.isEmpty }
    }

    // MARK: 网易云

    private struct SearchResp: Decodable {
        struct Result: Decodable { let songs: [Song]? }
        struct Song: Decodable { let id: Int; let name: String; let artists: [Artist]? }
        struct Artist: Decodable { let name: String }
        let result: Result?
    }

    private struct LyricResp: Decodable {
        struct L: Decodable { let lyric: String? }
        let lrc: L?
    }

    private func searchNetease(title: String, artist: String, retryOnMiss: Bool = true,
                               completion: @escaping ([LyricLine]) -> Void) {
        let q = artist.isEmpty ? title : "\(title) \(artist)"
        guard let escaped = q.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let url = URL(string: "https://music.163.com/api/search/get/web?type=1&s=\(escaped)&limit=5") else {
            completion([]); return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self else { return }
            guard let data,
                  let resp = try? JSONDecoder().decode(SearchResp.self, from: data),
                  let songs = resp.result?.songs, !songs.isEmpty else {
                if retryOnMiss, !artist.isEmpty {
                    // 带上歌手反而搜不到时，退回只按歌名再搜一次
                    self.searchNetease(title: title, artist: "", retryOnMiss: false, completion: completion)
                } else {
                    DispatchQueue.main.async { completion([]) }
                }
                return
            }

            // 同一首歌在网易云可能有翻唱/翻录，挑最像的那条，别把别人的歌词滚到这首歌上
            let norm: (String) -> String = { $0.lowercased().replacingOccurrences(of: " ", with: "") }
            let wantTitle = norm(title)
            let wantArtist = norm(artist)
            func score(_ song: SearchResp.Song) -> Int {
                var value = 0
                let name = norm(song.name)
                if name == wantTitle { value += 100 }
                else if name.contains(wantTitle) || wantTitle.contains(name) { value += 45 }
                let names = (song.artists ?? []).map { norm($0.name) }.joined(separator: ",")
                if !wantArtist.isEmpty, names.contains(wantArtist) { value += 70 }
                return value
            }

            let best = songs.max { score($0) < score($1) } ?? songs[0]
            if score(best) < 45, retryOnMiss, !artist.isEmpty {
                self.searchNetease(title: title, artist: "", retryOnMiss: false, completion: completion)
                return
            }
            self.fetchLyric(id: best.id, completion: completion)
        }.resume()
    }

    private func fetchLyric(id: Int, completion: @escaping ([LyricLine]) -> Void) {
        guard let url = URL(string: "https://music.163.com/api/song/lyric?id=\(id)&lv=1&kv=1&tv=-1") else {
            completion([]); return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { data, _, _ in
            guard let data,
                  let resp = try? JSONDecoder().decode(LyricResp.self, from: data),
                  let lrc = resp.lrc?.lyric else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            let lines = Self.parseLRC(lrc)
            DispatchQueue.main.async { completion(lines) }
        }.resume()
    }

    /// 把 `[00:12.34]这句` 解析成带时间轴的行
    static func parseLRC(_ raw: String) -> [LyricLine] {
        var out: [LyricLine] = []
        let pattern = try? NSRegularExpression(pattern: "\\[(\\d+):(\\d+)(?:[.:](\\d+))?\\]")
        for line in raw.split(separator: "\n") {
            let s = String(line)
            guard let re = pattern else { continue }
            let ns = s as NSString
            let matches = re.matches(in: s, range: NSRange(location: 0, length: ns.length))
            guard let last = matches.last else { continue }
            let text = ns.substring(from: last.range.location + last.range.length)
                .trimmingCharacters(in: .whitespaces)
            if text.isEmpty { continue }
            let m = Int(ns.substring(with: last.range(at: 1))).map(Double.init) ?? 0
            let sec = Double(ns.substring(with: last.range(at: 2))) ?? 0
            var frac = 0.0
            if last.range(at: 3).location != NSNotFound,
               let f = Double(ns.substring(with: last.range(at: 3))) {
                frac = f / pow(10, Double(ns.substring(with: last.range(at: 3)).count))
            }
            out.append(LyricLine(time: m * 60 + sec + frac, text: text))
        }
        return out.sorted { $0.time < $1.time }
    }
}
