// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "StreamGuard",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "StreamGuardDaemon", targets: ["StreamGuardDaemon"]),
        .executable(name: "StreamGuard", targets: ["StreamGuardApp"]),
    ],
    targets: [
        .target(
            name: "StreamGuardShared",
            path: "Sources/StreamGuardShared"
        ),
        // The background daemon — runs as root via LaunchDaemon, owns port 53
        .executableTarget(
            name: "StreamGuardDaemon",
            dependencies: ["StreamGuardShared"],
            path: "Sources/StreamGuardDaemon"
        ),
        // The SwiftUI menu-bar app — talks to the daemon via Unix socket
        .executableTarget(
            name: "StreamGuardApp",
            dependencies: ["StreamGuardShared"],
            path: "Sources/StreamGuardApp",
            swiftSettings: [
                .unsafeFlags(["-parse-as-library"])
            ]
        ),
    ]
)
