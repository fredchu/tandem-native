// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TandemKit",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [.library(name: "TandemKit", targets: ["TandemKit"])],
    targets: [
        .target(name: "TandemKit"),
        .testTarget(name: "TandemKitTests", dependencies: ["TandemKit"]),
    ]
)
