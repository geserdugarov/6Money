// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SixMoney",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "LedgerCore", targets: ["LedgerCore"]),
        .library(name: "LedgerStore", targets: ["LedgerStore"]),
        .library(name: "LedgerPresentation", targets: ["LedgerPresentation"]),
    ],
    targets: [
        .systemLibrary(name: "CSQLite", providers: [.apt(["libsqlite3-dev"])]),
        .target(name: "LedgerCore"),
        .target(name: "LedgerStore", dependencies: ["LedgerCore", "CSQLite"]),
        .target(name: "LedgerPresentation", dependencies: ["LedgerCore"]),
        .testTarget(name: "LedgerCoreTests", dependencies: ["LedgerCore"]),
        .testTarget(
            name: "LedgerStoreTests",
            dependencies: ["LedgerStore", "LedgerCore"]
        ),
        .testTarget(
            name: "LedgerPresentationTests",
            dependencies: ["LedgerPresentation", "LedgerCore"]
        ),
    ]
)
