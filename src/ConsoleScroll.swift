import SwiftUI
import AppKit
import QuartzCore

/// 代码控制台的滚动自动跟随。
///
/// 规则：
/// - 模型思考、写代码时，内容长了就自动贴着底部滚，不用手推；
/// - 这个「自己滚」的过程不出滚动条——滚动条改成自绘的一条细条，只在用户自己滚时露一下；
/// - 用户往上翻就不抢，翻回底部后自动恢复跟随。
@MainActor
final class ConsoleScrollState: ObservableObject {
    struct Bar {
        var visible: Bool = false
        var progress: CGFloat = 0     // 0 = 顶部，1 = 底部
        var fraction: CGFloat = 0     // 滑块占轨道的比例
    }

    @Published private(set) var logBar = Bar()
    @Published private(set) var thoughtBar = Bar()
    /// 用户自己翻上去了（离底超过一屏的一部分）：给一个「回到最新」的入口，别让人找不着北。
    @Published private(set) var logAway = false
    @Published private(set) var thoughtAway = false

    private var followLog = true
    private var followThought = true

    private struct Track {
        weak var scrollView: NSScrollView?
        var distanceFromBottom: CGFloat = 0
        var offset: CGFloat = 0
        var viewport: CGFloat = 0
        var content: CGFloat = 0
    }

    private var tracks: [String: Track] = [:]
    /// 贴底节流：流式逐 token 变化很密，每 60ms 最多真正滚一次，
    /// 免得 NSScrollView 每次都重排 + 发通知，自己把自己拖卡。
    private var lastStick: [String: CFTimeInterval] = [:]
    private var hideWork: [String: DispatchWorkItem] = [:]
    private var monitor: Any?

    var logFollows: Bool { followLog }
    var thoughtFollows: Bool { followThought }

    func register(column: String, scrollView: NSScrollView) {
        var t = tracks[column] ?? Track()
        t.scrollView = scrollView
        tracks[column] = t
        installMonitorIfNeeded()
    }

    func update(column: String, distanceFromBottom: CGFloat,
                offset: CGFloat, viewport: CGFloat, content: CGFloat) {
        var t = tracks[column] ?? Track()
        t.distanceFromBottom = distanceFromBottom
        t.offset = offset
        t.viewport = viewport
        t.content = content
        tracks[column] = t

        let away = distanceFromBottom > 90
        if column == "log" {
            if logAway != away { logAway = away }
        } else if thoughtAway != away {
            thoughtAway = away
        }
        if distanceFromBottom < 14 { setFollow(true, column) }
        refreshBarGeometry(column, track: t)
    }

    /// 一键回到最新：恢复跟随，并立刻滚到底
    func jumpToLatest(_ column: String) {
        setFollow(true, column)
        stickBottom(column, force: true)
        DispatchQueue.main.async { [weak self] in self?.stickBottom(column, force: true) }
    }

    /// 新任务开始：不管之前翻到哪，重新跟住底部
    func followAgain() {
        followLog = true
        followThought = true
    }

    // MARK: - 自绘滚动条

    private func refreshBarGeometry(_ column: String, track: Track) {
        let scrollable = max(0, track.content - track.viewport)
        let fraction = track.content > 1 ? min(1, track.viewport / track.content) : 0
        let progress = scrollable > 1 ? min(1, max(0, track.offset / scrollable)) : 0
        if column == "log" {
            var b = logBar
            b.fraction = fraction
            b.progress = progress
            if abs(b.progress - logBar.progress) > 0.004 || abs(b.fraction - logBar.fraction) > 0.004 {
                logBar = b
            }
        } else {
            var b = thoughtBar
            b.fraction = fraction
            b.progress = progress
            if abs(b.progress - thoughtBar.progress) > 0.004 || abs(b.fraction - thoughtBar.fraction) > 0.004 {
                thoughtBar = b
            }
        }
    }

    private func setFollow(_ value: Bool, _ column: String) {
        if column == "log" {
            if followLog != value { followLog = value }
        } else if followThought != value {
            followThought = value
        }
    }

    // MARK: - 用户手势检测

    private func installMonitorIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
            guard let self else { return event }
            self.handleUserScroll(event)
            return event
        }
    }

    private nonisolated func handleUserScroll(_ event: NSEvent) {
        MainActor.assumeIsolated {
            guard let window = event.window else { return }
            let point = event.locationInWindow
            for (column, track) in tracks {
                guard let sv = track.scrollView, sv.window === window else { continue }
                let local = sv.convert(point, from: nil)
                guard sv.bounds.contains(local) else { continue }
                revealBar(column)
                if track.distanceFromBottom > 26 { setFollow(false, column) }
            }
        }
    }

    private func revealBar(_ column: String) {
        if column == "log" {
            if !logBar.visible { logBar.visible = true }
        } else if !thoughtBar.visible {
            thoughtBar.visible = true
        }
        hideWork[column]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            withAnimation(.easeOut(duration: 0.3)) {
                if column == "log" { self.logBar.visible = false } else { self.thoughtBar.visible = false }
            }
        }
        hideWork[column] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: work)
    }
}

/// 贴在滚动内容里的探针：只读外层 NSScrollView 的滚动位置，不参与命中测试。
private struct ScrollEdgeProbe: NSViewRepresentable {
    let column: String
    let state: ConsoleScrollState

