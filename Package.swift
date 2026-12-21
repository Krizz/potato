// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "potato",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "potato",
            path: "Sources/Overdive",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "potatoTests",
            dependencies: ["potato"],
            path: "Tests/OverdiveTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
