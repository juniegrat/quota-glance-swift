// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "QuotaGlance",
    platforms: [
        .macOS(.v15),
        // QuotaCore is shared with the iOS companion. The executable targets below are macOS-only
        // and are simply never built for iOS.
        .iOS(.v18),
    ],
    products: [
        .library(name: "QuotaCore", targets: ["QuotaCore"]),
        .executable(name: "QuotaGlance", targets: ["QuotaGlance"]),
        .executable(name: "quota-glance", targets: ["QuotaGlanceCLI"]),
        .executable(name: "QuotaGlanceStatusBridge", targets: ["ClaudeStatusBridge"]),
    ],
    targets: [
        .target(
            name: "QuotaCore",
            linkerSettings: [
                .linkedFramework("Security"),
            ]
        ),
        .executableTarget(
            name: "QuotaGlance",
            dependencies: ["QuotaCore"],
            resources: [
                .process("Resources"),
            ]
        ),
        .executableTarget(
            name: "QuotaGlanceCLI",
            dependencies: ["QuotaCore"]
        ),
        .executableTarget(
            name: "ClaudeStatusBridge",
            dependencies: ["QuotaCore"]
        ),
        .testTarget(
            name: "QuotaCoreTests",
            dependencies: ["QuotaCore", "QuotaGlance", "ClaudeStatusBridge"],
            resources: [
                .process("Fixtures"),
            ]
        ),
    ]
)