    func makeNSView(context: Context) -> NSView {
        ProbeView(column: column, state: state)
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    final class ProbeView: NSView {
        private let column: String
        private weak var state: ConsoleScrollState?
        private weak var observed: NSScrollView?

        init(column: String, state: ConsoleScrollState) {
            self.column = column
            self.state = state
            super.init(frame: .zero)
            frame = NSRect(x: 0, y: 0, width: 1, height: 1)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            resolve()
        }

        override func layout() {
            super.layout()
            resolve()
            report()
        }

        private func resolve() {
            guard let sv = enclosingScrollView, sv !== observed else { return }
            observed = sv
            state?.register(column: column, scrollView: sv)
            sv.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self,
                                                   selector: #selector(contentChanged),
                                                   name: NSView.boundsDidChangeNotification,
                                                   object: sv.contentView)
            NotificationCenter.default.addObserver(self,
                                                   selector: #selector(contentChanged),
                                                   name: NSView.frameDidChangeNotification,
                                                   object: sv.contentView)
            report()
        }

        @objc private func contentChanged() { report() }

        private func report() {
            guard let sv = observed else { return }
            let clip = sv.contentView
            let viewport = clip.bounds.height
            let content = sv.documentView?.bounds.height ?? 0
            let offset = clip.bounds.origin.y
            let distance = max(0, content - (offset + viewport))
            state?.update(column: column,
                          distanceFromBottom: distance,
                          offset: offset,
                          viewport: viewport,
                          content: content)
        }
    }
}

/// 自绘的细滚动条：程序自己滚的时候完全不出现，只有用户动手滚才淡入一下。
struct ScrollMiniBar: View {
    @ObservedObject var state: ConsoleScrollState
    let column: String
    let s: CGFloat

    private var bar: ConsoleScrollState.Bar {
        column == "log" ? state.logBar : state.thoughtBar
    }

    var body: some View {
        GeometryReader { geo in
            let bar = self.bar
            let track = geo.size.height
            let height = max(14 * s, track * bar.fraction)
            let travel = max(0, track - height)
            if track > 4 {
                Capsule()
                    .fill(Color.white.opacity(0.18))
                    .frame(width: 3 * s, height: height)
                    .offset(y: travel * bar.progress)
                    .opacity(bar.visible && bar.fraction < 0.995 ? 1 : 0)
                    .animation(.easeOut(duration: 0.22), value: bar.visible)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(width: 3 * s)
        .allowsHitTesting(false)
    }
}

extension View {
    /// 让这个滚动内容在被观察的滚动视图里上报位置
    func scrollEdgeProbe(column: String, state: ConsoleScrollState) -> some View {
        background(
            ScrollEdgeProbe(column: column, state: state)
                .frame(width: 0, height: 0)
        )
    }
}

extension ConsoleScrollState {
    /// 直接把 NSScrollView 拉到最底：不依赖 ScrollViewReader 的时机，流式逐字也不掉队。
    func stickBottom(_ column: String, force: Bool = false) {
        let now = CACurrentMediaTime()
        if !force, let last = lastStick[column], now - last < 0.06 { return }
        guard let sv = tracks[column]?.scrollView, let doc = sv.documentView else { return }
        let clip = sv.contentView
        let y = max(0, doc.bounds.height - clip.bounds.height)
        guard abs(clip.bounds.origin.y - y) > 0.5 else { return }
        lastStick[column] = now
        clip.scroll(to: NSPoint(x: 0, y: y))
        sv.reflectScrolledClipView(clip)
    }
}

/// 贴在滚动内容里的「自动贴底」探针：内容长高就跟着往下挪，用户自己往上翻就不抢。
/// 给代码卡这种内嵌小滚动区用。
struct ScrollStickyBottom: NSViewRepresentable {
    var enabled: Bool

    func makeNSView(context: Context) -> NSView { ProbeView(enabled: enabled) }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? ProbeView)?.enabled = enabled
    }

    final class ProbeView: NSView {
        var enabled: Bool
        private weak var observed: NSScrollView?

        init(enabled: Bool) {
            self.enabled = enabled
            super.init(frame: .zero)
            frame = NSRect(x: 0, y: 0, width: 1, height: 1)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            resolve()
        }

        override func layout() {
            super.layout()
            resolve()
            settle()
        }

        private func resolve() {
            guard let sv = enclosingScrollView, sv !== observed else { return }
            observed = sv
            sv.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(changed),
                                                   name: NSView.boundsDidChangeNotification,
                                                   object: sv.contentView)
            if let doc = sv.documentView {
                doc.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(changed),
                                                       name: NSView.frameDidChangeNotification,
                                                       object: doc)
            }
            settle()
        }

        @objc private func changed() { settle() }

        private func settle() {
            guard enabled, let sv = observed, let doc = sv.documentView else { return }
            let clip = sv.contentView
            let distance = max(0, doc.bounds.height - (clip.bounds.origin.y + clip.bounds.height))
            // 用户已经翻上去看前面了，就等他翻回底部再接管
            guard distance < 44 else { return }
            let y = max(0, doc.bounds.height - clip.bounds.height)
            guard abs(clip.bounds.origin.y - y) > 0.5 else { return }
            clip.scroll(to: NSPoint(x: 0, y: y))
            sv.reflectScrolledClipView(clip)
        }
    }
}
