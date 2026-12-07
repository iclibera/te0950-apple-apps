// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TE0950Core",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "TE0950Core", targets: ["TE0950Core"])],
    targets: [
        .target(name: "TE0950Core", path: "Sources/Core"),
        .executableTarget(name: "DirectProbe", dependencies: ["TE0950Core"], path: "Tests/DirectProbe"),
        .executableTarget(name: "TransportProbe", dependencies: ["TE0950Core"], path: "Tests/Probe"),
        .testTarget(name: "TE0950CoreTests", dependencies: ["TE0950Core"], path: "Tests/CoreTests")
    ]
)
