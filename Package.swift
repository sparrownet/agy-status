// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgyStatus",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "AgyStatus", targets: ["AgyStatus"]),
        .executable(name: "agy-status-hook", targets: ["AgyStatusHook"]),
    ],
    targets: [
        .target(
            name: "AgyStatusCore",
            path: "Sources/AgyStatusCore"
        ),
        .executableTarget(
            name: "AgyStatusHook",
            dependencies: ["AgyStatusCore"],
            path: "Sources/AgyStatusHook"
        ),
        .executableTarget(
            name: "AgyStatus",
            dependencies: ["AgyStatusCore"],
            path: "Sources/AgyStatus"
        ),
    ]
)
