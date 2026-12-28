// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SixMoney",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "LedgerCore", targets: ["LedgerCore"]),
        .library(name: "LedgerStore", targets: ["LedgerStore"]),
        .library(name: "OneMoneyCSV", targets: ["OneMoneyCSV"]),
        .library(name: "LedgerPresentation", targets: ["LedgerPresentation"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0"),
    ],
    targets: [
        .systemLibrary(name: "CSQLite", providers: [.apt(["libsqlite3-dev"])]),
        .target(
            name: "LedgerCore",
            dependencies: [.product(name: "Crypto", package: "swift-crypto")]
        ),
        .target(name: "LedgerStore", dependencies: ["LedgerCore", "CSQLite"]),
        .target(name: "OneMoneyCSV", dependencies: ["LedgerCore"]),
        .target(name: "LedgerPresentation", dependencies: ["LedgerCore"]),
        .testTarget(name: "LedgerCoreTests", dependencies: ["LedgerCore"]),
        .testTarget(
            name: "OneMoneyCSVTests",
            dependencies: ["OneMoneyCSV", "LedgerCore", "LedgerStore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "LedgerStoreTests",
            dependencies: ["LedgerStore", "LedgerCore", "OneMoneyCSV"]
        ),
        .testTarget(
            name: "LedgerPresentationTests",
            dependencies: ["LedgerPresentation", "LedgerCore"]
        ),
    ]
)
