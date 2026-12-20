// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AsdaCoreKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "AsdaCoreKit",
            targets: ["AsdaCoreKit"]
        ),
    ],
    targets: [
        .target(
            name: "AsdaCoreKit",
            path: "swift/Sources/AsdaCoreKit"
        ),
        .testTarget(
            name: "AsdaCoreKitTests",
            dependencies: ["AsdaCoreKit"],
            path: "swift/Tests/AsdaCoreKitTests"
        ),
    ]
)
