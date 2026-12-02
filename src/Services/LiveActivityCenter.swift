import Foundation
import IOKit.ps
import IOBluetooth
import CoreAudio
import CoreGraphics

// MARK: - 实时活动事件

/// 收起态顶部的一次性小胶囊：电源、蓝牙、麦克风这类“系统刚发生了什么”
struct LiveEvent: Equatable {
    enum Kind: String {
        case charging
        case batteryFull
        case batteryLow
        case batteryUnplugged
        case bluetoothOn
        case bluetoothOff
        case lowPower
        case micOn
        /// 扩展脚本弹的提示，走同一个胶囊
        case extensionEvent
    }

    var kind: Kind
    var title: String
    var detail: String
    var symbol: String
    /// 拔电那一刻的屏幕亮度（0–100），只有 .batteryUnplugged 会带
    var brightness: Int? = nil
    /// 事件发生时的电量，电池类图标按真实电量画填充
    var batteryPercent: Int? = nil
}

// MARK: - 系统状态轮询

/// 只做“变化检测”，不常驻 UI。所有回调都在主线程。
final class LiveActivityCenter {
    /// 事件回调：事件 + 建议停留时长
    var onEvent: ((LiveEvent) -> Void)?

    private var timer: Timer?
    private var lastPercent: Int?
    private var lastCharging: Bool?
    private var lastExternal: Bool?
    private var lastBluetooth: Set<String>?
    private var lastLowPower: Bool?
    private var lastMicInUse: Bool?
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        // 先静默采一次基线，避免刚启动就把“正在充电”弹出来
        if let b = Self.battery() {
            lastPercent = b.percent
            lastCharging = b.charging
            lastExternal = b.external
        }
        lastBluetooth = Self.connectedBluetoothNames()
        lastLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        lastMicInUse = Self.micInUse()

        let t = Timer(timeInterval: 4.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        started = false
    }

    private func tick() {
        checkPower()
        checkLowPower()
        checkBluetooth()
        checkMic()
    }

    // MARK: 电源

    struct BatterySnapshot {
        var percent: Int
        var charging: Bool
        var external: Bool
        var full: Bool
    }

    private func checkPower() {
        guard let b = Self.battery() else { return }
        defer {
            lastPercent = b.percent
            lastCharging = b.charging
            lastExternal = b.external
        }

        // 插上 / 拔掉电源
        if let ext = lastExternal, ext != b.external {
            if b.external {
                emit(.charging, L("正在充电"), "\(b.percent)%", "bolt.fill", batteryPercent: b.percent)
            } else {
                let event = LiveEvent(kind: .batteryUnplugged,
                                      title: L("已断开电源"),
                                      detail: "\(b.percent)%",
                                      symbol: "powerplug.fill",
                                      brightness: Self.screenBrightness(),
                                      batteryPercent: b.percent)
                emit(event)
            }
            return
        }

        // 充满
        if b.charging, b.full, lastPercent != 100 {
            emit(.batteryFull, L("已充满"), "100%", "battery.100.bolt", batteryPercent: 100)
            return
        }

        // 电量低（只在跨过 20% 那一刻提示一次）
        if !b.charging, let prev = lastPercent, prev > 20, b.percent <= 20 {
            emit(.batteryLow, L("电量不足"), "剩余 \(b.percent)%", "battery.25", batteryPercent: b.percent)
        }
    }

