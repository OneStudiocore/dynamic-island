import AppKit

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

    /// (屏幕坐标, 这一帧鼠标是否移动过)
    typealias Handler = (CGPoint, Bool) -> Void

    private var timer: Timer?
    private var handlers: [Handler] = []
    /// 分频订阅：每 N 帧叫一次（20Hz 下 1 帧=50ms、5 帧=250ms、20 帧=1s）
    private var dividers: [(every: Int, count: Int, handler: () -> Void)] = []
    private(set) var location: CGPoint = NSEvent.mouseLocation
    private var lastEmitted: CGPoint?

    private init() {}

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            self?.fire()
        }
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
    }
}
