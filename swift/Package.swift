// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PricingKit",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "PricingKit", resources: [.process("Resources")]),
    ]
)
