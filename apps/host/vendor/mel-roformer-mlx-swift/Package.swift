// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SwiftSourceSeparation",
    platforms: [.macOS(.v15)],
    products: [
        .library(
            name: "SwiftRoFormer",
            targets: ["SwiftRoFormer"]
        )
    ],
    dependencies: [
        .package(
            url: "https://github.com/ml-explore/mlx-swift.git",
            exact: "0.33.0"
        ),
        .package(
            url: "https://github.com/huggingface/swift-transformers",
            from: "1.1.6"
        ),
    ],
    targets: [
        .target(
            name: "SwiftRoFormer",
            dependencies: [
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXNN", package: "mlx-swift"),
                .product(name: "MLXFFT", package: "mlx-swift"),
                .product(name: "Hub", package: "swift-transformers"),
            ],
            path: "Sources/SwiftRoFormer"
        )
    ]
)
