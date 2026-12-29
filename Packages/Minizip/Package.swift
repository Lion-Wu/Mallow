// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Minizip",
    platforms: [.iOS(.v18), .macOS(.v15), .visionOS(.v2)],
    products: [.library(name: "Minizip", type: .static, targets: ["Minizip"])],
    targets: [
        .target(
            name: "Minizip",
            cSettings: [
                .define("MZ_TARGET_APPSTORE", to: "1"),
                .define("HAVE_ARC4RANDOM_BUF"),
                .define("HAVE_ZLIB"),
                .define("ZLIB_COMPAT")
            ],
            linkerSettings: [.linkedLibrary("z"), .linkedFramework("Security")]
        )
    ]
)
