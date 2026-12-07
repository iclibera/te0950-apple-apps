// swift-tools-version: 5.10
import PackageDescription
let package = Package(name: "VersalChat", platforms: [.macOS(.v14)], products: [.executable(name: "VersalChat", targets: ["VersalChat"])], targets: [.target(name: "VersalCore"), .executableTarget(name: "VersalChat", dependencies: ["VersalCore"]), .testTarget(name: "VersalAppTests", dependencies: ["VersalChat"]), .testTarget(name: "VersalCoreTests", dependencies: ["VersalCore"], resources: [.copy("Fixtures")])])
