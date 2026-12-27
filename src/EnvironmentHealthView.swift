import SwiftUI
import AppKit
import AVFoundation
import ApplicationServices
import CoreGraphics
import UserNotifications

// MARK: - 状态

enum HealthLevel {
    case ok
    case needAction
    case manual
    case checking

    var color: Color {
        switch self {
        case .ok: return Color(red: 0.42, green: 0.84, blue: 0.58)
        case .needAction: return Color(red: 1.0, green: 0.66, blue: 0.30)
        case .manual: return Color(red: 0.55, green: 0.72, blue: 1.0)
        case .checking: return Color.white.opacity(0.38)
        }
    }

    var label: String {
        switch self {
        case .ok: return "正常"
        case .needAction: return "待处理"
        case .manual: return "需确认"
        case .checking: return "检测中"
        }
    }
}

enum HealthActionKind {
    case askAccessibility
    case askScreenCapture
    case askMicrophone
    case askCamera
    case askNotifications
    case privacy(String)
    case openNotifications
    case retry
    case openModelSettings
    case copyOllamaCommand
    case openOllama
}

struct HealthRow: Identifiable {
    let id: String
    let title: String
    let detail: String
    let level: HealthLevel
    let actionTitle: String?
    let action: HealthActionKind?
}

// MARK: - Store

@MainActor
final class EnvironmentHealthStore: ObservableObject {
    static let shared = EnvironmentHealthStore()

    @Published private(set) var accessibility = false
    @Published private(set) var screenCapture = false
    @Published private(set) var microphone: AVAuthorizationStatus = .notDetermined
    @Published private(set) var camera: AVAuthorizationStatus = .notDetermined
    @Published private(set) var notifications: UNAuthorizationStatus = .notDetermined
    @Published private(set) var ollamaOK: Bool?
    @Published private(set) var ollamaDetail = "尚未检测"
    @Published private(set) var comfyOK: Bool?
    @Published private(set) var comfyDetail = "尚未检测"
    @Published private(set) var diskFreeGB: Double?
    @Published private(set) var isRefreshing = false
    @Published var notice: String?

    private init() {}

    func refresh() {
        accessibility = AXIsProcessTrusted()
        screenCapture = CGPreflightScreenCaptureAccess()
        microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        camera = AVCaptureDevice.authorizationStatus(for: .video)
        diskFreeGB = Self.freeDiskGB()
        isRefreshing = true

        Task {
            let status = await Self.notificationSettings()
            self.notifications = status
        }

        Task {
            let endpoint = UserDefaults.standard.string(forKey: "llamaEndpoint")
                ?? AppEndpoints.ollamaDefault
            let result = await Self.ping(base: endpoint, path: "/api/tags", service: "Ollama")
            ollamaOK = result.ok
            ollamaDetail = result.detail
        }

        Task {
            let endpoint = UserDefaults.standard.string(forKey: "imggen.endpoint")
                ?? AppEndpoints.comfyUIDefault
            let result = await Self.ping(base: endpoint, path: "/system_stats", service: "ComfyUI")
            comfyOK = result.ok
            comfyDetail = result.detail
            isRefreshing = false
        }
    }

