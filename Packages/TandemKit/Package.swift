// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TandemKit",
    platforms: [.iOS("26.0"), .macOS("26.0"), .visionOS("26.0")],
    products: [.library(name: "TandemKit", targets: ["TandemKit"])],
    dependencies: [.package(url: "https://github.com/groue/GRDB.swift.git", from: "7.8.0")],
    targets: [
        .target(name: "TandemKit", dependencies: [.product(name: "GRDB", package: "GRDB.swift")], resources: [.copy("Reader")]),
        .testTarget(name: "TandemKitTests", dependencies: ["TandemKit"]),
    ]
)
