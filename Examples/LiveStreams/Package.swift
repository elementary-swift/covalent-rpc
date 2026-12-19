// swift-tools-version:6.5
import PackageDescription

let package = Package(
    name: "elementary-live-streams",
    platforms: [.macOS(.v27)],
    dependencies: [
        .package(name: "covalent-rpc", path: "../.."),
        .package(url: "https://github.com/elementary-swift/elementary-ui.git", from: "0.10.0"),
        .package(url: "https://github.com/elementary-swift/elementary-flow.git", from: "0.1.0"),
        .package(url: "https://github.com/swiftwasm/JavaScriptKit.git", from: "0.65.0"),
        .package(url: "https://github.com/swiftlang/swift-serialization.git", .upToNextMinor(from: "0.1.1")),
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.29.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.6.0"),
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
                .product(name: "Serialization", package: "swift-serialization"),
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
            name: "Server",
            dependencies: [
                "Shared",
                .product(name: "CovalentRPC", package: "covalent-rpc"),
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "Logging", package: "swift-log"),
            ]
        ),
        .testTarget(
            name: "LiveTests",
            dependencies: [
                "Server",
                "Shared",
                .product(name: "CovalentRPC", package: "covalent-rpc"),
            ]
        ),
    ]
)
