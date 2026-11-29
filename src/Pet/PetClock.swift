import AppKit
import Foundation

/// 所有桌宠共用的一条 120Hz 时钟。
///
/// 原来是每只宠物各起一条 90Hz Timer、各自调一次 `NSEvent.mouseLocation`，
/// 3 只就是每秒 270 次系统查询 + 3 条主线程定时器。这里合并成一条：
/// 时钟每 tick 只读一次鼠标，再分发给各只宠物；全部静止时整条时钟降到 20Hz，
/// 宠物只补呼吸相位，不做物理积分、也不做撞击判定。
/// 选 120Hz 而不是 90Hz：60fps 出帧正好落在每 2 个 tick 上，帧间隔是均匀的 16.7ms。
final class PetClock {
    static let shared = PetClock()

    private var swings: [PetSwing] = []
    private var timer: Timer?
    private var ticks = 0
    private let fastDT: Double = 1.0 / 120.0
    private let idleDT: Double = 1.0 / 24.0
    /// 当前时钟是否按 90Hz 跑；全静止时降到 20Hz，省掉 3/4 的定时器与鼠标查询
    private var fastMode = true
    /// 自检用：--pet-debug 时把每只宠物的状态定期写进 /tmp/pet_debug.txt
    static var debugPath: String?

    private init() {}

    func add(_ swing: PetSwing) {
        if !swings.contains(where: { $0 === swing }) { swings.append(swing) }
        startIfNeeded()
    }

    func remove(_ swing: PetSwing) {
        swings.removeAll { $0 === swing }
        if swings.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }

    private func startIfNeeded() {
        guard timer == nil else { return }
        fastMode = true
        schedule(fast: true)
    }

    private func schedule(fast: Bool) {
        timer?.invalidate()
        let t = Timer(timeInterval: fast ? fastDT : idleDT, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        ticks &+= 1
        let now = Date().timeIntervalSince1970
        let mouse = NSEvent.mouseLocation          // 每 tick 只读一次
        let fast = swings.contains { $0.moving }
        for s in swings {
            s.advance(now: now, mouse: mouse, slowPass: !fast)
        }
        if fast != fastMode {
            fastMode = fast
            schedule(fast: fast)
        }
        if ticks % 180 == 0, let path = PetClock.debugPath {
            let line = "t=\(Int(now)) fast=\(fastMode ? 1 : 0) " + swings.map { $0.debugState }.joined(separator: " | ") + "\n"
            if let h = FileHandle(forWritingAtPath: path) {
                h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
            }
        }
    }
}
