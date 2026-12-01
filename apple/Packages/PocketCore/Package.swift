// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "PocketCore",
    platforms: [.iOS("18.0"), .macOS(.v14)],
    products: [.library(name: "PocketCore", targets: ["PocketCore"])],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"]), .brew(["sqlite3"])]),
        .target(name: "PocketCore", dependencies: ["CSQLite"]),
        .testTarget(name: "PocketCoreTests", dependencies: ["PocketCore"])
    ]
)
