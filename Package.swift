// swift-tools-version: 6.0
import PackageDescription

var products: [Product] = [
    .library(name: "LimitsCore", targets: ["LimitsCore"]),
]
var targets: [Target] = [
    .target(name: "LimitsCore"),
    .testTarget(name: "LimitsCoreTests", dependencies: ["LimitsCore"]),
]

// The app needs AppKit, SwiftUI and WebKit. The core has no such dependency,
// so its tests also run on Linux.
#if os(macOS)
products.append(.executable(name: "Limits", targets: ["Limits"]))
targets.append(.executableTarget(name: "Limits", dependencies: ["LimitsCore"]))
targets.append(.testTarget(name: "LimitsTests", dependencies: ["Limits", "LimitsCore"]))
#endif

let package = Package(
    name: "Limits",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets
)