    func request(_ action: HealthActionKind, openSettings: @escaping () -> Void) {
        notice = nil
        switch action {
        case .askAccessibility:
            ScreenContext.ensureAccessibility(prompt: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.refresh()
            }
        case .askScreenCapture:
            ScreenContext.ensureScreenCapture(prompt: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.refresh()
            }
        case .askMicrophone:
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                Task { @MainActor in self.refresh() }
            }
        case .askCamera:
            AVCaptureDevice.requestAccess(for: .video) { _ in
                Task { @MainActor in self.refresh() }
            }
        case .askNotifications:
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
                Task { @MainActor in self.refresh() }
            }
        case .privacy(let anchor):
            let urlString = anchor.isEmpty
                ? "x-apple.systempreferences:com.apple.preference.security"
                : "x-apple.systempreferences:com.apple.preference.security?\(anchor)"
            if let url = URL(string: urlString) {
                NSWorkspace.shared.open(url)
            }
        case .openNotifications:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") {
                NSWorkspace.shared.open(url)
            }
        case .retry:
            refresh()
        case .openModelSettings:
            openSettings()
        case .copyOllamaCommand:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("ollama serve", forType: .string)
            notice = "已复制 `ollama serve`；如果已安装 Ollama，也可以直接打开 Ollama App。"
        case .openOllama:
            Self.openOllamaApp()
        }
    }

    var memoryGB: Double {
        Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
    }

    // MARK: - Private

    private static func notificationSettings() async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    private static func freeDiskGB() -> Double? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let bytes = values?.volumeAvailableCapacityForImportantUsage else { return nil }
        return Double(bytes) / 1_073_741_824.0
    }

    private static func ping(base raw: String, path: String, service: String) async -> (ok: Bool, detail: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let base = URL(string: trimmed),
              let url = URL(string: path, relativeTo: base) else {
            return (false, "端点格式不正确：\(raw)")
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2
        config.timeoutIntervalForResource = 3
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (data, response) = try await session.data(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return (false, "服务有响应，但 HTTP \(http.statusCode)")
            }
            if service == "Ollama",
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let models = object["models"] as? [[String: Any]] {
                return (true, "已连接，发现 \(models.count) 个模型")
            }
            if service == "ComfyUI" {
                return (true, "图像服务已连接")
            }
            return (true, "已连接")
        } catch {
            return (false, "未响应；确认 \(service) 已启动且端点正确")
        }
    }

    private static func openOllamaApp() {
        let candidates = [
            "/Applications/Ollama.app",
            NSHomeDirectory() + "/Applications/Ollama.app"
        ]
        if let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        } else if let url = URL(string: "https://ollama.com/download") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - View

struct EnvironmentHealthView: View {
    @ObservedObject private var store = EnvironmentHealthStore.shared
    @ObservedObject private var model: IslandModel

    private let s: CGFloat
    private let accent: Color

