// swift-tools-version: 6.2

import PackageDescription

/// Approachable concurrency, applied to every target.
/// - `NonisolatedNonsendingByDefault`: a nonisolated async function runs on its caller's actor.
/// - `InferIsolatedConformances`: a global-actor-isolated type's conformances are inferred isolated.
let swift62Settings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

#if canImport(Darwin)
    let mlxIsAvailableOnThisHost = true
#else
    let mlxIsAvailableOnThisHost = false
#endif

let mlxDependencies: [Package.Dependency] =
    mlxIsAvailableOnThisHost
    ? [
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", from: "3.33.0"),
        .package(url: "https://github.com/ml-explore/mlx-swift", from: "0.33.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", from: "1.4.0"),
        .package(url: "https://github.com/obyw-one/BackendKit.git", from: "0.3.0"),
    ]
    : []

let mlxProducts: [Product] =
    mlxIsAvailableOnThisHost
    ? [
        .library(
            name: "AIKitMLX",
            targets: ["AIKitMLX"]
        ),
        .library(
            name: "AIKitVision",
            targets: ["AIKitVision"]
        ),
    ]
    : []

let mlxTargets: [Target] =
    mlxIsAvailableOnThisHost
    ? [
        .target(
            name: "AIKitMLX",
            dependencies: [
                "AIKit",
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ],
            swiftSettings: swift62Settings
        ),
        .target(
            name: "AIKitConsumer",
            dependencies: ["AIKit", .product(name: "CoreKit", package: "CoreKit")],
            path: "Sources/AIKitConsumer",
            swiftSettings: swift62Settings
        ),
        .testTarget(
            name: "AIKitMLXTests",
            dependencies: [
                "AIKitMLX",
                "AIKit",
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "CoreKitTestSupport", package: "CoreKit"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
            ],
            swiftSettings: swift62Settings
        ),
        .target(
            name: "AIKitVision",
            dependencies: [
                "AIKit",
                "AIKitImageCompare",
                .product(name: "BackendKitSQLite", package: "BackendKit"),
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXRandom", package: "mlx-swift"),
            ],
            swiftSettings: swift62Settings
        ),
        .target(
            name: "AIKitVisionTestSupport",
            swiftSettings: swift62Settings
        ),
        .testTarget(
            name: "AIKitVisionTests",
            dependencies: ["AIKitVision", "AIKitVisionTestSupport"],
            swiftSettings: swift62Settings
        ),
        .testTarget(
            name: "AIKitVisionBenchmarkTests",
            dependencies: ["AIKitVision", "AIKitVisionTestSupport"],
            swiftSettings: swift62Settings
        ),
    ]
    : []

let package = Package(
    name: "AIKit",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
        .tvOS(.v18),
        .visionOS(.v2),
    ],
    products: [
        .library(
            name: "AIKit",
            targets: ["AIKit"]
        ),
        .library(
            name: "AIKitTestSupport",
            targets: ["AIKitTestSupport"]
        ),
        .library(
            name: "AIKitAgentRunner",
            targets: ["AIKitAgentRunner"]
        ),
        .library(
            name: "AIKitImageCompare",
            targets: ["AIKitImageCompare"]
        ),
    ] + mlxProducts,
    dependencies: [
        .package(url: "https://github.com/obyw-one/NetKit.git", from: "3.5.0"),
        .package(url: "https://github.com/obyw-one/CoreKit.git", from: "0.25.0"),
        .package(url: "https://github.com/obyw-one/SwiftMCP.git", from: "0.20.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.17.2"),
        .package(url: "https://github.com/shikki-io/ShellKit", from: "0.20.0"),
        .package(url: "https://github.com/LebJe/TOMLKit.git", from: "0.6.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "4.5.2"),
    ] + mlxDependencies,
    targets: [
        .target(
            name: "AIKitImageCompare",
            swiftSettings: swift62Settings
        ),
        .target(
            name: "AIKitAgentRunner",
            dependencies: [
                "AIKit",
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "SwiftMCPCore", package: "SwiftMCP"),
            ],
            swiftSettings: swift62Settings
        ),
        .testTarget(
            name: "AIKitAgentRunnerTests",
            dependencies: [
                "AIKitAgentRunner",
                "AIKit",
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "SwiftMCPCore", package: "SwiftMCP"),
            ],
            swiftSettings: swift62Settings
        ),
        .testTarget(
            name: "AIKitImageCompareTests",
            dependencies: ["AIKitImageCompare"],
            swiftSettings: swift62Settings
        ),
        .target(
            name: "AIKit",
            dependencies: [
                .product(name: "NetKit", package: "NetKit"),
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "SwiftMCPCore", package: "SwiftMCP"),
                .product(name: "TOMLKit", package: "TOMLKit"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "ShellKit", package: "ShellKit", condition: .when(platforms: [.macOS, .linux])),
                .product(
                    name: "Crypto",
                    package: "swift-crypto",
                    condition: .when(platforms: [.linux, .android, .windows, .wasi])
                ),
            ],
            swiftSettings: swift62Settings
        ),
        .target(
            name: "AIKitTestSupport",
            dependencies: [
                "AIKit",
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "Logging", package: "swift-log"),
            ],
            swiftSettings: swift62Settings
        ),
        .executableTarget(
            name: "public-api-render",
            dependencies: [.product(name: "CoreKit", package: "CoreKit")],
            swiftSettings: swift62Settings
        ),
        .testTarget(
            name: "AIKitLiveTests",
            dependencies: [
                "AIKit",
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "CoreKitTestSupport", package: "CoreKit"),
            ],
            swiftSettings: swift62Settings
        ),
        .testTarget(
            name: "AIKitTests",
            dependencies: [
                "AIKit",
                "AIKitTestSupport",
                .product(name: "NetKit", package: "NetKit"),
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "SwiftMCPCore", package: "SwiftMCP"),
                .product(name: "CoreKitTestSupport", package: "CoreKit"),
                .product(name: "TOMLKit", package: "TOMLKit"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "ShellKit", package: "ShellKit", condition: .when(platforms: [.macOS, .linux])),
                .product(
                    name: "Crypto",
                    package: "swift-crypto",
                    condition: .when(platforms: [.linux, .android, .windows, .wasi])
                ),
            ],
            resources: [.copy("Fixtures")],
            swiftSettings: swift62Settings
        ),
        .testTarget(
            name: "AIKitPublicSurfaceTests",
            dependencies: [
                "AIKit",
                "AIKitTestSupport",
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "CoreKitTestSupport", package: "CoreKit"),
                .product(name: "ShellKit", package: "ShellKit", condition: .when(platforms: [.macOS, .linux])),
            ],
            swiftSettings: swift62Settings
        ),
    ] + mlxTargets
)
