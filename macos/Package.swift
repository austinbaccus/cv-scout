// swift-tools-version: 6.1
import PackageDescription

let grdb = Target.Dependency.product(name: "GRDB", package: "GRDB.swift")

let package = Package(
    name: "CVScout",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.0.0"),
        .package(url: "https://github.com/weichsel/ZIPFoundation", from: "0.9.19"),
    ],
    targets: [
        // Records and rules. No interface code, so it can be tested alone, also on Linux.
        .target(name: "CVScoutCore", dependencies: [grdb, "ZIPFoundation"]),
        // Step 1: reads the job sites that have a public feed.
        .target(name: "JobFinder", dependencies: ["CVScoutCore", "ZIPFoundation"]),
        // The code half of step 2: checks what an agent wrote for a resume, and makes the PDF.
        .target(name: "ResumeMaker", dependencies: ["CVScoutCore"]),
        // Fills a data folder with made-up data, to try the app with.
        .executableTarget(name: "ScoutTool", dependencies: ["CVScoutCore"]),
        .testTarget(name: "CVScoutCoreTests", dependencies: ["CVScoutCore"]),
        .testTarget(name: "JobFinderTests", dependencies: ["JobFinder", "CVScoutCore", "ZIPFoundation"]),
        .testTarget(name: "ResumeMakerTests", dependencies: ["ResumeMaker", "CVScoutCore"]),
    ]
)

// SwiftUI only exists on a Mac.
#if os(macOS)
package.targets.append(.executableTarget(name: "CVScout", dependencies: ["CVScoutCore", "JobFinder", "ResumeMaker", grdb]))
#endif
