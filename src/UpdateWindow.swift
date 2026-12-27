import SwiftUI
import AppKit
import CryptoKit

// MARK: - 页面状态

@MainActor
final class UpdatePageModel: ObservableObject {
    enum Phase {
        case checking
        case upToDate(UpdateInfo)
        case available(UpdateInfo)
        case downloading(UpdateInfo)
        case done(UpdateInfo, URL)
        case failed(String)
    }

    @Published var phase: Phase = .checking
    @Published var received: Int64 = 0
    @Published var expected: Int64 = 0
    @Published var eta: TimeInterval?
    @Published var requesting = false
    @Published var installing = false
    @Published var autoOn = UserDefaults.standard.object(forKey: "update.auto") as? Bool ?? true
    @Published var includePrerelease = UserDefaults.standard.bool(forKey: "update.prerelease")
    @Published var deferred = false
    /// 现在走的哪条线路、开了几个线程；没下载时是 nil
    @Published var routeText: String?
    /// 实时速度（字节/秒）
    @Published var speed: Double = 0
    @Published var fastOn = UserDefaults.standard.object(forKey: "update.fast") as? Bool ?? true

    private let downloader = ReleaseDownloader()
    private var lastSpeedAt: Date?
    private var lastSpeedBytes: Int64 = 0
    private var preset: UpdateInfo?
    private let demo: Bool

    init(preset: UpdateInfo? = nil, demo: Bool = false) {
        self.preset = preset
        self.demo = demo || ProcessInfo.processInfo.arguments.contains("--demo-update")
    }

    func setAuto(_ on: Bool) {
        autoOn = on
        UserDefaults.standard.set(on, forKey: "update.auto")
    }

    func setFast(_ on: Bool) {
        fastOn = on
        UserDefaults.standard.set(on, forKey: "update.fast")
    }

    func setIncludePrerelease(_ on: Bool) {
        includePrerelease = on
        UserDefaults.standard.set(on, forKey: "update.prerelease")
        switch phase {
        case .downloading, .done:
            break
        default:
            Task { await load() }
        }
    }

