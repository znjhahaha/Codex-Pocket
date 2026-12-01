// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "PocketWire",
    platforms: [.iOS("18.0"), .macOS(.v14)],
    products: [.library(name: "PocketWire", targets: ["PocketWire"])],
    targets: [
        .binaryTarget(name: "PocketWireFFI", path: "PocketWire.xcframework"),
        .target(name: "PocketWire", dependencies: ["PocketWireFFI"], path: "Generated",
                exclude: ["PocketWireFFI.h", "PocketWireFFI.modulemap"],
                resources: [.copy("Licenses")],
                linkerSettings: [.linkedLibrary("c++"), .linkedLibrary("z"),
                                 .linkedFramework("Security"), .linkedFramework("SystemConfiguration")])
    ]
)
