// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SessionOrb",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "SessionOrb", targets: ["SessionOrb"])
    ],
    targets: [
        .executableTarget(
            name: "SessionOrb",
            path: "Sources/SessionOrb",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Network")
            ]
        ),
        .testTarget(
            name: "SessionOrbTests",
            dependencies: ["SessionOrb"],
            path: "Tests/SessionOrbTests"
        )
    ]
)