    static func battery() -> BatterySnapshot? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }
        for src in list {
            guard let raw = IOPSGetPowerSourceDescription(blob, src)?.takeUnretainedValue(),
                  let d = raw as? [String: Any] else { continue }
            guard let type = d[kIOPSTypeKey as String] as? String,
                  type == (kIOPSInternalBatteryType as String) else { continue }

            let current = d[kIOPSCurrentCapacityKey as String] as? Int ?? 0
            let maxCap = d[kIOPSMaxCapacityKey as String] as? Int ?? 100
            let percent = maxCap > 0 ? Int((Double(current) / Double(maxCap) * 100).rounded()) : current
            let charging = d[kIOPSIsChargingKey as String] as? Bool ?? false
            let full = d[kIOPSIsChargedKey as String] as? Bool ?? false
            let state = d[kIOPSPowerSourceStateKey as String] as? String
            let external = state == (kIOPSACPowerValue as String)
            return BatterySnapshot(percent: percent, charging: charging, external: external, full: full)
        }
        return nil
    }

    // MARK: 低电量模式

    private func checkLowPower() {
        let now = ProcessInfo.processInfo.isLowPowerModeEnabled
        defer { lastLowPower = now }
        guard let prev = lastLowPower, prev != now else { return }
        emit(.lowPower, L("低电量模式"), now ? L("已开启") : L("已关闭"), "battery.50",
             batteryPercent: Self.battery()?.percent)
    }

    // MARK: 蓝牙

    private func checkBluetooth() {
        let now = Self.connectedBluetoothNames()
        defer { lastBluetooth = now }
        guard let prev = lastBluetooth else { return }

        if let added = now.subtracting(prev).first {
            emit(.bluetoothOn, added, L("已连接"), "antenna.radiowaves.left.and.right")
        } else if let removed = prev.subtracting(now).first {
            emit(.bluetoothOff, removed, L("已断开"), "antenna.radiowaves.left.and.right")
        }
    }

    static func connectedBluetoothNames() -> Set<String> {
        guard let devices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return [] }
        var names = Set<String>()
        for d in devices where d.isConnected() {
            if let name = d.name, !name.isEmpty { names.insert(name) }
        }
        return names
    }

    // MARK: 屏幕亮度

    /// macOS 没有公开亮度 API；CoreDisplay 的私有函数能拿到 0–1 的用户亮度。
    /// 外接屏不一定给得出，取不到就返回 nil，胶囊只显示电量。
    static func screenBrightness() -> Int? {
        guard let handle = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY) else {
            return nil
        }
        defer { dlclose(handle) }
        guard let sym = dlsym(handle, "CoreDisplay_Display_GetUserBrightness") else { return nil }
        typealias GetBrightness = @convention(c) (CGDirectDisplayID) -> Double
        let fn = unsafeBitCast(sym, to: GetBrightness.self)
        let value = fn(CGMainDisplayID())
        guard value.isFinite, value > 0.001 else { return nil }
        return Int((min(max(value, 0), 1) * 100).rounded())
    }

    // MARK: 麦克风

    private func checkMic() {
        let now = Self.micInUse()
        defer { lastMicInUse = now }
        guard let prev = lastMicInUse else { return }
        if !prev, now {
            emit(.micOn, L("麦克风正在使用"), L("有 App 打开了麦克风"), "mic.fill")
        }
    }

    static func micInUse() -> Bool {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                         &addr, 0, nil, &size, &device) == noErr,
              device != 0 else { return false }

        var running: UInt32 = 0
        var rsize = UInt32(MemoryLayout<UInt32>.size)
        var raddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(device, &raddr, 0, nil, &rsize, &running) == noErr else {
            return false
        }
        return running != 0
    }

    // MARK: 自检

    /// 这台机器有内置电池吗（台式机没有，电源事件永远不会触发）
    static var hasBattery: Bool { battery() != nil }

    static func probeDescription() -> String {
        var lines: [String] = []
        if let b = battery() {
            lines.append("电源: \(b.percent)% 充电=\(b.charging) 充满=\(b.full) 接电=\(b.external)")
        } else {
            lines.append("电源: 无内置电池（台式机）")
        }
        let names = connectedBluetoothNames().sorted()
        lines.append("蓝牙已连接: " + (names.isEmpty ? "无" : names.joined(separator: " / ")))
        lines.append("麦克风占用: " + (micInUse() ? "是" : "否"))
        lines.append("低电量模式: " + (ProcessInfo.processInfo.isLowPowerModeEnabled ? "开" : "关"))
        lines.append("屏幕亮度: " + (screenBrightness().map { "\($0)%" } ?? "读不到"))
        return lines.joined(separator: "\n")
    }

    // MARK: 派发

    private func emit(_ kind: LiveEvent.Kind, _ title: String, _ detail: String, _ symbol: String, batteryPercent: Int? = nil) {
        emit(LiveEvent(kind: kind, title: title, detail: detail, symbol: symbol, batteryPercent: batteryPercent))
    }

    private func emit(_ event: LiveEvent) {
        DispatchQueue.main.async { [weak self] in
            self?.onEvent?(event)
        }
    }
}
