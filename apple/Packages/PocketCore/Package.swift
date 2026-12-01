// swift-tools-version: 5.10
import PackageDescription

// Apple destinations resolve sqlite3 from their selected SDK. Host pkg-config can
// inject Homebrew's macOS dylib into an iPhone or simulator link.
#if os(Linux)
let sqliteTarget = Target.systemLibrary(name: "CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])])
#else
let sqliteTarget = Target.systemLibrary(name: "CSQLite")
#endif

let package = Package(
    name: "PocketCore",
    platforms: [.iOS("18.0"), .macOS(.v14)],
    products: [.library(name: "PocketCore", targets: ["PocketCore"])],
    targets: [
        sqliteTarget,
        .target(name: "PocketCore", dependencies: ["CSQLite"]),
        .testTarget(name: "PocketCoreTests", dependencies: ["PocketCore"])
    ]
)
