// swift-tools-version: 6.2

import PackageDescription

/// Approachable concurrency, applied to every target.
///
/// - `NonisolatedNonsendingByDefault`: a nonisolated async function runs on its caller's actor instead of hopping to the generic executor, so anything that must leave the caller says `@concurrent`.
/// - `InferIsolatedConformances`: a global-actor-isolated type's protocol conformances are inferred isolated to that actor.
///
/// AIKit is a kit, so it sets no `defaultIsolation`; only app UI modules do.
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
        // Vision embeddings (DINOv2, V-JEPA 2, embedding store, battle arena),
        // moved from Irori's `IroriVision`. A THIRD product, not a target inside
        // `AIKitMLX`: it needs only `mlx-swift` (MLX, MLXNN, MLXRandom), so an app
        // that wants on-device LLMs does not link vision code, and one that wants
        // vision does not link mlx-swift-lm or swift-transformers. It does not
        // depend on `AIKit` either, which keeps `AIKit` MLX-free (BR-AIL-14).
        //
        // DECLARED IN THE MLX BLOCK, not beside `AIKit`, and this moved in the
        // restack onto W30's manifest. The original commit put it in the
        // unconditional `products:` list, which was correct against the manifest
        // it was written on — W30 had not yet made the MLX half host-conditional.
        // It is not correct here: this product's target names `mlx-swift`
        // products, and on a non-Apple host `mlxDependencies` is empty, so the
        // package would declare a product whose target depends on a package that
        // is not in the graph. SwiftPM fails to load such a manifest, which would
        // have broken W30's Linux job — the one thing this epic added to prove
        // AIKit builds there.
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
        // WHY: a consumer LINKS the public surface, which is what checks the platform declarations above.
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
        // `MLXVisionBackend` is compiled only under `#if canImport(MLX)`; where
        // MLX is unavailable `VJEPAInference` routes to `ReferenceVisionBackend`
        // (BR-17), so the target's SOURCES build everywhere AIKit does.
        //
        // Its DECLARATION still cannot: it names three `mlx-swift` products, and
        // mlx-swift is in the graph only on an Apple host (see the block at the
        // top of this file). `#if canImport(MLX)` guards a compile; it cannot
        // guard a manifest. So the target sits here with the rest of the MLX
        // half, and the Linux job resolves a graph without it.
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
        // WHY: the floors shikki-chat-mcp and shikki-client already ship, so a client embedding both does not have to raise either.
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
        .package(url: "https://github.com/obyw-one/SwiftMCP.git", from: "0.19.0"),
        // swift-log — the three CLI providers log their attempts and fallbacks.
        .package(url: "https://github.com/apple/swift-log.git", from: "1.17.2"),
        .package(url: "https://github.com/shikki-io/ShellKit", from: "0.19.0"),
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
