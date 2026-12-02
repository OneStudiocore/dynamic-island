import AppKit
import SwiftUI

/// 录屏时让画面持续有微小变化，避免 screencapture 把静止帧丢掉
private let batteryDemoEpoch = Date()

/// 只用于录屏的电池演示条：一条纯黑顶栏 + 真实 LiveActivityPill，不依赖本机电池
struct BatteryDemoStage: View {
    private let model = IslandModel()
    private let started = batteryDemoEpoch

    private let demos: [LiveEvent] = [
        LiveEvent(kind: .charging, title: "正在充电", detail: "68%",
                  symbol: "bolt.fill", batteryPercent: 68),
        LiveEvent(kind: .lowPower, title: "低电量模式", detail: "已开启",
                  symbol: "battery.50", batteryPercent: 18),
        LiveEvent(kind: .batteryLow, title: "电量不足", detail: "剩余 18%",
                  symbol: "battery.25", batteryPercent: 18),
        LiveEvent(kind: .batteryUnplugged, title: "已断开电源", detail: "68%",
                  symbol: "powerplug.fill", brightness: 62, batteryPercent: 68),
        LiveEvent(kind: .batteryFull, title: "已充满", detail: "100%",
                  symbol: "battery.100.bolt", batteryPercent: 100)
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let index = Int(context.date.timeIntervalSince(started) / 7.0) % demos.count
            VStack(spacing: 0) {
                ZStack {
                    LiveActivityPill(model: model, event: demos[index])
                        .frame(width: 300, height: 40)
                        .background(Capsule(style: .continuous).fill(Color.black))
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(Color.white.opacity(0.06), lineWidth: 0.8)
                        )
                        .shadow(color: .black.opacity(0.45), radius: 10, y: 3)
                        .id(index)
                        .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .top)))
                }
                .frame(width: 300, height: 40)
                .animation(.easeInOut(duration: 0.28), value: index)
                .padding(.top, 8)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .bottomLeading) {
                Rectangle()
                    .fill(Color.white.opacity(0.018))
                    .frame(width: 2, height: 2)
                    .offset(x: CGFloat((context.date.timeIntervalSinceReferenceDate * 73)
                        .truncatingRemainder(dividingBy: 1920)))
            }
        }
        .background(Color.black)
    }
}

@MainActor
enum BatteryDemoMode {
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let width = screen.frame.width
        let rect = NSRect(x: screen.frame.minX,
                          y: screen.frame.maxY - 120,
                          width: width,
                          height: 120)

        let window = NSWindow(contentRect: rect,
                              styleMask: [.borderless],
                              backing: .buffered,
                              defer: false)
        window.isOpaque = true
        window.backgroundColor = .black
        window.hasShadow = false
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isMovable = false
        window.isReleasedWhenClosed = false
        window.title = "BatteryDemoStage"
        window.contentView = NSHostingView(rootView: BatteryDemoStage())
        window.orderFrontRegardless()
        print("battery demo window: \(window.windowNumber)")

        app.run()
    }
}
