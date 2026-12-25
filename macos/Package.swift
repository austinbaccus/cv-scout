// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "CVScout",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.0.0"),
        .package(url: "https://github.com/weichsel/ZIPFoundation", from: "0.9.19"),
    ],
    targets: [
        // Records and rules. No interface code, so it can be tested alone, also on Linux.
        .target(
            name: "CVScoutCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift"), "ZIPFoundation"]
        ),
        .testTarget(name: "CVScoutCoreTests", dependencies: ["CVScoutCore"]),
    ]
)

#if os(macOS)
package.targets.append(
    .executableTarget(
        name: "CVScout",
        dependencies: ["CVScoutCore", .product(name: "GRDB", package: "GRDB.swift")],
        resources: [.copy("Fonts")]
    )
)
#endif
