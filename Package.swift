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
    ]
    : []

let mlxProducts: [Product] =
    mlxIsAvailableOnThisHost
    ? [
        .library(
            name: "AIKitMLX",
            targets: ["AIKitMLX"]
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
    ]
    : []

let package = Package(
    name: "AIKit",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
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
    ] + mlxProducts,
    dependencies: [
        .package(url: "https://github.com/obyw-one/NetKit.git", from: "3.3.0"),
        .package(url: "https://github.com/obyw-one/CoreKit.git", from: "0.21.0"),
        .package(url: "https://github.com/obyw-one/SwiftMCP.git", from: "0.8.0"),
        // swift-log — the three CLI providers log their attempts and fallbacks.
        .package(url: "https://github.com/apple/swift-log.git", from: "1.17.2"),
        .package(url: "https://github.com/shikki-io/ShellKit", from: "0.14.0"),
        .package(url: "https://github.com/LebJe/TOMLKit.git", from: "0.6.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "4.5.2"),
    ] + mlxDependencies,
    targets: [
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
