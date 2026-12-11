// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BangumiSDK",
    platforms: [
        .iOS("15.4"),
        .macOS(.v12)
    ],
    products: [
        .library(name: "BangumiSDK", targets: ["BangumiSDK"])
    ],
    targets: [
        .target(name: "BangumiSDK"),
        .testTarget(name: "BangumiSDKTests", dependencies: ["BangumiSDK"])
    ]
)
