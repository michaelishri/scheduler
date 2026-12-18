// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Scheduler",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "SchedulerCore", targets: ["SchedulerCore"]),
        .library(name: "SchedulerMCP", targets: ["SchedulerMCP"]),
        .library(name: "SchedulerControl", targets: ["SchedulerControl"]),
        .library(name: "SchedulerTUI", targets: ["SchedulerTUI"]),
        .executable(name: "scheduler-mcp", targets: ["scheduler-mcp"]),
        .executable(name: "scheduler-tui", targets: ["scheduler-tui"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.4.0"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "1.0.0"),
    ],
    targets: [
        .target(
            name: "SchedulerCore",
            dependencies: [.product(name: "Yams", package: "Yams")]
        ),
        // The MCP server: Scheduler's jobs and groups as tools for agents.
        .target(
            name: "SchedulerMCP",
            dependencies: ["SchedulerCore", .product(name: "MCP", package: "swift-sdk")]
        ),
        // How copies of Scheduler work together: one runs the jobs, the others are its clients.
        .target(name: "SchedulerControl", dependencies: ["SchedulerCore"]),
        // The terminal version of Scheduler.
        .target(name: "SchedulerTUI", dependencies: ["SchedulerCore", "SchedulerControl", "SchedulerMCP"]),
        // The command an MCP client launches: it joins the client to the running app.
        .executableTarget(name: "scheduler-mcp", dependencies: ["SchedulerCore"]),
        // The command people type: `scheduler`. Named apart from the app, whose file is "Scheduler".
        .executableTarget(name: "scheduler-tui", dependencies: ["SchedulerTUI", "SchedulerControl", "SchedulerCore"]),
        .testTarget(
            name: "SchedulerCoreTests",
            dependencies: ["SchedulerCore"]
        ),
        .testTarget(
            name: "SchedulerControlTests",
            dependencies: ["SchedulerControl", "SchedulerCore"]
        ),
        .testTarget(
            name: "SchedulerTUITests",
            dependencies: ["SchedulerTUI", "SchedulerControl", "SchedulerCore", "SchedulerMCP"]
        ),
        .testTarget(
            name: "SchedulerMCPTests",
            // The command is listed so that it is built before these tests, which run it.
            dependencies: ["SchedulerMCP", "SchedulerCore", "scheduler-mcp", .product(name: "MCP", package: "swift-sdk")]
        ),
    ]
)
