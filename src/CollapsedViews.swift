import SwiftUI

// MARK: - 空闲（假刘海本体）

struct IdleNotch: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        // 纯黑胶囊，不放摄像头 / 传感器装饰
        Color.clear
    }
}

// MARK: - 刘海态左侧图标（相机左边那一格）

struct NotchLeadingBadge: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.compactScale }

    var body: some View {
        Group {
            if let transient = model.transient {
                switch transient {
                case .volume:
                    Image(systemName: volumeSymbol)
                        .font(.system(size: 11 * s, weight: .semibold))
                        .foregroundColor(.white.opacity(0.9))
                case .clipboard:
                    Image(systemName: "doc.on.clipboard.fill")
                        .font(.system(size: 11 * s, weight: .semibold))
                        .foregroundColor(model.effectiveAccent)
                case .timerDone:
                    Image(systemName: "bell.badge.fill")
                        .font(.system(size: 12 * s, weight: .semibold))
                        .foregroundColor(model.effectiveAccent)
                case .live(let event):
                    if event.kind == .bluetoothOn || event.kind == .bluetoothOff {
                        BluetoothMark(color: liveTint(event.kind, accent: model.effectiveAccent), size: 11 * s)
                    } else if isBatteryKind(event.kind) {
                        BatteryGlyph(percent: event.batteryPercent ?? 100,
                                     style: event.kind == .charging ? .charging : .normal,
                                     height: 10 * s,
                                     showsPercent: false,
                                     tintOverride: liveTint(event.kind, accent: model.effectiveAccent))
                    } else {
                        Image(systemName: event.symbol)
                            .font(.system(size: 11 * s, weight: .semibold))
                            .foregroundColor(liveTint(event.kind, accent: model.effectiveAccent))
                    }
                case .notice:
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11.5 * s, weight: .semibold))
                        .foregroundColor(model.effectiveAccent)
                }
            } else if model.timer.running {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.14), lineWidth: 2 * s)
                    Circle()
                        .trim(from: 0, to: max(0.002, model.timer.progress))
                        .stroke(model.effectiveAccent, style: StrokeStyle(lineWidth: 2 * s, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 14 * s, height: 14 * s)
            } else if let np = model.nowPlaying {
                ArtworkView(image: np.artwork, size: 20 * s, radius: 5 * s, accent: model.effectiveAccent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var volumeSymbol: String {
        if model.volume < 0.001 { return "speaker.slash.fill" }
        if model.volume < 0.33 { return "speaker.wave.1.fill" }
        if model.volume < 0.66 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    private func isBatteryKind(_ kind: LiveEvent.Kind) -> Bool {
        switch kind {
        case .charging, .batteryFull, .batteryLow, .batteryUnplugged, .lowPower:
            return true
        default:
            return false
        }
    }
}

// MARK: - 播放中（收起态）

struct MusicPill: View {
    @ObservedObject var model: IslandModel
    var np: NowPlaying
    private var s: CGFloat { model.compactScale }

    var body: some View {
        HStack(spacing: 7 * s) {
            if !model.isNotchSplit {
                ArtworkView(image: np.artwork, size: 21 * s, radius: 5.5 * s, accent: model.effectiveAccent)
            }

            Equalizer(playing: np.isPlaying, color: model.effectiveAccent, scale: s,
                      reduceMotion: model.reduceMotion)

            Text(np.title)
                .font(.system(size: 11.5 * s, weight: .medium))
                .foregroundColor(.white.opacity(0.92))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            if np.duration > 0 {
                Text(formatTime(np.duration - np.liveElapsed))
                    .font(.system(size: 10.5 * s, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundColor(.white.opacity(0.38))
                    .fixedSize(horizontal: true, vertical: false)
            }

        }
        .padding(.leading, 7 * s)
        .padding(.trailing, 10 * s)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 计时中（收起态）

struct TimerPill: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.compactScale }

    var body: some View {
        HStack(spacing: 8 * s) {
            if !model.isNotchSplit {
                ZStack {
                    Circle()
                        .stroke(Color.white.opacity(0.12), lineWidth: 2.4 * s)
                    Circle()
                        .trim(from: 0, to: max(0.002, model.timer.progress))
                        .stroke(model.effectiveAccent, style: StrokeStyle(lineWidth: 2.4 * s, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 15 * s, height: 15 * s)
            }

            Text(timeString(model.timer.remaining))
                .font(.system(size: 12 * s, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundColor(.white.opacity(0.94))

            Text(model.timer.running ? L("计时中") : L("已暂停"))
                .font(.system(size: 10 * s, weight: .medium))
                .foregroundColor(.white.opacity(0.38))

            Spacer(minLength: 0)
        }
        .padding(.leading, 12 * s)
        .padding(.trailing, 10 * s)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 实时活动

struct LiveActivityPill: View {
    @ObservedObject var model: IslandModel
    var event: LiveEvent
    private var s: CGFloat { model.compactScale }
    private var tint: Color { liveTint(event.kind, accent: model.effectiveAccent) }

    var body: some View {
        HStack(spacing: 9 * s) {
            switch event.kind {
            case .charging, .batteryFull, .batteryLow, .lowPower:
                batteryLayout
            case .batteryUnplugged:
                unpluggedMetrics
            default:
                leadingBadge
                textLayout
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 10 * s)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 普通事件：圆形底 + 符号
    @ViewBuilder private var leadingBadge: some View {
        if !model.isNotchSplit {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.16))
                    .frame(width: 20 * s, height: 20 * s)
                if event.kind == .bluetoothOn || event.kind == .bluetoothOff {
                    BluetoothMark(color: tint, size: 11 * s)
                } else {
                    Image(systemName: event.symbol)
                        .font(.system(size: 10.5 * s, weight: .semibold))
                        .foregroundColor(tint)
                }
            }
        }
    }

    private var textLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6 * s) {
                Text(event.title)
                    .font(.system(size: 11 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)
                if !event.detail.isEmpty {
                    Text(event.detail)
                        .font(.system(size: 10 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.42))
                        .lineLimit(1)
                }
            }
        }
    }

    /// 电池类事件：iPhone 式左文右图标，数字用系统字体
    private var batteryLayout: some View {
        HStack(spacing: 8 * s) {
            VStack(alignment: .leading, spacing: 0.5 * s) {
                Text(event.title)
                    .font(.system(size: 11 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.94))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if !event.detail.isEmpty {
                    Text(event.detail)
                        .font(.system(size: 9.5 * s, weight: .medium))
                        .foregroundColor(.white.opacity(0.40))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            Spacer(minLength: 2 * s)
            batteryAccessory
        }
    }

    @ViewBuilder private var batteryAccessory: some View {
        switch event.kind {
        case .lowPower:
            // 黄底黑电池，照 iOS 26 低电量模式弹窗
            BatteryGlyph(percent: batteryPercent, style: .lowPower, height: 11 * s, showsPercent: false)
                .padding(.horizontal, 6 * s)
                .padding(.vertical, 3.5 * s)
                .background(Capsule().fill(tint))
        case .batteryLow:
            BatteryGlyph(percent: batteryPercent, style: .low, height: 16 * s, showsPercent: false, pulsing: true)
        case .charging:
            BatteryGlyph(percent: batteryPercent, style: .charging, height: 16 * s, showsPercent: false)
        default:
            BatteryGlyph(percent: batteryPercent, style: .charging, height: 15 * s)
        }
    }

    /// 拔电：亮度 + iPhone 式电池（数字内嵌）
    private var unpluggedMetrics: some View {
        HStack(spacing: 8 * s) {
            HStack(spacing: 4 * s) {
                Image(systemName: "sun.max.fill")
                    .font(.system(size: 10.5 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
                Text(event.brightness.map { "\($0)%" } ?? "--")
                    .font(.system(size: 11.5 * s, weight: .semibold).monospacedDigit())
                    .foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)
            }
            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(width: 1, height: 12 * s)
            BatteryGlyph(percent: batteryPercent, style: .normal, height: 14 * s)
        }
    }

    private var batteryPercent: Int {
        if let p = event.batteryPercent { return p }
        return Int(event.detail.filter(\.isNumber)) ?? 100
    }
}

/// 实时活动的强调色：电源绿、低电红、低电量模式黄、蓝牙蓝、麦克风橙
func liveTint(_ kind: LiveEvent.Kind, accent: Color) -> Color {
    switch kind {
    case .charging, .batteryFull:
        return Color(red: 0.28, green: 0.86, blue: 0.46)
    case .batteryLow:
        return Color(red: 1.0, green: 0.33, blue: 0.30)
    case .lowPower:
        return Color(red: 1.0, green: 0.78, blue: 0.22)
    case .bluetoothOn, .bluetoothOff:
        return Color(red: 0.36, green: 0.62, blue: 1.0)
    case .micOn:
        return Color(red: 1.0, green: 0.55, blue: 0.22)
    case .batteryUnplugged, .extensionEvent:
        return accent
    }
}

// MARK: - 音量 HUD

struct VolumeHUD: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.compactScale }

    var body: some View {
        HStack(spacing: 9 * s) {
            if !model.isNotchSplit {
                Image(systemName: speakerSymbol)
                    .font(.system(size: 11 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.9))
                    .frame(width: 15 * s)
            }

            VolumeSegments(value: model.volume, scale: s, tint: model.effectiveAccent)

            Text("\(Int((model.volume * 100).rounded()))")
                .font(.system(size: 10.5 * s, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundColor(.white.opacity(0.55))
                .frame(width: 22 * s, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var speakerSymbol: String {
        if model.volume < 0.001 { return "speaker.slash.fill" }
        if model.volume < 0.33 { return "speaker.wave.1.fill" }
        if model.volume < 0.66 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }
}

// MARK: - 复制提示

struct ClipboardToast: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.compactScale }

    var body: some View {
        HStack(spacing: 8 * s) {
            if !model.isNotchSplit {
                Image(systemName: "doc.on.clipboard.fill")
                    .font(.system(size: 11 * s, weight: .semibold))
                    .foregroundColor(model.effectiveAccent)
            }

            Text(L("已复制"))
                .font(.system(size: 11.5 * s, weight: .semibold))
                .foregroundColor(.white.opacity(0.9))

            Text(model.clipboardItems.first ?? "")
                .font(.system(size: 10.5 * s))
                .foregroundColor(.white.opacity(0.38))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 13 * s)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 计时结束

struct TimerDoneView: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.compactScale }

    var body: some View {
        HStack(spacing: 9 * s) {
            if !model.isNotchSplit {
                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 13 * s, weight: .semibold))
                    .foregroundColor(model.effectiveAccent)
            }

            Text(L("时间到"))
                .font(.system(size: 12.5 * s, weight: .semibold))
                .foregroundColor(.white)

            Text(timeString(model.timer.total))
                .font(.system(size: 11 * s, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundColor(.white.opacity(0.4))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 通用提示

struct NoticeView: View {
    @ObservedObject var model: IslandModel
    var text: String
    private var s: CGFloat { model.compactScale }

    var body: some View {
        HStack(spacing: 7 * s) {
            if !model.isNotchSplit {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12 * s, weight: .semibold))
                    .foregroundColor(model.effectiveAccent)
            }
            Text(text)
                .font(.system(size: 11.5 * s, weight: .medium))
                .foregroundColor(.white.opacity(0.88))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

func timeString(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds > 0 else { return "0:00" }
    let total = Int(ceil(seconds))
    return String(format: "%d:%02d", total / 60, total % 60)
}
