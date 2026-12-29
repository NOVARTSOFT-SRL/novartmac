// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Backup2iCloud",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "SyncEngine"),
        .target(name: "AppSound"),
        .executableTarget(name: "Backup2iCloud", dependencies: ["SyncEngine", "AppSound"]),
        .testTarget(name: "SyncEngineTests", dependencies: ["SyncEngine", "AppSound"]),
    ]
)
