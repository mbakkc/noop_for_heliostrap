// swift-tools-version: 5.9
import PackageDescription

// Everything here is UI-free and Bluetooth-free, so `swift test` covers it on macOS and Linux.
let package = Package(
    name: "HelioKit",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "HelioProtocol", targets: ["HelioProtocol"]),
        .library(name: "HelioAnalytics", targets: ["HelioAnalytics"]),
        .library(name: "HelioStore", targets: ["HelioStore"]),
    ],
    targets: [
        .target(name: "HelioProtocol"),
        .target(name: "HelioAnalytics", dependencies: ["HelioProtocol"]),
        // Only used on Linux; Apple platforms ship their own SQLite3 module.
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])]),
        .target(
            name: "HelioStore",
            dependencies: [
                "HelioAnalytics",
                "HelioProtocol",
                .target(name: "CSQLite", condition: .when(platforms: [.linux])),
            ]
        ),
        .testTarget(name: "HelioProtocolTests", dependencies: ["HelioProtocol", "HelioStore"], resources: [.copy("Fixtures")]),
        .testTarget(name: "HelioAnalyticsTests", dependencies: ["HelioAnalytics", "HelioProtocol"]),
        .testTarget(name: "HelioStoreTests", dependencies: ["HelioStore", "HelioProtocol", "HelioAnalytics"]),
    ]
)
