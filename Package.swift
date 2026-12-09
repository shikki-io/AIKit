// swift-tools-version: 6.2

import PackageDescription

// BR-62-01/02/04 of spec 4179a346 (the fleet moves to Swift 6.2).
//
// ONE list, applied to EVERY target in this package, so "approachable
// concurrency is on" is a property of the manifest rather than something each
// target remembers. `Swift62ManifestRatchetTests` reads this file and fails if
// a target is declared without it.
//
//  * NonisolatedNonsendingByDefault (SE-0461) — a nonisolated async function
//    runs on its CALLER's actor instead of hopping to the generic executor.
//    Under 6.0 semantics every such function hopped, which is why BR-62-03
//    exists: a function that MUST leave the caller now has to say so with
//    @concurrent.
//  * InferIsolatedConformances (SE-0470) — a global-actor-isolated type's
//    protocol conformances are inferred isolated to that actor.
//
// No `defaultIsolation` here, and that is BR-62-04, not an omission: AIKit is a
// KIT, so it stays nonisolated by default. Only app UI modules take
// `.defaultIsolation(MainActor.self)`.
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
        .package(url: "https://github.com/obyw-one/NetKit.git", from: "3.2.0"),
        .package(url: "https://github.com/obyw-one/CoreKit.git", from: "0.19.0"),
        // swift-log — the three CLI providers log their attempts and fallbacks.
        .package(url: "https://github.com/apple/swift-log.git", from: "1.17.2"),
        .package(url: "https://github.com/shikki-io/ShellKit", from: "0.11.0"),
        .package(url: "https://github.com/LebJe/TOMLKit.git", from: "0.6.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "4.5.2"),
    ] + mlxDependencies,
    targets: [
        .target(
            name: "AIKit",
            dependencies: [
                .product(name: "NetKit", package: "NetKit"),
                .product(name: "CoreKit", package: "CoreKit"),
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
