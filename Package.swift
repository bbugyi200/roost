// swift-tools-version: 6.0
import PackageDescription

#if os(macOS)
    let platformTargets: [Target] = [
        .target(
            name: "RoostDaemon",
            dependencies: ["RoostCore", "RoostIPC", "RoostService"],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("SystemConfiguration"),
            ]
        ),
        .executableTarget(
            name: "roostd",
            dependencies: ["RoostDaemon", "RoostService"]
        ),
        .executableTarget(
            name: "RoostApp",
            dependencies: ["RoostCore", "RoostIPC", "RoostAppModel"]
        ),
        .testTarget(
            name: "RoostDaemonTests",
            dependencies: ["RoostDaemon"]
        ),
    ]
#else
    let platformTargets: [Target] = []
#endif

let package = Package(
    name: "roost",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(
            url: "https://github.com/apple/swift-argument-parser.git",
            exact: "1.6.1"
        )
    ],
    targets: [
        .target(name: "RoostCore"),
        .target(name: "RoostIPC"),
        .target(name: "RoostAppModel", dependencies: ["RoostCore", "RoostIPC"]),
        .target(
            name: "RoostService",
            dependencies: ["RoostCore", "RoostIPC"]
        ),
        .target(
            name: "RoostCLI",
            dependencies: [
                "RoostCore",
                "RoostIPC",
                .product(
                    name: "ArgumentParser",
                    package: "swift-argument-parser"
                ),
            ]
        ),
        .executableTarget(
            name: "roost",
            dependencies: ["RoostCLI"]
        ),
        .target(
            name: "RoostTestSupport",
            dependencies: ["RoostCore", "RoostIPC", "RoostService"]
        ),
        .executableTarget(
            name: "roost-fakedaemon",
            dependencies: ["RoostTestSupport", "RoostIPC"]
        ),
        .testTarget(
            name: "RoostCoreTests",
            dependencies: ["RoostCore", "RoostTestSupport"]
        ),
        .testTarget(
            name: "RoostIPCTests",
            dependencies: ["RoostIPC", "RoostTestSupport"]
        ),
        .testTarget(
            name: "RoostAppModelTests",
            dependencies: ["RoostAppModel", "RoostCore", "RoostIPC", "RoostTestSupport"],
            exclude: ["Goldens"]
        ),
        .testTarget(
            name: "RoostServiceTests",
            dependencies: ["RoostService", "RoostTestSupport"]
        ),
        .testTarget(
            name: "RoostCLITests",
            dependencies: ["RoostCLI", "RoostCore", "RoostIPC", "RoostTestSupport"],
            exclude: ["Goldens"]
        ),
    ] + platformTargets
)