    func load() async {
        phase = .checking
        if let preset {
            phase = .available(preset)
            return
        }
        do {
            var info = try await UpdateChecker.latest(includePrerelease: includePrerelease)
            if demo {
                // 演示态：版本号 +0.1，说明仍取仓库真实更新日志
                var bumped = Int(info.version.split(separator: ".").last ?? "4") ?? 4
                bumped += 1
                let parts = info.version.split(separator: ".")
                let head = parts.dropLast().map(String.init).joined(separator: ".")
                info.version = head.isEmpty ? "\(bumped)" : "\(head).\(bumped)"
            }
            if demo || VersionCompare.isNewer(info.version, than: UpdateChecker.currentVersion) {
                phase = .available(info)
            } else {
                phase = .upToDate(info)
            }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func startDownload(_ info: UpdateInfo) {
        guard let dmg = info.dmg else {
            NSWorkspace.shared.open(info.pageURL)
            return
        }
        requesting = true
        received = 0
        expected = dmg.size
        eta = nil
        routeText = nil
        speed = 0
        lastSpeedAt = Date()
        lastSpeedBytes = 0
        phase = .downloading(info)
        downloader.onRoute = { [weak self] route in
            guard let self else { return }
            self.routeText = route
        }
        downloader.onProgress = { [weak self] got, total, eta in
            guard let self else { return }
            self.requesting = false
            self.phase = .downloading(info)
            self.received = got
            if total > 0 { self.expected = total }
            self.eta = eta
            // 速度自己再平滑一遍，界面上的数字别抖
            let now = Date()
            if let last = self.lastSpeedAt {
                let dt = now.timeIntervalSince(last)
                if dt >= 0.5 {
                    let inst = Double(got - self.lastSpeedBytes) / dt
                    self.speed = self.speed == 0 ? inst : self.speed * 0.55 + inst * 0.45
                    self.lastSpeedAt = now
                    self.lastSpeedBytes = got
                }
            }
        }
        downloader.onFinish = { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let url):
                self.eta = nil
                // 下载完先自己验一遍，别把一个坏包推到安装环节
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
                if dmg.size > 0, size != dmg.size {
                    try? FileManager.default.removeItem(at: url)
                    self.phase = .failed(L("安装包长度不对（\(size) / 应为 \(dmg.size)），这次下载已丢弃，重试一次通常就好"))
                    return
                }
                if let digest = dmg.digest, digest.hasPrefix("sha256:") {
                    let expectedHex = String(digest.dropFirst(7)).lowercased()
                    guard let hash = Self.sha256(url), hash == expectedHex else {
                        try? FileManager.default.removeItem(at: url)
                        self.phase = .failed(L("安装包校验没通过，已丢弃这次下载，稍后重试或去发布页手动下"))
                        return
                    }
                }
                guard Self.dmgLooksIntact(url) else {
                    try? FileManager.default.removeItem(at: url)
                    self.phase = .failed(L("安装镜像本身校验不通过，已丢弃，稍后重试或去发布页手动下"))
                    return
                }
                self.phase = .done(info, url)
                // 下载并校验通过就直接装：用户点过一次「现在更新」就够了，
                // 不再让他回来点第二次。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                    guard let self, !self.installing else { return }
                    if case .done(_, let ready) = self.phase {
                        self.installNow(info, dmg: ready)
                    }
                }
            case .failure(let err):
                self.phase = .failed(err.localizedDescription)
            }
        }
        // 拼包前先验内容：不对就让下载器退回单线路重下一遍，而不是把坏包推给安装
        downloader.validator = { url in
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
            guard dmg.size <= 0 || size == dmg.size else { return false }
            if let digest = dmg.digest, digest.hasPrefix("sha256:") {
                return UpdatePageModel.sha256(url) == String(digest.dropFirst(7)).lowercased()
            }
            return true
        }
        downloader.start(dmg)
    }

    /// 真的往这个目录里写一个探针文件，能写才算能就地替换。
    static func canWriteInto(_ dir: URL) -> Bool {
        let probe = dir.appendingPathComponent(".island-writetest-\(getpid())")
        do {
            try Data("ok".utf8).write(to: probe, options: .atomic)
            try? FileManager.default.removeItem(at: probe)
            return true
        } catch {
            try? FileManager.default.removeItem(at: probe)
            return false
        }
    }

    /// 用系统自己的 hdiutil 验一下镜像有没有坏，坏包不往下走
    static func dmgLooksIntact(_ url: URL) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["verify", "-quiet", url.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch {
            return false
        }
    }

    static func sha256(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 点「立即更新」：不再让用户自己去开安装包。
    /// 起一个脱离本进程的安装脚本，等自己被关掉之后再挂 DMG、换掉 .app、去隔离、重新打开。
    /// 本进程直接退出——换掉一个正在运行的 bundle 时，先退再换最稳。
    func installNow(_ info: UpdateInfo, dmg: URL) {
        guard !installing else { return }
        let target = Bundle.main.bundleURL
        let parent = target.deletingLastPathComponent()

        // 装在自己的位置上，得真的能往父目录里写。
        // isWritableFile 对「桌面 / 文稿 / 下载」这类受系统保护的目录会误报可写，
        // 所以这里直接试写一个探针文件——写过才算过。
        guard Self.canWriteInto(parent) else {
            installing = false
            phase = .failed(L("灵动岛现在放在受系统保护的文件夹里（桌面、文稿、下载这类），系统不允许我直接替换它。把它拖到「应用程序」文件夹再点更新，就能全自动装好。"))
            NSWorkspace.shared.open(dmg)
            return
        }
        installing = true

        let scriptURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("island-installer-\(getpid()).sh")
        let script = """
        #!/bin/bash
        # 由灵动岛自己写下并执行：等旧进程退出 → 挂载 DMG → 替换 .app → 去隔离 → 重新打开
        PID="$1"; DMG="$2"; TARGET="$3"
        LOG=/tmp/island-update.log
        exec >>"$LOG" 2>&1
        echo "=== $(date) 开始安装 $TARGET ==="
        for _ in $(seq 1 150); do
          kill -0 "$PID" 2>/dev/null || break
          sleep 0.2
        done
        sleep 0.5
        MNT="$(mktemp -d /tmp/island-upd.XXXXXX)" || { echo "mktemp 失败"; exit 2; }
        if ! hdiutil attach "$DMG" -nobrowse -noverify -readonly -mountpoint "$MNT" >/dev/null 2>&1; then
          echo "挂载失败 $DMG"
          rmdir "$MNT" 2>/dev/null
          [ -d "$TARGET" ] && open "$TARGET"
          open "$DMG"; exit 3
        fi
        echo "已挂载到 $MNT"
        SRC="$MNT/灵动岛.app"
        if [ ! -x "$SRC/Contents/MacOS/DynamicIsland" ]; then
          echo "安装包里没有可执行文件：$SRC"
          hdiutil detach "$MNT" -quiet >/dev/null 2>&1; rmdir "$MNT" 2>/dev/null
          [ -d "$TARGET" ] && open "$TARGET"
          open "$DMG"; exit 4
        fi
        OLD="$(dirname "$TARGET")/.island-old-$$.app"
        rm -rf "$OLD"
        [ -d "$TARGET" ] && mv "$TARGET" "$OLD"
        OK=0
        if ditto "$SRC" "$TARGET"; then
          xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null
          rm -rf "$OLD"
          OK=1
          echo "替换完成"
        else
          echo "ditto 失败，回滚"
          rm -rf "$TARGET"
          [ -d "$OLD" ] && mv "$OLD" "$TARGET"
        fi
        hdiutil detach "$MNT" -quiet >/dev/null 2>&1
        rmdir "$MNT" 2>/dev/null
        if [ "$OK" = "1" ]; then
          open "$TARGET"
        else
          echo "替换失败，已回滚"
          [ -d "$TARGET" ] && open "$TARGET"
          open "$DMG"
        fi
        rm -f "$0"
        """

        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = [scriptURL.path, String(getpid()), dmg.path, target.path]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
        } catch {
            installing = false
            phase = .failed(L("更新脚本没跑起来，试试手动打开安装包"))
            NSWorkspace.shared.open(dmg)
            return
        }

        // 让安装脚本先离开本进程，再关掉自己
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            NSApplication.shared.terminate(nil)
        }
    }

    var progressFraction: Double {
        guard expected > 0 else { return 0 }
        return min(1, max(0, Double(received) / Double(expected)))
    }

    var speedText: String? {
        guard speed > 2048 else { return nil }
        if speed >= 1024 * 1024 { return String(format: "%.1f MB/s", speed / (1024 * 1024)) }
        return String(format: "%.0f KB/s", speed / 1024)
    }

    var etaText: String? {
        guard let eta else { return nil }
        if eta < 5 { return L("马上就好") }
        let secs = Int(eta.rounded())
        if secs < 60 { return L("约剩 ") + "\(secs) " + L("秒") }
        let m = secs / 60, s = secs % 60
        if m < 60 { return L("约剩 ") + "\(m) " + L("分 ") + "\(s) " + L("秒") }
        return L("约剩 ") + "\(m / 60) " + L("小时 ")
    }
}

