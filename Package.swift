// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DynamicIsland",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "DynamicIsland",
            path: "src",
            // Info.plist 由 build.sh 处理；tts_worker.py 由 build.sh 拷进 Resources，
            // 都不参与 SwiftPM 编译，显式排除以免每次构建报 unhandled file 警告。
            exclude: ["Info.plist", "Services/tts_worker.py"]
        )
    ]
)
