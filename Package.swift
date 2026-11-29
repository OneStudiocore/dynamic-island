// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DynamicIsland",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "DynamicIsland",
            path: "src",
            exclude: ["Info.plist"]
        )
    ]
)
