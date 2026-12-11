// swift-tools-version:6.5
import PackageDescription

let package = Package(
    name: "covalent-rpc",
    platforms: [.macOS(.v27), .iOS(.v27)],
    products: [
        .library(name: "CovalentRPC", targets: ["CovalentRPC"]),
        .library(name: "CovalentRPCFetch", targets: ["CovalentRPCFetch"]),
        .library(name: "CovalentRPCURLSession", targets: ["CovalentRPCURLSession"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-serialization.git", exact: "0.0.1"),
        .package(url: "https://github.com/apple/swift-http-types.git", from: "1.8.0", traits: []),
        .package(url: "https://github.com/swiftwasm/JavaScriptKit.git", from: "0.65.0"),
    ],
    targets: [
        .target(
            name: "CovalentRPC",
            dependencies: [
                .product(name: "HTTPTypes", package: "swift-http-types"),
                .product(name: "NewCodable", package: "swift-serialization"),
            ],
            swiftSettings: [
                .enableExperimentalFeature("Lifetimes"),
                .enableUpcomingFeature("ExistentialAny"),
                .enableUpcomingFeature("InternalImportsByDefault"),
                .enableUpcomingFeature("MemberImportVisibility"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
            ]
        ),
        .target(
            name: "CovalentRPCFetch",
            dependencies: [
                "CovalentRPC",
                .product(name: "HTTPTypes", package: "swift-http-types"),
                .product(name: "JavaScriptKit", package: "JavaScriptKit"),
            ],
            swiftSettings: [
                .enableExperimentalFeature("Extern"),
                .enableExperimentalFeature("Lifetimes"),
                .enableUpcomingFeature("ExistentialAny"),
                .enableUpcomingFeature("InternalImportsByDefault"),
                .enableUpcomingFeature("MemberImportVisibility"),
            ],
            plugins: [
                .plugin(name: "BridgeJS", package: "JavaScriptKit")
            ]
        ),
        .target(
            name: "CovalentRPCURLSession",
            dependencies: [
                "CovalentRPC",
                .product(name: "HTTPTypes", package: "swift-http-types"),
            ],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
                .enableUpcomingFeature("InternalImportsByDefault"),
                .enableUpcomingFeature("MemberImportVisibility"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
            ]
        ),
        .testTarget(
            name: "CovalentRPCTests",
            dependencies: ["CovalentRPC"],
            swiftSettings: [.enableUpcomingFeature("NonisolatedNonsendingByDefault")]
        ),
        .testTarget(
            name: "CovalentRPCURLSessionTests",
            dependencies: ["CovalentRPC", "CovalentRPCURLSession"],
            swiftSettings: [.enableUpcomingFeature("NonisolatedNonsendingByDefault")]
        ),
    ]
)
