// swift-tools-version: 5.10
import PackageDescription
import Foundation

let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let vendorLib = "\(here)/vendor"

let package = Package(
    name: "GoftarStudio",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "GoftarStudio", targets: ["GoftarStudio"]),
        .executable(name: "goftar-bench", targets: ["goftar-bench"]),
        .library(name: "GoftarKit", targets: ["GoftarKit"])
    ],
    targets: [
        .target(
            name: "CTinyASR",
            path: "Sources/CTinyASR",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedLibrary("z"),
                .unsafeFlags(["-L\(vendorLib)", "-ltinyasr"])
            ]
        ),
        .target(
            name: "GoftarKit",
            dependencies: ["CTinyASR"],
            path: "Sources/GoftarKit",
            resources: [.process("Resources")],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "GoftarStudio",
            dependencies: ["GoftarKit", "CTinyASR"],
            path: "Sources/GoftarStudio"
        ),
        .executableTarget(
            name: "goftar-bench",
            dependencies: ["GoftarKit", "CTinyASR"],
            path: "Sources/goftar-bench"
        )
    ]
)
