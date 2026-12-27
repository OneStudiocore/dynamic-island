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
    /// 静止超过 20 秒再降到 4Hz；超过 2 分钟降到 2Hz。
    /// 真实移动事件会立刻 `poke()` 把节拍提回 20Hz，所以跟手感不受影响。
    static let deepIdleInterval: TimeInterval = 0.25
    static let sleepInterval: TimeInterval = 0.5

    /// (屏幕坐标, 这一帧鼠标是否移动过)
    typealias Handler = (CGPoint, Bool) -> Void

    private var timer: Timer?
    private var handlers: [Handler] = []
    /// 分频订阅：每 N 帧叫一次。注意帧率会随空闲降频（20Hz → 8Hz），
    /// 所以按「每 N 次移动帧」的订阅在静止时会被无限推迟。
    private var dividers: [(every: Int, count: Int, lastAt: CFTimeInterval, handler: (TimeInterval) -> Void)] = []
    /// 需要按时触发的低频订阅：与空闲降频无关，按墙上时间触发
    private var timed: [(interval: TimeInterval, last: CFTimeInterval, handler: () -> Void)] = []
    private(set) var location: CGPoint = NSEvent.mouseLocation
    private var lastEmitted: CGPoint?
    /// 最近一次真实位移时间；低频轮询可用它判断用户是否还在操作电脑。
    private(set) var lastMovementAt: Date?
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
    /// 回调带上「距上次触发过了多少秒」：帧率会随空闲降频，
    /// 订阅者按时长自己算进度，才不会出现「鼠标一停倒计时就变慢」。
    func addEvery(frames: Int, _ handler: @escaping (TimeInterval) -> Void) {
        dividers.append((max(1, frames), 0, CACurrentMediaTime(), handler))
        start()
    }

    /// 真实输入进来时叫一下：把节拍立刻提回 20Hz，并马上补一帧判定悬停。
    /// 全局鼠标事件在 120Hz 下很密，调用方负责节流。
    func poke() {
        stillSince = nil
        if let t = timer, t.fireDate > Date() { t.fireDate = Date() }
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
        if moved { lastMovementAt = Date() }
        for h in handlers { h(p, moved) }
        let now = CACurrentMediaTime()
        for i in dividers.indices {
            dividers[i].count += 1
            if dividers[i].count >= dividers[i].every {
                dividers[i].count = 0
                let dt = now - dividers[i].lastAt
                dividers[i].lastAt = now
                dividers[i].handler(dt)
            }
        }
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
        let delay: TimeInterval
        if moved || stillFor < 1.0 {
            delay = Self.interval
        } else if stillFor < 20 {
            delay = Self.idleInterval
        } else if stillFor < 120 {
            delay = Self.deepIdleInterval
        } else {
            delay = Self.sleepInterval
        }
        timer?.fireDate = Date().addingTimeInterval(delay)
    }
}
