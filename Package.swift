// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "QingShu",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "QingShu", targets: ["QingShu"])],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0")
    ],
    targets: [
        .target(name: "CoreKit", path: "CoreKit"),
        .executableTarget(
            name: "QingShu",
            dependencies: [
                "CoreKit",
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "App"
        ),
        .executableTarget(name: "CoreChecks", dependencies: ["CoreKit"], path: "Tests/CoreTests")
    ]
)
