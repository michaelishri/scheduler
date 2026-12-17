// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Scheduler",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "SchedulerCore", targets: ["SchedulerCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.4.0"),
    ],
    targets: [
        .target(
            name: "SchedulerCore",
            dependencies: [.product(name: "Yams", package: "Yams")]
        ),
        .testTarget(
            name: "SchedulerCoreTests",
            dependencies: ["SchedulerCore"]
        ),
    ]
)