    init(model: IslandModel, scale: CGFloat, accent: Color) {
        self.model = model
        self.s = scale
        self.accent = accent
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 8 * s) {
                permissionSection
                serviceSection
                resourceSection
            }
            .padding(.trailing, 4 * s)
            .padding(.bottom, 4 * s)
        }
        .onAppear { store.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.refresh()
        }
    }

    // MARK: - 权限

    private var permissionSection: some View {
        sectionCard(title: "系统权限", symbol: "lock.shield") {
            ForEach(permissionRows) { row in
                healthRow(row)
            }
        }
    }

    private var permissionRows: [HealthRow] {
        [
            HealthRow(
                id: "accessibility",
                title: "辅助功能",
                detail: store.accessibility ? "可读取选中文字、控制媒体键和执行界面操作。" : "未授权时，选中文字、媒体控制和部分电脑操作会失效。",
                level: store.accessibility ? .ok : .needAction,
                actionTitle: store.accessibility ? "系统设置" : "去授权",
                action: store.accessibility ? .privacy("Privacy_Accessibility") : .askAccessibility
            ),
            HealthRow(
                id: "screen",
                title: "屏幕录制",
                detail: store.screenCapture ? "可框选屏幕并把截图送入对话。" : "框选提问、屏幕 OCR 和截图输入需要屏幕录制权限。",
                level: store.screenCapture ? .ok : .needAction,
                actionTitle: store.screenCapture ? "系统设置" : "去授权",
                action: store.screenCapture ? .privacy("Privacy_ScreenCapture") : .askScreenCapture
            ),
            mediaRow(
                id: "microphone",
                title: "麦克风",
                detail: "长按空格听写、语音指令需要麦克风。",
                status: store.microphone,
                ask: .askMicrophone,
                anchor: "Privacy_Microphone"
            ),
            mediaRow(
                id: "camera",
                title: "摄像头",
                detail: "摄像头镜子和拍照输入需要摄像头权限。",
                status: store.camera,
                ask: .askCamera,
                anchor: "Privacy_Camera"
            ),
            HealthRow(
                id: "notifications",
                title: "通知",
                detail: notificationDetail,
                level: notificationLevel,
                actionTitle: notificationLevel == .ok ? "系统设置" : "去授权",
                action: notificationLevel == .ok
                    ? .openNotifications
                    : .askNotifications
            ),
            HealthRow(
                id: "fda",
                title: "完全磁盘访问",
                detail: "整理下载、文稿或外置盘文件时，如系统拒绝访问，再到这里手动开启。系统不允许 App 直接读取该开关状态。",
                level: .manual,
                actionTitle: "打开设置",
                action: .privacy("Privacy_AllFiles")
            ),
            HealthRow(
                id: "automation",
                title: "自动化 / AppleScript",
                detail: "控制音乐、终端或其他 App 时，系统会单独弹出授权；也可在自动化设置中检查。",
                level: .manual,
                actionTitle: "打开设置",
                action: .privacy("Privacy_Automation")
            )
        ]
    }

    private var notificationDetail: String {
        switch store.notifications {
        case .authorized, .provisional, .ephemeral:
            return "审批和 Agent 提问可以发送系统通知。"
        case .denied:
            return "通知已被拒绝；审批等待时只能打开灵动岛查看。"
        case .notDetermined:
            return "尚未决定是否允许通知。"
        @unknown default:
            return "通知状态未知。"
        }
    }

    private var notificationLevel: HealthLevel {
        switch store.notifications {
        case .authorized, .provisional, .ephemeral: return .ok
        case .denied: return .needAction
        default: return .manual
        }
    }

    private func mediaRow(id: String,
                          title: String,
                          detail: String,
                          status: AVAuthorizationStatus,
                          ask: HealthActionKind,
                          anchor: String) -> HealthRow {
        let level: HealthLevel
        let actionTitle: String
        let action: HealthActionKind

        switch status {
        case .authorized:
            level = .ok
            actionTitle = "系统设置"
            action = .privacy(anchor)
        case .denied, .restricted:
            level = .needAction
            actionTitle = "打开设置"
            action = .privacy(anchor)
        case .notDetermined:
            level = .manual
            actionTitle = "请求权限"
            action = ask
        @unknown default:
            level = .manual
            actionTitle = "打开设置"
            action = .privacy(anchor)
        }

        return HealthRow(id: id, title: title, detail: detail, level: level,
                         actionTitle: actionTitle, action: action)
    }

    // MARK: - 服务

    private var serviceSection: some View {
        sectionCard(title: "模型与本地服务", symbol: "cpu") {
            healthRow(HealthRow(
                id: "ollama",
                title: "Ollama 本地模型",
                detail: store.ollamaDetail,
                level: store.ollamaOK == true ? .ok : (store.ollamaOK == false ? .needAction : .checking),
                actionTitle: store.ollamaOK == true ? "模型设置" : "复制启动命令",
                action: store.ollamaOK == true ? .openModelSettings : .copyOllamaCommand
            ))
            healthRow(HealthRow(
                id: "ollama-open",
                title: "打开 Ollama",
                detail: "如果已经安装，可直接启动 Ollama App；没有安装则打开下载页。",
                level: .manual,
                actionTitle: "打开",
                action: .openOllama
            ))
            healthRow(HealthRow(
                id: "comfy",
                title: "ComfyUI 图像服务",
                detail: store.comfyDetail,
                level: store.comfyOK == true ? .ok : (store.comfyOK == false ? .manual : .checking),
                actionTitle: "重新检测",
                action: .retry
            ))
            if let notice = store.notice {
                Text(notice)
                    .font(.system(size: 7.2 * s))
                    .foregroundColor(accent.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(7 * s)
                    .background(RoundedRectangle(cornerRadius: 8 * s).fill(accent.opacity(0.08)))
            }
        }
    }

    // MARK: - 资源

    private var resourceSection: some View {
        sectionCard(title: "本机资源", symbol: "memorychip") {
            let gb = store.memoryGB
            let memoryLevel: HealthLevel = gb < 8 ? .needAction : (gb < 16 ? .manual : .ok)
            let memoryDetail: String = {
                if gb < 8 {
                    return String(format: "物理内存约 %.0f GB；本地大模型能力不足，建议使用云端模型。", gb)
                } else if gb < 16 {
                    return String(format: "物理内存约 %.0f GB；适合 4B/8B 级模型，大模型会比较吃力。", gb)
                } else if gb < 24 {
                    return String(format: "物理内存约 %.0f GB；可尝试 8B 级模型，长上下文需留意内存压力。", gb)
                } else {
                    return String(format: "物理内存约 %.0f GB；可按欢迎页推荐尝试 12B 或更高模型。", gb)
                }
            }()

            healthRow(HealthRow(
                id: "memory",
                title: "内存",
                detail: memoryDetail,
                level: memoryLevel,
                actionTitle: "模型设置",
                action: .openModelSettings
            ))

            if let free = store.diskFreeGB {
                healthRow(HealthRow(
                    id: "disk",
                    title: "可用磁盘",
                    detail: String(format: "系统盘剩余约 %.1f GB；模型、视频和备份都会占用空间。", free),
                    level: free < 20 ? .needAction : .ok,
                    actionTitle: "重新检测",
                    action: .retry
                ))
            }
        }
    }

    // MARK: - 组件

    private func sectionCard<Content: View>(title: String,
                                            symbol: String,
                                            @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7 * s) {
            HStack(spacing: 5 * s) {
                Image(systemName: symbol)
                    .font(.system(size: 8.5 * s, weight: .semibold))
                    .foregroundColor(accent.opacity(0.82))
                Text(title)
                    .font(.system(size: 9.5 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))
                Spacer(minLength: 0)
                if store.isRefreshing {
                    Text("检测中")
                        .font(.system(size: 6.8 * s))
                        .foregroundColor(.white.opacity(0.32))
                }
            }
            content()
        }
        .padding(9 * s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10 * s, style: .continuous)
            .fill(Color.white.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 10 * s, style: .continuous)
            .stroke(Color.white.opacity(0.06), lineWidth: 0.6 * s))
    }

    private func healthRow(_ row: HealthRow) -> some View {
        HStack(alignment: .top, spacing: 7 * s) {
            Circle()
                .fill(row.level.color)
                .frame(width: 6 * s, height: 6 * s)
                .padding(.top, 4 * s)

            VStack(alignment: .leading, spacing: 2 * s) {
                HStack(spacing: 5 * s) {
                    Text(row.title)
                        .font(.system(size: 8.5 * s, weight: .semibold))
                        .foregroundColor(.white.opacity(0.88))
                    Text(row.level.label)
                        .font(.system(size: 6.2 * s, weight: .semibold))
                        .foregroundColor(row.level.color.opacity(0.9))
                    Spacer(minLength: 0)
                }
                Text(row.detail)
                    .font(.system(size: 7 * s))
                    .foregroundColor(.white.opacity(0.38))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let title = row.actionTitle, let action = row.action {
                Button {
                    store.request(action) { model.openSettings() }
                } label: {
                    Text(title)
                        .font(.system(size: 7 * s, weight: .semibold))
                        .foregroundColor(.white.opacity(0.74))
                        .padding(.horizontal, 7 * s)
                        .frame(height: 20 * s)
                        .background(Capsule().fill(Color.white.opacity(0.075)))
                        .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 0.5 * s))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(7 * s)
        .background(RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
            .fill(Color.white.opacity(0.04)))
    }
}
