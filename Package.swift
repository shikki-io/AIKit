// swift-tools-version: 6.0

import PackageDescription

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
        .package(url: "https://github.com/obyw-one/BackendKit.git", from: "0.2.0"),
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
            ]
        ),
        .testTarget(
            name: "AIKitMLXTests",
            dependencies: [
                "AIKitMLX",
                "AIKit",
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "CoreKitTestSupport", package: "CoreKit"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
            ]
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
            ]
        ),
        .testTarget(
            name: "AIKitVisionTests",
            dependencies: ["AIKitVision"]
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
        .library(
            name: "AIKitImageCompare",
            targets: ["AIKitImageCompare"]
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
        .target(name: "AIKitImageCompare"),
        .testTarget(
            name: "AIKitImageCompareTests",
            dependencies: ["AIKitImageCompare"]
        ),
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
            ]
        ),
        .target(
            name: "AIKitTestSupport",
            dependencies: [
                "AIKit",
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "Logging", package: "swift-log"),
            ]
        ),
        .executableTarget(
            name: "public-api-render",
            dependencies: [.product(name: "CoreKit", package: "CoreKit")]
        ),
        .testTarget(
            name: "AIKitLiveTests",
            dependencies: [
                "AIKit",
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "CoreKitTestSupport", package: "CoreKit"),
            ]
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
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "AIKitPublicSurfaceTests",
            dependencies: [
                "AIKit",
                "AIKitTestSupport",
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "CoreKitTestSupport", package: "CoreKit"),
                .product(name: "ShellKit", package: "ShellKit", condition: .when(platforms: [.macOS, .linux])),
            ]
        ),
    ] + mlxTargets
)
