// swift-tools-version:6.5
import PackageDescription

// Runs each client executor against a real server: see `run.sh`.
let package = Package(
    name: "integration-tests",
    platforms: [.macOS(.v27)],
    dependencies: [
        .package(name: "covalent-rpc", path: ".."),
        .package(url: "https://github.com/swiftlang/swift-serialization.git", .upToNextMinor(from: "0.1.1")),
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.29.0"),
        .package(url: "https://github.com/swiftwasm/JavaScriptKit.git", from: "0.65.0"),
    ],
    targets: [
        .target(
            name: "TestService",
            dependencies: [
                .product(name: "CovalentRPC", package: "covalent-rpc"),
                .product(name: "Serialization", package: "swift-serialization"),
            ],
            // The Wasm SDK's static stdlib doesn't link Distributed on its own.
            linkerSettings: [.linkedLibrary("swiftDistributed", .when(platforms: [.wasi]))]
        ),
        .executableTarget(
            name: "TestServer",
            dependencies: [
                "TestService",
                .product(name: "CovalentRPC", package: "covalent-rpc"),
                .product(name: "Hummingbird", package: "hummingbird"),
            ]
        ),
        // JavaScriptKit's test packager skips conditional dependencies when it gathers BridgeJS glue,
        // so the ones with glue are unconditional.
        .testTarget(
            name: "ClientTests",
            dependencies: [
                "TestService",
                .product(name: "CovalentRPC", package: "covalent-rpc"),
                .product(name: "CovalentRPCURLSession", package: "covalent-rpc", condition: .when(platforms: [.macOS, .linux])),
                .product(name: "CovalentRPCFetch", package: "covalent-rpc"),
                .product(name: "JavaScriptKit", package: "JavaScriptKit"),
                // Natively it would take over the global executor, which aborts on Linux.
                .product(
                    name: "JavaScriptEventLoopTestSupport",
                    package: "JavaScriptKit",
                    condition: .when(platforms: [.wasi])
                ),
            ]
        ),
    ]
)
