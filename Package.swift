// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CapgoCapacitorScreenRecorder",
    platforms: [.iOS(.v16)],
    products: [
        .library(
            name: "CapgoCapacitorScreenRecorder",
            targets: ["ScreenRecorderPlugin"])
    ],
    dependencies: [
        .package(url: "https://github.com/ionic-team/capacitor.git", from: "9.0.0")
    ],
    targets: [
        .target(
            name: "ScreenRecorderPlugin",
            dependencies: [
                .product(name: "Capacitor", package: "capacitor")
            ],
            path: "ios/Sources/ScreenRecorderPlugin"),
        .testTarget(
            name: "ScreenRecorderPluginTests",
            dependencies: ["ScreenRecorderPlugin"],
            path: "ios/Tests/ScreenRecorderPluginTests")
    ]
)