// MARK: - 界面

struct SoftwareUpdateView: View {
    @StateObject private var model: UpdatePageModel

    init() {
        _model = StateObject(wrappedValue: UpdatePageModel())
    }

    private let green = Color(red: 0.2, green: 0.78, blue: 0.45)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text(L("软件更新"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white.opacity(0.9))
                Spacer()
                Text("v" + UpdateChecker.currentVersion)
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.3))
            }

            VStack(alignment: .leading, spacing: 10) {
                settingsCard
                content
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }

            Text(L("更新即表示你同意 MIT 许可与第三方组件说明。"))
                .font(.system(size: 10))
                .foregroundColor(.white.opacity(0.35))
                .padding(.top, 2)
        }
        .task { await model.load() }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 左列：两个开关行

    private var settingsCard: some View {
        VStack(spacing: 0) {
            Button {
                model.setAuto(!model.autoOn)
            } label: {
                rowLabel(L("自动更新"), value: model.autoOn ? L("打开") : L("关闭"))
            }
            .buttonStyle(.plain)
            Divider().overlay(Color.white.opacity(0.07)).padding(.leading, 12)
            Button {
                model.setFast(!model.fastOn)
            } label: {
                rowLabel(L("加速下载"), value: model.fastOn ? L("多线程") : L("关闭"))
            }
            .buttonStyle(.plain)
            Divider().overlay(Color.white.opacity(0.07)).padding(.leading, 12)
            HStack(spacing: 8) {
                Text(L("测试版更新"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.85))
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(
                    get: { model.includePrerelease },
                    set: { model.setIncludePrerelease($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(.white.opacity(0.72))

                Button {
                    NSWorkspace.shared.open(UpdateChecker.releasesPage)
                } label: {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.white.opacity(0.42))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("在 GitHub 查看全部版本"))
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Tokens.R.card, style: .continuous)
                .fill(Tokens.S.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.R.card, style: .continuous)
                .strokeBorder(Tokens.S.stroke, lineWidth: 0.7)
        )
    }

    private func rowLabel(_ title: String, value: String) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white.opacity(0.85))
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 10.5))
                .foregroundColor(.white.opacity(0.45))
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(.white.opacity(0.3))
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .contentShape(Rectangle())
    }

    // MARK: 右列

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .checking:
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(L("正在检查更新…"))
                    .font(.system(size: 11.5))
                    .foregroundColor(.white.opacity(0.5))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 110)

        case .available(let info):
            updateCard(info, state: .available)
        case .upToDate(let info):
            updateCard(info, state: .upToDate)
        case .downloading(let info):
            updateCard(info, state: .downloading)
        case .done(let info, let url):
            updateCard(info, state: .done(url))
        case .failed(let reason):
            VStack(spacing: 8) {
                Text(L("检查更新失败"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
                Text(reason)
                    .font(.system(size: 10.5))
                    .foregroundColor(.white.opacity(0.45))
                    .multilineTextAlignment(.center)
                Button(L("重试")) { Task { await model.load() } }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.white.opacity(Tokens.A.secondary))
                    .buttonStyle(IslandPressStyle(scale: 0.97))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 90)
        }
    }

    private enum CardState { case available, upToDate, downloading, done(URL) }

    private func isDevelopmentAhead(_ info: UpdateInfo, state: CardState) -> Bool {
        guard case .upToDate = state else { return false }
        return VersionCompare.isNewer(UpdateChecker.currentVersion, than: info.version)
    }

    private func remoteChannelName(_ info: UpdateInfo) -> String {
        info.isPrerelease ? L("最新测试版") : L("最新正式版")
    }

    private func aheadDescription(_ info: UpdateInfo) -> String {
        info.isPrerelease
            ? L("你正在使用比 GitHub 最新测试版更新的开发版；这里不会提示降级安装，等后续版本发布后再检查更新。")
            : L("你正在使用比 GitHub 最新正式版更新的开发版；这里不会提示降级安装，等后续正式版发布后再检查更新。")
    }

    private func updateCard(_ info: UpdateInfo, state: CardState) -> some View {
        let ahead = isDevelopmentAhead(info, state: state)
        let cardVersion = ahead ? UpdateChecker.currentVersion : info.version

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                appIcon
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("灵动岛 ") + cardVersion)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                    subtitle(info, state: state, ahead: ahead)
                }
                if info.isPrerelease {
                    Text(L("测试版"))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.white.opacity(0.72))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.white.opacity(0.12))
                        )
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)

            notesArea(info, state: state)

            Divider().overlay(Color.white.opacity(0.07))
                .padding(.top, 12)

            switch state {
            case .available:
                VStack(spacing: 0) {
                    Button {
                        model.startDownload(info)
                    } label: {
                        Text(L("现在更新"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Tokens.Control.onAccent)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(RoundedRectangle(cornerRadius: Tokens.R.field, style: .continuous)
                                .fill(Color.white))
                    }
                    .buttonStyle(IslandPressStyle(scale: 0.98))

                    if model.deferred {
                        Text(L("已安排在今晚 23:00"))
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.45))
                            .frame(maxWidth: .infinity)
                            .padding(.top, 9)
                            .padding(.bottom, 8)
                    } else {
                        Button {
                            let tonight = Calendar.current.date(bySettingHour: 23, minute: 0, second: 0, of: Date()) ?? Date()
                            UserDefaults.standard.set(tonight, forKey: "update.deferUntil")
                            self.model.deferred = true
                        } label: {
                            Text(L("今晚更新"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(.white.opacity(Tokens.A.secondary))
                                .frame(maxWidth: .infinity)
                                .padding(.top, 9)
                                .padding(.bottom, 8)
                        }
                        .buttonStyle(IslandPressStyle(scale: 0.98))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 6)

            case .downloading:
                progressBlock
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .padding(.bottom, 16)

            case .done(let url):
                VStack(spacing: 0) {
                    Text(model.installing
                         ? L("正在替换旧版本，几秒后自动重开…")
                         : L("已下载并校验通过，马上自动替换当前版本并重开…"))
                        .font(.system(size: 10.5))
                        .foregroundColor(.white.opacity(0.45))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 9)
                    HStack(spacing: 7) {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.65)
                            .frame(width: 12, height: 12)
                        Text(model.installing ? L("正在更新…") : L("正在安装…"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white.opacity(0.9))
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)

                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } label: {
                        Text(L("在访达中看一下安装包"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.white.opacity(Tokens.A.secondary))
                            .frame(maxWidth: .infinity)
                            .padding(.top, 9)
                            .padding(.bottom, 4)
                    }
                    .buttonStyle(IslandPressStyle(scale: 0.98))
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 8)

            case .upToDate:
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(green)
                    Text(ahead ? L("当前开发版比 GitHub 正式版更新") : L("已是最新版本"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.7))
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Tokens.R.card, style: .continuous)
                .fill(Tokens.S.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.R.card, style: .continuous)
                .strokeBorder(Tokens.S.stroke, lineWidth: 0.7)
        )
    }

    @ViewBuilder
    private func notesArea(_ info: UpdateInfo, state: CardState) -> some View {
        let ahead = isDevelopmentAhead(info, state: state)
        switch state {
        case .available, .downloading:
            if info.notes.isEmpty {
                EmptyView()
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    Text(verbatim: UpdatePageModel.prettyNotes(info.notes))
                        .font(.system(size: 11.5))
                        .foregroundColor(.white.opacity(0.75))
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 238)
                .mask(
                    LinearGradient(stops: [
                        .init(color: .black, location: 0.92),
                        .init(color: .black.opacity(0), location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                )
                .padding(.horizontal, 14)
                .padding(.top, 10)
            }
        case .upToDate:
            Text(ahead
                 ? aheadDescription(info)
                 : L("当前已经是最新版本，等新版本发布时再来这里。"))
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.45))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.top, 8)
        case .done:
            EmptyView()
        }
    }

    @ViewBuilder
    private func subtitle(_ info: UpdateInfo, state: CardState, ahead: Bool) -> some View {
        let sizeText = info.dmg.map { ByteSize.human($0.size) } ?? ""
        switch state {
        case .available:
            Text(sizeText)
                .font(.system(size: 10.5))
                .foregroundColor(.white.opacity(0.45))
        case .downloading:
            Text(sizeText)
                .font(.system(size: 10.5))
                .foregroundColor(.white.opacity(0.45))
        case .upToDate:
            Text(ahead
                 ? L("当前开发版") + " · GitHub " + remoteChannelName(info) + " \(info.version)"
                 : L("当前版本"))
                .font(.system(size: 10.5))
                .foregroundColor(.white.opacity(0.45))
                .lineLimit(2)
        case .done:
            Text(L("已下载到「下载」文件夹"))
                .font(.system(size: 10.5))
                .foregroundColor(.white.opacity(0.45))
        }
    }

    private var progressBlock: some View {
        VStack(alignment: .leading, spacing: 7) {
            if model.requesting {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.mini)
                    Text(L("正在请求更新…"))
                        .font(.system(size: 10.5))
                        .foregroundColor(.white.opacity(0.5))
                    Spacer()
                }
                .frame(height: 12)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule()
                        .fill(LinearGradient(colors: [Color.white.opacity(0.72), Color.white],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(5, geo.size.width * CGFloat(model.progressFraction)))
                        .animation(.easeOut(duration: 0.25), value: model.progressFraction)
                }
            }
            .frame(height: 5)
            .opacity(model.requesting ? 0 : 1)

            HStack(spacing: 6) {
                Text(model.requesting ? L("正在请求更新…") : L("正在下载…"))
                    .font(.system(size: 10.5))
                    .foregroundColor(.white.opacity(0.5))
                if !model.requesting, let route = model.routeText {
                    Text(route)
                        .font(.system(size: 10.5))
                        .foregroundColor(.white.opacity(0.32))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 6)
                if !model.requesting, let speed = model.speedText {
                    Text(speed)
                        .font(.system(size: 10.5))
                        .foregroundColor(.white.opacity(0.5))
                        .monospacedDigit()
                }
                if let eta = model.etaText, !model.requesting {
                    Text(eta)
                        .font(.system(size: 10.5))
                        .foregroundColor(.white.opacity(0.5))
                        .monospacedDigit()
                }
            }
        }
    }

    private var appIcon: some View {
        Group {
            if let icon = SoftwareUpdateView.appIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color(white: 0.2))
            }
        }
        .frame(width: 40, height: 40)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(white: 0.19))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private static let appIconImage: NSImage? = {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        return NSApp.applicationIconImage
    }()
}

extension UpdatePageModel {
    /// 把 GitHub 的 Markdown 弄成能直接读的段落：去标题井号、加粗星号、折叠空行
    static func prettyNotes(_ raw: String) -> String {
        var lines: [String] = []
        for var line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                line = String(trimmed.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                line = "·  " + trimmed.dropFirst(2)
            }
            line = line.replacingOccurrences(of: "**", with: "")
            line = line.replacingOccurrences(of: "`", with: "")
            lines.append(line)
        }
        var result = lines.joined(separator: "\n")
        while result.contains("\n\n\n") {
            result = result.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
