// swift-tools-version: 6.2
import PackageDescription

let grdb = Target.Dependency.product(name: "GRDB", package: "GRDB.swift")

let package = Package(
    name: "CVScout",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.0.0"),
        .package(url: "https://github.com/weichsel/ZIPFoundation", from: "0.9.19"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk", from: "1.0.0"),
        .package(url: "https://github.com/apple/swift-nio", from: "2.65.0"),
        .package(url: "https://github.com/apple/swift-crypto", "4.0.0"..<"6.0.0"),
    ],
    targets: [
        // Records and rules. No interface code, so it can be tested alone, also on Linux.
        .target(name: "CVScoutCore", dependencies: [grdb, "ZIPFoundation"]),
        // Step 1: reads the job sites that have a public feed.
        .target(name: "JobFinder", dependencies: ["CVScoutCore", "ZIPFoundation"]),
        // The code half of step 2: checks what an agent wrote for a resume, and makes the PDF.
        .target(name: "ResumeMaker", dependencies: ["CVScoutCore"]),
        // How agents reach all of it: an MCP server, and the small web server in front of it.
        .target(
            name: "AgentServer",
            dependencies: [
                "CVScoutCore",
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
            ]),
        // Replaces the app with a newer release.
        .target(name: "Updater", dependencies: [.product(name: "Crypto", package: "swift-crypto")]),
        // Fills a data folder with made-up data, to try the app with.
        .executableTarget(name: "ScoutTool", dependencies: ["CVScoutCore", "AgentServer"]),
        .testTarget(name: "CVScoutCoreTests", dependencies: ["CVScoutCore"]),
        .testTarget(name: "JobFinderTests", dependencies: ["JobFinder", "CVScoutCore", "ZIPFoundation"]),
        .testTarget(name: "ResumeMakerTests", dependencies: ["ResumeMaker", "CVScoutCore"]),
        .testTarget(name: "AgentServerTests", dependencies: ["AgentServer", "CVScoutCore"]),
        .testTarget(name: "UpdaterTests", dependencies: ["Updater"]),
    ]
)

// SwiftUI only exists on a Mac.
#if os(macOS)
package.targets.append(
    .executableTarget(name: "CVScout", dependencies: ["CVScoutCore", "JobFinder", "ResumeMaker", "AgentServer", "Updater", grdb]))
#endif
