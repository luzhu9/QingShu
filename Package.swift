// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "QingShu",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "QingShu", targets: ["QingShu"])],
    targets: [
        .target(name: "CoreKit", path: "CoreKit"),
        .executableTarget(name: "QingShu", dependencies: ["CoreKit"], path: "App"),
        .executableTarget(name: "CoreChecks", dependencies: ["CoreKit"], path: "Tests/CoreTests")
    ]
)
