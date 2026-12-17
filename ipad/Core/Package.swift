// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PhononCore",
    platforms: [.iOS("18.0"), .macOS(.v14)],
    products: [.library(name: "ReaderCore", targets: ["ReaderCore"])],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.21"),
        .package(url: "https://github.com/scinfu/SwiftSoup.git", exact: "2.15.0")
    ],
    targets: [
        .target(name: "ReaderCore", dependencies: ["SwiftSoup", .product(name: "ZIPFoundation", package: "ZIPFoundation")]),
        .testTarget(name: "ReaderCoreTests", dependencies: ["ReaderCore", .product(name: "ZIPFoundation", package: "ZIPFoundation")])
    ]
)
