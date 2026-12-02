// swift-tools-version: 5.9
// Test-only package for the pure-Foundation flow coordinator (#503). The plugin
// package depends on ../FlutterFramework, which only the flutter tool generates,
// so it cannot be `swift test`ed directly. tool/sync.sh copies the coordinator
// source in (the copy is gitignored).
import PackageDescription

let package = Package(
    name: "coordinator_tests",
    platforms: [.macOS("10.15")],
    targets: [
        .target(name: "OidcFlowCore", path: "Sources/OidcFlowCore"),
        .testTarget(
            name: "OidcFlowCoreTests",
            dependencies: ["OidcFlowCore"],
            path: "Tests/OidcFlowCoreTests"
        ),
    ]
)
