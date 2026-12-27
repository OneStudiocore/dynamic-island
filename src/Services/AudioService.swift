import AppKit
import CoreAudio

/// CoreAudio 的 C 回调只负责把事件转交主线程；不在音频回调线程里碰 UI 或可变缓存。
private func islandDefaultOutputChanged(
    _ objectID: AudioObjectID,
    _ count: UInt32,
    _ addresses: UnsafePointer<AudioObjectPropertyAddress>,
    _ context: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let context else { return noErr }
    let service = Unmanaged<AudioService>.fromOpaque(context).takeUnretainedValue()
    DispatchQueue.main.async {
        MainActor.assumeIsolated { service.defaultOutputDidChange() }
    }
    return noErr
}

private func islandVolumePropertyChanged(
    _ objectID: AudioObjectID,
    _ count: UInt32,
    _ addresses: UnsafePointer<AudioObjectPropertyAddress>,
    _ context: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let context else { return noErr }
    let service = Unmanaged<AudioService>.fromOpaque(context).takeUnretainedValue()
    DispatchQueue.main.async {
        MainActor.assumeIsolated { service.volumePropertyDidChange() }
    }
    return noErr
}

/// 读取 / 设置系统默认输出音量（用于 HUD 与岛内滑杆）。
///
/// 【对标 Veylit / src/Audio.swift（MIT）】默认输出设备、音量与静音改为属性事件监听；
/// 【自研优化】保留本项目的元素通道缓存，并处理零音量、设备热插拔与监听器重复安装。
@MainActor
final class AudioService {
    static let shared = AudioService()

    private var onVolumeChange: ((Double) -> Void)?
    private var monitoredDevice: AudioDeviceID = 0
    private var monitoredVolumeElement: UInt32?
    private var defaultListenerInstalled = false
    private var volumeListenerInstalled = false
    private var muteListenerInstalled = false
    private var lastMonitoringError: OSStatus = noErr

    private var deviceID: AudioDeviceID {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device
        )
        guard status == noErr else {
            lastMonitoringError = status
            return 0
        }
        return device
    }

    /// 记下上一次真正读到数的那条元素通道：绝大多数设备是 main。
    private var volumeElement: UInt32?

    private func readVolume(device: AudioObjectID, element: UInt32) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element
        )
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        // 零是合法音量；旧代码把 value == 0 当失败，导致静音设备每次都重新扫描通道。
        guard status == noErr, value.isFinite, value >= 0 else { return nil }
        return min(max(Double(value), 0), 1)
    }

    func volume() -> Double {
        let device = deviceID
        guard device != 0 else { return 0 }

        if let element = volumeElement, let value = readVolume(device: device, element: element) {
            return value
        }
        for element in [kAudioObjectPropertyElementMain, 1, 2] as [UInt32] {
            if let value = readVolume(device: device, element: element) {
                volumeElement = element
                return value
            }
        }
        return 0
    }

    /// 启动事件监听。重复调用只替换回调，不重复向 CoreAudio 注册。
    func startMonitoring(onChange: @escaping (Double) -> Void) {
        onVolumeChange = onChange
        installDefaultDeviceListenerIfNeeded()
        attachDeviceListeners()
        onChange(volume())
    }

    private func installDefaultDeviceListenerIfNeeded() {
        guard !defaultListenerInstalled else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let context = Unmanaged.passUnretained(self).toOpaque()
        let status = AudioObjectAddPropertyListener(
            AudioObjectID(kAudioObjectSystemObject), &address, islandDefaultOutputChanged, context
        )
        guard status == noErr else {
            lastMonitoringError = status
            NSLog("[DynamicIsland][Audio] 默认输出设备监听注册失败：%d", status)
            return
        }
        defaultListenerInstalled = true
    }

    private func attachDeviceListeners() {
        let device = deviceID
        guard device != 0 else {
            detachDeviceListeners()
            return
        }
        if monitoredDevice != device {
            detachDeviceListeners()
            monitoredDevice = device
            volumeElement = nil
        }

        if !volumeListenerInstalled {
            // 先确定实际可读通道，避免给不支持 main 的设备安装一个永远不触发的监听。
            _ = volume()
            let element = volumeElement ?? kAudioObjectPropertyElementMain
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: element
            )
            let status = AudioObjectAddPropertyListener(
                device, &address, islandVolumePropertyChanged, Unmanaged.passUnretained(self).toOpaque()
            )
            if status == noErr {
                monitoredVolumeElement = element
                volumeListenerInstalled = true
            } else {
                lastMonitoringError = status
                NSLog("[DynamicIsland][Audio] 音量监听注册失败（设备 %u）：%d", device, status)
            }
        }

        if !muteListenerInstalled {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectHasProperty(device, &address) else { return }
            let status = AudioObjectAddPropertyListener(
                device, &address, islandVolumePropertyChanged, Unmanaged.passUnretained(self).toOpaque()
            )
            if status == noErr {
                muteListenerInstalled = true
            } else {
                lastMonitoringError = status
                NSLog("[DynamicIsland][Audio] 静音监听注册失败（设备 %u）：%d", device, status)
            }
        }
    }

    private func detachDeviceListeners() {
        let device = monitoredDevice
        guard device != 0 else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        if volumeListenerInstalled {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: monitoredVolumeElement ?? kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListener(device, &address, islandVolumePropertyChanged, context)
        }
        if muteListenerInstalled {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListener(device, &address, islandVolumePropertyChanged, context)
        }
        volumeListenerInstalled = false
        muteListenerInstalled = false
        monitoredVolumeElement = nil
        monitoredDevice = 0
    }

    fileprivate func defaultOutputDidChange() {
        attachDeviceListeners()
        onVolumeChange?(volume())
    }

    fileprivate func volumePropertyDidChange() {
        onVolumeChange?(volume())
    }

    func setVolume(_ value: Double) {
        let device = deviceID
        guard device != 0 else { return }
        let clamped = Float32(min(max(value, 0), 1))

        for element in [kAudioObjectPropertyElementMain, 1, 2] as [UInt32] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: element
            )
            guard AudioObjectHasProperty(device, &address) else { continue }
            var scalar = clamped
            let size = UInt32(MemoryLayout<Float32>.size)
            let status = AudioObjectSetPropertyData(device, &address, 0, nil, size, &scalar)
            if status != noErr { lastMonitoringError = status }
        }
    }
}
