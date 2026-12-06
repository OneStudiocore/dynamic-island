import AppKit
import QuartzCore

/// 全 App 唯一的鼠标位置时钟。
///
/// 以前是两条独立的 Timer 各自读 `NSEvent.mouseLocation`：
/// AppDelegate 0.04s（25Hz）判断鼠标在不在岛上，HoverState 0.05s（20Hz）判断在不在某个按钮上。
/// 同一件事实测两遍、两条都唤醒主线程，纯属浪费。
/// 现在合成一条 20Hz：读一次位置，分发给所有人，并告诉他们「这一帧鼠标到底动没动」，
/// 订阅者据此决定要不要真的去算。
final class PointerClock {
    static let shared = PointerClock()

    /// 20Hz。悬停要跟手，再低会顿；再高只是白烧 CPU。
    static let interval: TimeInterval = 0.05
    /// 鼠标静止一会儿后降到 8Hz：静止时没人需要 20Hz，
    /// 但也不能太慢，否则用户把鼠标甩进来要等下一拍才发现。
    static let idleInterval: TimeInterval = 0.125

    /// (屏幕坐标, 这一帧鼠标是否移动过)
    typealias Handler = (CGPoint, Bool) -> Void

    private var timer: Timer?
    private var handlers: [Handler] = []
    /// 分频订阅：每 N 帧叫一次。注意帧率会随空闲降频（20Hz → 8Hz），
    /// 所以按「每 N 次移动帧」的订阅在静止时会被无限推迟。
    private var dividers: [(every: Int, count: Int, handler: () -> Void)] = []
    /// 需要按时触发的低频订阅：与空闲降频无关，按墙上时间触发
    private var timed: [(interval: TimeInterval, last: CFTimeInterval, handler: () -> Void)] = []
    private(set) var location: CGPoint = NSEvent.mouseLocation
    private var lastEmitted: CGPoint?
    /// 鼠标从什么时候开始没动过；一动就清空
    private var stillSince: Date?

    private init() {}

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            self?.fire()
        }
        // 容差放宽到 9ms：允许系统把这拍往后并一并，别为了准点把 CPU 叫醒
        t.tolerance = 0.009
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// 订阅；时钟按需自启。
    func add(_ handler: @escaping Handler) {
        handlers.append(handler)
        start()
    }

    /// 按帧数分频订阅：把原来那些 250ms / 1s 的独立 Timer 并到位，
    /// 主线程上就只剩这一条时钟在醒来。
    func addEvery(frames: Int, _ handler: @escaping () -> Void) {
        dividers.append((max(1, frames), 0, handler))
        start()
    }

    /// 按真实间隔订阅：空闲降频时也准时触发（全屏检测这类必须按时到的事走这里）
    func addEvery(seconds: TimeInterval, _ handler: @escaping () -> Void) {
        timed.append((seconds, CACurrentMediaTime(), handler))
        start()
    }

    private func fire() {
        let p = NSEvent.mouseLocation
        location = p
        let moved = (lastEmitted != p)
        lastEmitted = p
        for h in handlers { h(p, moved) }
        for i in dividers.indices {
            dividers[i].count += 1
            if dividers[i].count >= dividers[i].every {
                dividers[i].count = 0
                dividers[i].handler()
            }
        }
        let now = CACurrentMediaTime()
        for i in timed.indices where now - timed[i].last >= timed[i].interval {
            timed[i].last = now
            timed[i].handler()
        }

        // 空闲降频：鼠标停住 1 秒后把下一拍推迟，静止期间只留 8Hz 的轻量检查。
        if moved {
            stillSince = nil
        } else if stillSince == nil {
            stillSince = Date()
        }
        let stillFor = stillSince.map { Date().timeIntervalSince($0) } ?? 0
        let delay = (moved || stillFor < 1.0) ? Self.interval : Self.idleInterval
        timer?.fireDate = Date().addingTimeInterval(delay)
    }
}
