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
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        .package(url: "https://github.com/swiftcsv/SwiftCSV.git", from: "0.9.0"),
        .package(url: "https://github.com/CoreOffice/CoreXLSX.git", from: "0.14.0"),
        .package(url: "https://github.com/ZipArchive/ZipArchive.git", from: "2.5.0")
    ],
    targets: [
        .target(
            name: "LedgerCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "SwiftCSV", package: "SwiftCSV"),
                .product(name: "CoreXLSX", package: "CoreXLSX"),
                .product(name: "ZipArchive", package: "ZipArchive")
            ]
        ),
        .testTarget(
            name: "LedgerCoreTests",
            dependencies: [
                "LedgerCore",
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "ZipArchive", package: "ZipArchive")
            ]
        )
    ]
)
