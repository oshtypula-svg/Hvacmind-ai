// swift-tools-version: 5.10
// HVACMindCore: platform-neutral domain logic shared by the iOS app (and future iPad/macOS targets).
// No UIKit/SwiftUI/SwiftData here, so it is unit-testable with `swift test` on macOS.
import PackageDescription

let package = Package(
    name: "HVACMindCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "HVACMindCore", targets: ["HVACMindCore"]),
    ],
    targets: [
        .target(
            name: "HVACMindCore",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "HVACMindCoreTests",
            dependencies: ["HVACMindCore"]
        ),
    ]
)
