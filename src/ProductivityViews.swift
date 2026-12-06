import SwiftUI
import AVFoundation

// MARK: - 待办事项

struct TodoPanel: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    var body: some View {
        VStack(spacing: 8 * s) {
            // 新增输入
            HStack(spacing: 6 * s) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 11 * s))
                    .foregroundColor(.white.opacity(0.4))
                TextField(L("添加一项待办，回车确认"), text: Binding(
                    get: { model.todoDraft },
                    set: { model.todoDraft = $0 }
                ))
                .textFieldStyle(.plain)
                .font(.system(size: 10.5 * s))
                .foregroundColor(.white)
                .onSubmit { model.addTodo() }
            }
            .padding(.horizontal, 9 * s)
            .padding(.vertical, 6 * s)
            .background(
                RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                    .fill(Tokens.S.chip)
            )

            if model.todos.isEmpty {
                Spacer(minLength: 0)
                VStack(spacing: 5 * s) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 18 * s))
                        .foregroundColor(.white.opacity(0.22))
                    Text(L("还没有待办，先加一条吧"))
                        .font(.system(size: 9.5 * s))
                        .foregroundColor(.white.opacity(0.3))
                }
                Spacer(minLength: 0)
            } else {
                // 列表以前挂在 ScrollView 里：行画得出来，点击却常常打不中
                // （ScrollView 在固定高的父容器里拿不到可靠命中区）。待办面板本来就只装
                // 十来条，直接铺 VStack，多出来的部分自己滚动由系统列表替代不合适，
                // 这里改成「最多显示 8 条 + 剩余条数」，点哪条都能立刻响应。
                VStack(spacing: 4 * s) {
                    ForEach(Array(model.todos.prefix(8))) { item in
                        todoRow(item)
                    }
                    if model.todos.count > 8 {
                        Text("还有 \(model.todos.count - 8) 项，先完成上面的")
                            .font(.system(size: 8.5 * s))
                            .foregroundColor(.white.opacity(0.3))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 8 * s)
                            .padding(.top, 2 * s)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .layoutPriority(1)
            }

            HStack(spacing: 6 * s) {
                let doneCount = model.todos.filter { $0.done }.count
                Text("共 \(model.todos.count) 项 · 完成 \(doneCount) 项")
                    .font(.system(size: 8.5 * s))
                    .foregroundColor(.white.opacity(0.4))
                Spacer()
                if doneCount > 0 {
                    Button { model.clearDoneTodos() } label: {
                        Text(L("清除已完成"))
                            .font(.system(size: 8.5 * s, weight: .medium))
                            .foregroundColor(.white.opacity(0.8))
                            .padding(.horizontal, 8 * s)
                            .padding(.vertical, 4 * s)
                            .background(Capsule().fill(Tokens.S.sunken))
                    }
                    .buttonStyle(.plain)
                }
            }

            // 内容少的时候别整块居中：输入行顶着面板上沿，留白放到下面
            Spacer(minLength: 0)
        }
    }

    private func todoRow(_ item: TodoItem) -> some View {
        HStack(spacing: 7 * s) {
            // 勾选行：以前只有 13pt 的小圆圈是按钮，落在 ScrollView 里命中区又小，
            // 点在圆圈上也常常打不中。现在「圆圈 + 标题」整段都能点，命中区大得多。
            HStack(spacing: 7 * s) {
                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13 * s))
                    .foregroundColor(item.done
                                     ? Color(red: 0.45, green: 0.75, blue: 1.0)
                                     : .white.opacity(0.45))

                Text(item.title)
                    .font(.system(size: 10.5 * s, weight: .medium))
                    .foregroundColor(item.done ? .white.opacity(0.46) : .white.opacity(0.85))
                    .strikethrough(item.done, color: .white.opacity(0.3))
                    .lineLimit(2)
            }
            .contentShape(Rectangle())
            .onTapGesture { model.toggleTodo(item) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(item.done ? [.isButton, .isSelected] : [.isButton])
            .accessibilityLabel(item.title)
            .accessibilityAction { model.toggleTodo(item) }

            Spacer(minLength: 0)

            Button { model.deleteTodo(item) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.36))
                    .frame(width: 18 * s, height: 18 * s)
            }
            .buttonStyle(.plain)
            .help("删除")
        }
        .padding(.horizontal, 8 * s)
        .padding(.vertical, 5 * s)
        .background(
            RoundedRectangle(cornerRadius: 9 * s, style: .continuous)
                .fill(Color.white.opacity(0.04))
        )
    }
}

// MARK: - 速记（自动保存的常驻草稿）

