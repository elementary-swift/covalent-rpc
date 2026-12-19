// swift-tools-version:6.5
import PackageDescription

let package = Package(
    name: "elementary-treasure-hunt",
    platforms: [.macOS(.v27)],
    dependencies: [
        .package(name: "covalent-rpc", path: "../.."),
        .package(url: "https://github.com/elementary-swift/elementary-ui.git", from: "0.10.0"),
        .package(url: "https://github.com/elementary-swift/elementary-flow.git", from: "0.1.0"),
        .package(url: "https://github.com/swiftwasm/JavaScriptKit.git", from: "0.65.0"),
        .package(url: "https://github.com/swiftlang/swift-serialization.git", .upToNextMinor(from: "0.1.1")),
        .package(url: "https://github.com/apple/swift-http-types.git", from: "1.8.0", traits: []),
        .package(url: "https://github.com/awslabs/swift-aws-lambda-runtime.git", from: "3.0.0"),
        .package(url: "https://github.com/awslabs/swift-aws-lambda-events.git", from: "1.5.0"),
    ],
    targets: [
        .target(
            name: "Shared",
            dependencies: [
                .product(name: "CovalentRPC", package: "covalent-rpc"),
                .product(name: "Serialization", package: "swift-serialization"),
            ]
        ),
        .executableTarget(
            name: "WebApp",
            dependencies: [
                "Shared",
                .product(name: "CovalentRPC", package: "covalent-rpc"),
                .product(name: "CovalentRPCFetch", package: "covalent-rpc"),
                .product(name: "ElementaryUI", package: "elementary-ui"),
                .product(name: "ElementaryFlow", package: "elementary-flow"),
                .product(name: "JavaScriptKit", package: "JavaScriptKit"),
                .product(name: "JavaScriptEventLoop", package: "JavaScriptKit"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5),
                .enableExperimentalFeature("Extern"),
                .enableUpcomingFeature("ExistentialAny"),
                .enableExperimentalFeature("SuppressedAssociatedTypesWithDefaults"),
                .treatWarning("EmbeddedRestrictions", as: .warning),
            ]
        ),
        .executableTarget(
            name: "Lambda",
            dependencies: [
                "Shared",
                .product(name: "CovalentRPC", package: "covalent-rpc"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
                .product(name: "AWSLambdaRuntime", package: "swift-aws-lambda-runtime"),
                .product(name: "AWSLambdaEvents", package: "swift-aws-lambda-events"),
            ]
        ),
        .testTarget(
            name: "HuntTests",
            dependencies: [
                "Lambda",
                "Shared",
                .product(name: "CovalentRPC", package: "covalent-rpc"),
            ]
        ),
    ]
)
