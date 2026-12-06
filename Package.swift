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
        .package(url: "https://github.com/obyw-one/CoreKit.git", from: "0.18.0"),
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
