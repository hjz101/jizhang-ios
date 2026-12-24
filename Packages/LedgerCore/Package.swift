// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LedgerCore",
    platforms: [
        .iOS(.v26),
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "LedgerCore",
            targets: ["LedgerCore"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0")
    ],
    targets: [
        .target(
            name: "LedgerCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift")
            ]
        ),
        .testTarget(
            name: "LedgerCoreTests",
            dependencies: [
                "LedgerCore",
                .product(name: "GRDB", package: "GRDB.swift")
            ]
        )
    ]
)
