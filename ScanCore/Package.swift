// swift-tools-version:5.9
import PackageDescription

// Everything about geometry lives here, without ARKit or UIKit, so it can be tested on any machine.
let package = Package(
    name: "ScanCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "ScanCore", targets: ["ScanCore"])],
    targets: [
        .target(name: "ScanCore"),
        .testTarget(name: "ScanCoreTests", dependencies: ["ScanCore"]),
    ]
)