struct NotesPanel: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    var body: some View {
        VStack(spacing: 7 * s) {
            HStack(spacing: 5 * s) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 10 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.55))
                Text(L("速记 · 自动保存"))
                    .font(.system(size: 9.5 * s, weight: .medium))
                    .foregroundColor(.white.opacity(0.55))
                Spacer()
                if !model.scratchpad.isEmpty {
                    Button { model.updateScratchpad("") } label: {
                        Text(L("清空"))
                            .font(.system(size: 8.5 * s))
                            .foregroundColor(.white.opacity(0.5))
                    }
                    .buttonStyle(.plain)
                }
            }

            TextEditor(text: Binding(
                get: { model.scratchpad },
                set: { model.updateScratchpad($0) }
            ))
            .font(.system(size: 10.5 * s))
            .foregroundColor(.white.opacity(0.9))
            .scrollContentBackground(.hidden)
            .padding(8 * s)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: Tokens.R.card * s, style: .continuous)
                    .fill(Color.white.opacity(0.04))
            )

            Text("\(model.scratchpad.count) 字")
                .font(.system(size: 8 * s))
                .foregroundColor(.white.opacity(0.32))
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

// MARK: - 摄像头镜子

struct CameraMirrorView: View {
    @ObservedObject var model: IslandModel
    private var s: CGFloat { model.screenScale }

    var body: some View {
        VStack(spacing: 8 * s) {
            HStack(spacing: 5 * s) {
                Image(systemName: "camera.fill")
                    .font(.system(size: 10 * s, weight: .semibold))
                    .foregroundColor(.white.opacity(0.6))
                Text(L("镜子"))
                    .font(.system(size: 9.5 * s, weight: .medium))
                    .foregroundColor(.white.opacity(0.6))
                Spacer()
                Button { model.closeCameraMirror() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13 * s))
                        .foregroundColor(.white.opacity(0.55))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12 * s)
            .padding(.top, 10 * s)

            ZStack {
                CameraPreview(
                    onDenied: { model.cameraDenied = true },
                    onAuthStarted: { model.cameraAuthInFlight = true },
                    onAuthFinished: { model.cameraAuthInFlight = false }
                )
                .clipShape(RoundedRectangle(cornerRadius: 12 * s, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12 * s, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.25), lineWidth: 1)
                )

                if model.cameraDenied {
                    deniedOverlay
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 12 * s)
            .padding(.bottom, 12 * s)
        }
        // 整块不透明黑底：岛体底部本就是渐隐透明，避免后面的窗口透进来
        .background(Color.black)
    }

    private var deniedOverlay: some View {
        VStack(spacing: 6 * s) {
            Image(systemName: "camera.metering.unknown")
                .font(.system(size: 20 * s))
                .foregroundColor(.white.opacity(0.5))
            Text(L("无法使用摄像头"))
                .font(.system(size: 11 * s, weight: .semibold))
                .foregroundColor(.white.opacity(0.85))
            Text(L("请在系统设置里允许灵动岛访问摄像头"))
                .font(.system(size: 9 * s))
                .foregroundColor(.white.opacity(0.5))
            Button { model.openCameraPrivacySettings() } label: {
                Text(L("打开隐私设置"))
                    .font(.system(size: 9.5 * s, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12 * s)
                    .padding(.vertical, 5 * s)
                    .background(Capsule().fill(Color(red: 0.18, green: 0.4, blue: 0.7)))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.92))
        .clipShape(RoundedRectangle(cornerRadius: 12 * s, style: .continuous))
    }
}

struct CameraPreview: NSViewRepresentable {
    var onDenied: () -> Void
    var onAuthStarted: () -> Void
    var onAuthFinished: () -> Void

    func makeNSView(context: Context) -> CameraPreviewView {
        let v = CameraPreviewView()
        v.onDenied = onDenied
        v.onAuthStarted = onAuthStarted
        v.onAuthFinished = onAuthFinished
        v.start()
        return v
    }

    func updateNSView(_ nsView: CameraPreviewView, context: Context) {}

    static func dismantleNSView(_ nsView: CameraPreviewView, coordinator: ()) {
        nsView.stop()
    }
}

final class CameraPreviewView: NSView {
    private let session = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var configured = false
    var onDenied: (() -> Void)?
    var onAuthStarted: (() -> Void)?
    var onAuthFinished: (() -> Void)?

    override init(frame frameRect: NSRect) {
        let p = AVCaptureVideoPreviewLayer(session: session)
        p.videoGravity = .resizeAspectFill
        p.backgroundColor = NSColor.black.cgColor
        super.init(frame: frameRect)
        layer = p
        wantsLayer = true
        previewLayer = p
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        previewLayer?.frame = bounds
    }

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndRun()
        case .notDetermined:
            onAuthStarted?()
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    self.onAuthFinished?()
                    if granted { self.configureAndRun() }
                    else { self.onDenied?() }
                }
            }
        case .denied, .restricted:
            onDenied?()
        @unknown default:
            onDenied?()
        }
    }

    private func configureAndRun() {
        guard !configured,
              let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)
        configured = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.startRunning()
        }
    }

    func stop() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.stopRunning()
        }
    }
}
