import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

if CommandLine.arguments.contains("--battery-demo") {
    MainActor.assumeIsolated {
        BatteryDemoMode.run()
    }
    exit(0)
}

if let index = CommandLine.arguments.firstIndex(of: "--preview-chat") {
    let output = CommandLine.arguments.count > index + 1
        ? CommandLine.arguments[index + 1]
        : "/tmp/island-chat.png"
    MainActor.assumeIsolated {
        ChatPreviewMode.run(outputPath: output)
    }
    print("chat preview written to \(output)")
    exit(0)
}

if let index = CommandLine.arguments.firstIndex(of: "--preview-workbench") {
    let output = CommandLine.arguments.count > index + 1
        ? CommandLine.arguments[index + 1]
        : "/tmp/island-workbench.png"
    let mode = CommandLine.arguments.count > index + 2
        ? CommandLine.arguments[index + 2] : "op"
    MainActor.assumeIsolated {
        WorkbenchPreviewMode.run(outputPath: output, mode: mode)
    }
    print("workbench preview written to \(output)")
    exit(0)
}

if let index = CommandLine.arguments.firstIndex(of: "--progress-seq") {
    let a = CommandLine.arguments
    let dir = a.count > index + 1 ? a[index + 1] : "/tmp/island-seq"
    let frames = a.count > index + 2 ? (Int(a[index + 2]) ?? 300) : 300
    let fps = a.count > index + 3 ? (Double(a[index + 3]) ?? 30) : 30
    MainActor.assumeIsolated {
        ProgressSeqMode.run(dir: dir, frames: frames, fps: fps)
    }
    exit(0)
}

if let index = CommandLine.arguments.firstIndex(of: "--snapshot") {
    let output = CommandLine.arguments.count > index + 1
        ? CommandLine.arguments[index + 1]
        : "/tmp/island-preview.png"
    MainActor.assumeIsolated {
        SnapshotMode.run(outputPath: output)
    }
    print("snapshot written to \(output)")
    exit(0)
}

if let index = CommandLine.arguments.firstIndex(of: "--settings-shot") {
    let path = CommandLine.arguments.count > index + 1
        ? CommandLine.arguments[index + 1]
        : "/tmp/island-settings.png"
    let section = CommandLine.arguments.count > index + 2
        ? CommandLine.arguments[index + 2]
        : "cloudAI"
    MainActor.assumeIsolated {
        SettingsShotMode.run(section: section, outputPath: path)
    }
    exit(0)
}

if CommandLine.arguments.contains("--probe-live") {
    print(LiveActivityCenter.probeDescription())
    exit(0)
}

if CommandLine.arguments.contains("--probe") {
    MainActor.assumeIsolated {
        let probe = AppDelegate()
        probe.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        print(probe.probeDescription)
    }
    exit(0)
}

let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
